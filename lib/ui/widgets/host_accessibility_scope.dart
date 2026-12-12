import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../core/platform/glass_environment.dart';
import '../../core/platform/glass_tokens.dart';
import '../../core/platform/host_accessibility.dart';

/// Feeds the host's accessibility preferences to everything below it.
///
/// Sits above `MaterialApp`, so the app picks its high-contrast themes from
/// the injected `MediaQuery`, and rebuilds only the widgets that read the
/// flags, never [child] itself. It also resolves the environment-dependent
/// values — the physical hairline, the motion durations, the badge alphas —
/// once, so no widget has to derive them again.
class HostAccessibilityScope extends StatelessWidget {
  const HostAccessibilityScope({
    required this.accessibility,
    required this.child,
    super.key,
  });

  final ValueListenable<HostAccessibility> accessibility;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<HostAccessibility>(
        valueListenable: accessibility,
        child: child,
        builder: (context, a11y, child) => MediaQuery(
          data: a11y.applyTo(MediaQuery.of(context)),
          child: GlassEnvironment(
            hairline: GlassControl.hairlineForDpr(
              MediaQuery.devicePixelRatioOf(context),
            ),
            motion: GlassMotionData.from(reduced: a11y.reduceMotion),
            reduceTransparency: a11y.reduceTransparency,
            increaseContrast: a11y.increaseContrast,
            differentiateWithoutColor: a11y.differentiateWithoutColor,
            badge: GlassBadgeAlphas.of(highContrast: a11y.increaseContrast),
            child: child!,
          ),
        ),
      );
}
