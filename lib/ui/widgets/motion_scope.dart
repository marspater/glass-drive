import 'package:material_ui/material_ui.dart';

import '../theme/glass_tokens.dart';

/// Mirrors the system Reduce Motion / accessible navigation settings into
/// [GlassMotion.reduced]. Place it below the app's `MediaQuery`.
class MotionScope extends StatelessWidget {
  const MotionScope({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    GlassMotion.reduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    return child;
  }
}
