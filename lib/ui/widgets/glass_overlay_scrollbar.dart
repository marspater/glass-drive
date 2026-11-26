import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/drive_glass_theme.dart';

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
    this.padding = const EdgeInsets.only(top: 12, bottom: 12, right: 3),
    this.minThumbLength = 34.0,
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
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncFromController);
      widget.controller.addListener(_syncFromController);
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

    final nextPixels = pos.pixels;
    final nextMax = pos.maxScrollExtent;
    final nextViewport = pos.viewportDimension;
    final changed =
        (nextPixels - _scrollPixels).abs() > 0.25 ||
        (nextMax - _maxScrollExtent).abs() > 0.25 ||
        (nextViewport - _viewportDimension).abs() > 0.25;

    if (!changed && !showThumb) return;

    setState(() {
      _scrollPixels = nextPixels;
      _maxScrollExtent = nextMax;
      _viewportDimension = nextViewport;
      if (showThumb && nextMax > 0.5) {
        _visible = true;
      } else if (nextMax <= 0.5) {
        _visible = false;
      }
    });

    if (showThumb && nextMax > 0.5) {
      _scheduleAutoFade();
    }
  }

  void _scheduleAutoFade() {
    _fadeTimer?.cancel();
    if (_hovered || _dragging) return;
    _fadeTimer = Timer(const Duration(milliseconds: 1100), () {
      if (!mounted || _hovered || _dragging) return;
      setState(() => _visible = false);
    });
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    final canScroll = metrics.maxScrollExtent > 0.5;
    final shouldShow =
        canScroll &&
        (notification is ScrollUpdateNotification ||
            notification is ScrollStartNotification ||
            notification is OverscrollNotification);

    if ((metrics.pixels - _scrollPixels).abs() > 0.25 ||
        (metrics.maxScrollExtent - _maxScrollExtent).abs() > 0.25 ||
        (metrics.viewportDimension - _viewportDimension).abs() > 0.25 ||
        (shouldShow && !_visible)) {
      setState(() {
        _scrollPixels = metrics.pixels;
        _maxScrollExtent = metrics.maxScrollExtent;
        _viewportDimension = metrics.viewportDimension;
        if (shouldShow) {
          _visible = true;
        } else if (!canScroll) {
          _visible = false;
        }
      });
    }

    if (shouldShow) {
      _scheduleAutoFade();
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

  void _handleDragEnd(DragEndDetails details) {
    setState(() => _dragging = false);
    _scheduleAutoFade();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final canScroll = _maxScrollExtent > 0.5 && _viewportDimension > 0.5;
    final expanded = _hovered || _dragging;

    return NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: Stack(
        children: <Widget>[
          widget.child,
          if (canScroll)
            Positioned(
              top: widget.padding.top,
              bottom: widget.padding.bottom,
              right: widget.padding.right,
              width: 14,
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

                  final thumbColor = palette.isDark
                      ? p3Color(
                          1.0,
                          1.0,
                          1.0,
                          _dragging ? 0.58 : (_hovered ? 0.44 : 0.24),
                        )
                      : p3Color(
                          0.0,
                          0.0,
                          0.0,
                          _dragging ? 0.50 : (_hovered ? 0.36 : 0.20),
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
                    child: AnimatedOpacity(
                      opacity: (_visible || expanded) ? 1.0 : 0.0,
                      duration: GlassMotion.base,
                      curve: GlassMotion.standard,
                      child: Stack(
                        children: <Widget>[
                          Positioned(
                            top: thumbTop,
                            right: 1,
                            height: thumbHeight,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onVerticalDragStart: _handleDragStart,
                              onVerticalDragUpdate: (d) =>
                                  _handleDragUpdate(d, trackScrollable),
                              onVerticalDragEnd: _handleDragEnd,
                              child: Center(
                                child: AnimatedContainer(
                                  duration: GlassMotion.fast,
                                  curve: GlassMotion.standard,
                                  width: expanded ? 8.0 : 5.5,
                                  height: thumbHeight,
                                  decoration: BoxDecoration(
                                    color: thumbColor,
                                    borderRadius: BorderRadius.circular(
                                      GlassRadii.pill,
                                    ),
                                    border: expanded
                                        ? Border.all(
                                            color: palette.isDark
                                                ? p3Color(1.0, 1.0, 1.0, 0.24)
                                                : p3Color(0.0, 0.0, 0.0, 0.14),
                                            width: 0.6,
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
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
