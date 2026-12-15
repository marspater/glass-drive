import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/glass_environment.dart';
import '../theme/drive_glass_theme.dart';

/// Immutable motion preferences resolved from the nearest [MotionScope].
@immutable
class MotionData {
  const MotionData({required this.reduced, required this.ambientEnabled});

  final bool reduced;
  final bool ambientEnabled;

  @override
  bool operator ==(Object other) =>
      other is MotionData &&
      other.reduced == reduced &&
      other.ambientEnabled == ambientEnabled;

  @override
  int get hashCode => Object.hash(reduced, ambientEnabled);
}

/// Reactive scope that subscribes to system Reduce Motion
/// (`disableAnimations`) and `accessibleNavigation`, exposing [MotionData]
/// through an [InheritedWidget]. Durations come from
/// `GlassEnvironment.motionOf(context)`.
///
/// Also hosts a single shared [GlassShimmerScope] ticker for all loading
/// skeletons and thumbnail placeholders underneath it.
class MotionScope extends StatelessWidget {
  const MotionScope({
    required this.child,
    this.allowAmbientInTests = false,
    this.isWindowActive = true,
    super.key,
  });

  final Widget child;

  /// Test-only escape hatch so widget tests can exercise live ambient
  /// animations and verify they stop immediately when Reduce Motion toggles.
  final bool allowAmbientInTests;

  /// Whether the host window is currently active/focused. When `false`, only
  /// ambient animations pause: a dialog or toast opened by a Finder drop must
  /// still fade in, so tickers keep running.
  final bool isWindowActive;

  /// Subscribes [context] to the nearest [MotionScope] (or falls back to
  /// `MediaQuery` if no [MotionScope] ancestor is mounted).
  static MotionData of(BuildContext context) {
    final inherited = context
        .dependOnInheritedWidgetOfExactType<_InheritedMotionScope>();
    if (inherited != null) return inherited.data;
    final disableAnim = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final accessNav = MediaQuery.maybeAccessibleNavigationOf(context) ?? false;
    final reduced =
        disableAnim || accessNav || GlassEnvironment.motionOf(context).reduced;
    final ambient =
        !reduced && !Platform.environment.containsKey('FLUTTER_TEST');
    return MotionData(reduced: reduced, ambientEnabled: ambient);
  }

  /// Whether animations should be reduced for [context].
  static bool isReduced(BuildContext context) => of(context).reduced;

  /// Whether continuous ambient animations (shimmer, pulse, sheen, spin)
  /// should run for [context].
  static bool isAmbientEnabled(BuildContext context) =>
      of(context).ambientEnabled;

  @override
  Widget build(BuildContext context) {
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final inTest = Platform.environment.containsKey('FLUTTER_TEST');
    final ambientEnabled =
        !reduced && isWindowActive && (!inTest || allowAmbientInTests);
    return _InheritedMotionScope(
      data: MotionData(reduced: reduced, ambientEnabled: ambientEnabled),
      child: GlassShimmerScope(child: child),
    );
  }
}

class _InheritedMotionScope extends InheritedWidget {
  const _InheritedMotionScope({required this.data, required super.child});

  final MotionData data;

  @override
  bool updateShouldNotify(_InheritedMotionScope oldWidget) =>
      oldWidget.data != data;
}

/// Perf-session flag (`--dart-define=GD_PERF_NO_SHIMMER=true`): disables shared
/// shimmer ticks during profiling runs.
const bool _perfNoShimmer = bool.fromEnvironment('GD_PERF_NO_SHIMMER');

/// Shared, reference-counted shimmer clock managed by [GlassShimmerScope].
///
/// The underlying ticker only runs while at least one shimmer consumer is
/// mounted AND ambient motion is enabled, so idle CPU/GPU cost is zero and
/// every visible skeleton sweeps in synchronized phase.
abstract class GlassShimmerClock {
  Listenable get listenable;
  double get value;
  bool get isAnimating;

  /// Registers an active shimmer consumer; returns a disposer to release it.
  VoidCallback acquire();
}

/// Provides a single shared [GlassShimmerClock] to all descendants.
class GlassShimmerScope extends StatefulWidget {
  const GlassShimmerScope({required this.child, super.key});

  final Widget child;

  static GlassShimmerClock? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_InheritedShimmerScope>()
      ?.clock;

  @override
  State<GlassShimmerScope> createState() => _GlassShimmerScopeState();
}

class _GlassShimmerScopeState extends State<GlassShimmerScope>
    with SingleTickerProviderStateMixin
    implements GlassShimmerClock {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: GlassAmbientMotion.shimmer,
  );

  int _consumers = 0;
  bool _ambientEnabled = false;

  @override
  Listenable get listenable => _controller;

  @override
  double get value => _controller.value;

  @override
  bool get isAnimating => _controller.isAnimating;

  void _syncTicker() {
    final shouldRun = _consumers > 0 && _ambientEnabled && !_perfNoShimmer;
    if (shouldRun && !_controller.isAnimating) {
      unawaited(_controller.repeat());
    } else if (!shouldRun && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  VoidCallback acquire() {
    _consumers++;
    _syncTicker();
    var released = false;
    return () {
      if (released) return;
      released = true;
      _consumers = (_consumers - 1).clamp(0, 1 << 30);
      _syncTicker();
    };
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = MotionScope.isAmbientEnabled(context);
    if (next != _ambientEnabled) {
      _ambientEnabled = next;
      _syncTicker();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _InheritedShimmerScope(
      clock: this,
      ambientEnabled: _ambientEnabled,
      child: widget.child,
    );
  }
}

class _InheritedShimmerScope extends InheritedWidget {
  const _InheritedShimmerScope({
    required this.clock,
    required this.ambientEnabled,
    required super.child,
  });

  final GlassShimmerClock clock;
  final bool ambientEnabled;

  @override
  bool updateShouldNotify(_InheritedShimmerScope oldWidget) =>
      oldWidget.clock != clock || oldWidget.ambientEnabled != ambientEnabled;
}

/// Synchronized shimmer surface backed by the nearest [GlassShimmerScope].
/// Falls back to a static surface when Reduce Motion is enabled or in tests.
class GlassShimmerBox extends StatefulWidget {
  const GlassShimmerBox({
    super.key,
    this.width,
    this.height,
    this.borderRadius,
    this.baseColor,
    this.highlightColor,
  });

  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final Color? baseColor;
  final Color? highlightColor;

  @override
  State<GlassShimmerBox> createState() => _GlassShimmerBoxState();
}

class _GlassShimmerBoxState extends State<GlassShimmerBox> {
  GlassShimmerClock? _clock;
  VoidCallback? _release;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextClock = GlassShimmerScope.of(context);
    if (nextClock != _clock) {
      _release?.call();
      _clock = nextClock;
      _release = _clock?.acquire();
    }
  }

  @override
  void dispose() {
    _release?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final baseA = widget.baseColor ?? palette.cardInsetSurface;
    final baseB = widget.highlightColor ?? palette.cardHoverSurface;
    final radius = widget.borderRadius;
    final ambient = MotionScope.isAmbientEnabled(context) && !_perfNoShimmer;
    final clock = _clock;

    Widget paintBox(double? phase) {
      final decoration = phase == null
          ? BoxDecoration(color: baseA, borderRadius: radius)
          : BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment((-1.2 + phase * 2.4) - 0.6, -0.35),
                end: Alignment((-1.2 + phase * 2.4) + 0.6, 0.35),
                colors: <Color>[baseA, baseB, baseA],
                stops: const <double>[0.1, 0.5, 0.9],
              ),
            );
      if (widget.width != null || widget.height != null) {
        return Container(
          width: widget.width,
          height: widget.height,
          decoration: decoration,
        );
      }
      return DecoratedBox(decoration: decoration);
    }

    if (!ambient || clock == null) {
      return paintBox(null);
    }

    return AnimatedBuilder(
      animation: clock.listenable,
      builder: (context, _) => paintBox(clock.value),
    );
  }
}

/// Tells the items of the scroll view below it when the content is moving, so
/// hover effects and fades can wait until it settles.
class ScrollMotionScope extends StatefulWidget {
  const ScrollMotionScope({super.key, required this.child});

  final Widget child;

  /// Outlasts the gap between wheel ticks, which each start and end a scroll.
  static const Duration settle = Duration(milliseconds: 100);

  static ValueNotifier<bool>? _moving(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_InheritedScrollMotion>()?.moving;

  static bool isMoving(BuildContext context) =>
      _moving(context)?.value ?? false;

  @override
  State<ScrollMotionScope> createState() => _ScrollMotionScopeState();
}

class _ScrollMotionScopeState extends State<ScrollMotionScope> {
  final ValueNotifier<bool> _moving = ValueNotifier<bool>(false);
  Timer? _settle;

  bool _onScroll(ScrollUpdateNotification _) {
    _moving.value = true;
    _settle?.cancel();
    _settle = Timer(ScrollMotionScope.settle, () => _moving.value = false);
    return false;
  }

  @override
  void dispose() {
    _settle?.cancel();
    _moving.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _InheritedScrollMotion(
    moving: _moving,
    child: NotificationListener<ScrollUpdateNotification>(
      onNotification: _onScroll,
      child: widget.child,
    ),
  );
}

class _InheritedScrollMotion extends InheritedWidget {
  const _InheritedScrollMotion({required this.moving, required super.child});

  final ValueNotifier<bool> moving;

  @override
  bool updateShouldNotify(_InheritedScrollMotion oldWidget) => false;
}

/// A [MouseRegion] for scrolling items: content sliding under a still pointer
/// hovers nothing until the [ScrollMotionScope] settles. Clicks still land.
class ScrollHoverRegion extends StatefulWidget {
  const ScrollHoverRegion({
    super.key,
    required this.onHoverChanged,
    required this.child,
    this.cursor = MouseCursor.defer,
  });

  final ValueChanged<bool> onHoverChanged;
  final MouseCursor cursor;
  final Widget child;

  @override
  State<ScrollHoverRegion> createState() => _ScrollHoverRegionState();
}

class _ScrollHoverRegionState extends State<ScrollHoverRegion> {
  /// Non-null while the pointer is inside but the hover is held back.
  ValueNotifier<bool>? _waitingOn;
  bool _hovered = false;

  void _enter(PointerEnterEvent _) {
    final moving = ScrollMotionScope._moving(context);
    if (moving == null || !moving.value) {
      _hover();
    } else {
      _waitingOn = moving..addListener(_settled);
    }
  }

  void _settled() {
    if (_waitingOn?.value ?? true) return;
    _stopWaiting();
    _hover();
  }

  void _hover() {
    _hovered = true;
    widget.onHoverChanged(true);
  }

  void _exit(PointerExitEvent _) {
    _stopWaiting();
    if (!_hovered) return;
    _hovered = false;
    widget.onHoverChanged(false);
  }

  void _stopWaiting() {
    _waitingOn?.removeListener(_settled);
    _waitingOn = null;
  }

  @override
  void dispose() {
    _stopWaiting();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.cursor,
    onEnter: _enter,
    onExit: _exit,
    child: widget.child,
  );
}

/// Builds hover-only content the first time it is [shown], so items that just
/// scroll past never pay for it. The first build gets `false` for one frame,
/// which gives implicit animations a start to animate from.
class RevealOnDemand extends StatefulWidget {
  const RevealOnDemand({super.key, required this.shown, required this.builder});

  final bool shown;
  final Widget Function(BuildContext context, bool shown) builder;

  @override
  State<RevealOnDemand> createState() => _RevealOnDemandState();
}

class _RevealOnDemandState extends State<RevealOnDemand> {
  late bool _built = widget.shown;
  bool _firstFrame = false;

  @override
  void didUpdateWidget(RevealOnDemand oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_built || !widget.shown) return;
    _built = true;
    _firstFrame = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _firstFrame = false);
    });
  }

  @override
  Widget build(BuildContext context) => _built
      ? widget.builder(context, widget.shown && !_firstFrame)
      : const SizedBox.shrink();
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

  /// Triggers a celebratory spring pop whenever [trigger] changes (and
  /// optionally only when [active] is true, e.g. toggling a favorite on).
  static Widget pop({
    Key? key,
    required Object? trigger,
    required Widget child,
    bool active = true,
    double peakScale = 1.24,
    SpringDescription? spring,
    Alignment alignment = Alignment.center,
  }) => _SpringPop(
    key: key,
    trigger: trigger,
    active: active,
    peakScale: peakScale,
    spring: spring,
    alignment: alignment,
    child: child,
  );

  @override
  State<SpringScale> createState() => _SpringScaleState();
}

class _SpringScaleState extends State<SpringScale>
    with TickerProviderStateMixin {
  AnimationController? _controller;
  bool _reduced = false;

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        _controller != null &&
        !_controller!.isAnimating) {
      setState(_disposeController);
    }
  }

  void _disposeController() {
    _controller?.dispose();
    _controller = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MotionScope.isReduced(context);
    if (reduced != _reduced) {
      _reduced = reduced;
      if (_reduced) {
        _disposeController();
      }
    }
  }

  @override
  void didUpdateWidget(SpringScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scale != widget.scale) {
      if (_reduced) {
        _disposeController();
      } else {
        final controller = _controller ??= AnimationController.unbounded(
          value: oldWidget.scale,
          vsync: this,
        )..addStatusListener(_handleStatus);
        springTo(
          controller,
          widget.scale,
          widget.spring ?? GlassSprings.hover,
          reduced: _reduced,
        );
      }
    }
  }

  @override
  void dispose() {
    _disposeController();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Animation<double> scale =
        _controller ?? AlwaysStoppedAnimation<double>(widget.scale);
    return ScaleTransition(
      scale: scale,
      alignment: widget.alignment,
      child: widget.child,
    );
  }
}

class _SpringPop extends StatefulWidget {
  const _SpringPop({
    super.key,
    required this.trigger,
    required this.active,
    required this.peakScale,
    required this.child,
    this.spring,
    this.alignment = Alignment.center,
  });

  final Object? trigger;
  final bool active;
  final double peakScale;
  final SpringDescription? spring;
  final Alignment alignment;
  final Widget child;

  @override
  State<_SpringPop> createState() => _SpringPopState();
}

class _SpringPopState extends State<_SpringPop> with TickerProviderStateMixin {
  AnimationController? _controller;
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MotionScope.isReduced(context);
    if (_reduced) _disposeController();
  }

  @override
  void didUpdateWidget(_SpringPop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      _disposeController();
    } else if (oldWidget.trigger != widget.trigger && !_reduced) {
      final controller = _controller ??= AnimationController.unbounded(
        vsync: this,
      )..addStatusListener(_handleStatus);
      controller.value = widget.peakScale;
      springTo(
        controller,
        1.0,
        widget.spring ?? GlassSprings.snappy,
        kick: 2.0,
        reduced: _reduced,
      );
    }
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      setState(_disposeController);
    }
  }

  void _disposeController() {
    _controller?.dispose();
    _controller = null;
  }

  @override
  void dispose() {
    _disposeController();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (controller == null) return widget.child;
    return ScaleTransition(
      scale: controller,
      alignment: widget.alignment,
      child: widget.child,
    );
  }
}

/// Drives [controller] to [target] on [spring], keeping its current velocity
/// plus [kick]. Jumps when reduced motion is on.
void springTo(
  AnimationController controller,
  double target,
  SpringDescription spring, {
  double kick = 0,
  bool reduced = false,
}) {
  if (reduced) {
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

/// How much of itself a glass surface shows while it enters or leaves.
///
/// The surface and its content move on different curves. A fade drops the
/// Liquid Glass shader to its flat tint ([_RenderLiquidGlass] treats any
/// opacity below 255 as faded), which reads as a tint-only panel that pops
/// into refraction on the last frame, and the HUD used to ride an overshooting
/// spring that crossed 1.0 and flickered. So: [surface] stays at 1 while the
/// surface arrives, and only [content] fades.
@immutable
class GlassFadeData {
  const GlassFadeData({required this.content, required this.surface});

  /// Fully shown, outside any transition.
  static const GlassFadeData none = GlassFadeData(content: 1.0, surface: 1.0);

  /// Opacity of what sits inside the surface.
  final double content;

  /// Opacity of the surface itself.
  final double surface;

  /// The opacities for a surface at [t] of its enter (or leave, when
  /// [exiting]) choreography.
  static GlassFadeData resolve(double t, {required bool exiting}) {
    final content = GlassMotion.contentOpacity(t, exiting: exiting);
    return GlassFadeData(
      content: content,
      surface: GlassMotion.glassOpacity(content, exiting: exiting),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GlassFadeData &&
      other.content == content &&
      other.surface == surface;

  @override
  int get hashCode => Object.hash(content, surface);
}

/// Publishes a [GlassFadeData] to the glass surfaces below it, which fade
/// their content and hold their own material opaque.
class GlassFadeScope extends InheritedWidget {
  const GlassFadeScope({
    required this.content,
    required this.surface,
    required super.child,
    super.key,
  });

  final double content;
  final double surface;

  /// The nearest scope's opacities, or [GlassFadeData.none] at rest.
  static GlassFadeData of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassFadeScope>()?.data ??
      GlassFadeData.none;

  GlassFadeData get data => GlassFadeData(content: content, surface: surface);

  @override
  bool updateShouldNotify(GlassFadeScope oldWidget) =>
      oldWidget.content != content || oldWidget.surface != surface;
}

/// Enter/exit choreography for one glass surface: slides and scales it on the
/// spring, fades only its content, and holds the material opaque throughout.
///
/// Feed it an [AnimatedSwitcher] transition, or any 1 -> 0 / 0 -> 1
/// animation that reports [AnimationStatus.reverse] on the way out.
class GlassSurfaceTransition extends StatelessWidget {
  const GlassSurfaceTransition({
    super.key,
    required this.animation,
    required this.child,
    this.slideFrom = Offset.zero,
    this.alignment = Alignment.center,
    this.enterScale = GlassMotion.enterScale,
    this.exitScale = GlassMotion.exitScale,
  });

  final Animation<double> animation;
  final Widget child;

  /// Where the surface slides in from, as a share of its size.
  final Offset slideFrom;
  final Alignment alignment;
  final double enterScale;
  final double exitScale;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final t = animation.value.clamp(0.0, 1.0);
        final exiting = animation.status == AnimationStatus.reverse;
        // Read every frame: Reduce Motion turning on mid-run settles it now,
        // and an exiting surface is gone rather than frozen.
        if (MotionScope.isReduced(context)) {
          return exiting ? const SizedBox.shrink() : child!;
        }
        final fade = GlassFadeData.resolve(t, exiting: exiting);
        final scale = exiting
            ? ui.lerpDouble(exitScale, 1.0, fade.content)!
            : ui.lerpDouble(
                enterScale,
                1.0,
                GlassMotion.springSoft.transform(t),
              )!;
        return GlassFadeScope(
          content: fade.content,
          surface: fade.surface,
          child: SlideTransition(
            position: Tween<Offset>(begin: slideFrom, end: Offset.zero).animate(
              animation.drive(CurveTween(curve: GlassMotion.springSoft)),
            ),
            child: ScaleTransition(
              scale: AlwaysStoppedAnimation<double>(scale),
              alignment: alignment,
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// Runs a repeating spin to the end of the turn it is in, at the spin's own
/// pace, instead of snapping back to upright mid-revolution. Completes at once
/// when it is already past the last sliver of the turn.
Future<void> finishSpin(AnimationController controller, Duration period) {
  final remaining = (1.0 - controller.value).clamp(0.0, 1.0);
  if (remaining <= 0.02) {
    controller
      ..stop()
      ..value = 0.0;
    return Future<void>.value();
  }
  final ms = (remaining * period.inMilliseconds).round().clamp(
    90,
    period.inMilliseconds,
  );
  return controller.animateTo(
    1.0,
    duration: Duration(milliseconds: ms),
    curve: GlassMotion.standard,
  );
}
