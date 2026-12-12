import 'package:flutter/widgets.dart';

import 'glass_tokens.dart';

/// Motion durations resolved from the platform's Reduce Motion preference.
///
/// Widgets take them from the nearest [GlassEnvironment] instead of reading a
/// process-wide flag, so a preference change moves the whole tree at once.
@immutable
class GlassMotionData {
  const GlassMotionData({
    required this.reduced,
    required this.fast,
    required this.base,
    required this.slow,
    required this.surface,
  });

  /// Full motion: the token durations as written.
  static const GlassMotionData full = GlassMotionData(
    reduced: false,
    fast: GlassMotion.fastDuration,
    base: GlassMotion.baseDuration,
    slow: GlassMotion.slowDuration,
    surface: GlassMotion.surfaceDuration,
  );

  /// Reduce Motion: every interaction duration collapses to zero.
  static const GlassMotionData none = GlassMotionData(
    reduced: true,
    fast: Duration.zero,
    base: Duration.zero,
    slow: Duration.zero,
    surface: Duration.zero,
  );

  static GlassMotionData from({required bool reduced}) => reduced ? none : full;

  final bool reduced;
  final Duration fast;
  final Duration base;
  final Duration slow;
  final Duration surface;

  @override
  bool operator ==(Object other) =>
      other is GlassMotionData &&
      other.reduced == reduced &&
      other.fast == fast &&
      other.base == base &&
      other.slow == slow &&
      other.surface == surface;

  @override
  int get hashCode => Object.hash(reduced, fast, base, slow, surface);
}

/// The compact badge tint and rim for the current contrast setting.
@immutable
class GlassBadgeAlphas {
  const GlassBadgeAlphas({required this.fill, required this.rim});

  static const GlassBadgeAlphas standard = GlassBadgeAlphas(
    fill: GlassAlpha.badgeFill,
    rim: GlassAlpha.badgeRim,
  );

  static const GlassBadgeAlphas highContrast = GlassBadgeAlphas(
    fill: GlassAlpha.badgeFillHighContrast,
    rim: GlassAlpha.badgeRimHighContrast,
  );

  static GlassBadgeAlphas of({required bool highContrast}) =>
      highContrast ? GlassBadgeAlphas.highContrast : standard;

  final double fill;
  final double rim;

  @override
  bool operator ==(Object other) =>
      other is GlassBadgeAlphas && other.fill == fill && other.rim == rim;

  @override
  int get hashCode => Object.hash(fill, rim);
}

/// Environment-dependent values, resolved once above `MaterialApp`.
///
/// Everything that depends on the device pixel ratio or on a system
/// accessibility preference reads it here, so tokens stay constant and the
/// resolved values have exactly one source.
class GlassEnvironment extends InheritedWidget {
  const GlassEnvironment({
    required super.child,
    this.hairline = 1.0,
    this.motion = GlassMotionData.full,
    this.reduceTransparency = false,
    this.increaseContrast = false,
    this.differentiateWithoutColor = false,
    this.badge = GlassBadgeAlphas.standard,
    super.key,
  });

  /// One physical pixel, in logical points, for the current display.
  final double hairline;

  /// Interaction durations after Reduce Motion.
  final GlassMotionData motion;

  /// Paint glass as an opaque surface: no backdrop blur or refraction.
  final bool reduceTransparency;

  /// macOS Increase Contrast, as delivered by the host bridge.
  final bool increaseContrast;

  /// macOS Differentiate Without Colour, as delivered by the host bridge.
  ///
  /// `MediaQuery` has no field for it, so this is its only route into the tree.
  final bool differentiateWithoutColor;

  /// Badge tint and rim for the current contrast setting.
  final GlassBadgeAlphas badge;

  static GlassEnvironment? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassEnvironment>();

  /// Whether glass under [context] must be opaque; false with no ancestor.
  static bool reduceTransparencyOf(BuildContext context) =>
      maybeOf(context)?.reduceTransparency ?? false;

  /// Whether Increase Contrast is on, falling back to `MediaQuery`.
  static bool increaseContrastOf(BuildContext context) =>
      maybeOf(context)?.increaseContrast ??
      (MediaQuery.maybeHighContrastOf(context) ?? false);

  /// Whether colour must not be the only cue under [context].
  static bool differentiateWithoutColorOf(BuildContext context) =>
      maybeOf(context)?.differentiateWithoutColor ?? false;

  /// One physical pixel for [context], falling back to the device ratio.
  static double hairlineOf(BuildContext context) =>
      maybeOf(context)?.hairline ?? GlassControl.hairlineOf(context);

  /// Interaction durations for [context], falling back to `MediaQuery`.
  static GlassMotionData motionOf(BuildContext context) =>
      maybeOf(context)?.motion ??
      GlassMotionData.from(
        reduced:
            MediaQuery.maybeDisableAnimationsOf(context) == true ||
            MediaQuery.maybeAccessibleNavigationOf(context) == true,
      );

  /// Badge alphas for [context], falling back to `MediaQuery`.
  static GlassBadgeAlphas badgeOf(BuildContext context) =>
      maybeOf(context)?.badge ??
      GlassBadgeAlphas.of(highContrast: increaseContrastOf(context));

  @override
  bool updateShouldNotify(GlassEnvironment oldWidget) =>
      oldWidget.hairline != hairline ||
      oldWidget.motion != motion ||
      oldWidget.reduceTransparency != reduceTransparency ||
      oldWidget.increaseContrast != increaseContrast ||
      oldWidget.differentiateWithoutColor != differentiateWithoutColor ||
      oldWidget.badge != badge;
}
