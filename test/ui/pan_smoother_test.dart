import 'package:drive_glass/ui/pan_smoother.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Duration us(double ms) => Duration(microseconds: (ms * 1000).round());
  late List<PointerEvent> out;
  late PanSmoother smoother;
  setUp(() {
    out = <PointerEvent>[];
    smoother = PanSmoother(dispatch: out.add, requestFrame: () {});
  });
  void pan(double ms, double dy) => smoother.handle(
    PointerPanZoomUpdateEvent(timeStamp: us(ms), pan: Offset(0, dy)),
  );
  List<double> deltas() => [
    for (final e in out.whereType<PointerPanZoomUpdateEvent>()) e.panDelta.dy,
  ];

  for (final interval in <double>[8.3, 11, 15.5]) {
    test('events every $interval ms move 60 Hz frames evenly', () {
      smoother.handle(const PointerPanZoomStartEvent());
      var event = 0.0;
      for (var f = 1; f <= 60; f++) {
        final now = f * 16.667;
        // 1 px per ms; raw frames would swing by a whole event.
        while (event + interval <= now) {
          event += interval;
          pan(event, event);
        }
        smoother.onFrame(us(now));
      }
      expect(deltas().skip(20), hasLength(greaterThan(35)));
      expect(deltas().skip(20), everyElement(closeTo(16.667, 0.6)));
    });
  }

  test('lifting the fingers delivers the whole distance before the end', () {
    smoother.handle(const PointerPanZoomStartEvent());
    pan(8, 10);
    smoother.onFrame(us(12));
    pan(16, 30);
    smoother.handle(PointerPanZoomEndEvent(timeStamp: us(17)));
    expect(deltas().reduce((a, b) => a + b), closeTo(30, 0.001));
    expect(out.last, isA<PointerPanZoomEndEvent>());
    smoother.onFrame(us(32));
    expect(out.last, isA<PointerPanZoomEndEvent>());
  });

  test('a frame clock that disagrees with the events loses nothing', () {
    smoother.handle(PointerPanZoomStartEvent(timeStamp: us(50000)));
    pan(50008, 12);
    smoother.onFrame(us(16));
    expect(deltas(), <double>[12]);
  });

  testWidgets('a smoothed trackpad pan scrolls a real list', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ListView(
          controller: scroll,
          children: const <Widget>[SizedBox(height: 5000)],
        ),
      ),
    );
    final smoother = PanSmoother(
      dispatch: tester.binding.handlePointerEvent,
      requestFrame: () {},
    );
    const at = Offset(400, 300);
    smoother.handle(
      const PointerPanZoomStartEvent(pointer: 7, device: 3, position: at),
    );
    for (var f = 1; f <= 10; f++) {
      final now = f * 16.0;
      smoother.handle(
        PointerPanZoomUpdateEvent(
          pointer: 7,
          device: 3,
          timeStamp: us(now),
          position: at,
          pan: Offset(0, -20.0 * f),
        ),
      );
      smoother.onFrame(us(now));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, greaterThan(100));
    smoother.handle(
      PointerPanZoomEndEvent(
        pointer: 7,
        device: 3,
        timeStamp: us(170),
        position: at,
      ),
    );
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThanOrEqualTo(180));
  });
}
