import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late FakeFileOps ops;
  late FakeUploads uploads;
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
    ops = FakeFileOps();
    uploads = FakeUploads();
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () =>
          (ops: ops, uploads: uploads, drive: FakeShareDrive()),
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
        home: ListenableBuilder(
          listenable: c,
          builder: (context, _) =>
              DriveGlassShell(controller: c, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('rename in the conflict dialog rejects a name the destination '
      'already holds, in any case', (tester) async {
    await pumpShell(tester);
    ops.takenNames.add('taken.mov');
    ConflictResolution? answer;
    unawaited(
      c
          .resolveConflict(
            const NameConflict(
              name: 'a.mov',
              destFolderId: 'root',
              existingId: 'vid_root_4k',
              existingIsFolder: false,
              incomingIsFolder: false,
              remaining: 0,
            ),
          )
          .then((v) => answer = v),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('conflict_rename_toggle')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('conflict_rename_field')),
      'TAKEN.mov',
    );
    await tester.tap(find.byKey(const Key('conflict_rename_submit')));
    await tester.pump();
    expect(find.byKey(const Key('conflict_rename_error')), findsOneWidget);
    expect(answer, isNull);

    await tester.enterText(
      find.byKey(const Key('conflict_rename_field')),
      'free.mov',
    );
    await tester.tap(find.byKey(const Key('conflict_rename_submit')));
    await tester.pumpAndSettle();
    expect(answer?.customName, 'free.mov');
  });

  testWidgets('New Folder refuses a folder under a trashed ancestor in every '
      'scope', (tester) async {
    await pumpShell(tester);
    c.selectScope(LibraryScope.allFiles);
    await tester.pumpAndSettle();
    c.navigateToFolder('folder_studio');
    await tester.pumpAndSettle();
    expect(c.app.browser.query.scope, LibraryScope.allFiles);
    expect(c.app.newFolderRefusal, isNull);

    uploads.trashedFolders.add('folder_studio');
    expect(c.app.newFolderRefusal, isNotNull);
  });

  testWidgets('parentFolderIdsOf reads a folder parent from the folder tree, '
      'null when the folder is not in it', (tester) async {
    await pumpShell(tester);
    SubfolderCard card(String id) =>
        SubfolderCard(id: id, name: id, relPath: id, videoCount: 0);

    expect(c.parentFolderIdsOf(const [], [card('folder_kyoto')]), {
      'folder_trips',
    });
    expect(
      c.parentFolderIdsOf(const [], [card('folder_kyoto'), card('gone')]),
      {'folder_trips', null},
    );
  });
}
