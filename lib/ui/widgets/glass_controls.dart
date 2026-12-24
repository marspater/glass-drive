import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../../core/platform/liquid_glass.dart';
import '../theme/drive_glass_theme.dart';
import 'motion_scope.dart';
import 'native_menu_trigger.dart';
import '../../core/platform/glass_environment.dart';

/// One horizontal resize drag of a panel, accumulating its target from the
/// width shown when it started: the width can lag a rebuild behind fast
/// updates, and tiny steps would be dropped if each update were applied on its
/// own.
class ResizeDrag {
  double _target = 0;
  bool _rebaseOnWidthChange = false;

  void begin(double currentWidth) {
    _target = currentWidth;
    _rebaseOnWidthChange = false;
  }

  /// A keyboard or accessibility step moved the panel while the pointer may
  /// still be down: the width that arrives next is where the drag continues
  /// from, so the step is not wound back by a stale pointer target.
  void stepOutsideDrag() => _rebaseOnWidthChange = true;

  /// A rebuild shows a width the drag did not ask for last; after an outside
  /// step, it becomes the base the rest of the drag is measured from.
  void didChangeWidth(double width) {
    if (!_rebaseOnWidthChange) return;
    _rebaseOnWidthChange = false;
    _target = width;
  }

  /// Adds [dx] and returns the change from [currentWidth] that puts the panel
  /// where the whole drag so far leads. [fromTrailingEdge] is for a handle
  /// whose panel grows as the drag goes left, so the change comes back in
  /// the drag's own direction. Movement past [minWidth] or [maxWidth] is
  /// dropped, so reversing the drag resizes the panel at once instead of
  /// first winding back the discarded distance.
  double update(
    double dx,
    double currentWidth, {
    bool fromTrailingEdge = false,
    double minWidth = double.negativeInfinity,
    double maxWidth = double.infinity,
  }) {
    _rebaseOnWidthChange = false; // pointer input decides from here on
    final sign = fromTrailingEdge ? -1.0 : 1.0;
    _target = (_target + sign * dx).clamp(minWidth, maxWidth);
    return sign * (_target - currentWidth);
  }
}

/// Left and Right Arrow on a focused resize handle: steps the panel by
/// [GlassControl.resizeKeyStep] through [onResizeDelta], and leaves keys
/// with a modifier to the shortcuts that own them.
KeyEventResult handleResizeKey(
  KeyEvent event,
  ValueChanged<double> onResizeDelta,
) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return KeyEventResult.ignored;
  }
  final keyboard = HardwareKeyboard.instance;
  if (keyboard.isMetaPressed ||
      keyboard.isControlPressed ||
      keyboard.isAltPressed) {
    return KeyEventResult.ignored;
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
    onResizeDelta(-GlassControl.resizeKeyStep);
    return KeyEventResult.handled;
  }
  if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
    onResizeDelta(GlassControl.resizeKeyStep);
    return KeyEventResult.handled;
  }
  return KeyEventResult.ignored;
}

/// A panel's resize splitter: a grab area that drags, a grip that lights up,
/// and slider semantics for VoiceOver and the arrow keys. [fromTrailingEdge]
/// is for a panel on the right that grows as the drag goes left.
class GlassResizeHandle extends StatefulWidget {
  const GlassResizeHandle({
    super.key,
    required this.handleKey,
    required this.palette,
    required this.currentWidth,
    required this.onResizeDelta,
    required this.onResetWidth,
    required this.label,
    required this.minWidth,
    required this.maxWidth,
    this.fromTrailingEdge = false,
  });

  /// Key on the gesture area, so a test can drag the handle.
  final Key handleKey;
  final DriveGlassPalette palette;
  final double currentWidth;
  final ValueChanged<double> onResizeDelta;
  final VoidCallback onResetWidth;
  final String label;
  final double minWidth;
  final double maxWidth;
  final bool fromTrailingEdge;

  @override
  State<GlassResizeHandle> createState() => _GlassResizeHandleState();
}

class _GlassResizeHandleState extends State<GlassResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;
  bool _focused = false;
  final _drag = ResizeDrag();

  /// The change that widens the panel, which the drag applies itself.
  double get _widenStep => widget.fromTrailingEdge
      ? -GlassControl.resizeAccessibilityStep
      : GlassControl.resizeAccessibilityStep;

  int _widthAt(double delta) => (widget.currentWidth + delta)
      .clamp(widget.minWidth, widget.maxWidth)
      .round();

  /// A step the pointer did not make: it rebases the drag when the new width
  /// arrives, so a drag resumed afterwards starts from the stepped width.
  void _stepBy(double delta) {
    _drag.stepOutsideDrag();
    widget.onResizeDelta(delta);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) =>
      handleResizeKey(event, _stepBy);

  @override
  void didUpdateWidget(covariant GlassResizeHandle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.currentWidth != oldWidget.currentWidth) {
      _drag.didChangeWidth(widget.currentWidth);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = _hovered || _dragging || _focused;
    return Semantics(
      slider: true,
      label: widget.label,
      value: '${widget.currentWidth.round()} pixels',
      increasedValue:
          '${_widthAt(GlassControl.resizeAccessibilityStep)} pixels',
      decreasedValue:
          '${_widthAt(-GlassControl.resizeAccessibilityStep)} pixels',
      hint: 'Drag horizontally or press Left and Right Arrow keys to resize',
      onIncrease: () => _stepBy(_widenStep),
      onDecrease: () => _stepBy(-_widenStep),
      child: Focus(
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: widget.handleKey,
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) => setState(() {
              _dragging = true;
              _drag.begin(widget.currentWidth);
            }),
            onHorizontalDragUpdate: (details) => widget.onResizeDelta(
              _drag.update(
                details.delta.dx,
                widget.currentWidth,
                fromTrailingEdge: widget.fromTrailingEdge,
                minWidth: widget.minWidth,
                maxWidth: widget.maxWidth,
              ),
            ),
            onHorizontalDragEnd: (_) => setState(() => _dragging = false),
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            onDoubleTap: widget.onResetWidth,
            child: Align(
              alignment: widget.fromTrailingEdge
                  ? Alignment.centerLeft
                  : Alignment.centerRight,
              child: AnimatedContainer(
                duration: GlassEnvironment.motionOf(context).fast,
                width: _dragging || _focused
                    ? GlassControl.resizeGripActive
                    : GlassControl.resizeGrip,
                height: active ? GlassControl.resizeGripLength : 0.0,
                margin: widget.fromTrailingEdge
                    ? const EdgeInsets.only(left: GlassSpace.xxs)
                    : const EdgeInsets.only(right: GlassSpace.xxs),
                decoration: BoxDecoration(
                  color: _dragging || _focused
                      ? widget.palette.accent
                      : widget.palette.strongHairline,
                  borderRadius: BorderRadius.circular(GlassRadii.pill),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Native Liquid Glass material plus the specular rim, with the corner radius
/// that belongs to its [variant]. Every floating chrome surface uses this.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.hostBridge,
    required this.variant,
    required this.child,
    this.elevated = false,
  });

  final HostPlatformBridge hostBridge;
  final GlassVariant variant;
  final Widget child;
  final bool elevated;

  static double radiusFor(GlassVariant variant) => switch (variant) {
    GlassVariant.sidebar => GlassRadii.panel,
    GlassVariant.toolbar => GlassRadii.toolbar,
    GlassVariant.hud => GlassRadii.hud,
    GlassVariant.popover ||
    GlassVariant.sheet ||
    GlassVariant.inspector => GlassRadii.popover,
  };

  /// Whether [variant] may refract. The content layer is frost only.
  static bool refracts(GlassVariant variant) => switch (variant) {
    GlassVariant.sheet || GlassVariant.inspector => false,
    GlassVariant.sidebar ||
    GlassVariant.toolbar ||
    GlassVariant.hud ||
    GlassVariant.popover => true,
  };

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final borderRadius = BorderRadius.circular(radiusFor(variant));
    // A surface entering or leaving fades its content and keeps its material
    // opaque: under an opacity the shader paints its flat tint and pops back
    // into refraction on the last frame (P1-2).
    final fade = GlassFadeScope.of(context);
    // Inside a fade scope the wrapper stays once the fade completes: dropping
    // it would remount the content and take keyboard focus from a field the
    // user had already clicked into.
    final Widget content = identical(fade, GlassFadeData.none)
        ? child
        : Opacity(opacity: fade.content, child: child);
    final Widget surface = hostBridge.buildGlassSurface(
      variant: variant,
      borderRadius: borderRadius,
      brightness: palette.brightness,
      elevated: elevated,
      child: ValueListenableBuilder<bool>(
        valueListenable: LiquidGlass.ready,
        child: content,
        // The shader lights its own rim and sets its own tint; the painted
        // frame on top would wash it white in light mode and double the rim.
        // The sidebar never takes the shader, so it keeps the frame.
        builder: (context, shaded, content) => shaded && refracts(variant)
            ? content!
            : SpecularGlassFrame(
                palette: palette,
                borderRadius: borderRadius,
                elevated: elevated,
                child: content!,
              ),
      ),
    );
    return fade.surface >= 1.0
        ? surface
        : Opacity(opacity: fade.surface, child: surface);
  }
}

/// The one hover/press state machine: pointer cursor, press scale, tooltip,
/// dual-tone keyboard focus ring, WCAG minimum hit target, and semantics.
///
/// With a null [onTap] it only tracks hover, so it can dress a child whose
/// taps are handled by a parent (e.g. a popup menu trigger).
class GlassPressable extends StatefulWidget {
  const GlassPressable({
    super.key,
    required this.builder,
    this.onTap,
    this.tooltip,
    this.cursor,
    this.pressScale = GlassMotion.pressScale,
    this.hoverScale = 1.0,
    this.focusable = true,
    this.borderRadius = GlassRadii.control,
    this.disabled = false,
    this.prominent = false,
    this.semanticLabel,
    this.semanticHint,
    this.selected,
    this.toggled,
    this.checked,
    this.excludeChildSemantics = false,
    this.isButton,
    this.minHitTarget,
    this.focusNode,
    this.focusRingOutset,
    this.skipTraversal = false,
  });

  final Widget Function(BuildContext context, bool hovered, bool pressed)
  builder;
  final VoidCallback? onTap;
  final String? tooltip;
  final MouseCursor? cursor;
  final double pressScale;

  /// Scale while the pointer rests on it; above 1 lifts it toward the cursor.
  /// Keep 1 for anything with text, which blurs when scaled.
  final double hoverScale;

  /// False when an enclosing widget is already the keyboard stop for it.
  final bool focusable;

  /// Corner radius for the keyboard focus ring.
  final double borderRadius;

  /// A real action that is currently unavailable: still announced as a button.
  final bool disabled;

  /// True when the control uses an accent fill so the focus ring adds an outer
  /// high-contrast halo for legibility.
  final bool prominent;

  final String? semanticLabel;
  final String? semanticHint;
  final bool? selected;
  final bool? toggled;
  final bool? checked;
  final bool excludeChildSemantics;
  final bool? isButton;

  /// Minimum interactive hit target side; defaults to
  /// [GlassControl.minHitTarget] (24pt) when interactive. Pass `0` to opt out.
  final double? minHitTarget;

  final FocusNode? focusNode;

  /// Draw the focus ring this far outside the visual control instead of
  /// inside the hit target, for small controls that fill with the accent
  /// (switch, checkbox), where an inside ring would vanish (A11Y-04).
  final double? focusRingOutset;

  /// Still focusable (arrow keys, `requestFocus`) but not a Tab stop; how a
  /// roving-tabindex group keeps one stop.
  final bool skipTraversal;

  @override
  State<GlassPressable> createState() => _GlassPressableState();
}

class _GlassPressableState extends State<GlassPressable>
    with SingleTickerProviderStateMixin {
  bool _hovered = false;
  bool _pressed = false;
  bool _focusHighlight = false;
  bool _reducedMotion = false;
  late final AnimationController _scale = AnimationController.unbounded(
    value: 1.0,
    vsync: this,
  );

  double get _restScale => (!_reducedMotion && _hovered && widget.onTap != null)
      ? widget.hoverScale
      : 1.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextReduced = GlassEnvironment.motionOf(context).reduced;
    if (nextReduced != _reducedMotion) {
      _reducedMotion = nextReduced;
      if (_reducedMotion) {
        _scale.value = 1.0;
      }
    }
  }

  @override
  void didUpdateWidget(GlassPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Disabled mid-press: the gesture detector goes without a cancel, so
    // nothing else would let the scale back up.
    if (widget.onTap == null && oldWidget.onTap != null) {
      _pressed = false;
      // The focus detector unmounts with the tap, and never reports the loss.
      _focusHighlight = false;
      if (_reducedMotion) {
        _scale.value = 1.0;
      } else {
        springTo(_scale, _restScale, GlassSprings.hover);
      }
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  // Bound here so the shell's global Enter / Space shortcuts never see them.
  static const Map<ShortcutActivator, Intent> _activateKeys =
      <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      };

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
    if (_reducedMotion) {
      _scale.value = 1.0;
      return;
    }
    if (value) {
      springTo(_scale, widget.pressScale, GlassSprings.press);
      return;
    }
    // A click faster than the press spring still dips: carry the missing
    // travel as velocity, so every click reads as a squeeze and a bounce.
    final missing = _scale.value - widget.pressScale;
    springTo(_scale, _restScale, GlassSprings.release, kick: -missing * 28);
  }

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() {
      _hovered = value;
      if (!value) _pressed = false;
    });
    if (_reducedMotion) {
      _scale.value = 1.0;
      return;
    }
    springTo(_scale, _restScale, GlassSprings.hover);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final interactive = enabled || widget.disabled;
    final palette = DriveGlassPalette.of(context);
    final minTarget =
        widget.minHitTarget ?? (interactive ? GlassControl.minHitTarget : 0.0);

    final ring = _focusHighlight
        ? GlassFocusRingPainter(
            accent: palette.accent,
            contrastHalo: widget.prominent
                ? palette.onFill(palette.accentFill)
                : palette.focusHalo(
                    highContrast:
                        MediaQuery.maybeHighContrastOf(context) ?? false,
                  ),
            borderRadius: widget.borderRadius + (widget.focusRingOutset ?? 0),
            outset: widget.focusRingOutset ?? 0,
          )
        : null;
    final ringOutside = widget.focusRingOutset != null;

    Widget child = ScaleTransition(
      scale: _scale,
      child: widget.builder(context, _hovered, _pressed),
    );
    if (ringOutside) {
      child = CustomPaint(foregroundPainter: ring, child: child);
    }
    if (minTarget > 0) {
      child = ConstrainedBox(
        constraints: BoxConstraints(minWidth: minTarget, minHeight: minTarget),
        child: Center(widthFactor: 1.0, heightFactor: 1.0, child: child),
      );
    }
    if (enabled) {
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The Semantics below owns the tap; a second tap action here would
        // split the control into a nameless button and a separate label node.
        excludeFromSemantics: true,
        onTapDown: (_) => _setPressed(true),
        onTapUp: (_) => _setPressed(false),
        onTapCancel: () => _setPressed(false),
        onTap: widget.onTap,
        child: child,
      );
      child = FocusableActionDetector(
        enabled: widget.focusable,
        focusNode: widget.focusNode,
        skipTraversal: widget.skipTraversal,
        shortcuts: _activateKeys,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (v) => setState(() => _focusHighlight = v),
        child: CustomPaint(
          foregroundPainter: ringOutside ? null : ring,
          child: child,
        ),
      );
    }
    final isButton = widget.isButton ?? interactive;
    final tooltip = widget.tooltip;
    child = ScrollHoverRegion(
      // macOS buttons keep the arrow; only links opt in to the hand.
      cursor: widget.cursor ?? SystemMouseCursors.basic,
      onHoverChanged: _setHovered,
      child: child,
    );
    if (tooltip != null) {
      child = Tooltip(
        message: tooltip,
        excludeFromSemantics: widget.semanticLabel != null,
        child: child,
      );
    }
    // Outermost and a boundary: each control is one node of its own (never
    // merged into a toolbar or strip label), keyed widgets find it directly.
    return Semantics(
      container: interactive || widget.semanticLabel != null,
      button: isButton,
      enabled: widget.disabled ? false : (enabled ? true : null),
      label: widget.semanticLabel,
      hint: widget.semanticHint,
      selected: widget.selected,
      toggled: widget.toggled,
      checked: widget.checked,
      excludeSemantics: widget.excludeChildSemantics,
      onTap: enabled ? widget.onTap : null,
      child: child,
    );
  }
}

/// Dual-tone keyboard focus ring visible on both tonal surfaces and prominent
/// accent-filled controls (WCAG 1.4.11 non-text contrast ≥ 3:1).
class GlassFocusRingPainter extends CustomPainter {
  const GlassFocusRingPainter({
    required this.accent,
    required this.contrastHalo,
    required this.borderRadius,
    this.outset = 0,
  });

  final Color accent;
  final Color contrastHalo;
  final double borderRadius;

  /// Grows the ring beyond the painted box (it is not clipped).
  final double outset;

  Path _pathFor(Rect rect) {
    if (borderRadius >= GlassRadii.pill) {
      return const StadiumBorder().getOuterPath(rect);
    }
    if (borderRadius >= GlassRadii.menu) {
      return RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(borderRadius),
      ).getOuterPath(rect);
    }
    return Path()
      ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(borderRadius)));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = (Offset.zero & size).inflate(outset);
    // Outer accent ring.
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = GlassControl.focusRing
      ..color = accent;
    canvas.drawPath(
      _pathFor(rect.deflate(GlassControl.focusRingOuterInset)),
      outerPaint,
    );

    // Inner contrasting separator ring so focus remains crisp on prominent
    // accent fills as well as dark/light glass.
    final innerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = GlassControl.focusRingSeparator
      ..color = contrastHalo;
    canvas.drawPath(
      _pathFor(rect.deflate(GlassControl.focusRingInnerInset)),
      innerPaint,
    );
  }

  @override
  bool shouldRepaint(covariant GlassFocusRingPainter oldDelegate) =>
      oldDelegate.accent != accent ||
      oldDelegate.contrastHalo != contrastHalo ||
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.outset != outset;
}

/// Recessed box around an inline text field or dropdown; the border turns to
/// an opaque 1.8pt accent ring while anything inside holds focus.
class GlassFieldBox extends StatefulWidget {
  const GlassFieldBox({
    super.key,
    required this.child,
    this.minHeight = GlassControl.height,
    this.borderRadius = GlassRadii.control,
    this.padding = const EdgeInsets.symmetric(horizontal: GlassSpace.smPlus),
  });

  final Widget child;
  final double minHeight;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  @override
  State<GlassFieldBox> createState() => _GlassFieldBoxState();
}

class _GlassFieldBoxState extends State<GlassFieldBox> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final fill = _focused
        ? palette.fieldFocusedSurface
        : (_hovered ? palette.fieldHoverSurface : palette.fieldSurface);
    // Recessed fields keep the strong hairline at rest; hover only thickens it.
    final borderColor = _focused ? palette.accent : palette.strongHairline;
    final borderWidth = _focused
        ? GlassControl.focusedField
        : (_hovered
              ? GlassControl.borderHoverOf(context)
              : GlassEnvironment.hairlineOf(context));

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (v) => setState(() => _focused = v),
        child: AnimatedContainer(
          duration: GlassEnvironment.motionOf(context).reduced
              ? Duration.zero
              : GlassEnvironment.motionOf(context).fast,
          curve: GlassMotion.standard,
          constraints: BoxConstraints(minHeight: widget.minHeight),
          alignment: Alignment.centerLeft,
          padding: widget.padding,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(widget.borderRadius),
            border: Border.all(color: borderColor, width: borderWidth),
            boxShadow: _focused
                ? GlassElevation.focusGlow(palette.accent)
                : const <BoxShadow>[],
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// [c] moved toward white (positive [k]) or black (negative), keeping its
/// alpha and colour space; a clear colour stays clear.
Color _lit(Color c, double k) {
  final t = k > 0 ? 1.0 : 0.0;
  final a = k.abs();
  return c.withValues(
    red: c.r + (t - c.r) * a,
    green: c.g + (t - c.g) * a,
    blue: c.b + (t - c.b) * a,
  );
}

/// Capsule control used for toolbar buttons, toggles, filter chips and tabs.
///
/// Tonal by default; [active] tints it with the accent, [prominent] fills it.
/// Pass [child] instead of [icon]/[label] for custom content: it inherits the
/// right foreground through [IconTheme] and [DefaultTextStyle].
///
/// Every pill is an action: one without [onTap] is dimmed and announced as a
/// disabled button. Pass [staticLabel] for a pill that only shows something,
/// or whose taps a parent handles (a popup menu trigger).
class GlassPill extends StatelessWidget {
  const GlassPill({
    super.key,
    this.icon,
    this.label,
    this.child,
    this.onTap,
    this.tooltip,
    this.cursor,
    this.active,
    this.prominent = false,
    this.chip = false,
    this.iconOnly,
    this.borderless = false,
    this.radius = GlassRadii.pill,
    this.tint,
    this.action,
    this.staticLabel = false,
    this.activeFill = true,
    this.semanticLabel,
    this.semanticHint,
    this.selected,
    this.toggled,
    this.checked,
    this.focusable = true,
    this.focusNode,
    this.skipTraversal = false,
    this.minHitTarget,
  }) : assert(icon != null || label != null || child != null),
       assert(
         selected == null || toggled == null,
         'A pill is either selectable or a toggle, not both.',
       );

  final IconData? icon;
  final String? label;
  final Widget? child;
  final VoidCallback? onTap;
  final String? tooltip;
  final MouseCursor? cursor;

  /// Accent-tinted state of a tab, chip or selectable row. Passing it (true
  /// or false) makes the pill selectable for assistive technology, so an
  /// inactive tab reads as "not selected"; leave it null on plain buttons.
  final bool? active;
  final bool prominent;

  /// Compact chip metrics instead of the toolbar control height.
  final bool chip;

  /// Optional override for icon-only square metrics, hover lift, and tooltip
  /// semantic-label fallback when passing a custom icon [child].
  final bool? iconOnly;

  /// Transparent until hovered or active (tabs, segmented rows).
  final bool borderless;
  final double radius;

  /// Fill for a [prominent] pill instead of the accent (e.g. a status colour).
  /// On a tonal pill it colours the label, icon and border instead, which is
  /// how destructive secondary actions read.
  final Color? tint;

  /// False when the container draws the selection and hover surfaces behind
  /// the pill (segmented control): [active] only colours the content, and
  /// the pill paints no surface of its own, hovered or not.
  final bool activeFill;

  /// A real action, so a null [onTap] dims it and announces it disabled.
  /// Null means true: every pill is an action unless it is a [staticLabel].
  // shortcut: nullable so the many existing `action: true` call sites stay
  // lint-clean; drop the parameter once they are swept.
  final bool? action;

  /// Opts out of [action]: the pill shows information or dresses a child
  /// whose taps a parent handles, so a null [onTap] neither dims it nor
  /// announces a disabled button.
  final bool staticLabel;

  final String? semanticLabel;
  final String? semanticHint;
  final bool? selected;
  final bool? toggled;
  final bool? checked;
  final bool focusable;
  final FocusNode? focusNode;

  /// See [GlassPressable.skipTraversal].
  final bool skipTraversal;

  /// Minimum interactive hit area passed to [GlassPressable.minHitTarget].
  /// Defaults to [GlassControl.minHitTarget] (24pt) when interactive.
  final double? minHitTarget;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final isActive = active ?? false;
    final fillColor = tint ?? (prominent ? palette.accentFill : palette.accent);
    final onFill = palette.onFill(fillColor);
    final foreground = prominent
        ? onFill
        : (tint ?? (isActive ? palette.textPrimary : palette.textSecondary));
    final iconColor = prominent
        ? onFill
        : (tint ?? (isActive ? palette.accentText : palette.textSecondary));
    final iconSize = chip ? GlassControl.chipIcon : GlassControl.pillIcon;
    final isIconOnly =
        iconOnly ?? (child == null && label == null && icon != null);
    final minSide = chip ? GlassControl.chipHeight : GlassControl.height;

    final content =
        child ??
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null)
              AnimatedSwitcher(
                duration: GlassEnvironment.motionOf(context).base,
                child: Icon(icon, key: ValueKey<IconData?>(icon)),
              ),
            if (icon != null && label != null)
              SizedBox(width: chip ? GlassSpace.xs : GlassSpace.xsPlus),
            if (label != null)
              Flexible(
                child: Text(
                  label!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        );

    // An action without onTap is disabled and must look it; a prominent pill
    // is always an action.
    final disabled =
        (prominent || ((action ?? true) && !staticLabel)) && onTap == null;
    final effectiveLabel = semanticLabel ?? (isIconOnly ? tooltip : null);
    final excludeChildren =
        semanticLabel != null || (isIconOnly && tooltip != null);

    return GlassPressable(
      onTap: onTap,
      disabled: disabled,
      prominent: prominent,
      tooltip: tooltip,
      cursor: cursor,
      borderRadius: radius,
      focusable: focusable,
      focusNode: focusNode,
      skipTraversal: skipTraversal,
      minHitTarget: minHitTarget,
      semanticLabel: effectiveLabel,
      semanticHint: semanticHint,
      // A toggle reports [toggled]; otherwise an explicit [active] (either
      // way) makes the pill selectable.
      selected: selected ?? (toggled == null ? active : null),
      toggled: toggled,
      checked: checked,
      excludeChildSemantics: excludeChildren,
      // Icons can lift toward the cursor; text would blur.
      hoverScale: isIconOnly ? GlassMotion.iconHoverScale : 1.0,
      pressScale: isIconOnly
          ? GlassMotion.pressScaleIcon
          : GlassMotion.pressScale,
      builder: (context, hovered, pressed) {
        hovered = hovered && !disabled;
        pressed = pressed && !disabled;
        final Color fill;
        final Color border;
        if (prominent) {
          fill = pressed
              ? _lit(fillColor, -0.14)
              : hovered
              ? Color.lerp(fillColor, onFill, 0.08)!
              : fillColor;
          border = GlassMedia.hairline;
        } else if (isActive && activeFill) {
          fill = palette.accentSoft;
          border = palette.accentBorder;
        } else if (!activeFill || (borderless && !hovered)) {
          fill = Colors.transparent;
          border = Colors.transparent;
        } else {
          fill = pressed
              ? palette.strongHairline
              : hovered
              ? palette.controlHoverSurface
              : palette.controlSurface;
          border =
              tint?.withValues(alpha: hovered ? 0.6 : 0.4) ??
              (hovered ? palette.strongHairline : palette.hairlineBorder);
        }
        final alphaScale = disabled ? GlassControl.disabledOpacity : 1.0;
        final scaledFill = fill.withValues(alpha: fill.a * alphaScale);
        final scaledBorder = border.withValues(alpha: border.a * alphaScale);
        final scaledForeground = foreground.withValues(
          alpha: foreground.a * alphaScale,
        );
        final scaledIconColor = iconColor.withValues(
          alpha: iconColor.a * alphaScale,
        );
        final ShapeBorder shape = radius >= GlassRadii.pill
            ? StadiumBorder(
                side: BorderSide(
                  color: scaledBorder,
                  width: GlassEnvironment.hairlineOf(context),
                ),
              )
            : RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(radius),
                side: BorderSide(
                  color: scaledBorder,
                  width: GlassEnvironment.hairlineOf(context),
                ),
              );
        return AnimatedContainer(
          duration: GlassEnvironment.motionOf(context).fast,
          curve: GlassMotion.standard,
          constraints: BoxConstraints(
            minHeight: minSide,
            minWidth: isIconOnly ? minSide : 0,
          ),
          padding: EdgeInsets.symmetric(
            horizontal: isIconOnly ? 0 : GlassSpace.smPlus,
            vertical: GlassSpace.xxs,
          ),
          decoration: ShapeDecoration(
            // Lit from above like the glass it sits on: a soft sheen at the
            // top edge, a touch of shade at the bottom.
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[
                _lit(scaledFill, prominent ? 0.20 : 0.07),
                scaledFill,
                _lit(scaledFill, prominent ? -0.12 : -0.05),
              ],
              stops: const <double>[0.0, 0.5, 1.0],
            ),
            shape: shape,
            shadows: (!disabled && prominent && hovered)
                ? GlassElevation.glow(fillColor)
                : null,
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: IconTheme.merge(
              data: IconThemeData(size: iconSize, color: scaledIconColor),
              child: DefaultTextStyle.merge(
                style: chip
                    ? GlassText.caption(
                        color: scaledForeground,
                        weight: (isActive || prominent)
                            ? FontWeight.w600
                            : FontWeight.w500,
                        tabular: true,
                      )
                    : GlassText.callout(
                        color: scaledForeground,
                        weight: (isActive || prominent)
                            ? FontWeight.w600
                            : FontWeight.w500,
                        tabular: true,
                      ),
                child: content,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Option descriptor for [GlassSegmentedControl].
@immutable
class GlassSegmentOption<T> {
  const GlassSegmentOption({
    required this.value,
    required this.label,
    this.icon,
    this.tooltip,
    this.semanticLabel,
    this.key,
  });

  final T value;
  final String label;
  final IconData? icon;
  final String? tooltip;
  final String? semanticLabel;
  final Key? key;
}

/// Unified Liquid Glass segmented control with a sliding selection
/// indicator, concentric inner radius (`r = 8`), and Left/Right/Home/End
/// keys that select the next segment and move keyboard focus onto it.
///
/// Segments share one width: the slot of the widest label when [expand] is
/// false, an equal share of the available width when it is true.
class GlassSegmentedControl<T> extends StatefulWidget {
  const GlassSegmentedControl({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
    this.compact = false,
    this.expand = true,
  });

  final List<GlassSegmentOption<T>> options;
  final T selected;
  final ValueChanged<T> onChanged;
  final bool compact;
  final bool expand;

  @override
  State<GlassSegmentedControl<T>> createState() =>
      _GlassSegmentedControlState<T>();
}

class _GlassSegmentedControlState<T> extends State<GlassSegmentedControl<T>> {
  final List<FocusNode> _nodes = <FocusNode>[];

  /// Segment under the pointer: it gets a full-slot hover surface.
  int? _hovered;

  int get _selectedIndex =>
      widget.options.indexWhere((o) => o.value == widget.selected);

  @override
  void initState() {
    super.initState();
    _syncNodes();
  }

  @override
  void didUpdateWidget(covariant GlassSegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncNodes();
  }

  /// One node per segment, created and disposed with the options.
  void _syncNodes() {
    while (_nodes.length < widget.options.length) {
      _nodes.add(FocusNode(debugLabel: 'GlassSegment ${_nodes.length}'));
    }
    if (_nodes.length > widget.options.length) {
      final removed = _nodes.sublist(widget.options.length);
      _nodes.removeRange(widget.options.length, _nodes.length);
      // Their Focus widgets unmount in the coming build; dispose after it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final node in removed) {
          node.dispose();
        }
      });
    }
  }

  @override
  void dispose() {
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  void _select(int index) {
    final options = widget.options;
    if (index < 0 || index >= options.length) return;
    widget.onChanged(options[index].value);
    _nodes[index].requestFocus();
  }

  /// Steps from the focused segment, falling back to the selected one.
  void _step(int delta) {
    final count = widget.options.length;
    if (count == 0) return;
    final focused = _nodes.indexWhere((n) => n.hasFocus);
    final from = focused >= 0 ? focused : _selectedIndex;
    _select(from < 0 ? 0 : (from + delta + count) % count);
  }

  @override
  Widget build(BuildContext context) {
    final options = widget.options;
    final palette = DriveGlassPalette.of(context);
    final reduced = GlassEnvironment.motionOf(context).reduced;
    const outerRadius = GlassRadii.menu;
    const inset = GlassSpace.xs;
    final innerRadius = GlassRadii.inner(outerRadius, inset);
    final selectedIndex = _selectedIndex;
    // Roving tab stop: only the selected segment (or the first, when none
    // is) is in Tab order; arrows reach the others.
    final tabStop = selectedIndex < 0 ? 0 : selectedIndex;
    final alignX = options.length <= 1
        ? 0.0
        : -1.0 + (2.0 * selectedIndex / (options.length - 1));

    Widget slot(int i) => MouseRegion(
      onEnter: (_) => setState(() => _hovered = i),
      onExit: (_) {
        if (_hovered == i) setState(() => _hovered = null);
      },
      child: GlassPill(
        key: options[i].key,
        icon: options[i].icon,
        label: options[i].label,
        tooltip: options[i].tooltip,
        semanticLabel: options[i].semanticLabel,
        active: i == selectedIndex,
        activeFill: false,
        borderless: true,
        chip: widget.compact,
        radius: innerRadius,
        focusNode: _nodes[i],
        skipTraversal: i != tabStop,
        onTap: () => widget.onChanged(options[i].value),
      ),
    );

    Widget buildSegments({required bool canExpand}) {
      return Stack(
        alignment: Alignment.center,
        children: <Widget>[
          // One surface per state, each the full slot: hover never stacks a
          // second, content-sized capsule inside the selection.
          Positioned.fill(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (var i = 0; i < options.length; i++)
                  Expanded(
                    child: _hovered == i && i != selectedIndex
                        ? DecoratedBox(
                            key: const Key('glass_segment_hover'),
                            decoration: ShapeDecoration(
                              color: palette.controlHoverSurface,
                              shape: RoundedSuperellipseBorder(
                                borderRadius: BorderRadius.circular(
                                  innerRadius,
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
          if (selectedIndex >= 0)
            Positioned.fill(
              child: AnimatedAlign(
                // A new key when Reduce Motion flips remounts it at the target,
                // settling a slide already running.
                key: ValueKey<bool>(reduced),
                duration: GlassEnvironment.motionOf(context).slow,
                // Keep the full-width highlight within the strip at either end.
                curve: GlassMotion.standard,
                alignment: Alignment(alignX, 0),
                child: FractionallySizedBox(
                  widthFactor: 1 / options.length,
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: palette.accentSoft,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(innerRadius),
                        side: BorderSide(
                          color: palette.accentBorder,
                          width: GlassEnvironment.hairlineOf(context),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (canExpand)
            Row(
              children: <Widget>[
                for (var i = 0; i < options.length; i++)
                  Expanded(child: slot(i)),
              ],
            )
          else
            _EqualSlotRow(
              children: <Widget>[
                for (var i = 0; i < options.length; i++) slot(i),
              ],
            ),
        ],
      );
    }

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
          const SingleActivator(LogicalKeyboardKey.home): () => _select(0),
          const SingleActivator(LogicalKeyboardKey.end): () =>
              _select(options.length - 1),
        },
        child: Container(
          padding: const EdgeInsets.all(inset),
          decoration: ShapeDecoration(
            color: palette.controlSurface,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(outerRadius),
              side: BorderSide(
                color: palette.hairlineBorder,
                width: GlassEnvironment.hairlineOf(context),
              ),
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => buildSegments(
              canExpand: widget.expand && constraints.maxWidth.isFinite,
            ),
          ),
        ),
      ),
    );
  }
}

/// Unified Liquid Glass checkbox with WCAG 24×24 minimum hit target,
/// `checked` semantics, dual-tone focus ring, and spring pop micro-interaction.
class GlassCheckbox extends StatelessWidget {
  const GlassCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
    this.tooltip,
    this.focusable = true,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;
  final String? tooltip;
  final bool focusable;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = GlassEnvironment.motionOf(context).reduced;
    final enabled = onChanged != null;

    return GlassPressable(
      onTap: enabled ? () => onChanged!(!value) : null,
      disabled: !enabled,
      focusable: focusable,
      tooltip: tooltip,
      semanticLabel: semanticLabel,
      checked: value,
      isButton: false,
      excludeChildSemantics: semanticLabel != null,
      borderRadius: GlassRadii.badge,
      focusRingOutset: GlassControl.focusRingOutset,
      builder: (context, hovered, _) {
        // A checked box is already accent-filled: hover lightens that fill so
        // the cue survives where the border widths cannot differ (1×).
        final checkedFill = hovered
            ? _lit(palette.accentFill, 0.12)
            : palette.accentFill;
        final bg = value
            ? checkedFill
            : (hovered ? palette.controlHoverSurface : palette.controlSurface);
        final border = value
            ? checkedFill
            : (hovered ? palette.strongHairline : palette.hairlineBorder);
        return SpringScale.pop(
          trigger: value,
          active: value,
          peakScale: GlassMotion.checkPopScale,
          child: AnimatedContainer(
            // Remounts at the target when Reduce Motion flips mid-fade.
            key: ValueKey<bool>(reduced),
            duration: GlassEnvironment.motionOf(context).fast,
            curve: GlassMotion.standard,
            width: GlassControl.checkboxSize,
            height: GlassControl.checkboxSize,
            decoration: ShapeDecoration(
              color: bg,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(GlassRadii.badge),
                side: BorderSide(
                  color: border,
                  width: hovered
                      ? GlassControl.borderHoverOf(context)
                      : GlassEnvironment.hairlineOf(context),
                ),
              ),
            ),
            child: value
                ? Icon(
                    Icons.check_rounded,
                    size: GlassControl.checkboxGlyph,
                    color: palette.onFill(palette.accentFill),
                  )
                : null,
          ),
        );
      },
    );
  }
}

/// Canonical on/off switch: a stadium track with a sliding thumb, `toggled`
/// semantics under [semanticLabel], Enter/Space to flip it, the dual-tone
/// focus ring and a 24pt hit target (all through [GlassPressable]).
class GlassSwitch extends StatelessWidget {
  const GlassSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
    this.tooltip,
    this.focusable = true,
    this.focusNode,
  });

  final bool value;

  /// Null disables the switch; it stays announced as a disabled toggle.
  final ValueChanged<bool>? onChanged;
  final String semanticLabel;
  final String? tooltip;
  final bool focusable;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = GlassEnvironment.motionOf(context).reduced;
    final enabled = onChanged != null;
    const thumb = GlassControl.switchHeight - 2 * GlassControl.switchThumbInset;

    return GlassPressable(
      onTap: enabled ? () => onChanged!(!value) : null,
      disabled: !enabled,
      focusable: focusable,
      focusNode: focusNode,
      tooltip: tooltip,
      semanticLabel: semanticLabel,
      toggled: value,
      isButton: false,
      excludeChildSemantics: true,
      borderRadius: GlassRadii.pill,
      focusRingOutset: GlassControl.focusRingOutset,
      builder: (context, hovered, _) {
        hovered = hovered && enabled;
        final alphaScale = enabled ? 1.0 : GlassControl.disabledOpacity;
        final baseTrack = value
            ? palette.accentFill
            : (hovered ? palette.controlHoverSurface : palette.controlSurface);
        final baseBorder = value
            ? palette.accentFill
            : (hovered ? palette.strongHairline : palette.hairlineBorder);
        final track = baseTrack.withValues(alpha: baseTrack.a * alphaScale);
        final border = baseBorder.withValues(alpha: baseBorder.a * alphaScale);
        final thumbColor = palette.onAccent.withValues(
          alpha: palette.onAccent.a * alphaScale,
        );
        final thumbBorder = palette.hairlineBorder.withValues(
          alpha: palette.hairlineBorder.a * alphaScale,
        );
        return AnimatedContainer(
          // A new key when Reduce Motion flips remounts track and thumb at
          // their targets, settling a slide already running.
          key: ValueKey<bool>(reduced),
          duration: GlassEnvironment.motionOf(context).fast,
          curve: GlassMotion.standard,
          width: GlassControl.switchWidth,
          height: GlassControl.switchHeight,
          padding: const EdgeInsets.all(GlassControl.switchThumbInset),
          decoration: ShapeDecoration(
            color: track,
            shape: StadiumBorder(
              side: BorderSide(
                color: border,
                width: GlassEnvironment.hairlineOf(context),
              ),
            ),
          ),
          child: AnimatedAlign(
            duration: GlassEnvironment.motionOf(context).base,
            curve: GlassMotion.springSoft,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: thumbColor,
                shape: CircleBorder(
                  side: BorderSide(
                    color: thumbBorder,
                    width: GlassEnvironment.hairlineOf(context),
                  ),
                ),
              ),
              child: const SizedBox.square(dimension: thumb),
            ),
          ),
        );
      },
    );
  }
}

/// Canonical slider: the themed Material [Slider] (arrow keys, value
/// semantics) labelled with [semanticLabel], plus the dual-tone focus ring
/// while it holds keyboard focus.
class GlassSlider extends StatelessWidget {
  const GlassSlider({
    super.key,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.onChangeEnd,
    this.semanticFormatterCallback,
    this.focusNode,
  });

  final double value;

  /// Null disables the slider.
  final ValueChanged<double>? onChanged;
  final String semanticLabel;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChangeEnd;

  /// Spoken value, e.g. `(v) => '${v.round()} MB'`.
  final SemanticFormatterCallback? semanticFormatterCallback;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    return _GlassFocusRing(
      borderRadius: GlassRadii.pill,
      child: MergeSemantics(
        child: Semantics(
          label: semanticLabel,
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
            semanticFormatterCallback: semanticFormatterCallback,
            focusNode: focusNode,
          ),
        ),
      ),
    );
  }
}

/// Canonical pop-up button: a capsule that opens the host's native menu, with
/// the current choice ticked, through [NativeMenuTrigger].
///
/// Without a [hostBridge], or while disabled (the trigger has no disabled
/// state), it is a Material [DropdownButton] of the same shape.
class GlassDropdown<T> extends StatelessWidget {
  const GlassDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    required this.semanticLabel,
    this.hint,
    this.isExpanded = true,
    this.focusNode,
    this.hostBridge,
  });

  final T? value;

  /// The native menu titles come from each item's [Text] child.
  final List<DropdownMenuItem<T>> items;

  /// Null disables the dropdown.
  final ValueChanged<T?>? onChanged;
  final String semanticLabel;
  final Widget? hint;
  final bool isExpanded;

  /// Only the Material form takes it: [NativeMenuTrigger] owns its node.
  final FocusNode? focusNode;

  /// Shows the native menu.
  final HostPlatformBridge? hostBridge;

  static String _titleOf<T>(DropdownMenuItem<T> item) => switch (item.child) {
    Text(:final String data) => data,
    _ => '${item.value}',
  };

  Widget _buildNative(
    BuildContext context,
    HostPlatformBridge bridge,
    ValueChanged<T?> onChanged,
  ) {
    final palette = DriveGlassPalette.of(context);
    final current = items.where((i) => i.value == value).firstOrNull;
    final shown = DefaultTextStyle.merge(
      style: GlassText.body(color: palette.textPrimary),
      child: current?.child ?? hint ?? const SizedBox.shrink(),
    );
    // One node: the trigger's own focus and tap nodes would be nameless.
    return MergeSemantics(
      child: NativeMenuTrigger(
        hostBridge: bridge,
        semanticLabel: current == null
            ? semanticLabel
            : '$semanticLabel: ${_titleOf(current)}',
        semanticHint: 'Opens a menu',
        items: <NativeMenuEntry>[
          for (final (i, item) in items.indexed)
            NativeMenuEntry(
              id: '$i',
              title: _titleOf(item),
              enabled: item.enabled,
              checked: identical(item, current),
            ),
        ],
        onSelected: (id) {
          final item = items[int.parse(id)];
          item.onTap?.call();
          onChanged(item.value);
        },
        // A capsule, like the trigger's focus ring.
        child: GlassFieldBox(
          borderRadius: GlassRadii.pill,
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: isExpanded ? MainAxisSize.max : MainAxisSize.min,
              children: <Widget>[
                if (isExpanded)
                  Expanded(child: shown)
                else
                  Flexible(child: shown),
                Icon(
                  Icons.unfold_more_rounded,
                  size: GlassControl.pillIcon,
                  color: palette.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if ((hostBridge, onChanged) case (final bridge?, final onChanged?)) {
      return _buildNative(context, bridge, onChanged);
    }
    final palette = DriveGlassPalette.of(context);
    final alphaScale = onChanged == null ? GlassControl.disabledOpacity : 1.0;
    final textColor = palette.textPrimary.withValues(
      alpha: palette.textPrimary.a * alphaScale,
    );
    final iconColor = palette.textSecondary.withValues(
      alpha: palette.textSecondary.a * alphaScale,
    );
    return GlassFieldBox(
      borderRadius: GlassRadii.pill,
      child: MergeSemantics(
        child: Semantics(
          label: semanticLabel,
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: value,
              items: items,
              onChanged: onChanged,
              hint: hint,
              isExpanded: isExpanded,
              isDense: true,
              focusNode: focusNode,
              // The field box draws the focus ring.
              focusColor: Colors.transparent,
              dropdownColor: palette.menuSurface,
              borderRadius: BorderRadius.circular(GlassRadii.menu),
              style: GlassText.body(color: textColor),
              icon: Icon(
                Icons.unfold_more_rounded,
                size: GlassControl.pillIcon,
                color: iconColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints the dual-tone focus ring around [child] while a descendant holds
/// keyboard focus (not after a mouse click).
class _GlassFocusRing extends StatefulWidget {
  const _GlassFocusRing({required this.child, required this.borderRadius});

  final Widget child;
  final double borderRadius;

  @override
  State<_GlassFocusRing> createState() => _GlassFocusRingState();
}

class _GlassFocusRingState extends State<_GlassFocusRing> {
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_onHighlightMode);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_onHighlightMode);
    super.dispose();
  }

  // Click then arrow key: the mode flips with focus unchanged.
  void _onHighlightMode(FocusHighlightMode _) {
    if (_focused && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final keyboard =
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (v) => setState(() => _focused = v),
      child: CustomPaint(
        foregroundPainter: _focused && keyboard
            ? GlassFocusRingPainter(
                accent: palette.accent,
                contrastHalo: palette.focusHalo(
                  highContrast:
                      MediaQuery.maybeHighContrastOf(context) ?? false,
                ),
                borderRadius: widget.borderRadius,
              )
            : null,
        child: widget.child,
      ),
    );
  }
}

/// Smooth animated progress bar with a moving translucent sheen during active
/// downloads, uploads, or background scans. Reacts immediately to live
/// [MotionScope] Reduce Motion toggles.
class SheenProgressBar extends StatefulWidget {
  const SheenProgressBar({
    super.key,
    required this.progress,
    required this.color,
    required this.trackColor,
    this.height = GlassControl.progressBarHeight,
  });

  final double? progress;
  final Color color;
  final Color trackColor;
  final double height;

  @override
  State<SheenProgressBar> createState() => _SheenProgressBarState();
}

class _SheenProgressBarState extends State<SheenProgressBar>
    with SingleTickerProviderStateMixin {
  AnimationController? _sheenController;
  bool _ambientEnabled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextAmbient = MotionScope.isAmbientEnabled(context);
    if (nextAmbient != _ambientEnabled) {
      _ambientEnabled = nextAmbient;
    }
    _syncSheen();
  }

  @override
  void didUpdateWidget(covariant SheenProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSheen();
  }

  /// The sheen ticks only while a determinate bar is still filling.
  void _syncSheen() {
    final p = widget.progress;
    final active = _ambientEnabled && p != null && p < 1;
    if (active) {
      _sheenController ??= AnimationController(
        vsync: this,
        duration: GlassAmbientMotion.sheen,
      );
      if (!_sheenController!.isAnimating) {
        unawaited(_sheenController!.repeat());
      }
    } else {
      _sheenController?.stop();
    }
  }

  @override
  void dispose() {
    _sheenController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final progress = widget.progress;
    final reduced = GlassEnvironment.motionOf(context).reduced;
    final controller = (_sheenController?.isAnimating ?? false)
        ? _sheenController
        : null;

    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        child: SizedBox(
          height: widget.height,
          child: DecoratedBox(
            decoration: BoxDecoration(color: widget.trackColor),
            child: progress == null
                ? (reduced
                      ? FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: 0.35,
                          child: ColoredBox(
                            color: widget.color.withValues(alpha: 0.72),
                          ),
                        )
                      : LinearProgressIndicator(
                          minHeight: widget.height,
                          backgroundColor: Colors.transparent,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            widget.color,
                          ),
                        ))
                : TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: progress.clamp(0.0, 1.0)),
                    duration: GlassEnvironment.motionOf(context).slow,
                    curve: GlassMotion.standard,
                    builder: (context, value, _) {
                      return Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: value,
                          heightFactor: 1.0,
                          child: controller == null
                              ? ColoredBox(color: widget.color)
                              : AnimatedBuilder(
                                  animation: controller,
                                  builder: (context, _) {
                                    final x = -1.2 + (controller.value * 2.4);
                                    return DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: widget.color,
                                        gradient: LinearGradient(
                                          begin: Alignment(x - 0.45, 0),
                                          end: Alignment(x + 0.45, 0),
                                          colors: <Color>[
                                            widget.color,
                                            Color.lerp(
                                              widget.color,
                                              GlassMedia.onMedia,
                                              0.42,
                                            )!,
                                            widget.color,
                                          ],
                                          stops: const <double>[0.0, 0.5, 1.0],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}

/// Unified animated progress banner backed by [SheenProgressBar] for scan,
/// refresh, trash, upload and transfer states.
///
/// Assistive technology reads one node: [label] as its label and [detail]
/// plus the percentage as its value, neither live, so progress ticks are
/// never re-announced. Only [liveMessage] is announced, whenever it changes,
/// so it must change on state changes alone (started, finished, failed).
class GlassProgressStrip extends StatelessWidget {
  const GlassProgressStrip({
    super.key,
    required this.visible,
    required this.label,
    this.detail,
    this.progress,
    this.icon = Icons.sync_rounded,
    this.accentColor,
    this.trailing,
    this.liveMessage,
    this.radius = GlassRadii.card,
    this.padding = const EdgeInsets.symmetric(
      horizontal: GlassSpace.md,
      vertical: GlassSpace.smPlus,
    ),
  });

  final bool visible;
  final String label;
  final String? detail;
  final double? progress;
  final IconData icon;
  final Color? accentColor;
  final Widget? trailing;

  /// Announced when it changes; null uses [label], which callers keep free
  /// of counts. An empty message announces nothing.
  final String? liveMessage;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final tint = accentColor ?? palette.accent;
    final pct = progress != null
        ? '${(progress!.clamp(0.0, 1.0) * 100).round()}%'
        : null;
    final live = liveMessage ?? label;
    final announces = live.isNotEmpty;

    return AnimatedSize(
      duration: GlassEnvironment.motionOf(context).base,
      curve: GlassMotion.standard,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: GlassEnvironment.motionOf(context).base,
        switchInCurve: GlassMotion.standard,
        switchOutCurve: GlassMotion.exit,
        child: !visible
            ? const SizedBox.shrink()
            : Semantics(
                container: true,
                label: label,
                value: (detail == null && pct == null)
                    ? null
                    : <String>[?detail, ?pct].join(', '),
                child: Container(
                  key: const ValueKey<String>('progress_strip_visible'),
                  padding: padding,
                  decoration: ShapeDecoration(
                    color: palette.cardSurface,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(radius),
                      side: BorderSide(
                        color: tint.withValues(alpha: 0.32),
                        width: GlassEnvironment.hairlineOf(context),
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          // The live node rides on the icon: a zero-size
                          // node can be dropped as invisible.
                          Semantics(
                            container: announces,
                            liveRegion: announces,
                            label: announces ? live : null,
                            child: ExcludeSemantics(
                              child: Icon(
                                icon,
                                size: GlassControl.iconBody,
                                color: tint,
                              ),
                            ),
                          ),
                          const SizedBox(width: GlassSpace.sm),
                          Expanded(
                            child: ExcludeSemantics(
                              child: Text(
                                label,
                                style: GlassText.calloutStrong(
                                  color: palette.textPrimary,
                                  tabular: true,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          if (detail != null) ...<Widget>[
                            const SizedBox(width: GlassSpace.sm),
                            ExcludeSemantics(
                              child: Text(
                                detail!,
                                style: GlassText.caption(
                                  color: palette.textSecondary,
                                  tabular: true,
                                ),
                              ),
                            ),
                          ],
                          if (pct != null) ...<Widget>[
                            const SizedBox(width: GlassSpace.sm),
                            ExcludeSemantics(
                              child: Text(
                                pct,
                                style: GlassText.captionStrong(
                                  color: palette.accentText,
                                  tabular: true,
                                ),
                              ),
                            ),
                          ],
                          if (trailing != null) ...<Widget>[
                            const SizedBox(width: GlassSpace.sm),
                            trailing!,
                          ],
                        ],
                      ),
                      const SizedBox(height: GlassSpace.sm),
                      SheenProgressBar(
                        progress: progress,
                        color: tint,
                        trackColor: palette.controlSurface,
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}

/// Sizes of the rounded plate behind a [GlassIconTile] glyph. Each is the
/// square the tile occupies, the glyph inside it, and the concentric corner.
enum GlassIconTileSize {
  /// Title-row mark in a card or dialog header.
  small(dimension: 36, glyph: GlassControl.iconRow, radius: GlassRadii.control),

  /// Header mark that carries a figure.
  medium(dimension: 40, glyph: 20, radius: GlassRadii.control),

  /// Empty-state mark, the largest tile in the app.
  large(
    dimension: 64,
    glyph: GlassControl.iconPlaceholder,
    radius: GlassRadii.panel,
  );

  const GlassIconTileSize({
    required this.dimension,
    required this.glyph,
    required this.radius,
  });

  final double dimension;
  final double glyph;
  final double radius;
}

/// A rounded plate behind one glyph, so a card, dialog or empty state carries
/// the same mark. The plate is a [tint] wash by default; pass [fill] for a
/// palette surface, or [gradient] for the empty state's sheen.
class GlassIconTile extends StatelessWidget {
  const GlassIconTile({
    super.key,
    required this.icon,
    this.size = GlassIconTileSize.small,
    this.tint,
    this.fill,
    this.glyphColor,
    this.gradient,
    this.borderColor,
  });

  final IconData icon;
  final GlassIconTileSize size;

  /// Plate wash and, unless [glyphColor] is set, the glyph colour.
  final Color? tint;

  /// Explicit plate colour for a palette fill that is not a wash of [tint].
  final Color? fill;

  final Color? glyphColor;

  /// Plate gradient; replaces [fill] and [tint] when set.
  final Gradient? gradient;

  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final plate = tint?.withValues(
      alpha: highContrast
          ? GlassAlpha.badgeFillHighContrast
          : GlassAlpha.tileFill,
    );
    return Container(
      width: size.dimension,
      height: size.dimension,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: gradient == null ? (fill ?? plate) : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(size.radius),
        border: borderColor == null
            ? null
            : Border.all(
                color: borderColor!,
                width: GlassControl.hairlineOf(context),
              ),
      ),
      child: ExcludeSemantics(
        child: Icon(icon, size: size.glyph, color: glyphColor ?? tint),
      ),
    );
  }
}

/// A compact tonal chip for a status, tier or grade label. Its fill and rim
/// come from the [GlassAlpha] badge pair, including the High Contrast one, so
/// every tonal badge in the app reads at the same weight.
class GlassBadge extends StatelessWidget {
  const GlassBadge({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.radius = GlassRadii.pill,
    this.padding = const EdgeInsets.symmetric(
      horizontal: GlassSpace.sm,
      vertical: GlassSpace.xxs,
    ),
    this.textStyle,
    this.liveRegion = false,
  });

  final String label;
  final Color color;

  /// Optional leading glyph; sized at [GlassControl.iconBody].
  final IconData? icon;

  final double radius;
  final EdgeInsetsGeometry padding;

  /// Defaults to [GlassText.captionStrong] in [color].
  final TextStyle? textStyle;

  /// Announce [label] when it changes, for a validation or notice chip.
  final bool liveRegion;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final Text text = Text(
      label,
      style: textStyle ?? GlassText.captionStrong(color: color),
    );
    final Widget content = icon == null
        ? text
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(icon, size: GlassControl.iconBody, color: color),
              ),
              const SizedBox(width: GlassSpace.sm),
              Flexible(child: text),
            ],
          );
    final Widget badge = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color.withValues(
          alpha: highContrast
              ? GlassAlpha.badgeFillHighContrast
              : GlassAlpha.badgeFill,
        ),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: color.withValues(
            alpha: highContrast
                ? GlassAlpha.badgeRimHighContrast
                : GlassAlpha.badgeRim,
          ),
          width: GlassControl.hairlineOf(context),
        ),
      ),
      child: content,
    );
    if (!liveRegion) return badge;
    return Semantics(
      liveRegion: true,
      container: true,
      excludeSemantics: true,
      label: label,
      child: badge,
    );
  }
}

/// A determinate meter track: a pill-shaped well filled to [value].
///
/// Use beside [SheenProgressBar] and [GlassProgressStrip]: a meter reports a
/// share (quota, storage tier, quality score) at rest, while those animate a
/// task. The fill settles over [GlassEnvironment.motionOf(context).slow] and is instant under Reduce
/// Motion.
class GlassMeterBar extends StatelessWidget {
  const GlassMeterBar({
    super.key,
    required this.value,
    required this.color,
    required this.trackColor,
    this.height = GlassControl.progressBarHeight,
  });

  /// Fraction filled, clamped to 0..1.
  final double value;
  final Color color;
  final Color trackColor;
  final double height;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(GlassRadii.pill);
    return ClipRRect(
      borderRadius: radius,
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            ColoredBox(color: trackColor),
            TweenAnimationBuilder<double>(
              tween: Tween<double>(end: value.clamp(0.0, 1.0)),
              duration: GlassEnvironment.motionOf(context).slow,
              curve: GlassMotion.standard,
              builder: (context, factor, _) => FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: factor,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: color, borderRadius: radius),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One label/value line in a details or preview inspector. The value is
/// [SelectableText], so a path, owner or size can be copied from either panel.
class GlassMetaRow extends StatelessWidget {
  const GlassMetaRow({
    super.key,
    required this.label,
    required this.value,
    required this.palette,
    this.labelWidth = GlassControl.previewLabelColumn,
    this.maxLines,
    this.valueKey,
  });

  final String label;
  final String value;
  final DriveGlassPalette palette;
  final double labelWidth;
  final int? maxLines;

  /// Key on the value text, for tests and for focus.
  final Key? valueKey;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: GlassSpace.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: labelWidth,
              child: Text(
                label,
                style: GlassText.callout(color: palette.textTertiary),
              ),
            ),
            Expanded(
              // Selectable text stays off the AX text-field path: the macOS
              // bridge crashed on an unclaimed node from it.
              child: StaticTextSemantics(
                text: value,
                child: SelectableText(
                  value,
                  key: valueKey,
                  maxLines: maxLines,
                  style: GlassText.callout(
                    color: palette.textPrimary,
                    tabular: true,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A one-physical-pixel rule in the palette's hairline colour.
///
/// [spacing] is the vertical room the line sits in; `0` makes the rule exactly
/// as thick as its stroke, for a divider between two panes.
class GlassDivider extends StatelessWidget {
  const GlassDivider({
    super.key,
    this.spacing = 0,
    this.indent = 0,
    this.endIndent = 0,
  });

  final double spacing;
  final double indent;
  final double endIndent;

  @override
  Widget build(BuildContext context) {
    final hairline = GlassControl.hairlineOf(context);
    return Divider(
      height: spacing == 0 ? hairline : spacing,
      thickness: hairline,
      color: DriveGlassPalette.of(context).hairlineBorder,
      indent: indent,
      endIndent: endIndent,
    );
  }
}

/// Hosts an optional modal over the entire window with:
/// - Bidirectional spring enter AND exit (`AnimatedSwitcher`)
/// - Blurred scrim (`GlassModalScrim`)
/// - `BlockSemantics(blocking: true)` so screen readers cannot traverse behind
/// - `FocusScope(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop)`
/// - Automatic focus restoration back to the triggering control on dismiss.
class GlassModalHost extends StatefulWidget {
  const GlassModalHost({super.key, required this.modal, this.blocked = false});

  /// Active modal widget (wrapped in [GlassModalScrim]), or `null` when none.
  final Widget? modal;

  /// True when a higher-layer modal owns focus, suppressing focus restoration.
  final bool blocked;

  @override
  State<GlassModalHost> createState() => _GlassModalHostState();
}

class _GlassModalHostState extends State<GlassModalHost> {
  FocusNode? _previousFocus;

  @override
  void didUpdateWidget(covariant GlassModalHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasOpen = oldWidget.modal != null;
    final isOpen = widget.modal != null;
    if (!wasOpen && isOpen) {
      _previousFocus = FocusManager.instance.primaryFocus;
    } else if (wasOpen && !isOpen) {
      final restore = _previousFocus;
      _previousFocus = null;
      if (restore != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              widget.modal == null &&
              !widget.blocked &&
              restore.canRequestFocus &&
              restore.context != null) {
            restore.requestFocus();
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: GlassEnvironment.motionOf(context).surface,
      reverseDuration: GlassEnvironment.motionOf(context).base,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: <Widget>[...previousChildren, ?currentChild],
      ),
      transitionBuilder: (child, animation) {
        // The builder runs once per child, so direction and Reduce Motion are
        // read on every frame: an outgoing modal's animation runs in reverse,
        // and Reduce Motion turning on mid-run snaps it to its end state.
        return AnimatedBuilder(
          animation: animation,
          child: child,
          builder: (context, child) {
            final t = animation.value.clamp(0.0, 1.0);
            final exiting = animation.status == AnimationStatus.reverse;
            final reduced = GlassEnvironment.motionOf(context).reduced;
            final fade = reduced
                ? (exiting
                      ? const GlassFadeData(content: 0.0, surface: 0.0)
                      : GlassFadeData.none)
                : GlassFadeData.resolve(t, exiting: exiting);
            final double scale;
            if (reduced) {
              scale = 1.0;
            } else if (exiting) {
              scale = ui.lerpDouble(GlassMotion.exitScale, 1.0, fade.content)!;
            } else {
              scale = ui.lerpDouble(
                GlassMotion.enterScale,
                1.0,
                GlassMotion.springSoft.transform(t),
              )!;
            }
            // GlassModalScrim reads the scope: only the dialog scales, and its
            // content fades through GlassFadeScope while its glass stays
            // opaque. The barrier stays full size, so it blocks the window
            // from the first frame, and ramps its blur, which cannot see the
            // window from inside a fading layer and would pop in at the end.
            // A leaving modal takes no pointer or key input.
            return _ModalTransitionScope(
              scale: scale,
              opacity: fade.content,
              child: GlassFadeScope(
                content: fade.content,
                surface: fade.surface,
                child: IgnorePointer(
                  ignoring: exiting,
                  child: ExcludeFocus(excluding: exiting, child: child!),
                ),
              ),
            );
          },
        );
      },
      child: widget.modal ?? const SizedBox.shrink(),
    );
  }
}

/// The modal transition in [GlassModalHost]: the dialog's scale, and how far
/// in the modal is (which ramps the barrier).
class _ModalTransitionScope extends InheritedWidget {
  const _ModalTransitionScope({
    required this.scale,
    required this.opacity,
    required super.child,
  });

  final double scale;
  final double opacity;

  /// Fully shown outside a [GlassModalHost] (e.g. a scrim pushed as a route).
  static ({double scale, double opacity}) of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_ModalTransitionScope>();
    return (scale: scope?.scale ?? 1.0, opacity: scope?.opacity ?? 1.0);
  }

  @override
  bool updateShouldNotify(_ModalTransitionScope oldWidget) =>
      oldWidget.scale != scale || oldWidget.opacity != opacity;
}

/// The barrier's blur, built once: an identical filter shares its layer and
/// its backdrop texture between frames.
final ui.ImageFilter _scrimBlur = ui.ImageFilter.blur(
  sigmaX: GlassControl.scrimBlurSigma,
  sigmaY: GlassControl.scrimBlurSigma,
  tileMode: ui.TileMode.clamp,
);

/// Blurred modal scrim with `BlockSemantics`, closed-loop `FocusScope`,
/// Escape dismissal, and centered dialog content.
class GlassModalScrim extends StatefulWidget {
  const GlassModalScrim({
    super.key,
    required this.onDismiss,
    required this.child,
    this.semanticLabel,
    this.dismissOnBarrierTap = true,
  });

  final VoidCallback onDismiss;
  final Widget child;
  final String? semanticLabel;
  final bool dismissOnBarrierTap;

  @override
  State<GlassModalScrim> createState() => _GlassModalScrimState();
}

class _GlassModalScrimState extends State<GlassModalScrim> {
  final FocusScopeNode _scopeNode = FocusScopeNode(
    // FocusScopeNode traverses closed-loop by default: Tab stays in the dialog.
    debugLabel: 'GlassModalScrimFocusScope',
  );

  @override
  void initState() {
    super.initState();
    LiquidGlass.beginModal();
    // autofocus yields while the opener still holds focus, which would leave
    // Enter on the opener and Escape outside the dialog: take it explicitly.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_scopeNode.hasFocus) _scopeNode.requestFocus();
    });
  }

  @override
  void dispose() {
    LiquidGlass.endModal();
    _scopeNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (:scale, :opacity) = _ModalTransitionScope.of(context);
    final reduceTransparency = GlassEnvironment.reduceTransparencyOf(context);
    return BlockSemantics(
      // Above the scope, so Escape arrives whether the scope itself or a
      // control inside it holds focus.
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): widget.onDismiss,
        },
        child: FocusScope(
          node: _scopeNode,
          autofocus: true,
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: widget.semanticLabel,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Semantics(
                  button: true,
                  label: 'Dismiss dialog',
                  onTap: widget.dismissOnBarrierTap ? widget.onDismiss : null,
                  child: GestureDetector(
                    key: const Key('modal_scrim'),
                    behavior: HitTestBehavior.opaque,
                    // The Semantics above owns the tap; a second tap action
                    // here creates a nameless full-screen button node.
                    excludeFromSemantics: true,
                    onTap: widget.dismissOnBarrierTap ? widget.onDismiss : null,
                    child: ClipRect(
                      child: reduceTransparency
                          ? ColoredBox(
                              color: GlassMedia.scrimStrong.withValues(
                                alpha: GlassMedia.scrimStrong.a * opacity,
                              ),
                            )
                          : BackdropFilter(
                              filter: _scrimBlur,
                              blendMode: BlendMode.src,
                              child: ColoredBox(
                                color: GlassMedia.scrimSoft.withValues(
                                  alpha: GlassMedia.scrimSoft.a * opacity,
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
                // No opacity over the dialog: the glass has to stay opaque
                // from the first frame (P1-2). Its content fades through the
                // GlassFadeScope the host publishes above it.
                Center(
                  child: Transform.scale(
                    scale: scale,
                    child: Padding(
                      padding: const EdgeInsets.all(GlassSpace.xl),
                      child: RepaintBoundary(child: widget.child),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Says that a view could not load and offers a retry: centred in place of
/// the data, or one [compact] line above older data that is still shown.
class GlassLoadFailure extends StatelessWidget {
  const GlassLoadFailure({
    super.key,
    required this.message,
    required this.onRetry,
    this.compact = false,
  });

  final String message;

  /// Null while a retry already runs.
  final VoidCallback? onRetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final icon = ExcludeSemantics(
      child: Icon(
        Icons.error_outline_rounded,
        size: compact
            ? GlassControl.iconBody
            : GlassControl.iconEmptyStateLarge,
        color: compact ? palette.statusAmber : palette.textTertiary,
      ),
    );
    final text = Semantics(
      liveRegion: true,
      child: Text(
        message,
        textAlign: compact ? TextAlign.start : TextAlign.center,
        style: compact
            ? GlassText.callout(color: palette.textPrimary)
            : GlassText.headline(color: palette.textPrimary),
      ),
    );
    final retry = GlassPill(
      icon: Icons.refresh_rounded,
      label: 'Retry',
      chip: compact,
      onTap: onRetry,
    );
    if (compact) {
      return Row(
        children: <Widget>[
          icon,
          const SizedBox(width: GlassSpace.sm),
          Expanded(child: text),
          const SizedBox(width: GlassSpace.sm),
          retry,
        ],
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(GlassSpace.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            icon,
            const SizedBox(height: GlassSpace.md),
            text,
            const SizedBox(height: GlassSpace.lg),
            retry,
          ],
        ),
      ),
    );
  }
}

/// Interactive [GlassPill] with a circular-arrow refresh/sync icon that spins
/// smoothly 360° whenever pressed (and continues spinning smoothly while [busy]
/// is true, finishing its revolution gracefully when [busy] clears).
///
/// Honors [MotionScope.isReduced] by skipping the rotation animation when
/// Reduce Motion is enabled.
class GlassSpinRefreshPill extends StatefulWidget {
  const GlassSpinRefreshPill({
    super.key,
    this.icon = Icons.refresh_rounded,
    this.label,
    this.busy = false,
    this.chip = false,
    this.borderless = false,
    this.action = true,
    this.prominent = false,
    this.tint,
    this.tooltip,
    this.semanticLabel,
    this.semanticHint,
    this.onTap,
  });

  final IconData icon;
  final String? label;
  final bool busy;
  final bool chip;
  final bool borderless;
  final bool action;
  final bool prominent;
  final Color? tint;
  final String? tooltip;
  final String? semanticLabel;
  final String? semanticHint;
  final VoidCallback? onTap;

  @override
  State<GlassSpinRefreshPill> createState() => _GlassSpinRefreshPillState();
}

class _GlassSpinRefreshPillState extends State<GlassSpinRefreshPill>
    with SingleTickerProviderStateMixin {
  static const Duration _oneShotDuration = Duration(milliseconds: 560);

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _oneShotDuration,
  );

  bool _reduced = false;
  bool _ambient = true;
  bool _repeating = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = GlassEnvironment.motionOf(context).reduced;
    _ambient = MotionScope.isAmbientEnabled(context);
    _syncBusy();
  }

  @override
  void didUpdateWidget(covariant GlassSpinRefreshPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.busy != widget.busy) {
      _syncBusy();
    }
  }

  void _syncBusy() {
    if (_reduced) {
      _repeating = false;
      _controller
        ..stop()
        ..value = 0.0;
      return;
    }
    if (widget.busy && _ambient) {
      if (!_repeating) {
        _repeating = true;
        _controller.duration = GlassAmbientMotion.spin;
        unawaited(_controller.repeat());
      }
    } else if (_repeating) {
      _repeating = false;
      // Smoothly complete the current revolution instead of snapping back.
      unawaited(
        finishSpin(_controller, _oneShotDuration).then((_) {
          if (mounted && !_repeating) _controller.value = 0.0;
        }),
      );
    }
  }

  void _handleTap() {
    if (!_reduced && !_repeating) {
      _controller.value = 0.0;
      unawaited(
        _controller
            .animateTo(
              1.0,
              duration: _oneShotDuration,
              curve: GlassMotion.standard,
            )
            .then((_) {
              if (mounted && !_repeating) _controller.value = 0.0;
            }),
      );
    }
    widget.onTap?.call();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final iconSize = widget.chip
        ? GlassControl.chipIcon
        : GlassControl.pillIcon;
    // Its own layer: the spin must not repaint the pill's gradient and glow
    // on every frame.
    final spinningIcon = RepaintBoundary(
      child: RotationTransition(
        turns: _controller,
        child: Icon(widget.icon, size: iconSize),
      ),
    );
    return GlassPill(
      chip: widget.chip,
      iconOnly: widget.label == null,
      borderless: widget.borderless,
      action: widget.action,
      prominent: widget.prominent,
      tint: widget.tint,
      tooltip: widget.tooltip,
      semanticLabel: widget.semanticLabel,
      semanticHint: widget.semanticHint,
      onTap: widget.onTap == null ? null : _handleTap,
      child: widget.label == null
          ? spinningIcon
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                spinningIcon,
                const SizedBox(width: GlassSpace.xsPlus),
                Flexible(
                  child: Text(
                    widget.label!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Tactile animated heart icon for adding and removing Favorites:
/// - **Add (`false -> true`)**: a spring pop to [GlassSprings.favoritePeak]
///   with an expanding halo ring and 6 delicate radiating rose sparks.
/// - **Remove (`true -> false`)**: a small recoil kick and a counter-tilt as
///   it transitions back to the outlined heart.
/// - **Toggled again mid-pop**: the same spring retargets, so the heart keeps
///   the flight it is in instead of snapping to rest and restarting.
/// - **Reduce Motion**: instant crisp swap with zero motion.
class GlassFavoriteHeart extends StatefulWidget {
  const GlassFavoriteHeart({
    super.key,
    required this.starred,
    required this.size,
    required this.activeColor,
    required this.inactiveColor,
    required this.burstColor,
  });

  final bool starred;
  final double size;
  final Color activeColor;
  final Color inactiveColor;
  final Color burstColor;

  @override
  State<GlassFavoriteHeart> createState() => _GlassFavoriteHeartState();
}

class _GlassFavoriteHeartState extends State<GlassFavoriteHeart>
    with TickerProviderStateMixin {
  /// The scale itself, on a spring, so a second toggle mid-pop retargets the
  /// flight instead of snapping back to rest and restarting it (P2-6).
  late final AnimationController _pop = AnimationController.unbounded(
    value: 1.0,
    vsync: this,
  );

  /// The halo and sparks of one add, restarted for each new one.
  late final AnimationController _burst = AnimationController(vsync: this);

  /// The counter-tilt of a removal.
  late final AnimationController _tilt = AnimationController(vsync: this);

  void _settle() {
    if (_pop.isAnimating || _pop.value != 1.0) _pop.value = 1.0;
    if (_burst.isAnimating || _burst.value != 0.0) _burst.value = 0.0;
    if (_tilt.isAnimating || _tilt.value != 0.0) _tilt.value = 0.0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final motion = GlassEnvironment.motionOf(context);
    _burst.duration = motion.surface;
    _tilt.duration = motion.base;
    // Reduce Motion switched on mid-pop: settle after the current build.
    if (motion.reduced &&
        (_pop.isAnimating ||
            _pop.value != 1.0 ||
            _burst.isAnimating ||
            _burst.value != 0.0 ||
            _tilt.isAnimating ||
            _tilt.value != 0.0)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !GlassEnvironment.motionOf(context).reduced) return;
        _settle();
      });
    }
  }

  @override
  void didUpdateWidget(covariant GlassFavoriteHeart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.starred == widget.starred) return;
    if (GlassEnvironment.motionOf(context).reduced) {
      _settle();
      return;
    }
    if (widget.starred) {
      unawaited(_burst.forward(from: 0.0));
      springTo(
        _pop,
        1.0,
        GlassSprings.favorite,
        kick: GlassSprings.favoriteKick,
      );
    } else {
      unawaited(_tilt.forward(from: 0.0));
      springTo(
        _pop,
        1.0,
        GlassSprings.favorite,
        kick: -GlassSprings.favoriteKick * 0.35,
      );
    }
  }

  @override
  void dispose() {
    _pop.dispose();
    _burst.dispose();
    _tilt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final iconColor = widget.starred
        ? widget.activeColor
        : widget.inactiveColor;
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[_pop, _burst, _tilt]),
      builder: (context, child) {
        final burst = _burst.value;
        return CustomPaint(
          painter: widget.starred && burst > 0.0 && burst < 1.0
              ? _FavoriteBurstPainter(
                  progress: burst,
                  color: widget.burstColor,
                  iconSize: widget.size,
                )
              : null,
          child: Transform.rotate(
            // A removal loses its angle over [GlassEnvironment.motionOf(context).base]; an add has
            // none to lose.
            angle: -math.sin(_tilt.value * math.pi) * 0.14,
            child: Transform.scale(scale: _pop.value, child: child),
          ),
        );
      },
      child: Icon(
        widget.starred ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        size: widget.size,
        color: iconColor,
      ),
    );
  }
}

class _FavoriteBurstPainter extends CustomPainter {
  const _FavoriteBurstPainter({
    required this.progress,
    required this.color,
    required this.iconSize,
  });

  final double progress;
  final Color color;
  final double iconSize;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final eased = Curves.easeOutCubic.transform(progress);
    final fade = (1.0 - Curves.easeIn.transform(progress)).clamp(0.0, 1.0);
    if (fade <= 0.01) return;

    // Expanding soft halo ring
    final ringRadius = iconSize * (0.38 + eased * 0.62);
    canvas.drawCircle(
      center,
      ringRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (1.8 * fade).clamp(0.5, 2.0)
        ..color = color.withValues(alpha: 0.55 * fade),
    );

    // 6 radial micro-sparks
    const sparkCount = 6;
    final dist = iconSize * (0.44 + eased * 0.56);
    final dotRadius = (2.1 * fade).clamp(0.6, 2.2);
    final dotPaint = Paint()..color = color.withValues(alpha: 0.90 * fade);
    for (var i = 0; i < sparkCount; i++) {
      final theta = (i * 2 * math.pi / sparkCount) - math.pi / 2;
      final dx = center.dx + math.cos(theta) * dist;
      final dy = center.dy + math.sin(theta) * dist;
      canvas.drawCircle(Offset(dx, dy), dotRadius, dotPaint);
    }
  }

  @override
  bool shouldRepaint(_FavoriteBurstPainter old) =>
      old.progress != progress || old.color != color;
}

class _EqualSlotRow extends MultiChildRenderObjectWidget {
  const _EqualSlotRow({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderEqualSlotRow();
}

class _EqualSlotParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderEqualSlotRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _EqualSlotParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _EqualSlotParentData> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _EqualSlotParentData) {
      child.parentData = _EqualSlotParentData();
    }
  }

  @override
  void performLayout() {
    if (childCount == 0) {
      size = constraints.smallest;
      return;
    }
    final loose = BoxConstraints(maxHeight: constraints.maxHeight);
    var maxSlotWidth = 0.0;
    var maxHeight = 0.0;
    var child = firstChild;
    while (child != null) {
      child.layout(loose, parentUsesSize: true);
      maxSlotWidth = math.max(maxSlotWidth, child.size.width);
      maxHeight = math.max(maxHeight, child.size.height);
      child = childAfter(child);
    }
    if (constraints.maxWidth.isFinite) {
      maxSlotWidth = math.min(maxSlotWidth, constraints.maxWidth / childCount);
    }
    final slotConstraints = BoxConstraints.tightFor(
      width: maxSlotWidth,
      height: maxHeight,
    );
    var x = 0.0;
    child = firstChild;
    while (child != null) {
      child.layout(slotConstraints, parentUsesSize: true);
      final parentData = child.parentData! as _EqualSlotParentData;
      parentData.offset = Offset(x, 0);
      x += maxSlotWidth;
      child = childAfter(child);
    }
    size = constraints.constrain(Size(maxSlotWidth * childCount, maxHeight));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }
}

/// The double-click a macOS title bar answers, for the Flutter drag regions
/// that cover it: AppKit never sees those presses.
///
/// The detector sits behind [child] rather than around it. Wrapping the controls
/// in it would put every button in a double-tap arena, and their single clicks
/// would wait for a second tap that never comes.
class TitlebarDoubleClickRegion extends StatelessWidget {
  const TitlebarDoubleClickRegion({
    super.key,
    required this.hostBridge,
    required this.child,
    this.detectorKey,
  });

  final HostPlatformBridge hostBridge;
  final Widget child;
  final Key? detectorKey;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: GestureDetector(
            key: detectorKey,
            behavior: HitTestBehavior.opaque,
            onDoubleTap: () =>
                unawaited(hostBridge.performTitlebarDoubleClick()),
          ),
        ),
        child,
      ],
    );
  }
}

/// A file's colour label: its hue as a swatch, and its silhouette when the
/// system asks for differentiation without colour.
///
/// The label's whole meaning is its hue, so with macOS Differentiate Without
/// Colour on the swatch is replaced by [GlassColorLabels.glyphFor]. Callers
/// own the semantics: both sites already announce the label name.
class GlassColorLabelCue extends StatelessWidget {
  const GlassColorLabelCue({
    super.key,
    required this.label,
    required this.swatch,
    this.size = GlassControl.dot,
    this.glow = true,
  });

  final String? label;
  final Color swatch;
  final double size;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final glyph = GlassEnvironment.differentiateWithoutColorOf(context)
        ? GlassColorLabels.glyphFor(label)
        : null;
    if (glyph != null) {
      return ExcludeSemantics(
        child: Icon(glyph, size: size, color: swatch),
      );
    }
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: swatch,
          boxShadow: glow ? GlassElevation.dotGlow(swatch) : null,
        ),
      ),
    );
  }
}

/// Exposes [child], a [SelectableText] showing [text], to assistive clients as
/// static text.
///
/// Flutter's macOS accessibility bridge aborts the app with
/// `-[AXPlatformNodeCocoa startEditing]: unrecognized selector` when the value
/// of a read-only text field changes while an assistive client is attached
/// (flutter/flutter#196761, open; engine fix in flutter/flutter#196583).
/// Every [SelectableText] is such a field. Mouse and keyboard selection are
/// unaffected. Remove once the app is on an engine carrying that fix.
class StaticTextSemantics extends StatelessWidget {
  const StaticTextSemantics({
    super.key,
    required this.text,
    required this.child,
  });

  final String text;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Semantics(label: text, excludeSemantics: true, child: child);
  }
}
