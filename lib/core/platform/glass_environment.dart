import 'package:flutter/widgets.dart';

/// Rendering preferences for glass surfaces that `MediaQuery` has no field
/// for.
class GlassEnvironment extends InheritedWidget {
  const GlassEnvironment({
    required this.reduceTransparency,
    required super.child,
    super.key,
  });

  /// Paint glass as an opaque surface: no backdrop blur or refraction.
  final bool reduceTransparency;

  /// Whether glass under [context] must be opaque; false with no ancestor.
  static bool reduceTransparencyOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<GlassEnvironment>()
          ?.reduceTransparency ??
      false;

  @override
  bool updateShouldNotify(GlassEnvironment oldWidget) =>
      oldWidget.reduceTransparency != reduceTransparency;
}
