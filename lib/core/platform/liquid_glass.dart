import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Optical make-up of one glass surface, in logical pixels.
@immutable
class LiquidGlassStyle {
  const LiquidGlassStyle({
    required this.tint,
    this.blurSigma = 20,
    this.bevel = 9,
    this.thickness = 20,
    this.ior = 1.45,
  });

  /// Base tint opacity; the shader thickens it over busy content.
  final double tint;

  /// Light scattering in the flat interior, as a Gaussian sigma. The bevel
  /// scatters much less, so what it refracts stays readable.
  final double blurSigma;

  /// Width of the rounded edge that bends light.
  final double bevel;

  /// Depth of the slab: how far a bent ray travels before the backdrop.
  final double thickness;

  /// Index of refraction. Window glass is about 1.5.
  final double ior;

  /// Blur for the flat interior's own pass: with the light blur every
  /// surface gets before the shader, it adds up to [blurSigma].
  double get preBlurSigma =>
      math.min(LiquidGlass._preBlur, math.max(0.0, blurSigma));

  double get interiorSigma => math.sqrt(
    math.max(0.0, blurSigma * blurSigma - preBlurSigma * preBlurSigma),
  );

  @override
  bool operator ==(Object other) =>
      other is LiquidGlassStyle &&
      other.tint == tint &&
      other.blurSigma == blurSigma &&
      other.bevel == bevel &&
      other.thickness == thickness &&
      other.ior == ior;

  @override
  int get hashCode => Object.hash(tint, blurSigma, bevel, thickness, ior);
}

/// The Liquid Glass fragment program: loaded once, used by every in-window
/// glass surface. It runs on the GPU through Impeller (Metal on macOS), the
/// only renderer that can use a shader as a backdrop filter, so [ready] stays
/// false elsewhere (tests included) and callers keep the plain frost.
abstract final class LiquidGlass {
  static const String shadedAsset = 'shaders/liquid_glass.frag';

  /// Experiment: the same surface as a small path tracer. Same uniforms.
  static const String pathTracedAsset = 'shaders/liquid_glass_rt.frag';

  /// Dev builds opt in with `--dart-define=GLASS_RT=true`.
  static const bool pathTraced = bool.fromEnvironment('GLASS_RT');

  static const String asset = pathTraced ? pathTracedAsset : shadedAsset;

  /// Blur the engine applies before the shader; the shader adds the rest.
  static const double _preBlur = 6;

  static ui.FragmentProgram? _program;

  /// Turns true once the shader can be used; surfaces listen and upgrade.
  static final ValueNotifier<bool> ready = ValueNotifier<bool>(false);

  /// Where the pointer is in its window, in physical pixels, or null when
  /// it has left: the glass's moving light.
  static Offset? _pointer;

  /// Glass layers in the scene, each with where it last sat in the window.
  static final Set<_LiquidGlassLayer> _surfaces = <_LiquidGlassLayer>{};

  /// How far, in units of a surface's reach, the pointer light carries. The
  /// shaders fade it to nothing at the same distance.
  static const double _lightRange = 2.5;

  static Future<void> load() async {
    if (_program != null || !ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _program = await ui.FragmentProgram.fromAsset(asset);
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
      ready.value = true;
    } on Object catch (e) {
      // A missing or uncompilable shader must not take the chrome down.
      debugPrint('Liquid Glass shader unavailable: $e');
    }
  }

  /// For frame-pacing probes: switch every surface to [asset], or to the
  /// plain frost with null, so variants can be compared within one run.
  @visibleForTesting
  static Future<void> debugUse(String? asset) async {
    ready.value = false;
    // Let the surfaces drop the shaders they built from the old program.
    await SchedulerBinding.instance.endOfFrame;
    if (asset == null) return;
    _program = await ui.FragmentProgram.fromAsset(asset);
    ready.value = true;
  }

  static void _onPointer(PointerEvent event) {
    // In the pixels of the view the event came from: a window on a second
    // display can have a different scale.
    final scale =
        ui.PlatformDispatcher.instance
            .view(id: event.viewId)
            ?.devicePixelRatio ??
        1.0;
    final next = switch (event) {
      PointerHoverEvent() ||
      PointerMoveEvent() ||
      PointerDownEvent() => event.position * scale,
      PointerRemovedEvent() => null,
      _ => _pointer,
    };
    final was = _pointer;
    if (next == was) return;
    _pointer = next;
    // Nothing is dirty, but the highlights depend on the pointer: composite
    // again, though only while it is close enough to light something.
    if (_lights(was) || _lights(next)) {
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  static bool _lights(Offset? pointer) =>
      pointer != null &&
      _surfaces.any(
        (s) => s._window.inflate(s._reach * _lightRange).contains(pointer),
      );
}

/// Refracting glass over whatever is painted behind [child]: a light blur,
/// then the Liquid Glass shader. Clip it to the surface's shape. Requires
/// [LiquidGlass.ready].
class LiquidGlassBackdrop extends SingleChildRenderObjectWidget {
  const LiquidGlassBackdrop({
    super.key,
    required this.radius,
    required this.dark,
    required this.style,
    required Widget super.child,
  });

  final double radius;
  final bool dark;
  final LiquidGlassStyle style;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderLiquidGlass(
    program: LiquidGlass._program!,
    radius: radius,
    dark: dark,
    style: style,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderLiquidGlass)
      ..radius = radius
      ..dark = dark
      ..style = style;
  }
}

class _RenderLiquidGlass extends RenderProxyBox {
  _RenderLiquidGlass({
    required ui.FragmentProgram program,
    required this._radius,
    required this._dark,
    required this._style,
  }) : _shader = program.fragmentShader();

  final ui.FragmentShader _shader;
  final LayerHandle<ClipRRectLayer> _interiorClip =
      LayerHandle<ClipRRectLayer>();
  final LayerHandle<BackdropFilterLayer> _interiorBlur =
      LayerHandle<BackdropFilterLayer>();

  double _radius;
  set radius(double v) {
    if (v == _radius) return;
    _radius = v;
    markNeedsPaint();
  }

  bool _dark;
  set dark(bool v) {
    if (v == _dark) return;
    _dark = v;
    markNeedsPaint();
  }

  LiquidGlassStyle _style;
  set style(LiquidGlassStyle v) {
    if (v == _style) return;
    _style = v;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      layer = null;
      return;
    }
    // The flat interior is frosted by the engine's own blur, which costs a
    // fraction of what shader taps do over a sheet-sized area. The shader
    // then only scatters along the bevel, where the blur must vary.
    final box = offset & size;
    final inner = box.deflate(_style.bevel);
    final frost = _style.interiorSigma;
    if (inner.shortestSide > 1 && frost > 0) {
      final corner = math.min(_radius, size.shortestSide / 2) - _style.bevel;
      final blur = _interiorBlur.layer ??= _FrostLayer();
      // Not shared between surfaces through a backdrop key: tried on the tab
      // strip and toolbar, and the second surface lost its frost.
      blur.filter = ui.ImageFilter.blur(sigmaX: frost, sigmaY: frost);
      _interiorClip.layer = context.pushClipRRect(
        true,
        Offset.zero,
        inner,
        RRect.fromRectAndRadius(inner, Radius.circular(math.max(corner, 0))),
        (context, _) => context.pushLayer(blur, (_, _) {}, Offset.zero),
        oldLayer: _interiorClip.layer,
      );
    } else {
      _interiorClip.layer = null;
      _interiorBlur.layer = null;
    }
    final glass = (layer as _LiquidGlassLayer?) ?? _LiquidGlassLayer(_shader);
    glass
      ..rect = box
      ..radius = _radius
      ..dark = _dark
      ..style = _style;
    layer = glass;
    context.pushLayer(glass, super.paint, offset);
  }

  @override
  void dispose() {
    _interiorClip.layer = null;
    _interiorBlur.layer = null;
    _shader.dispose();
    super.dispose();
  }
}

/// The shadow a glass surface casts on what lies around it. With
/// [adaptive] it is drawn by the shader from the content itself: stronger
/// over bright content, close to nothing over dark. Otherwise, and wherever
/// the shader cannot run, it is a plain soft shadow. Wrap the clipped
/// surface with it; the shadow paints outside the surface's own box.
class LiquidGlassShadow extends SingleChildRenderObjectWidget {
  const LiquidGlassShadow({
    super.key,
    required this.radius,
    required this.dark,
    required this.adaptive,
    required Widget super.child,
  });

  final double radius;
  final bool dark;
  final bool adaptive;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderGlassShadow(
    radius: radius,
    dark: dark,
    adaptive: adaptive && LiquidGlass.ready.value,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderGlassShadow)
      ..radius = radius
      ..dark = dark
      ..adaptive = adaptive && LiquidGlass.ready.value;
  }
}

class _RenderGlassShadow extends RenderProxyBox {
  _RenderGlassShadow({
    required this._radius,
    required this._dark,
    required this._adaptive,
  });

  /// How far the shadow reaches and how far it drops, logical pixels.
  static const double extent = 26;
  static const double drop = 8;

  final LayerHandle<ClipRectLayer> _clip = LayerHandle<ClipRectLayer>();
  final LayerHandle<_LiquidGlassLayer> _shade =
      LayerHandle<_LiquidGlassLayer>();
  ui.FragmentShader? _shader;

  double _radius;
  set radius(double v) {
    if (v == _radius) return;
    _radius = v;
    markNeedsPaint();
  }

  bool _dark;
  set dark(bool v) {
    if (v == _dark) return;
    _dark = v;
    markNeedsPaint();
  }

  bool _adaptive;
  set adaptive(bool v) {
    if (v == _adaptive) return;
    _adaptive = v;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _adaptive;

  @override
  void paint(PaintingContext context, Offset offset) {
    final box = offset & size;
    if (_adaptive) {
      final shader = _shader ??= LiquidGlass._program!.fragmentShader();
      final shade = (_shade.layer ??= _LiquidGlassLayer(shader, shadow: true))
        ..rect = box
        ..radius = _radius
        ..dark = _dark;
      _clip.layer = context.pushClipRect(
        true,
        Offset.zero,
        box.inflate(extent + drop),
        (context, _) => context.pushLayer(shade, (_, _) {}, Offset.zero),
        oldLayer: _clip.layer,
      );
    } else {
      _clip.layer = null;
      _shade.layer = null;
      // Built again when needed, from whichever program is current then.
      _shader?.dispose();
      _shader = null;
      final shape = RRect.fromRectAndRadius(
        box,
        Radius.circular(math.min(_radius, size.shortestSide / 2)),
      );
      context.canvas
        ..save()
        // Only around the slab: under it, the shadow would grey the glass.
        ..clipPath(
          Path.combine(
            PathOperation.difference,
            Path()..addRect(box.inflate(extent + drop)),
            Path()..addRRect(shape),
          ),
        )
        ..drawRRect(
          shape.shift(const Offset(0, drop * 0.6)),
          Paint()
            ..color = Color.fromRGBO(0, 0, 0, _dark ? 0.34 : 0.16)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, extent / 3),
        )
        ..restore();
    }
    super.paint(context, offset);
  }

  @override
  void dispose() {
    _clip.layer = null;
    _shade.layer = null;
    _shader?.dispose();
    super.dispose();
  }
}

/// The interior's frost. Inside another glass surface it does nothing: the
/// outer surface has already frosted what is behind, and a second copy and
/// blur would only cost.
class _FrostLayer extends BackdropFilterLayer {
  @override
  void addToScene(ui.SceneBuilder builder) {
    for (ContainerLayer? p = parent; p != null; p = p.parent) {
      if (p is BackdropFilterLayer) return;
    }
    super.addToScene(builder);
  }
}

/// A backdrop filter whose shader is told where the surface sits in the
/// window. That is only known when the scene is composited: an ancestor
/// layer can move this one (window resize, a popover following its anchor)
/// without it being painted again, so the rect is resolved in [addToScene].
class _LiquidGlassLayer extends BackdropFilterLayer {
  // Left on the default blend. `BlendMode.src` was tried: it removed a
  // hard-edged patch where one surface's shadow overlaps another surface,
  // but thin bars then lost their interior frost on screen.
  _LiquidGlassLayer(this._shader, {this.shadow = false});

  final ui.FragmentShader _shader;

  /// Draws the surface's shadow instead of the surface.
  final bool shadow;

  /// The surface in this layer's own coordinates.
  Rect rect = Rect.zero;
  double radius = 0;
  bool dark = true;
  LiquidGlassStyle style = const LiquidGlassStyle(tint: 0.5);

  /// Where the surface last sat in the window, and how far its pointer
  /// light reaches, both in physical pixels.
  Rect _window = Rect.zero;
  double _reach = 0;

  @override
  bool get alwaysNeedsAddToScene => true;

  @override
  void attach(covariant Object owner) {
    super.attach(owner);
    if (!shadow) LiquidGlass._surfaces.add(this);
  }

  @override
  void detach() {
    LiquidGlass._surfaces.remove(this);
    super.detach();
  }

  /// Whether [layer] draws its children into a pass of its own, where
  /// window coordinates no longer hold.
  static bool _ownPass(ContainerLayer layer) =>
      (layer is OpacityLayer && layer.alpha != 255) ||
      layer is ColorFilterLayer ||
      layer is ShaderMaskLayer ||
      layer is ImageFilterLayer ||
      // Glass inside glass: the inner surface sits in the outer one's pass.
      layer is BackdropFilterLayer ||
      (layer is ClipRectLayer &&
          layer.clipBehavior == Clip.antiAliasWithSaveLayer) ||
      (layer is ClipRRectLayer &&
          layer.clipBehavior == Clip.antiAliasWithSaveLayer) ||
      (layer is ClipPathLayer &&
          layer.clipBehavior == Clip.antiAliasWithSaveLayer);

  @override
  void addToScene(ui.SceneBuilder builder) {
    final ancestors = <ContainerLayer>[];
    for (ContainerLayer? p = parent; p != null; p = p.parent) {
      ancestors.add(p);
    }
    // Root first; the root layer carries the device pixel ratio, so the
    // result is in the physical pixels the filter input uses.
    final toWindow = Matrix4.identity();
    var faded = false;
    var nested = false;
    for (var i = ancestors.length - 1; i >= 0; i--) {
      final layer = ancestors[i];
      layer.applyTransform(i == 0 ? this : ancestors[i - 1], toWindow);
      // Inside an offscreen pass (a fade, a filter, another glass surface)
      // fall back to tint only.
      if (_ownPass(layer)) faded = true;
      if (layer is BackdropFilterLayer) nested = true;
    }
    if (shadow && faded) {
      addChildrenToScene(builder);
      return;
    }
    final r = MatrixUtils.transformRect(toWindow, rect);
    final scale = rect.width > 0 ? r.width / rect.width : 1.0;
    final pointer = LiquidGlass._pointer;
    _window = r;
    _reach = style.bevel * 14 * scale; // matches `reach` in the shaders
    _shader
      ..setFloat(2, r.left)
      ..setFloat(3, r.top)
      ..setFloat(4, r.width)
      ..setFloat(5, r.height)
      ..setFloat(6, radius * scale)
      ..setFloat(7, (shadow ? _RenderGlassShadow.extent : style.bevel) * scale)
      ..setFloat(
        8,
        (shadow ? _RenderGlassShadow.drop : style.thickness) * scale,
      )
      ..setFloat(9, style.ior)
      ..setFloat(10, dark ? 1 : 0)
      ..setFloat(11, shadow ? (dark ? 0.55 : 0.30) : style.tint)
      ..setFloat(12, shadow ? 3 : (faded ? 1 : 0))
      // Scatter radius along the bevel: a disc of radius R spreads light like
      // a Gaussian of sigma R / 2.
      ..setFloat(13, 2 * style.interiorSigma * scale)
      ..setFloat(14, pointer?.dx ?? 0)
      ..setFloat(15, pointer?.dy ?? 0)
      ..setFloat(16, pointer == null ? 0 : 1);
    // Bilinear: the default is nearest-neighbour, and refracted lookups land
    // between pixels, which would shimmer along the bevel.
    final optics = ui.ImageFilter.shader(
      _shader,
      filterQuality: ui.FilterQuality.low,
    );
    engineLayer = builder.pushBackdropFilter(
      // Glass inside glass skips the light blur too: the outer surface has
      // frosted its backdrop already.
      shadow || nested || style.preBlurSigma == 0
          ? optics
          : ui.ImageFilter.compose(
              outer: optics,
              inner: ui.ImageFilter.blur(
                sigmaX: style.preBlurSigma,
                sigmaY: style.preBlurSigma,
              ),
            ),
      blendMode: blendMode,
      oldLayer: engineLayer as ui.BackdropFilterEngineLayer?,
    );
    addChildrenToScene(builder);
    builder.pop();
  }
}
