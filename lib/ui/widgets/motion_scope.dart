import 'package:flutter/physics.dart';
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

/// Scales [child] to [scale] on a physical spring. Changing [scale] mid-flight
/// retargets the spring and keeps its velocity, so the motion never restarts.
class SpringScale extends StatefulWidget {
  const SpringScale({
    super.key,
    required this.scale,
    required this.child,
    this.spring,
    this.alignment = Alignment.center,
  });

  final double scale;
  final Widget child;

  /// Defaults to [GlassSprings.hover].
  final SpringDescription? spring;
  final Alignment alignment;

  @override
  State<SpringScale> createState() => _SpringScaleState();
}

class _SpringScaleState extends State<SpringScale>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    value: widget.scale,
    vsync: this,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final media = MediaQuery.maybeOf(context);
    if ((media?.disableAnimations == true ||
            media?.accessibleNavigation == true ||
            GlassMotion.reduced) &&
        _controller.isAnimating) {
      _controller.value = widget.scale;
    }
  }

  @override
  void didUpdateWidget(SpringScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scale != widget.scale) {
      springTo(_controller, widget.scale, widget.spring ?? GlassSprings.hover);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScaleTransition(
    scale: _controller,
    alignment: widget.alignment,
    child: widget.child,
  );
}

/// Drives [controller] to [target] on [spring], keeping its current velocity
/// plus [kick]. Jumps when reduced motion is on.
void springTo(
  AnimationController controller,
  double target,
  SpringDescription spring, {
  double kick = 0,
}) {
  if (GlassMotion.reduced) {
    controller.value = target;
    return;
  }
  controller.animateWith(
    SpringSimulation(
      spring,
      controller.value,
      target,
      controller.velocity + kick,
    ),
  );
}
