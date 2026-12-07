import 'dart:ui' as ui;

import 'package:drive_glass/ui/pan_smoother.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Runs under the app's own binding, not the test one: raw engine pointer data
/// in, real frames, a scrolled list out.
void main() {
  test('raw trackpad data scrolls a list through SmoothPanBinding', () async {
    SmoothPanBinding.ensureInitialized();
    final scroll = ScrollController();
    runApp(
      MaterialApp(
        home: ListView(
          controller: scroll,
          children: const <Widget>[SizedBox(height: 50000)],
        ),
      ),
    );
    await WidgetsBinding.instance.endOfFrame;

    final view = ui.PlatformDispatcher.instance.views.first;
    final clock = Stopwatch()..start();
    void send(ui.PointerChange change, {double pan = 0}) =>
        ui.PlatformDispatcher.instance.onPointerDataPacket!(
          ui.PointerDataPacket(
            data: <ui.PointerData>[
              ui.PointerData(
                viewId: view.viewId,
                change: change,
                kind: ui.PointerDeviceKind.trackpad,
                device: 3,
                pointerIdentifier: 7,
                timeStamp:
                    WidgetsBinding.instance.currentSystemFrameTimeStamp +
                    clock.elapsed,
                physicalX: view.physicalSize.width / 2,
                physicalY: view.physicalSize.height / 2,
                panY: pan * view.devicePixelRatio,
                scale: 1,
              ),
            ],
          ),
        );

    send(ui.PointerChange.panZoomStart);
    for (var i = 1; i <= 30; i++) {
      send(ui.PointerChange.panZoomUpdate, pan: -10.0 * i);
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    final dragged = scroll.offset;
    send(ui.PointerChange.panZoomEnd);
    expect(dragged, greaterThan(200));
    expect(scroll.offset, greaterThanOrEqualTo(dragged));

    runApp(const SizedBox());
    await WidgetsBinding.instance.endOfFrame;
    scroll.dispose();
  });
}
