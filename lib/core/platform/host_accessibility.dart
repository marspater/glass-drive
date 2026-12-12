import 'package:flutter/widgets.dart';

/// macOS display accessibility preferences, read from `NSWorkspace`.
///
/// Flutter's macOS embedder never forwards these to the framework, so
/// `MediaQuery` reports them as false unless [applyTo] injects them.
@immutable
final class HostAccessibility {
  const HostAccessibility({
    this.increaseContrast = false,
    this.reduceMotion = false,
    this.reduceTransparency = false,
    this.differentiateWithoutColor = false,
  });

  /// No preference set: the value before the host reports.
  static const HostAccessibility none = HostAccessibility();

  /// System Settings › Accessibility › Display › Increase contrast.
  final bool increaseContrast;

  /// System Settings › Accessibility › Motion › Reduce motion.
  final bool reduceMotion;

  /// System Settings › Accessibility › Display › Reduce transparency.
  final bool reduceTransparency;

  /// System Settings › Accessibility › Display › Differentiate without colour.
  /// `MediaQuery` has no field for it; read it from the host bridge.
  final bool differentiateWithoutColor;

  /// Parses the host's event payload; null when it is not the expected shape.
  static HostAccessibility? tryParse(Object? payload) => switch (payload) {
    {
      'increaseContrast': final bool increaseContrast,
      'reduceMotion': final bool reduceMotion,
      'reduceTransparency': final bool reduceTransparency,
      'differentiateWithoutColor': final bool differentiateWithoutColor,
    } =>
      HostAccessibility(
        increaseContrast: increaseContrast,
        reduceMotion: reduceMotion,
        reduceTransparency: reduceTransparency,
        differentiateWithoutColor: differentiateWithoutColor,
      ),
    _ => null,
  };

  /// [data] with these preferences added. A flag already set (by the engine
  /// on another platform, or by a test) stays set.
  MediaQueryData applyTo(MediaQueryData data) => data.copyWith(
    highContrast: data.highContrast || increaseContrast,
    disableAnimations: data.disableAnimations || reduceMotion,
    reduceMotion: data.reduceMotion || reduceMotion,
  );

  @override
  bool operator ==(Object other) =>
      other is HostAccessibility &&
      other.increaseContrast == increaseContrast &&
      other.reduceMotion == reduceMotion &&
      other.reduceTransparency == reduceTransparency &&
      other.differentiateWithoutColor == differentiateWithoutColor;

  @override
  int get hashCode => Object.hash(
    increaseContrast,
    reduceMotion,
    reduceTransparency,
    differentiateWithoutColor,
  );

  @override
  String toString() =>
      'HostAccessibility(increaseContrast: $increaseContrast, '
      'reduceMotion: $reduceMotion, reduceTransparency: $reduceTransparency, '
      'differentiateWithoutColor: $differentiateWithoutColor)';
}
