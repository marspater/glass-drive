import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_sidebar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../tasks/fakes.dart';

import 'fakes.dart';

void main() {
  testWidgets('the Videos badge leaves out shared videos, as its list does', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    DriveFile video(String id, {required bool mine}) => DriveFile(
      id: id,
      name: '$id.mp4',
      parentId: 'root',
      relPath: '$id.mp4',
      inMyDrive: mine,
      mimeType: 'video/mp4',
      size: 1,
      modifiedTime: '2026-11-24T10:15:00Z',
      durationMs: 1,
      width: 1,
      height: 1,
      thumbStatus: 'ok',
      lastOpened: 0,
    );
    final lib = FakeDriveLibraryService(
      videos: [video('own', mine: true), video('shared', mine: false)],
    );
    final host = FakeHostPlatformBridge();
    final centre = TaskCentre(runners: [FakeRunner('download')]);
    final controller = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    await controller.initialize();
    addTearDown(() async {
      controller.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: GlassSidebar(controller: controller, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const Key('scope_allVideos')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
  });
}
