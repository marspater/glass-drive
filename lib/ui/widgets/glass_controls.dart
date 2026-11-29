import 'dart:async';
import 'dart:ui' as ui;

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
      elevated: elevated,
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

  double get _restScale =>
      (!_reducedMotion && _hovered && widget.onTap != null)
      ? widget.hoverScale
      : 1.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextReduced = MotionScope.isReduced(context);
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

    Widget child = ScaleTransition(
      scale: _scale,
      child: widget.builder(context, _hovered, _pressed),
    );
    if (minTarget > 0) {
      child = ConstrainedBox(
        constraints: BoxConstraints(minWidth: minTarget, minHeight: minTarget),
        child: Center(widthFactor: 1.0, heightFactor: 1.0, child: child),
      );
    }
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
        focusNode: widget.focusNode,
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
          foregroundPainter: _focusHighlight
              ? _DualToneFocusRingPainter(
                  accent: palette.accent,
                  contrastHalo: widget.prominent
                      ? palette.onFill(palette.accent)
                      : (palette.isDark
                            ? const Color(0xD9000000)
                            : const Color(0xF2FFFFFF)),
                  borderRadius: widget.borderRadius,
                )
              : null,
          child: child,
        ),
      );
    }
    final isButton = widget.isButton ?? interactive;
    child = Semantics(
      button: isButton,
      enabled: widget.disabled ? false : (enabled ? true : null),
      label: widget.semanticLabel,
      hint: widget.semanticHint,
      selected: widget.selected,
      toggled: widget.toggled,
      checked: widget.checked,
      excludeSemantics: widget.excludeChildSemantics,
      onTap: enabled ? widget.onTap : null,
      child: MouseRegion(
        // macOS buttons keep the arrow; only links opt in to the hand.
        cursor: widget.cursor ?? SystemMouseCursors.basic,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: child,
      ),
    );
    final tooltip = widget.tooltip;
    return tooltip == null
        ? child
        : Tooltip(
            message: tooltip,
            excludeFromSemantics: widget.semanticLabel != null,
            child: child,
          );
  }
}

/// Dual-tone keyboard focus ring visible on both tonal surfaces and prominent
/// accent-filled controls (WCAG 1.4.11 non-text contrast ≥ 3:1).
class _DualToneFocusRingPainter extends CustomPainter {
  const _DualToneFocusRingPainter({
    required this.accent,
    required this.contrastHalo,
    required this.borderRadius,
  });

  final Color accent;
  final Color contrastHalo;
  final double borderRadius;

  Path _pathFor(Rect rect) {
    if (borderRadius >= GlassRadii.pill) {
      return const StadiumBorder().getOuterPath(rect);
    }
    if (borderRadius >= GlassRadii.menu) {
      return RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(borderRadius),
      ).getOuterPath(rect);
    }
    return Path()..addRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(borderRadius)),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    // Outer accent ring.
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = GlassControl.focusRing
      ..color = accent;
    canvas.drawPath(_pathFor(rect.deflate(1.0)), outerPaint);

    // Inner contrasting separator ring so focus remains crisp on prominent
    // accent fills as well as dark/light glass.
    final innerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..color = contrastHalo;
    canvas.drawPath(_pathFor(rect.deflate(2.5)), innerPaint);
  }

  @override
  bool shouldRepaint(covariant _DualToneFocusRingPainter oldDelegate) =>
      oldDelegate.accent != accent ||
      oldDelegate.contrastHalo != contrastHalo ||
      oldDelegate.borderRadius != borderRadius;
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
    final borderColor = _focused
        ? palette.accent
        : (_hovered ? palette.strongHairline : palette.strongHairline);
    final borderWidth = _focused
        ? GlassControl.focusedField
        : (_hovered ? GlassControl.borderHover : GlassControl.hairline);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (v) => setState(() => _focused = v),
        child: AnimatedContainer(
          duration: MotionScope.isReduced(context)
              ? Duration.zero
              : GlassMotion.fast,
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
    this.semanticLabel,
    this.semanticHint,
    this.selected,
    this.toggled,
    this.focusable = true,
    this.focusNode,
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

  final String? semanticLabel;
  final String? semanticHint;
  final bool? selected;
  final bool? toggled;
  final bool focusable;
  final FocusNode? focusNode;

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
        : (tint ?? (active ? palette.accentText : palette.textSecondary));
    final iconSize = chip ? 12.5 : 14.5;
    final iconOnly = child == null && label == null && icon != null;
    final minSide = chip ? GlassControl.chipHeight : GlassControl.height;
    final reduced = MotionScope.isReduced(context);

    final content =
        child ??
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null)
              AnimatedSwitcher(
                duration: reduced ? Duration.zero : GlassMotion.base,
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
    final effectiveLabel = semanticLabel ?? (iconOnly ? tooltip : null);
    final excludeChildren = semanticLabel != null || (iconOnly && tooltip != null);

    final pill = GlassPressable(
      onTap: onTap,
      disabled: disabled,
      prominent: prominent,
      tooltip: tooltip,
      cursor: cursor,
      borderRadius: radius,
      focusable: focusable,
      focusNode: focusNode,
      semanticLabel: effectiveLabel,
      semanticHint: semanticHint,
      selected: selected ?? (active && toggled == null ? true : null),
      toggled: toggled,
      excludeChildSemantics: excludeChildren,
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
          duration: reduced ? Duration.zero : GlassMotion.fast,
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
                style: chip
                    ? GlassText.caption(
                        color: foreground,
                        weight: (active || prominent)
                            ? FontWeight.w600
                            : FontWeight.w500,
                        tabular: true,
                      )
                    : GlassText.callout(
                        color: foreground,
                        weight: (active || prominent)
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
    return disabled ? Opacity(opacity: 0.45, child: pill) : pill;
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

/// Unified Liquid Glass segmented control with a sliding spring selection
/// indicator, concentric inner radius (`r = 8`), and Left/Right arrow-key
/// navigation.
class GlassSegmentedControl<T> extends StatelessWidget {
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

  void _step(int delta) {
    if (options.isEmpty) return;
    final current = options.indexWhere((o) => o.value == selected);
    final next = current < 0
        ? 0
        : (current + delta + options.length) % options.length;
    onChanged(options[next].value);
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    final outerRadius = GlassRadii.menu;
    const inset = GlassSpace.xs;
    final innerRadius = GlassRadii.inner(outerRadius, inset);
    final selectedIndex = options.indexWhere((o) => o.value == selected);
    final activeIdx = selectedIndex < 0 ? 0 : selectedIndex;
    final alignX = options.length <= 1
        ? 0.0
        : -1.0 + (2.0 * activeIdx / (options.length - 1));

    final Widget content = LayoutBuilder(
      builder: (context, constraints) {
        final hasWidth =
            expand && constraints.maxWidth.isFinite && options.isNotEmpty;
        final slotWidth = hasWidth ? constraints.maxWidth / options.length : 0.0;

        Widget buildButton(GlassSegmentOption<T> opt) {
          final isSelected = opt.value == selected;
          final pill = GlassPill(
            key: opt.key,
            icon: opt.icon,
            label: opt.label,
            tooltip: opt.tooltip,
            semanticLabel: opt.semanticLabel,
            active: isSelected,
            activeFill: !hasWidth,
            borderless: true,
            chip: compact,
            radius: innerRadius,
            selected: isSelected,
            onTap: () => onChanged(opt.value),
          );
          return hasWidth ? Expanded(child: pill) : pill;
        }

        final row = Row(
          mainAxisSize: hasWidth ? MainAxisSize.max : MainAxisSize.min,
          children: options.map(buildButton).toList(growable: false),
        );

        if (!hasWidth) return row;

        return Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Positioned.fill(
              child: AnimatedAlign(
                duration: reduced ? Duration.zero : GlassMotion.slow,
                curve: GlassMotion.springSoft,
                alignment: Alignment(alignX, 0),
                child: Container(
                  width: slotWidth,
                  decoration: ShapeDecoration(
                    color: palette.accentSoft,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(innerRadius),
                      side: BorderSide(
                        color: palette.accentBorder,
                        width: GlassControl.hairline,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            row,
          ],
        );
      },
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
        const SingleActivator(LogicalKeyboardKey.home): () {
          if (options.isNotEmpty) onChanged(options.first.value);
        },
        const SingleActivator(LogicalKeyboardKey.end): () {
          if (options.isNotEmpty) onChanged(options.last.value);
        },
      },
      child: Container(
        padding: const EdgeInsets.all(inset),
        decoration: ShapeDecoration(
          color: palette.controlSurface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(outerRadius),
            side: BorderSide(
              color: palette.hairlineBorder,
              width: GlassControl.hairline,
            ),
          ),
        ),
        child: content,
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
    final reduced = MotionScope.isReduced(context);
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
      builder: (context, hovered, _) {
        final bg = value
            ? palette.accent
            : (hovered ? palette.controlHoverSurface : palette.controlSurface);
        final border = value
            ? palette.accent
            : (hovered ? palette.strongHairline : palette.hairlineBorder);
        return SpringScale.pop(
          trigger: value,
          active: value,
          peakScale: 1.18,
          child: AnimatedContainer(
            duration: reduced ? Duration.zero : GlassMotion.fast,
            curve: GlassMotion.standard,
            width: 18,
            height: 18,
            decoration: ShapeDecoration(
              color: bg,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(GlassRadii.badge),
                side: BorderSide(
                  color: border,
                  width: hovered
                      ? GlassControl.borderHover
                      : GlassControl.hairline,
                ),
              ),
            ),
            child: value
                ? Icon(
                    Icons.check_rounded,
                    size: 13,
                    color: palette.onFill(palette.accent),
                  )
                : null,
          ),
        );
      },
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
    this.height = 4.5,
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
    final reduced = MotionScope.isReduced(context);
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
                    duration: reduced ? Duration.zero : GlassMotion.slow,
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

/// Unified animated progress banner backed by [SheenProgressBar] with
/// `Semantics(liveRegion: true)` for scan, refresh, trash, and upload states.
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
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    final tint = accentColor ?? palette.accent;
    final pct = progress != null
        ? '${(progress!.clamp(0.0, 1.0) * 100).round()}%'
        : null;

    return AnimatedSize(
      duration: reduced ? Duration.zero : GlassMotion.base,
      curve: GlassMotion.standard,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: reduced ? Duration.zero : GlassMotion.base,
        switchInCurve: GlassMotion.standard,
        switchOutCurve: GlassMotion.exit,
        child: !visible
            ? const SizedBox.shrink()
            : Semantics(
                liveRegion: true,
                label: detail != null ? '$label. $detail' : label,
                child: Container(
                  key: const ValueKey<String>('progress_strip_visible'),
                  padding: padding,
                  decoration: ShapeDecoration(
                    color: palette.cardSurface,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(GlassRadii.card),
                      side: BorderSide(
                        color: tint.withValues(alpha: 0.32),
                        width: GlassControl.hairline,
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          ExcludeSemantics(
                            child: Icon(icon, size: 15, color: tint),
                          ),
                          const SizedBox(width: GlassSpace.sm),
                          Expanded(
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
                          if (detail != null) ...<Widget>[
                            const SizedBox(width: GlassSpace.sm),
                            Text(
                              detail!,
                              style: GlassText.caption(
                                color: palette.textSecondary,
                                tabular: true,
                              ),
                            ),
                          ],
                          if (pct != null) ...<Widget>[
                            const SizedBox(width: GlassSpace.sm),
                            Text(
                              pct,
                              style: GlassText.captionStrong(
                                color: palette.accentText,
                                tabular: true,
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
                        height: 4.5,
                      ),
                    ],
                  ),
                ),
              ),
      ),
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
  const GlassModalHost({super.key, required this.modal});

  /// Active modal widget (wrapped in [GlassModalScrim]), or `null` when none.
  final Widget? modal;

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
          if (restore.canRequestFocus && restore.context != null) {
            restore.requestFocus();
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    return AnimatedSwitcher(
      duration: reduced ? Duration.zero : GlassMotion.surface,
      reverseDuration: reduced ? Duration.zero : GlassMotion.base,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: <Widget>[...previousChildren, ?currentChild],
      ),
      transitionBuilder: (child, animation) {
        if (reduced) return child;
        final isEntering = animation.status != AnimationStatus.reverse;
        final fade = CurvedAnimation(
          parent: animation,
          curve: isEntering ? GlassMotion.surfaceFade : GlassMotion.exit,
        );
        final scale = Tween<double>(
          begin: isEntering ? GlassMotion.enterScale : 0.94,
          end: 1.0,
        ).animate(
          CurvedAnimation(
            parent: animation,
            curve: isEntering ? GlassMotion.springSoft : GlassMotion.exit,
          ),
        );
        return FadeTransition(
          opacity: fade,
          child: ScaleTransition(scale: scale, child: child),
        );
      },
      child: widget.modal ?? const SizedBox.shrink(),
    );
  }
}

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
    debugLabel: 'GlassModalScrimFocusScope',
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );

  @override
  void dispose() {
    _scopeNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlockSemantics(
      blocking: true,
      child: FocusScope(
        node: _scopeNode,
        autofocus: true,
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): widget.onDismiss,
          },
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
                    onTap: widget.dismissOnBarrierTap ? widget.onDismiss : null,
                    child: ClipRect(
                      child: BackdropFilter(
                        filter: ui.ImageFilter.blur(
                          sigmaX: 8,
                          sigmaY: 8,
                          tileMode: ui.TileMode.clamp,
                        ),
                        child: const ColoredBox(color: GlassMedia.scrimSoft),
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(GlassSpace.xl),
                    child: widget.child,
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
