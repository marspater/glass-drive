import 'package:flutter/foundation.dart' show BindingBase;
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Trackpad events arrive out of step with frames, so a frame can get two
/// scroll deltas and the next none, which reads as stutter. This delivers one
/// pan per frame instead, interpolated to one event interval before the frame.
///
/// Flutter's own `resamplingEnabled` covers touch events only.
class PanSmoother {
  PanSmoother({required this.dispatch, required this.requestFrame});

  final void Function(PointerEvent event) dispatch;
  final VoidCallback requestFrame;

  /// The sample delay follows the measured event interval, so there is usually
  /// an event on each side of the sample time; at most one 60 Hz frame.
  static const double _minDelayUs = 8000, _maxDelayUs = 17000;
  static const double _delayWeight = 0.2;
  double _delayUs = _minDelayUs;
  Duration? _lastEvent;

  /// Beyond this the two clocks do not agree, and the newest event is used.
  static const Duration _maxLag = Duration(milliseconds: 100);

  final List<PointerPanZoomUpdateEvent> _queue = <PointerPanZoomUpdateEvent>[];

  /// The last delivered pan and its time, in the current gesture.
  Offset _pan = Offset.zero;
  Duration? _time;

  void handle(PointerEvent event) {
    if (event is PointerPanZoomUpdateEvent) {
      final last = _lastEvent;
      _lastEvent = event.timeStamp;
      if (last != null) {
        final gap = (event.timeStamp - last).inMicroseconds.toDouble();
        _delayUs +=
            (gap.clamp(_minDelayUs, _maxDelayUs) - _delayUs) * _delayWeight;
      }
      _queue.add(event);
      requestFrame();
      return;
    }
    // Nothing may overtake a queued pan.
    if (_queue.isNotEmpty) _deliver(_queue.last, _queue.last.pan, null);
    _queue.clear();
    if (event is PointerPanZoomStartEvent) {
      _pan = Offset.zero;
      _time = event.timeStamp;
      _lastEvent = null;
    }
    dispatch(event);
  }

  void onFrame(Duration frameTime) {
    if (_queue.isEmpty) return;
    final at = frameTime - Duration(microseconds: _delayUs.round());
    final newest = _queue.last;
    if (at >= newest.timeStamp || newest.timeStamp - at > _maxLag) {
      _queue.clear();
      _deliver(newest, newest.pan, null);
      return;
    }
    var fromPan = _pan;
    var fromTime = _time ?? _queue.first.timeStamp;
    while (_queue.first.timeStamp <= at) {
      fromPan = _queue.first.pan;
      fromTime = _queue.first.timeStamp;
      _queue.removeAt(0);
    }
    final next = _queue.first;
    final span = (next.timeStamp - fromTime).inMicroseconds;
    final into = (at - fromTime).inMicroseconds;
    if (span > 0 && into > 0) {
      _deliver(next, Offset.lerp(fromPan, next.pan, into / span)!, at);
    }
    requestFrame();
  }

  void _deliver(PointerPanZoomUpdateEvent event, Offset pan, Duration? at) {
    final delta = pan - _pan;
    _pan = pan;
    _time = at ?? event.timeStamp;
    // Not copyWith: it drops the pointer, and the gesture then ignores the pan.
    dispatch(
      PointerPanZoomUpdateEvent(
        viewId: event.viewId,
        timeStamp: _time!,
        device: event.device,
        pointer: event.pointer,
        position: event.position,
        pan: pan,
        panDelta: delta,
        scale: event.scale,
        rotation: event.rotation,
        synthesized: event.synthesized,
        embedderId: event.embedderId,
      ),
    );
  }
}

/// The app's binding, with trackpad pans passed through a [PanSmoother].
class SmoothPanBinding extends WidgetsFlutterBinding {
  late final PanSmoother _smoother = PanSmoother(
    dispatch: super.handlePointerEvent,
    requestFrame: _requestFrame,
  );
  bool _frameRequested = false;

  /// Installs this binding unless one is already up, as under
  /// `integration_test`, where a second binding fails an assert and the app
  /// never reaches `runApp`.
  static void ensureInitialized() {
    if (BindingBase.debugBindingType() == null) SmoothPanBinding();
  }

  void _requestFrame() {
    if (_frameRequested) return;
    _frameRequested = true;
    scheduleFrameCallback((_) {
      _frameRequested = false;
      _smoother.onFrame(currentSystemFrameTimeStamp);
    });
  }

  @override
  void handlePointerEvent(PointerEvent event) => _smoother.handle(event);
}
