import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import 'package:drive_glass/ui/drive_glass_app.dart';

import 'fakes.dart';

void main() {
  testWidgets(
    'scrolling Settings moves a layer instead of repainting the tab',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final library = FakeDriveLibraryService();
      final host = FakeHostPlatformBridge();
      addTearDown(() async {
        await library.dispose();
        await host.dispose();
      });
      await tester.pumpWidget(
        DriveGlassApp(
          libraryService: library,
          hostBridge: host,
          mountController: FakeMountController(),
          themeMode: ThemeMode.dark,
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      final body = find
          .descendant(
            of: find.byKey(const Key('settings_sheet_surface')),
            matching: find.byType(Scrollable),
          )
          .first;
      var paints = 0;
      debugProfilePaintsEnabled = true;
      debugOnProfilePaint = (_) => paints++;
      addTearDown(() {
        debugProfilePaintsEnabled = false;
        debugOnProfilePaint = null;
      });
      final gesture = await tester.startGesture(tester.getCenter(body));
      const frames = 20;
      for (var i = 0; i < frames; i++) {
        await gesture.moveBy(const Offset(0, -12));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      debugProfilePaintsEnabled = false;
      debugOnProfilePaint = null;
      await tester.pumpAndSettle();

      // Without the repaint boundary this was ~390 render objects per frame;
      // what is left is the scrollbar fading in.
      expect(paints / frames, lessThan(80));
    },
  );
}
