import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../../core/platform/liquid_glass.dart';
import '../theme/drive_glass_theme.dart';
import 'motion_scope.dart';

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
    GlassVariant.popover => GlassRadii.popover,
  };

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final borderRadius = BorderRadius.circular(radiusFor(variant));
    return hostBridge.buildGlassSurface(
      variant: variant,
      borderRadius: borderRadius,
      brightness: palette.brightness,
      child: ValueListenableBuilder<bool>(
        valueListenable: LiquidGlass.ready,
        child: child,
        // The shader lights its own rim and sets its own tint; the painted
        // frame on top would wash it white in light mode and double the rim.
        // The sidebar never takes the shader, so it keeps the frame.
        builder: (context, shaded, content) =>
            shaded && variant != GlassVariant.sidebar
            ? content!
            : SpecularGlassFrame(
                palette: palette,
                borderRadius: borderRadius,
                elevated: elevated,
                child: content!,
              ),
      ),
    );
  }
}

/// The one hover/press state machine: pointer cursor, press scale, tooltip and
/// button semantics. With a null [onTap] it only tracks hover, so it can dress
/// a child whose taps are handled by a parent (e.g. a popup menu trigger).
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

  @override
  State<GlassPressable> createState() => _GlassPressableState();
}

class _GlassPressableState extends State<GlassPressable>
    with SingleTickerProviderStateMixin {
  bool _hovered = false;
  bool _pressed = false;
  bool _focusHighlight = false;
  late final AnimationController _scale = AnimationController.unbounded(
    value: 1.0,
    vsync: this,
  );

  double get _restScale =>
      _hovered && widget.onTap != null ? widget.hoverScale : 1.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final media = MediaQuery.maybeOf(context);
    if ((media?.disableAnimations == true ||
            media?.accessibleNavigation == true ||
            GlassMotion.reduced) &&
        _scale.isAnimating) {
      _scale.value = _pressed ? widget.pressScale : _restScale;
    }
  }

  @override
  void didUpdateWidget(GlassPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Disabled mid-press: the gesture detector goes without a cancel, so
    // nothing else would let the scale back up.
    if (widget.onTap == null && oldWidget.onTap != null) {
      _pressed = false;
      springTo(_scale, _restScale, GlassSprings.hover);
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
    springTo(_scale, _restScale, GlassSprings.hover);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    Widget child = ScaleTransition(
      scale: _scale,
      child: widget.builder(context, _hovered, _pressed),
    );
    if (enabled) {
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _setPressed(true),
        onTapUp: (_) => _setPressed(false),
        onTapCancel: () => _setPressed(false),
        onTap: widget.onTap,
        child: child,
      );
      child = FocusableActionDetector(
        enabled: widget.focusable,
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
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: _focusHighlight
              ? BoxDecoration(
                  border: Border.all(
                    color: DriveGlassPalette.of(context).accent,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(widget.borderRadius),
                )
              : const BoxDecoration(),
          child: child,
        ),
      );
    }
    child = Semantics(
      button: enabled || widget.disabled,
      enabled: widget.disabled ? false : null,
      child: MouseRegion(
        // macOS buttons keep the arrow; only links opt in to the hand.
        cursor: widget.cursor ?? SystemMouseCursors.basic,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: child,
      ),
    );
    final tooltip = widget.tooltip;
    return tooltip == null ? child : Tooltip(message: tooltip, child: child);
  }
}

/// Recessed box around an inline text field or dropdown; the border turns to
/// the accent while anything inside holds focus, as in Settings.
class GlassFieldBox extends StatefulWidget {
  const GlassFieldBox({super.key, required this.child});

  final Widget child;

  @override
  State<GlassFieldBox> createState() => _GlassFieldBoxState();
}

class _GlassFieldBoxState extends State<GlassFieldBox> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (v) => setState(() => _focused = v),
      child: Container(
        height: GlassControl.height,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: GlassSpace.smPlus),
        decoration: BoxDecoration(
          color: palette.fieldSurface,
          borderRadius: BorderRadius.circular(GlassRadii.control),
          border: Border.all(
            color: _focused ? palette.accentBorder : palette.strongHairline,
            width: _focused ? 1.2 : GlassControl.hairline,
          ),
        ),
        child: widget.child,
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
class GlassPill extends StatelessWidget {
  const GlassPill({
    super.key,
    this.icon,
    this.label,
    this.child,
    this.onTap,
    this.tooltip,
    this.cursor,
    this.active = false,
    this.prominent = false,
    this.chip = false,
    this.borderless = false,
    this.radius = GlassRadii.pill,
    this.tint,
    this.action = false,
    this.activeFill = true,
  }) : assert(icon != null || label != null || child != null);

  final IconData? icon;
  final String? label;
  final Widget? child;
  final VoidCallback? onTap;
  final String? tooltip;
  final MouseCursor? cursor;
  final bool active;
  final bool prominent;

  /// Compact chip metrics instead of the toolbar control height.
  final bool chip;

  /// Transparent until hovered or active (tabs, segmented rows).
  final bool borderless;
  final double radius;

  /// Fill for a [prominent] pill instead of the accent (e.g. a status colour).
  /// On a tonal pill it colours the label, icon and border instead, which is
  /// how destructive secondary actions read.
  final Color? tint;

  /// False when a shared selection highlight sits behind the pill, so
  /// [active] only colours the content.
  final bool activeFill;

  /// Marks a tonal pill as a real action, so a null [onTap] dims it like a
  /// disabled prominent pill. Tonal pills without it may be static labels.
  final bool action;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final fillColor = tint ?? palette.accent;
    final onFill = palette.onFill(fillColor);
    final foreground = prominent
        ? onFill
        : (tint ?? (active ? palette.textPrimary : palette.textSecondary));
    final iconColor = prominent
        ? onFill
        : (tint ?? (active ? palette.accent : palette.textSecondary));
    final iconSize = chip ? 12.5 : 14.5;
    final iconOnly = child == null && label == null && icon != null;
    final minSide = chip ? GlassControl.chipHeight : GlassControl.height;

    final content =
        child ??
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null)
              AnimatedSwitcher(
                duration: GlassMotion.base,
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

    // A prominent pill is always an action, so one without onTap is disabled
    // and must look it; tonal pills also serve as static labels.
    final disabled = (prominent || action) && onTap == null;
    final pill = GlassPressable(
      onTap: onTap,
      disabled: disabled,
      tooltip: tooltip,
      cursor: cursor,
      borderRadius: radius,
      // Icons can lift toward the cursor; text would blur.
      hoverScale: iconOnly ? 1.08 : 1.0,
      builder: (context, hovered, _) {
        hovered = hovered && !disabled;
        final Color fill;
        final Color border;
        if (prominent) {
          fill = hovered ? Color.lerp(fillColor, onFill, 0.08)! : fillColor;
          border = GlassMedia.hairline;
        } else if (active && activeFill) {
          fill = palette.accentSoft;
          border = palette.accentBorder;
        } else if (borderless && !hovered) {
          fill = Colors.transparent;
          border = Colors.transparent;
        } else {
          fill = hovered ? palette.controlHoverSurface : palette.controlSurface;
          border =
              tint?.withValues(alpha: hovered ? 0.6 : 0.4) ??
              (hovered ? palette.strongHairline : palette.hairlineBorder);
        }
        final ShapeBorder shape = radius >= GlassRadii.pill
            ? StadiumBorder(
                side: BorderSide(color: border, width: GlassControl.hairline),
              )
            : RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(radius),
                side: BorderSide(color: border, width: GlassControl.hairline),
              );
        return AnimatedContainer(
          duration: GlassMotion.fast,
          curve: GlassMotion.standard,
          constraints: BoxConstraints(
            minHeight: minSide,
            minWidth: iconOnly ? minSide : 0,
          ),
          padding: EdgeInsets.symmetric(
            horizontal: iconOnly ? 0 : GlassSpace.smPlus,
            vertical: GlassSpace.xxs,
          ),
          decoration: ShapeDecoration(
            // Lit from above like the glass it sits on: a soft sheen at the
            // top edge, a touch of shade at the bottom.
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[
                _lit(fill, prominent ? 0.20 : 0.07),
                fill,
                _lit(fill, prominent ? -0.12 : -0.05),
              ],
              stops: const <double>[0.0, 0.5, 1.0],
            ),
            shape: shape,
            shadows: (prominent && hovered)
                ? GlassElevation.glow(fillColor)
                : null,
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: IconTheme.merge(
              data: IconThemeData(size: iconSize, color: iconColor),
              child: DefaultTextStyle.merge(
                style: DriveGlassTheme.tabularStyle.copyWith(
                  fontSize: chip ? GlassType.caption : GlassType.callout,
                  fontWeight: (active || prominent)
                      ? FontWeight.w600
                      : FontWeight.w500,
                  color: foreground,
                ),
                child: content,
              ),
            ),
          ),
        );
      },
    );
    return disabled ? Opacity(opacity: 0.45, child: pill) : pill;
  }
}
