import 'dart:async';

import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late GalleryController c;

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    lib = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    unawaited(c.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: DriveGlassShell(controller: c, hostBridge: host),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> sendCmdW(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'P2-7: Cmd+W closes active tab when multiple tabs exist, and closes window on last tab',
    (tester) async {
      await pumpShell(tester);
      expect(c.tabs.length, 1);

      c.newTab();
      await tester.pumpAndSettle();
      expect(c.tabs.length, 2);

      await sendCmdW(tester);
      expect(c.tabs.length, 1);
      expect(host.closeWindowCalls, 0);

      await sendCmdW(tester);
      expect(c.tabs.length, 1);
      expect(host.closeWindowCalls, 1);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'P2-6: inactive window subdues chrome without Opacity over static subtrees',
    (tester) async {
      await pumpShell(tester);
      expect(find.byKey(const Key('content_top_scroll_scrim')), findsOneWidget);
      expect(find.byKey(const Key('inactive_window_chrome')), findsNothing);

      host.emitWindowActive(false);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('inactive_window_chrome')), findsOneWidget);
      expect(find.byKey(const Key('content_top_scroll_scrim')), findsNothing);
      expect(
        find.ancestor(
          of: find.byType(Scaffold),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );

      host.emitWindowActive(true);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('content_top_scroll_scrim')), findsOneWidget);
      expect(find.byKey(const Key('inactive_window_chrome')), findsNothing);
    },
  );

  testWidgets('a conflict dialog fades in while the window is not key', (
    tester,
  ) async {
    await pumpShell(tester);
    host.emitWindowActive(false);
    await tester.pumpAndSettle();

    final answer = c.resolveConflict(
      const NameConflict(
        name: 'a.mov',
        destFolderId: 'root',
        existingId: 'x',
        existingIsFolder: false,
        incomingIsFolder: false,
        remaining: 0,
      ),
    );
    await tester.pumpAndSettle();
    final fades = tester.widgetList<FadeTransition>(
      find.ancestor(
        of: find.byKey(const Key('conflict_dialog')),
        matching: find.byType(FadeTransition),
      ),
    );
    expect(fades, isNotEmpty);
    expect(fades.map((f) => f.opacity.value), everyElement(1.0));

    await tester.tap(find.byKey(const Key('conflict_cancel')));
    await tester.pumpAndSettle();
    expect(await answer, isNull);
  });
}
