import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';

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
      child: SpecularGlassFrame(
        palette: palette,
        borderRadius: borderRadius,
        elevated: elevated,
        child: child,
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
    this.focusable = true,
    this.borderRadius = GlassRadii.control,
  });

  final Widget Function(BuildContext context, bool hovered, bool pressed)
  builder;
  final VoidCallback? onTap;
  final String? tooltip;
  final MouseCursor? cursor;
  final double pressScale;

  /// False when an enclosing widget is already the keyboard stop for it.
  final bool focusable;

  /// Corner radius for the keyboard focus ring.
  final double borderRadius;

  @override
  State<GlassPressable> createState() => _GlassPressableState();
}

class _GlassPressableState extends State<GlassPressable> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focusHighlight = false;

  // Bound here so the shell's global Enter / Space shortcuts never see them.
  static const Map<ShortcutActivator, Intent> _activateKeys =
      <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      };

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    Widget child = AnimatedScale(
      scale: _pressed ? widget.pressScale : 1.0,
      duration: GlassMotion.fast,
      curve: _pressed ? GlassMotion.standard : GlassMotion.spring,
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
      button: enabled,
      child: MouseRegion(
        cursor:
            widget.cursor ??
            (enabled ? SystemMouseCursors.click : SystemMouseCursors.basic),
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: child,
      ),
    );
    final tooltip = widget.tooltip;
    return tooltip == null ? child : Tooltip(message: tooltip, child: child);
  }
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

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final fillColor = tint ?? palette.accent;
    final foreground = prominent
        ? palette.onAccent
        : (tint ?? (active ? palette.textPrimary : palette.textSecondary));
    final iconColor = prominent
        ? palette.onAccent
        : (tint ?? (active ? palette.accent : palette.textSecondary));
    final iconSize = chip ? 12.5 : 14.5;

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

    return GlassPressable(
      onTap: onTap,
      tooltip: tooltip,
      cursor: cursor,
      borderRadius: radius,
      builder: (context, hovered, _) {
        final Color fill;
        final Color border;
        if (prominent) {
          fill = hovered
              ? Color.lerp(fillColor, palette.onAccent, 0.08)!
              : fillColor;
          border = GlassMedia.hairline;
        } else if (active) {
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
            minHeight: chip ? GlassControl.chipHeight : GlassControl.height,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: GlassSpace.smPlus,
            vertical: GlassSpace.xxs,
          ),
          decoration: ShapeDecoration(
            color: fill,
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
  }
}
