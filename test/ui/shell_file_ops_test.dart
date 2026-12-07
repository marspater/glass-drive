import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late FakeFileOps ops;
  late FakeUploads uploads;
  late FakeShareDrive drive;
  late GalleryController c;

  Future<void> pumpShell(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
    List<DriveFile>? files,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    lib = FakeDriveLibraryService(videos: files);
    host = FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    ops = FakeFileOps();
    uploads = FakeUploads();
    drive = FakeShareDrive();
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () => (ops: ops, uploads: uploads, drive: drive),
      chooseUploadItems: () async => <String>['/tmp/clip.mov'],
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

  Future<void> select(WidgetTester tester, String id) async {
    c.selectItem(id);
    await tester.pumpAndSettle();
  }

  testWidgets('header shows the folder and its Type chip filters', (
    tester,
  ) async {
    await pumpShell(tester);
    expect(
      tester.widget<Text>(find.byKey(const Key('header_title'))).data,
      'My Drive',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('header_status'))).data,
      startsWith('4 items · '),
    );
    await tester.tap(find.byKey(const Key('chip_type')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Images').last);
    await tester.pumpAndSettle();
    expect(lib.recordedQueries.last.kind, FileKindFilter.images);
    expect(find.byKey(const Key('video_card_vid_root_4k')), findsNothing);
  });

  testWidgets('grid/list toggle shows files as rows under folder cards', (
    tester,
  ) async {
    await pumpShell(tester);
    await tester.tap(find.byKey(const Key('toolbar_view_toggle')));
    await tester.pumpAndSettle();
    expect(c.viewMode, GalleryViewMode.list);
    expect(find.byKey(const Key('gallery_file_list')), findsOneWidget);
    expect(find.byKey(const Key('list_row_vid_root_4k')), findsOneWidget);
    expect(find.byKey(const Key('video_card_vid_root_4k')), findsNothing);
    expect(
      find.byKey(const Key('subfolder_card_folder_trips')),
      findsOneWidget,
    );
  });

  testWidgets('details panel actions call the controller; Undo toast undoes', (
    tester,
  ) async {
    await pumpShell(tester);
    c.showDetails();
    await tester.pumpAndSettle();
    // Wide window: once opened manually, the panel is docked, empty until a pick.
    expect(find.byKey(const Key('file_details_empty')), findsOneWidget);
    // Even empty, the docked panel fills its column, not just its content.
    expect(
      tester.getSize(find.byKey(const Key('file_details_panel'))).height,
      greaterThan(
        tester.view.physicalSize.height / tester.view.devicePixelRatio / 2,
      ),
    );
    expect(find.byKey(const Key('details_rename')), findsNothing);
    await select(tester, 'vid_root_4k');
    expect(find.byKey(const Key('file_details_panel')), findsOneWidget);
    expect(find.byKey(const Key('file_details_empty')), findsNothing);

    // Rename in place: Return commits inside the field.
    await tester.tap(find.byKey(const Key('details_rename')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('details_name_field')),
      'Dawn.mov',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(ops.calls.last, 'rename vid_root_4k Dawn.mov');

    await tester.tap(find.byKey(const Key('details_copy')));
    await tester.pumpAndSettle();
    expect(ops.calls.last, 'copy vid_root_4k null');

    await tester.tap(find.byKey(const Key('details_move')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('move_to_node_folder_studio')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('move_to_confirm')));
    await tester.pumpAndSettle();
    expect(ops.calls.last, 'move vid_root_4k folder_studio');

    await tester.tap(find.byKey(const Key('details_trash')));
    await tester.pumpAndSettle();
    expect(ops.calls.last, 'trash vid_root_4k');
    expect(find.text('Moved “Alpine Sunrise 4K.mov” to Trash'), findsOneWidget);
    final undo = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('toast_action_'),
    );
    expect(undo, findsOneWidget);
    await tester.tap(undo);
    await tester.pumpAndSettle();
    expect(ops.calls.last, 'undo');
    expect(undo, findsNothing);
  });

  testWidgets('share sheet lists people and adds one', (tester) async {
    await pumpShell(tester);
    c.showDetails();
    await select(tester, 'vid_root_4k');
    await tester.tap(find.byKey(const Key('details_share')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('share_sheet')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('share_email_field')),
      'kim@example.com',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('share_add')));
    await tester.pumpAndSettle();
    expect(drive.calls.single, 'add vid_root_4k kim@example.com reader true');
    expect(find.text('kim@example.com'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('share_sheet')), findsNothing);
  });

  testWidgets('folder Download queues a folder download; Trash shows Restore', (
    tester,
  ) async {
    await pumpShell(
      tester,
      files: <DriveFile>[
        ...FakeDriveLibraryService.sampleVideos,
        const DriveFile(
          id: 'gone',
          name: 'Old.mov',
          parentId: 'root',
          relPath: 'Old.mov',
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 10,
          modifiedTime: '2026-01-01T00:00:00Z',
          durationMs: 1000,
          width: 0,
          height: 0,
          thumbStatus: 'none',
          lastOpened: 0,
          trashed: true,
        ),
      ],
    );
    c.showDetails();
    await select(tester, 'folder_trips');
    expect(find.byKey(const Key('details_copy')), findsOneWidget);
    expect(
      tester.widget<GlassPill>(find.byKey(const Key('details_copy'))).onTap,
      isNull,
    );
    await tester.tap(find.byKey(const Key('details_download')));
    await tester.pumpAndSettle();
    expect(uploads.folderDownloads, <String>['folder_trips']);

    c.selectScope(LibraryScope.trash);
    await tester.pumpAndSettle();
    await select(tester, 'gone');
    expect(find.byKey(const Key('details_trash')), findsNothing);
    await tester.tap(find.byKey(const Key('details_restore')));
    await tester.pumpAndSettle();
    expect(ops.calls.last, 'restore gone');
  });

  testWidgets('rubber band selects the cards it touches', (tester) async {
    await pumpShell(tester);
    final folder = tester.getTopLeft(
      find.byKey(const Key('subfolder_card_folder_trips')),
    );
    final video = tester.getCenter(
      find.byKey(const Key('video_card_vid_root_4k')),
    );
    final gesture = await tester.startGesture(
      folder - const Offset(4, 12),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(10, 10));
    await gesture.moveTo(video);
    await tester.pump();
    expect(find.byKey(const Key('rubber_band_box')), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(c.selectedIds, containsAll(<String>['folder_trips', 'vid_root_4k']));
  });

  testWidgets('Cmd-click toggles and Shift-click extends without opening', (
    tester,
  ) async {
    await pumpShell(tester);
    c.showDetails();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(find.byKey(const Key('video_card_vid_root_4k')));
    await tester.tap(find.byKey(const Key('subfolder_card_folder_trips')));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(c.selectedIds, <String>['folder_trips', 'vid_root_4k']);
    expect(host.openedInPlayerCalls, isEmpty);
    expect(lib.recordedQueries.last.folderId, isEmpty);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(find.byKey(const Key('video_card_vid_root_portrait')));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(c.selectedIds, <String>[
      'folder_trips',
      'folder_studio',
      'vid_root_4k',
      'vid_root_portrait',
    ]);
    expect(find.byKey(const Key('file_details_summary')), findsOneWidget);

    // Cmd+A selects all, Esc clears.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(c.selection.isEmpty, isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(c.selection.length, 4);
  });

  testWidgets(
    'click selects, double-click or Return opens, empty space clears',
    (tester) async {
      await pumpShell(tester);
      final folder = find.byKey(const Key('subfolder_card_folder_trips'));
      final video = find.byKey(const Key('video_card_vid_root_4k'));
      Future<void> doubleTap(Finder f) async {
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tester.tap(video);
      await tester.pumpAndSettle();
      expect(c.selectedIds, <String>['vid_root_4k']);
      expect(host.openedInPlayerCalls, isEmpty);
      expect(find.byKey(const Key('file_details_panel')), findsNothing);
      c.showDetails();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('file_details_panel')), findsOneWidget);

      // Empty space below the header title clears.
      await tester.tapAt(
        tester.getBottomRight(find.byKey(const Key('header_status'))) +
            const Offset(40, 0),
      );
      await tester.pumpAndSettle();
      expect(c.selection.isEmpty, isTrue);

      await tester.tap(folder);
      await tester.pumpAndSettle();
      expect(c.selectedIds, <String>['folder_trips']);
      expect(lib.recordedQueries.last.folderId, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(lib.recordedQueries.last.folderId, 'folder_trips');

      c.navigateToFolder('root');
      await tester.pumpAndSettle();
      await doubleTap(folder);
      expect(lib.recordedQueries.last.folderId, 'folder_trips');

      c.navigateToFolder('root');
      await tester.pumpAndSettle();
      await doubleTap(video);
      expect(host.openedInPlayerCalls, hasLength(1));
    },
  );

  testWidgets('Upload is disabled per refusal and uploads when allowed', (
    tester,
  ) async {
    await pumpShell(tester);
    GlassPill upload() => tester.widget<GlassPill>(
      find.byKey(const Key('toolbar_upload_button')),
    );
    expect(upload().onTap, isNotNull);
    await tester.tap(find.byKey(const Key('toolbar_upload_button')));
    await tester.pumpAndSettle();
    expect(uploads.plans.single.$2, 'root');

    uploads.refusalText = 'The drive is mounted read-only';
    c.toggleViewMode(); // any rebuild
    await tester.pumpAndSettle();
    expect(upload().onTap, isNull);
    expect(upload().tooltip, 'The drive is mounted read-only');

    uploads.refusalText = null;
    c.selectScope(LibraryScope.trash);
    await tester.pumpAndSettle();
    expect(upload().onTap, isNull);
    expect(
      tester
          .widget<GlassPill>(find.byKey(const Key('toolbar_new_folder')))
          .onTap,
      isNull,
    );
  });

  testWidgets('several conflicts open the review; a stray click keeps it', (
    tester,
  ) async {
    await pumpShell(tester);
    NameConflict named(String id) => NameConflict(
      id: id,
      name: id,
      destFolderId: 'root',
      existingId: 'vid_root_4k',
      existingIsFolder: false,
      incomingIsFolder: false,
      remaining: 0,
    );
    final review = find.byKey(const Key('conflict_review'));
    var answer = c.app.resolveConflicts([named('a'), named('b')]);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 300));
    await tester.pumpAndSettle();
    expect(review, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect((await answer)!.perConflict.keys, ['a', 'b']);
    expect(review, findsNothing);

    answer = c.app.resolveConflicts([named('a'), named('b')]);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(await answer, isNull);
  });

  testWidgets('conflict prompt shows the dialog; Esc cancels', (tester) async {
    await pumpShell(tester);
    const conflict = NameConflict(
      name: 'Alpine Sunrise 4K.mov',
      destFolderId: 'root',
      existingId: 'vid_root_4k',
      existingIsFolder: false,
      incomingIsFolder: false,
      remaining: 1,
    );
    var answer = c.resolveConflict(conflict);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('conflict_dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('conflict_replace')));
    await tester.pumpAndSettle();
    final replace = await answer;
    expect(replace?.action, ConflictAction.replace);
    expect(replace?.applyToAll, isFalse);
    expect(find.byKey(const Key('conflict_dialog')), findsNothing);

    // Rename: the typed name reaches the resolver, for this item only.
    answer = c.resolveConflict(conflict);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('conflict_apply_all')));
    await tester.tap(find.byKey(const Key('conflict_rename_toggle')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('conflict_rename_field')),
      'Sunrise.mov',
    );
    await tester.tap(find.byKey(const Key('conflict_rename_submit')));
    await tester.pumpAndSettle();
    final rename = await answer;
    expect(rename?.action, ConflictAction.rename);
    expect(rename?.customName, 'Sunrise.mov');
    expect(rename?.applyToAll, isFalse);

    answer = c.resolveConflict(conflict);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(await answer, isNull);
  });

  for (final size in const <Size>[
    Size(960, 640),
    Size(1280, 800),
    Size(1392, 800),
  ]) {
    testWidgets(
      'toolbar fits at ${size.width.toInt()} wide with search focused',
      (tester) async {
        await pumpShell(tester, size: size);
        await tester.tap(find.byKey(const Key('toolbar_search_field')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('docked panel fits the minimum window', (tester) async {
    await pumpShell(tester, size: const Size(960, 640));
    c.showDetails();
    await select(tester, 'vid_root_4k');
    expect(find.byKey(const Key('file_details_panel')), findsOneWidget);
    expect(find.byKey(const Key('toolbar_upload_button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('file_details_close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('file_details_panel')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
