import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/drive_glass_theme.dart';
import '../../core/platform/glass_environment.dart';

/// Single sleek macOS-style overlay scrollbar with zero `Scrollbar`/`RawScrollbar`
/// duplication.
///
/// Renders a slim translucent rounded pill that widens smoothly on hover/drag,
/// auto-fades when idle, supports thumb drag scrubbing, and respects top/bottom
/// margins so it avoids floating chrome and rounded window corners.
class GlassOverlayScrollbar extends StatefulWidget {
  const GlassOverlayScrollbar({
    super.key,
    required this.controller,
    required this.child,
    this.padding = const EdgeInsets.only(
      top: GlassSpace.md,
      bottom: GlassSpace.md,
      right: GlassSpace.xs,
    ),
    this.minThumbLength = GlassScrollbar.minThumbLength,
  });

  final ScrollController controller;
  final Widget child;
  final EdgeInsets padding;
  final double minThumbLength;

  @override
  State<GlassOverlayScrollbar> createState() => _GlassOverlayScrollbarState();
}

class _GlassOverlayScrollbarState extends State<GlassOverlayScrollbar> {
  bool _visible = false;
  bool _hovered = false;
  bool _dragging = false;
  double _scrollPixels = 0.0;
  double _maxScrollExtent = 0.0;
  double _viewportDimension = 0.0;
  double _dragStartLocalY = 0.0;
  double _dragStartPixels = 0.0;
  Timer? _fadeTimer;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncFromController);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncFromController(showThumb: false);
    });
  }

  @override
  void didUpdateWidget(covariant GlassOverlayScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controllerChanged = oldWidget.controller != widget.controller;
    if (controllerChanged) {
      oldWidget.controller.removeListener(_syncFromController);
      widget.controller.addListener(_syncFromController);
    }
    if (controllerChanged ||
        oldWidget.padding.vertical != widget.padding.vertical ||
        oldWidget.minThumbLength != widget.minThumbLength) {
      _syncFromController(showThumb: false);
    }
  }

  @override
  void dispose() {
    _fadeTimer?.cancel();
    widget.controller.removeListener(_syncFromController);
    super.dispose();
  }

  void _syncFromController({bool showThumb = true}) {
    if (!mounted || !widget.controller.hasClients) return;
    final pos = widget.controller.position;
    if (!pos.hasPixels || !pos.hasContentDimensions) return;
    _updateMetrics(pos, showThumb: showThumb);
  }

  bool _hasTrack(double extent, double viewport) =>
      extent > 0.5 &&
      viewport - widget.padding.vertical > widget.minThumbLength;

  void _updateMetrics(ScrollMetrics metrics, {required bool showThumb}) {
    final hasTrack = _hasTrack(
      metrics.maxScrollExtent,
      metrics.viewportDimension,
    );
    final shouldShow = hasTrack && showThumb;
    final nextVisible = hasTrack && (shouldShow || _visible);
    if ((metrics.pixels - _scrollPixels).abs() > 0.25 ||
        (metrics.maxScrollExtent - _maxScrollExtent).abs() > 0.25 ||
        (metrics.viewportDimension - _viewportDimension).abs() > 0.25 ||
        nextVisible != _visible ||
        (!hasTrack && (_hovered || _dragging))) {
      setState(() {
        _scrollPixels = metrics.pixels;
        _maxScrollExtent = metrics.maxScrollExtent;
        _viewportDimension = metrics.viewportDimension;
        _visible = nextVisible;
        // Removing the MouseRegion does not emit onExit.
        if (!hasTrack) {
          _hovered = false;
          _dragging = false;
        }
      });
    }
    if (!hasTrack) _fadeTimer?.cancel();
    if (shouldShow) _scheduleAutoFade();
  }

  void _scheduleAutoFade() {
    _fadeTimer?.cancel();
    if (_hovered || _dragging) return;
    _fadeTimer = Timer(GlassAmbientMotion.scrollbarFade, () {
      if (!mounted || _hovered || _dragging) return;
      setState(() => _visible = false);
    });
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    _updateMetrics(
      notification.metrics,
      showThumb:
          notification is ScrollUpdateNotification ||
          notification is ScrollStartNotification ||
          notification is OverscrollNotification,
    );
    return false;
  }

  bool _handleMetricsNotification(ScrollMetricsNotification notification) {
    if (notification.depth == 0) {
      _updateMetrics(notification.metrics, showThumb: false);
    }
    return false;
  }

  void _handleDragStart(DragStartDetails details) {
    if (!widget.controller.hasClients || _maxScrollExtent <= 0.5) return;
    _fadeTimer?.cancel();
    setState(() {
      _dragging = true;
      _visible = true;
    });
    _dragStartLocalY = details.localPosition.dy;
    _dragStartPixels = widget.controller.offset;
  }

  void _handleDragUpdate(DragUpdateDetails details, double trackScrollable) {
    if (!widget.controller.hasClients ||
        _maxScrollExtent <= 0.5 ||
        trackScrollable <= 0.5) {
      return;
    }
    final deltaY = details.localPosition.dy - _dragStartLocalY;
    final deltaPixels = (deltaY / trackScrollable) * _maxScrollExtent;
    final target = (_dragStartPixels + deltaPixels).clamp(
      0.0,
      _maxScrollExtent,
    );
    widget.controller.jumpTo(target);
  }

  /// Moves one viewport toward a track click, never past the ends.
  void _pageToward(double tapY, double thumbTop, double thumbHeight) {
    if (!widget.controller.hasClients || _maxScrollExtent <= 0.5) return;
    final page = math.max(_viewportDimension * 0.9, 1.0);
    final down = tapY > thumbTop + thumbHeight / 2;
    final target = (widget.controller.offset + (down ? page : -page)).clamp(
      0.0,
      _maxScrollExtent,
    );
    if (GlassEnvironment.motionOf(context).reduced) {
      widget.controller.jumpTo(target);
    } else {
      unawaited(
        widget.controller.animateTo(
          target,
          duration: GlassEnvironment.motionOf(context).base,
          curve: GlassMotion.standard,
        ),
      );
    }
  }

  void _handleDragEnd(DragEndDetails details) {
    setState(() => _dragging = false);
    _scheduleAutoFade();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final hasTrack = _hasTrack(_maxScrollExtent, _viewportDimension);
    final expanded = _hovered || _dragging;

    return NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: Stack(
        children: <Widget>[
          NotificationListener<ScrollMetricsNotification>(
            onNotification: _handleMetricsNotification,
            child: widget.child,
          ),
          if (hasTrack)
            Positioned(
              top: widget.padding.top,
              bottom: widget.padding.bottom,
              right: widget.padding.right,
              width: GlassScrollbar.hitStrip,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final trackHeight = constraints.maxHeight;
                  if (trackHeight <= widget.minThumbLength) {
                    return const SizedBox.shrink();
                  }

                  final totalContent = _maxScrollExtent + _viewportDimension;
                  final rawThumb =
                      (_viewportDimension / totalContent) * trackHeight;
                  final thumbHeight = rawThumb.clamp(
                    widget.minThumbLength,
                    trackHeight,
                  );
                  final trackScrollable = math.max(
                    0.0,
                    trackHeight - thumbHeight,
                  );
                  final fraction = (_scrollPixels / _maxScrollExtent).clamp(
                    0.0,
                    1.0,
                  );
                  final thumbTop = trackScrollable * fraction;

                  final thumbColor = palette.textPrimary.withValues(
                    alpha: _dragging
                        ? GlassScrollbar.thumbAlphaDrag
                        : (_hovered
                              ? GlassScrollbar.thumbAlphaHover
                              : GlassScrollbar.thumbAlpha),
                  );

                  return MouseRegion(
                    onEnter: (_) {
                      _fadeTimer?.cancel();
                      setState(() {
                        _hovered = true;
                        _visible = true;
                      });
                    },
                    onExit: (_) {
                      setState(() => _hovered = false);
                      _scheduleAutoFade();
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      excludeFromSemantics: true,
                      // A click on the track pages toward the pointer; a press
                      // on the thumb becomes its drag and never reaches here.
                      onTapUp: (details) => _pageToward(
                        details.localPosition.dy,
                        thumbTop,
                        thumbHeight,
                      ),
                      child: AnimatedOpacity(
                        opacity: (_visible || expanded) ? 1.0 : 0.0,
                        duration: GlassEnvironment.motionOf(context).base,
                        curve: GlassMotion.standard,
                        child: Stack(
                          children: <Widget>[
                            Positioned(
                              top: thumbTop,
                              right: GlassSpace.xxs,
                              height: thumbHeight,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                excludeFromSemantics: true,
                                onVerticalDragStart: _handleDragStart,
                                onVerticalDragUpdate: (d) =>
                                    _handleDragUpdate(d, trackScrollable),
                                onVerticalDragEnd: _handleDragEnd,
                                child: Center(
                                  child: AnimatedContainer(
                                    duration: GlassEnvironment.motionOf(context)
                                        .fast,
                                    curve: GlassMotion.standard,
                                    width: expanded
                                        ? GlassScrollbar.thumbWidthExpanded
                                        : GlassScrollbar.thumbWidth,
                                    height: thumbHeight,
                                    decoration: BoxDecoration(
                                      color: thumbColor,
                                      borderRadius: BorderRadius.circular(
                                        GlassRadii.pill,
                                      ),
                                      border: expanded
                                          ? Border.all(
                                              color: palette.textPrimary
                                                  .withValues(alpha: 0.2),
                                              width:
                                                  GlassEnvironment.hairlineOf(
                                                    context,
                                                  ),
                                            )
                                          : null,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
