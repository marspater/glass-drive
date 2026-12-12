import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../logging/app_logger.dart';

/// Optical make-up of one glass surface, in logical pixels.
@immutable
class LiquidGlassStyle {
  const LiquidGlassStyle({
    required this.tint,
    this.tintColor,
    this.blurSigma = 20,
    this.scatterSigma = LiquidGlass._scatter,
    this.bevel = 9,
    this.thickness = 20,
    this.ior = 1.45,
    this.specularAmbient,
  });

  /// Base tint opacity; the shader thickens it over busy content.
  final double tint;

  /// Optional tokenized surface tint color; when null, the shaders use their
  /// built-in cool slate default.
  final Color? tintColor;

  /// Frost of the whole surface, rim and face alike, as a Gaussian sigma.
  /// One blur pass applies it before the shader, so the rim refracts the
  /// same blurred backdrop the face shows.
  final double blurSigma;

  /// Extra scatter the shader adds where the rim bends light, as a Gaussian
  /// sigma at the outer edge, easing to nothing where the face goes flat.
  final double scatterSigma;

  /// Width of the rounded edge that bends light.
  final double bevel;

  /// Depth of the slab: how far a bent ray travels before the backdrop.
  final double thickness;

  /// Index of refraction. Window glass is about 1.5.
  final double ior;

  /// Ambient light the top face mirrors (`u_specular_ambient`). Null keeps
  /// the shaders' built-in appearance default.
  final double? specularAmbient;

  @override
  bool operator ==(Object other) =>
      other is LiquidGlassStyle &&
      other.tint == tint &&
      other.tintColor == tintColor &&
      other.blurSigma == blurSigma &&
      other.scatterSigma == scatterSigma &&
      other.bevel == bevel &&
      other.thickness == thickness &&
      other.ior == ior &&
      other.specularAmbient == specularAmbient;

  @override
  int get hashCode => Object.hash(
    tint,
    tintColor,
    blurSigma,
    scatterSigma,
    bevel,
    thickness,
    ior,
    specularAmbient,
  );
}

/// The Liquid Glass fragment program: loaded once, used by every in-window
/// glass surface. It runs on the GPU through Impeller (Metal on macOS), the
/// only renderer that can use a shader as a backdrop filter, so [ready] stays
/// false elsewhere (tests included) and callers keep the plain frost.
abstract final class LiquidGlass {
  static const String shadedAsset = 'shaders/liquid_glass.frag';

  /// Experiment: the same surface as a small path tracer. Same uniforms.
  static const String pathTracedAsset = 'shaders/liquid_glass_rt.frag';

  /// Custom convex droplet shader for circular video-card play buttons.
  static const String playButtonAsset = 'shaders/liquid_glass_play_button.frag';

  /// Dev builds opt in with `--dart-define=GLASS_RT=true`.
  static const bool pathTraced = bool.fromEnvironment('GLASS_RT');

  static const String asset = pathTraced ? pathTracedAsset : shadedAsset;

  /// Default rim scatter; see [LiquidGlassStyle.scatterSigma].
  static const double _scatter = 3;

  static ui.FragmentProgram? _program;
  static ui.FragmentProgram? _playButtonProgram;
  static bool _pointerRouteAdded = false;

  /// Turns true once the shader can be used; surfaces listen and upgrade.
  static final ValueNotifier<bool> ready = ValueNotifier<bool>(false);

  /// Turns true once the play-button lens shader can be used.
  static final ValueNotifier<bool> playButtonReady = ValueNotifier<bool>(false);

  /// Where the pointer is in each window, in physical pixels: the glass's
  /// moving light.
  static final Map<int, Offset> _pointers = <int, Offset>{};

  /// Glass layers in the scene, each with where it last sat in the window.
  static final Set<_PointerLitSurface> _surfaces = <_PointerLitSurface>{};

  /// How far, in units of a surface's reach, the pointer light carries. The
  /// shaders fade it to nothing at the same distance.
  static const double _lightRange = 2.5;

  static void _ensurePointerRoute() {
    if (_pointerRouteAdded) return;
    _pointerRouteAdded = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  static Future<void> load() async {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    final loads = <Future<void>>[
      if (_program == null)
        () async {
          try {
            _program = await ui.FragmentProgram.fromAsset(asset);
            _ensurePointerRoute();
            ready.value = true;
          } on Object catch (e) {
            // A missing or uncompilable shader must not take the chrome down.
            AppLogger.instance.warn(
              'LiquidGlass',
              'Liquid Glass shader unavailable',
              e,
            );
          }
        }(),
      if (_playButtonProgram == null)
        () async {
          try {
            _playButtonProgram = await ui.FragmentProgram.fromAsset(
              playButtonAsset,
            );
            _ensurePointerRoute();
            playButtonReady.value = true;
          } on Object catch (e) {
            AppLogger.instance.warn(
              'LiquidGlass',
              'Liquid Glass play-button shader unavailable',
              e,
            );
          }
        }(),
    ];
    if (loads.isNotEmpty) {
      await Future.wait<void>(loads);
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

  /// Loads or unloads the play-button lens shader in tests.
  @visibleForTesting
  static Future<void> debugUsePlayButton(String? asset) async {
    playButtonReady.value = false;
    await SchedulerBinding.instance.endOfFrame;
    if (asset == null) {
      _playButtonProgram = null;
      return;
    }
    _playButtonProgram = await ui.FragmentProgram.fromAsset(asset);
    playButtonReady.value = true;
  }

  @visibleForTesting
  static void handlePointerForTest(PointerEvent event) => _onPointer(event);

  @visibleForTesting
  static bool hasPointerForView(int viewId) => _pointers.containsKey(viewId);

  @visibleForTesting
  static void clearPointersForTest() => _pointers.clear();

  static void _onPointer(PointerEvent event) {
    // Surfaces under Reduce Motion ignore the pointer themselves, so nothing
    // lights and no frame is scheduled for it.
    // In the pixels of the view the event came from: a window on a second
    // display can have a different scale.
    final scale =
        ui.PlatformDispatcher.instance
            .view(id: event.viewId)
            ?.devicePixelRatio ??
        1.0;
    final prev = _pointers[event.viewId];
    final next = switch (event) {
      PointerHoverEvent() ||
      PointerMoveEvent() ||
      PointerDownEvent() => event.position * scale,
      PointerRemovedEvent() => null,
      _ => prev,
    };
    if (next == prev) return;
    if (next == null) {
      _pointers.remove(event.viewId);
    } else {
      _pointers[event.viewId] = next;
    }
    // Nothing is dirty, but the highlights depend on the pointer: composite
    // again, though only while it is close enough to light something.
    if (_lightsForView(event.viewId, prev) ||
        _lightsForView(event.viewId, next)) {
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  static bool _lightsForView(int viewId, Offset? pointer) =>
      pointer != null &&
      _surfaces.any(
        (s) =>
            s.viewId == viewId &&
            s.pointerLit &&
            s.windowRect.inflate(s.lightReach * _lightRange).contains(pointer),
      );
}

abstract interface class _PointerLitSurface {
  int get viewId;
  Rect get windowRect;
  double get lightReach;

  /// False under Reduce Motion, where the surface ignores the pointer.
  bool get pointerLit;
}

/// Refracting glass over whatever is painted behind [child]: one frost blur
/// over the whole surface, then the Liquid Glass shader. Clip it to the
/// surface's shape. Requires [LiquidGlass.ready].
class LiquidGlassBackdrop extends SingleChildRenderObjectWidget {
  const LiquidGlassBackdrop({
    super.key,
    required this.radius,
    required this.dark,
    required this.reduced,
    required this.style,
    required Widget super.child,
  });

  final double radius;
  final bool dark;

  /// Reduce Motion: no pointer lighting, so the glass stays still.
  final bool reduced;
  final LiquidGlassStyle style;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderLiquidGlass(
    program: LiquidGlass._program!,
    radius: radius,
    dark: dark,
    style: style,
    reduced: reduced,
    viewId: View.maybeOf(context)?.viewId ?? 0,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderLiquidGlass)
      ..radius = radius
      ..dark = dark
      ..style = style
      ..reduced = reduced
      ..viewId = View.maybeOf(context)?.viewId ?? 0;
  }
}

class _RenderLiquidGlass extends RenderProxyBox {
  _RenderLiquidGlass({
    required ui.FragmentProgram program,
    required this._radius,
    required this._dark,
    required this._reduced,
    required this._style,
    required this._viewId,
  }) : _shader = program.fragmentShader();

  final ui.FragmentShader _shader;

  double _radius;
  set radius(double v) {
    if (v == _radius) return;
    _radius = v;
    markNeedsPaint();
  }

  bool _dark;
  bool _reduced;

  /// Reduce Motion drops the pointer light; nothing else changes.
  set reduced(bool v) {
    if (v == _reduced) return;
    _reduced = v;
    markNeedsPaint();
  }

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

  int _viewId;
  set viewId(int v) {
    if (v == _viewId) return;
    _viewId = v;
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
    final box = offset & size;
    final glass = (layer as _LiquidGlassLayer?) ?? _LiquidGlassLayer(_shader);
    glass
      ..rect = box
      ..radius = _radius
      ..dark = _dark
      ..reduced = _reduced
      ..style = _style
      ..viewId = _viewId;
    layer = glass;
    context.pushLayer(glass, super.paint, offset);
  }

  @override
  void dispose() {
    _shader.dispose();
    super.dispose();
  }
}

Path _buildShadowCutoutPath(
  Rect box,
  RRect shape,
  double extent,
  double drop,
) => Path()
  ..fillType = PathFillType.evenOdd
  ..addRect(box.inflate(extent + drop))
  ..addRRect(shape);

void _drawFallbackGlassShadow(
  Canvas canvas,
  Path cutout,
  RRect shape, {
  required bool dark,
  required double extent,
  required double drop,
  double? strength,
}) {
  final alpha = strength != null
      ? (strength * (dark ? 0.62 : 0.54)).clamp(0.12, 0.52)
      : (dark ? 0.34 : 0.16);
  canvas
    ..save()
    // Only around the slab: under it, the shadow would grey the glass.
    ..clipPath(cutout)
    ..drawRRect(
      shape.shift(Offset(0, drop * 0.6)),
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, alpha)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, extent / 3),
    )
    ..restore();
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
    this.extent = _RenderGlassShadow.defaultExtent,
    this.drop = _RenderGlassShadow.defaultDrop,
    this.strength,
    required Widget super.child,
  });

  final double radius;
  final bool dark;
  final bool adaptive;
  final double extent;
  final double drop;
  final double? strength;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderGlassShadow(
    radius: radius,
    dark: dark,
    adaptive: adaptive && LiquidGlass.ready.value,
    extent: extent,
    drop: drop,
    strength: strength,
    viewId: View.maybeOf(context)?.viewId ?? 0,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderGlassShadow)
      ..radius = radius
      ..dark = dark
      ..adaptive = adaptive && LiquidGlass.ready.value
      ..extent = extent
      ..drop = drop
      ..strength = strength
      ..viewId = View.maybeOf(context)?.viewId ?? 0;
  }
}

class _RenderGlassShadow extends RenderProxyBox {
  _RenderGlassShadow({
    required this._radius,
    required this._dark,
    required this._adaptive,
    required this._extent,
    required this._drop,
    required this._strength,
    required this._viewId,
  });

  /// Default reach and drop offset in logical pixels.
  static const double defaultExtent = 26;
  static const double defaultDrop = 8;

  final LayerHandle<ClipRectLayer> _clip = LayerHandle<ClipRectLayer>();
  final LayerHandle<_LiquidGlassLayer> _shade =
      LayerHandle<_LiquidGlassLayer>();
  ui.FragmentShader? _shader;

  Path? _cachedCutout;
  Rect _cachedBox = Rect.zero;
  double _cachedRadius = -1;
  double _cachedExtent = -1;
  double _cachedDrop = -1;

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

  double _extent;
  set extent(double v) {
    if (v == _extent) return;
    _extent = v;
    markNeedsPaint();
  }

  double _drop;
  set drop(double v) {
    if (v == _drop) return;
    _drop = v;
    markNeedsPaint();
  }

  double? _strength;
  set strength(double? v) {
    if (v == _strength) return;
    _strength = v;
    markNeedsPaint();
  }

  int _viewId;
  set viewId(int v) {
    if (v == _viewId) return;
    _viewId = v;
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
        ..dark = _dark
        ..viewId = _viewId
        ..shadowExtent = _extent
        ..shadowDrop = _drop
        ..shadowStrength = _strength;
      _clip.layer = context.pushClipRect(
        true,
        Offset.zero,
        box.inflate(_extent + _drop),
        (context, _) => context.pushLayer(shade, (_, _) {}, Offset.zero),
        oldLayer: _clip.layer,
      );
    } else {
      _clip.layer = null;
      _shade.layer = null;
      // Built again when needed, from whichever program is current then.
      _shader?.dispose();
      _shader = null;
      final effectiveRadius = math.min(_radius, size.shortestSide / 2);
      final shape = RRect.fromRectAndRadius(
        box,
        Radius.circular(effectiveRadius),
      );
      if (_cachedCutout == null ||
          _cachedBox != box ||
          _cachedRadius != effectiveRadius ||
          _cachedExtent != _extent ||
          _cachedDrop != _drop) {
        _cachedCutout = _buildShadowCutoutPath(box, shape, _extent, _drop);
        _cachedBox = box;
        _cachedRadius = effectiveRadius;
        _cachedExtent = _extent;
        _cachedDrop = _drop;
      }
      _drawFallbackGlassShadow(
        context.canvas,
        _cachedCutout!,
        shape,
        dark: _dark,
        extent: _extent,
        drop: _drop,
        strength: _strength,
      );
    }
    super.paint(context, offset);
  }

  @override
  void dispose() {
    _clip.layer = null;
    _shade.layer = null;
    _shader?.dispose();
    _cachedCutout = null;
    super.dispose();
  }
}

/// A backdrop filter whose shader is told where the surface sits in the
/// window. That is only known when the scene is composited: an ancestor
/// layer can move this one (window resize, a popover following its anchor)
/// without it being painted again, so the rect is resolved in [addToScene].
class _LiquidGlassLayer extends BackdropFilterLayer
    implements _PointerLitSurface {
  // Left on the default blend, so where the filter output is see-through
  // the backdrop shows under it. The shader keeps its lookups inside the
  // surface, where the engine has frosted the input, so no unfrosted
  // patch shows through at the rim.
  _LiquidGlassLayer(this._shader, {this.shadow = false});

  final ui.FragmentShader _shader;

  /// Draws the surface's shadow instead of the surface.
  final bool shadow;

  /// The surface in this layer's own coordinates.
  Rect rect = Rect.zero;
  double radius = 0;
  bool dark = true;

  /// Reduce Motion: no pointer light on this surface.
  bool reduced = false;

  @override
  bool get pointerLit => !reduced;
  @override
  int viewId = 0;
  LiquidGlassStyle style = const LiquidGlassStyle(tint: 0.5);
  double shadowExtent = _RenderGlassShadow.defaultExtent;
  double shadowDrop = _RenderGlassShadow.defaultDrop;
  double? shadowStrength;

  ui.Picture? _fallbackPicture;
  Rect _fbRect = Rect.zero;
  double _fbRadius = -1;
  bool _fbDark = false;
  double _fbExtent = -1;
  double _fbDrop = -1;
  double? _fbStrength;

  /// Where the surface last sat in the window, and how far its pointer
  /// light reaches, both in physical pixels.
  Rect _window = Rect.zero;
  double _reach = 0;

  @override
  Rect get windowRect => _window;

  @override
  double get lightReach => _reach;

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

  void _clearFallbackPicture() {
    _fallbackPicture?.dispose();
    _fallbackPicture = null;
  }

  ui.Picture _resolveFallbackShadowPicture() {
    if (_fallbackPicture != null &&
        _fbRect == rect &&
        _fbRadius == radius &&
        _fbDark == dark &&
        _fbExtent == shadowExtent &&
        _fbDrop == shadowDrop &&
        _fbStrength == shadowStrength) {
      return _fallbackPicture!;
    }
    _clearFallbackPicture();
    final effectiveRadius = math.min(radius, rect.shortestSide / 2);
    final shape = RRect.fromRectAndRadius(
      rect,
      Radius.circular(effectiveRadius),
    );
    final cutout = _buildShadowCutoutPath(
      rect,
      shape,
      shadowExtent,
      shadowDrop,
    );
    final recorder = ui.PictureRecorder();
    _drawFallbackGlassShadow(
      Canvas(recorder),
      cutout,
      shape,
      dark: dark,
      extent: shadowExtent,
      drop: shadowDrop,
      strength: shadowStrength,
    );
    _fbRect = rect;
    _fbRadius = radius;
    _fbDark = dark;
    _fbExtent = shadowExtent;
    _fbDrop = shadowDrop;
    _fbStrength = shadowStrength;
    return _fallbackPicture = recorder.endRecording();
  }

  @override
  void dispose() {
    _clearFallbackPicture();
    super.dispose();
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
      engineLayer = null;
      if (!rect.isEmpty) {
        builder.addPicture(Offset.zero, _resolveFallbackShadowPicture());
      }
      addChildrenToScene(builder);
      return;
    }
    _clearFallbackPicture();
    final r = MatrixUtils.transformRect(toWindow, rect);
    final double rawScale;
    if (rect.width > 0) {
      rawScale = r.width / rect.width;
    } else if (rect.height > 0) {
      rawScale = r.height / rect.height;
    } else {
      rawScale =
          (ui.PlatformDispatcher.instance.view(id: viewId) ??
                  ui.PlatformDispatcher.instance.implicitView)
              ?.devicePixelRatio ??
          1.0;
    }
    final scale = rawScale.isFinite && rawScale > 0 ? rawScale : 1.0;
    final pointer = reduced ? null : LiquidGlass._pointers[viewId];
    _window = r;
    _reach = style.bevel * 14 * scale; // matches `reach` in the shaders
    final tintColor = style.tintColor;
    _shader
      ..setFloat(2, r.left)
      ..setFloat(3, r.top)
      ..setFloat(4, r.width)
      ..setFloat(5, r.height)
      ..setFloat(6, radius * scale)
      ..setFloat(7, (shadow ? shadowExtent : style.bevel) * scale)
      ..setFloat(8, (shadow ? shadowDrop : style.thickness) * scale)
      ..setFloat(9, style.ior)
      ..setFloat(10, dark ? 1 : 0)
      ..setFloat(
        11,
        shadow ? (shadowStrength ?? (dark ? 0.55 : 0.30)) : style.tint,
      )
      ..setFloat(12, shadow ? 3 : (faded ? 1 : 0))
      // Rim scatter radius: a disc of radius R spreads light like a
      // Gaussian of sigma R / 2.
      ..setFloat(13, 2 * style.scatterSigma * scale)
      ..setFloat(14, pointer?.dx ?? 0)
      ..setFloat(15, pointer?.dy ?? 0)
      ..setFloat(16, pointer == null ? 0 : 1)
      ..setFloat(17, tintColor?.r ?? 0.0)
      ..setFloat(18, tintColor?.g ?? 0.0)
      ..setFloat(19, tintColor?.b ?? 0.0)
      ..setFloat(20, tintColor == null ? 0.0 : 1.0)
      // Negative selects the shaders' built-in ambient; 0 is a real value.
      ..setFloat(21, shadow ? -1.0 : (style.specularAmbient ?? -1.0));
    if (!ui.ImageFilter.isShaderFilterSupported) {
      engineLayer = null;
      if (shadow && !rect.isEmpty) {
        builder.addPicture(Offset.zero, _resolveFallbackShadowPicture());
      }
      addChildrenToScene(builder);
      return;
    }
    // Bilinear: the default is nearest-neighbour, and refracted lookups land
    // between pixels, which would shimmer along the bevel.
    final optics = ui.ImageFilter.shader(
      _shader,
      filterQuality: ui.FilterQuality.low,
    );
    // One frost for the whole surface. Glass inside glass skips it: the
    // outer surface has frosted its backdrop already.
    final frost = style.blurSigma;
    engineLayer = builder.pushBackdropFilter(
      shadow || nested || frost <= 0
          ? optics
          : ui.ImageFilter.compose(
              outer: optics,
              inner: ui.ImageFilter.blur(
                sigmaX: frost,
                sigmaY: frost,
                tileMode: ui.TileMode.clamp,
              ),
            ),
      blendMode: blendMode,
      oldLayer: engineLayer as ui.BackdropFilterEngineLayer?,
    );
    addChildrenToScene(builder);
    builder.pop();
  }
}

/// Custom convex liquid-glass lens backdrop for circular video-card play
/// buttons. Clip to a circle (e.g. [ClipOval]). Requires
/// [LiquidGlass.playButtonReady].
class LiquidGlassPlayButtonBackdrop extends SingleChildRenderObjectWidget {
  const LiquidGlassPlayButtonBackdrop({
    super.key,
    this.ior = 1.52,
    this.strength = 0.88,
    this.blurSigma = 4.5,
    this.reduced = false,
    required Widget super.child,
  });

  final double ior;
  final double strength;
  final double blurSigma;

  /// Reduce Motion: the lens stops tracking the pointer.
  final bool reduced;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLiquidGlassPlayButton(
        program: LiquidGlass._playButtonProgram!,
        ior: ior,
        strength: strength,
        blurSigma: blurSigma,
        reduced: reduced,
        viewId: View.maybeOf(context)?.viewId ?? 0,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderLiquidGlassPlayButton)
      ..reduced = reduced
      ..ior = ior
      ..strength = strength
      ..blurSigma = blurSigma
      ..viewId = View.maybeOf(context)?.viewId ?? 0;
  }
}

class _RenderLiquidGlassPlayButton extends RenderProxyBox {
  _RenderLiquidGlassPlayButton({
    required this._program,
    required this._reduced,
    required this._ior,
    required this._strength,
    required this._blurSigma,
    required this._viewId,
  });

  final ui.FragmentProgram _program;
  bool _reduced;
  ui.FragmentShader? _shader;

  set reduced(bool v) {
    if (v == _reduced) return;
    _reduced = v;
    markNeedsPaint();
  }

  double _ior;
  set ior(double v) {
    if (v == _ior) return;
    _ior = v;
    markNeedsPaint();
  }

  double _strength;
  set strength(double v) {
    if (v == _strength) return;
    _strength = v;
    markNeedsPaint();
  }

  double _blurSigma;
  set blurSigma(double v) {
    if (v == _blurSigma) return;
    _blurSigma = v;
    markNeedsPaint();
  }

  int _viewId;
  set viewId(int v) {
    if (v == _viewId) return;
    _viewId = v;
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
    final box = offset & size;
    // Allocate the GPU FragmentShader lazily on first paint so hidden cards
    // (AnimatedOpacity opacity == 0) in a 120Hz grid hold zero shader handles.
    final shader = _shader ??= _program.fragmentShader();
    final lens =
        (layer as _LiquidGlassPlayButtonLayer?) ??
        _LiquidGlassPlayButtonLayer(shader);
    lens
      ..rect = box
      ..ior = _ior
      ..strength = _strength
      ..blurSigma = _blurSigma
      ..viewId = _viewId
      ..reduced = _reduced;
    layer = lens;
    context.pushLayer(lens, super.paint, offset);
  }

  @override
  void dispose() {
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }
}

class _LiquidGlassPlayButtonLayer extends BackdropFilterLayer
    implements _PointerLitSurface {
  _LiquidGlassPlayButtonLayer(this._shader);

  final ui.FragmentShader _shader;

  Rect rect = Rect.zero;
  double ior = 1.52;
  double strength = 0.88;
  double blurSigma = 4.5;
  bool reduced = false;

  @override
  bool get pointerLit => !reduced;
  @override
  int viewId = 0;

  Rect _window = Rect.zero;
  double _reach = 0;

  @override
  Rect get windowRect => _window;

  @override
  double get lightReach => _reach;

  @override
  bool get alwaysNeedsAddToScene => true;

  @override
  void attach(covariant Object owner) {
    super.attach(owner);
    LiquidGlass._surfaces.add(this);
  }

  @override
  void detach() {
    LiquidGlass._surfaces.remove(this);
    super.detach();
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    final ancestors = <ContainerLayer>[];
    for (ContainerLayer? p = parent; p != null; p = p.parent) {
      ancestors.add(p);
    }
    final toWindow = Matrix4.identity();
    var faded = false;
    var nested = false;
    for (var i = ancestors.length - 1; i >= 0; i--) {
      final layer = ancestors[i];
      layer.applyTransform(i == 0 ? this : ancestors[i - 1], toWindow);
      if (_LiquidGlassLayer._ownPass(layer)) faded = true;
      if (layer is BackdropFilterLayer) nested = true;
    }
    final r = MatrixUtils.transformRect(toWindow, rect);
    final radiusPx = math.max(math.min(r.width, r.height) * 0.5, 1.0);
    final pointer = reduced ? null : LiquidGlass._pointers[viewId];
    _window = r;
    _reach = radiusPx * 4.5;
    _shader
      ..setFloat(2, r.left)
      ..setFloat(3, r.top)
      ..setFloat(4, r.width)
      ..setFloat(5, r.height)
      ..setFloat(6, ior)
      ..setFloat(7, strength)
      ..setFloat(8, faded ? 1.0 : 0.0)
      ..setFloat(9, pointer?.dx ?? 0.0)
      ..setFloat(10, pointer?.dy ?? 0.0)
      ..setFloat(11, pointer == null ? 0.0 : 1.0);
    if (!ui.ImageFilter.isShaderFilterSupported) {
      engineLayer = null;
      addChildrenToScene(builder);
      return;
    }
    final optics = ui.ImageFilter.shader(
      _shader,
      filterQuality: ui.FilterQuality.low,
    );
    engineLayer = builder.pushBackdropFilter(
      nested || blurSigma <= 0
          ? optics
          : ui.ImageFilter.compose(
              outer: optics,
              inner: ui.ImageFilter.blur(
                sigmaX: blurSigma,
                sigmaY: blurSigma,
                tileMode: ui.TileMode.clamp,
              ),
            ),
      blendMode: blendMode,
      oldLayer: engineLayer as ui.BackdropFilterEngineLayer?,
    );
    addChildrenToScene(builder);
    builder.pop();
  }
}
