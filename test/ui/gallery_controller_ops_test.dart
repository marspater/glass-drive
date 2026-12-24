import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/widgets/conflict_dialog.dart';
import 'package:drive_glass/ui/widgets/main_pane_header.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late FakeFileOps ops;
  late FakeUploads uploads;
  late FakeShareDrive drive;
  late GalleryController c;
  var chosen = <String>[];

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  setUp(() async {
    lib = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    ops = FakeFileOps();
    uploads = FakeUploads();
    drive = FakeShareDrive();
    chosen = <String>['/tmp/a.mov'];
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () => (ops: ops, uploads: uploads, drive: drive),
      chooseUploadItems: () async => chosen,
    );
    await c.initialize();
    await settle();
  });

  tearDown(() async {
    c.dispose();
    centre.dispose();
    await lib.dispose();
    await host.dispose();
  });

  test('a failed sharing reload still shows who was just added or '
      'removed', () async {
    await c.addSharePermission('a', email: 'old@example.com', role: 'reader');
    final old = (await c.sharePermissions('a')).single;
    await c.addSharePermission('a', email: 'new@example.com', role: 'reader');
    await c.removeSharePermission('a', old.id);
    drive.permissionsError = StateError('offline');
    expect(
      (await c.sharePermissions('a')).single.emailAddress,
      'new@example.com',
    );
  });

  for (final (change, left) in [('removed', 0), ('added', 2)]) {
    test('a sharing list asked for before someone was $change does not undo '
        'it', () async {
      await c.addSharePermission('a', email: 'one@example.com', role: 'reader');
      final one = (await c.sharePermissions('a')).single;
      final gate = drive.permissionsGate = Completer<void>();
      final late = c.sharePermissions('a');
      if (change == 'removed') {
        await c.removeSharePermission('a', one.id);
      } else {
        await c.addSharePermission('a', email: 'b@example.com', role: 'reader');
      }
      gate.complete();
      expect(await late, hasLength(left));
      drive.permissionsError = StateError('offline');
      expect(await c.sharePermissions('a'), hasLength(left));
    });
  }

  group('selection', () {
    test('order is folders then files; navigation clears', () async {
      expect(c.selection.order, <String>[
        'folder_trips',
        'folder_studio',
        'vid_root_4k',
        'vid_root_portrait',
      ]);
      c.selectItem('folder_trips');
      c.selectItem('vid_root_4k', extend: true);
      expect(c.selectedIds, <String>[
        'folder_trips',
        'folder_studio',
        'vid_root_4k',
      ]);
      c.selectItem('folder_studio', toggle: true);
      expect(c.selectedIds, <String>['folder_trips', 'vid_root_4k']);
      expect(c.selectedFolders.map((f) => f.id), <String>['folder_trips']);
      expect(c.selectedFiles.map((f) => f.id), <String>['vid_root_4k']);

      // The ⌘-click left the focus on the deselected folder: the commands
      // act on the file still selected.
      expect(c.selectedVideo?.id, 'vid_root_4k');
      // Focus shims: null while the focus is a selected folder.
      c.selectItem('folder_trips');
      expect(c.selectedVideo, isNull);
      c.selectItem('vid_root_4k');
      expect(c.selectedVideo?.id, 'vid_root_4k');
      expect(c.selectedVideoIndex, 0);
      c.selectVideoIndex(1);
      expect(c.selectedIds, <String>['vid_root_portrait']);

      c.selectAll();
      expect(c.selection.length, 4);
      c.navigateToFolder('folder_trips');
      expect(c.selection.isEmpty, isTrue);
      await settle();
      expect(c.selection.order, <String>['folder_kyoto', 'vid_trips_main']);
    });

    test('arrows move the focus; shift extends', () {
      c.moveSelection(deltaRow: 0, deltaCol: 1);
      expect(c.selectedIds, <String>['folder_trips']);
      c.moveSelection(deltaRow: 0, deltaCol: 1, extend: true);
      expect(c.selectedIds, <String>['folder_trips', 'folder_studio']);
      c.setViewMode(GalleryViewMode.list);
      c.moveSelection(deltaRow: 1, deltaCol: 0);
      expect(c.selectedIds, <String>['vid_root_4k']);
      c.moveSelection(deltaRow: 0, deltaCol: 1);
      expect(c.selectedIds, <String>['vid_root_4k']);
    });

    test('arrows step through folders by the folder grid columns', () {
      c.updateGridCrossAxisCount(1);
      c.updateFolderCrossAxisCount(2);
      c.selectItem('folder_trips');
      c.moveSelection(deltaRow: 1, deltaCol: 0);
      expect(c.selectedIds, <String>['vid_root_4k']);
      c.moveSelection(deltaRow: 1, deltaCol: 0);
      expect(c.selectedIds, <String>['vid_root_portrait']);
    });

    test('requery keeps only visible ids', () async {
      c.selectAll();
      c.setKindFilter(FileKindFilter.images);
      await settle();
      expect(c.selection.isEmpty, isFalse); // folders stay
      expect(c.selectedFiles, isEmpty);
    });

    test('All files keeps its scope when opening a folder', () async {
      c.selectScope(LibraryScope.allFiles);
      await settle();
      c.navigateToFolder('folder_trips');
      await settle();
      expect(lib.recordedQueries.last.scope, LibraryScope.allFiles);
      expect(c.currentFolderId, 'folder_trips');
      c.navigateToFolder('root');
      await settle();
      expect(c.currentFolderId, 'root');
    });

    test('a tab that has not loaded is titled by its folder', () async {
      const query = FileQuery(folderId: 'folder_trips');
      expect(deriveTabTitle(query), 'Home');
      expect(deriveTabTitle(query, folderName: 'Trips'), 'Trips');
      // Before its first results land, not after.
      c.openFolderInNewTab('folder_trips');
      expect(c.activeTab.queryResult, isNull);
      expect(c.activeTab.title, c.app.findFolderById('folder_trips')!.name);
      await settle();
    });

    test(
      'All files keeps its scope when opening a folder in a new tab',
      () async {
        c.selectScope(LibraryScope.allFiles);
        await settle();
        c.openFolderInNewTab('folder_trips');
        await settle();
        expect(lib.recordedQueries.last.scope, LibraryScope.allFiles);
        expect(lib.recordedQueries.last.folderId, 'folder_trips');
      },
    );
  });

  group('operations', () {
    test('success toasts offer Undo; undo and redo enable in turn', () async {
      expect(c.canUndo, isFalse);
      await c.renameItem('vid_root_4k', 'Sunrise.mov');
      expect(ops.calls, <String>['rename vid_root_4k Sunrise.mov']);
      expect(c.canUndo, isTrue);
      expect(c.undoLabel, 'Rename');
      final toast = c.toasts.single;
      expect(toast.message, 'Renamed to “Sunrise.mov”');
      expect(toast.actionLabel, 'Undo');

      // A newer change's toast replaces the older Undo toast.
      await c.trashItems(<String>['vid_root_4k', 'vid_root_portrait']);
      expect(c.toasts.single.message, 'Moved 2 items to Trash');

      c.runToastAction(c.toasts.single.id);
      await settle();
      expect(ops.calls.last, 'undo');
      expect(c.toasts, isEmpty);
      expect(c.canUndo, isFalse);
      expect(c.canRedo, isTrue);
      await c.redo();
      expect(ops.calls.last, 'redo');
      expect(c.canUndo, isTrue);
    });

    test('toasts name the item moved, not what is left in the view', () async {
      ops.onCall = () async {
        c.navigateToFolder('folder_trips');
        await settle();
      };
      await c.trashItems(<String>['vid_root_4k']);
      expect(c.toasts.single.message, contains('Alpine Sunrise 4K'));
    });

    test(
      'a toast does not name the first of several when one applied',
      () async {
        ops.appliedOverride = 1;
        await c.trashItems(<String>['vid_root_4k', 'vid_root_portrait']);
        expect(c.toasts.single.message, 'Moved 1 item to Trash');
      },
    );

    test('a failed query errors only its own tab', () async {
      lib.queryGate = Completer<void>()..completeError(StateError('boom'));
      await c.browser.requery();
      expect(c.loadError, contains('boom'));
      lib.queryGate = null;
      c.newTab();
      expect(c.loadError, isNull);
      c.selectTab(0);
      expect(c.loadError, contains('boom'));
    });

    test('inline errors become error toasts', () async {
      ops.failNext = const FileOpException('That name is taken.');
      final r = await c.renameItem('vid_root_4k', 'x');
      expect(r, isNull);
      expect(c.toasts.single.message, 'That name is taken.');
      expect(c.toasts.single.isError, isTrue);
      expect(c.toasts.single.onAction, isNull);
    });

    test('move, copy, restore and new folder reach the service', () async {
      await c.moveItems(<String>['vid_root_4k'], 'folder_studio');
      await c.copyItems(<String>['vid_root_4k']);
      await c.restoreItems(<String>['vid_root_4k']);
      await c.newFolder();
      expect(ops.calls, <String>[
        'move vid_root_4k folder_studio',
        'copy vid_root_4k null',
        'restore vid_root_4k',
        'newFolder root',
      ]);

      c.selectScope(LibraryScope.allVideos);
      await settle();
      expect(c.newFolderRefusal, isNotNull);
      await c.newFolder();
      expect(ops.calls, hasLength(4));
    });

    test('a hanging recovery holds the first sync, not the grid', () async {
      final ops2 = FakeFileOps()..recoverGate = Completer<void>();
      final lib2 = FakeDriveLibraryService();
      final c2 = GalleryController(
        libraryService: lib2,
        hostBridge: host,
        mountController: FakeMountController(),
        taskCentre: centre,
        createFileServices: () => (ops: ops2, uploads: null, drive: null),
      );
      var done = false;
      unawaited(c2.initialize().then((_) => done = true));
      for (var i = 0; i < 20 && c2.isInitializing; i++) {
        await settle();
      }
      expect(c2.isInitializing, isFalse);
      expect(c2.videos, isNotEmpty);
      // initialize() (and its auto-sync) waits for recovery.
      expect(done, isFalse);
      ops2.recoverGate!.complete();
      await settle();
      await settle();
      expect(done, isTrue);
      c2.dispose();
      await lib2.dispose();
    });

    test('pending ids and recovery', () async {
      expect(ops.recoverCalls, 1);
      lib.emitSyncStatus(const SyncStatus(phase: SyncPhase.done));
      await settle();
      expect(ops.recoverCalls, 2);
      ops.pending = <String>{'vid_root_4k'};
      expect(c.pendingIds, <String>{'vid_root_4k'});
    });
  });

  group('uploads', () {
    test('refused uploads plan nothing', () async {
      uploads.refusalText = 'The drive is mounted read-only';
      expect(c.uploadRefusal, 'The drive is mounted read-only');
      await c.uploadItems();
      expect(uploads.plans, isEmpty);
      expect(c.toasts.single.isError, isTrue);
    });

    test('allowed uploads go to the folder shown', () async {
      expect(c.uploadRefusal, isNull);
      await c.uploadItems();
      expect(uploads.plans.single.$1, <String>['/tmp/a.mov']);
      expect(uploads.plans.single.$2, 'root');

      chosen = <String>[];
      await c.uploadItems();
      expect(uploads.plans, hasLength(1));

      c.setSearchQueryImmediate('kyoto');
      await settle();
      expect(c.uploadRefusal, isNotNull);
    });

    test('folder downloads go to the upload service', () async {
      await c.downloadItem('folder_trips');
      expect(uploads.folderDownloads, <String>['folder_trips']);
    });
  });

  group('conflicts', () {
    test('opens the incoming or the existing side of a conflict', () async {
      NameConflict upload(String mime) => NameConflict(
        name: 'a',
        destFolderId: 'root',
        existingId: 'vid_root_4k',
        existingIsFolder: false,
        incomingIsFolder: false,
        incomingPath: '/tmp/a',
        existingMimeType: mime,
        remaining: 0,
      );
      await c.app.openConflictFile(upload('image/png'), existing: false);
      expect(host.quickLookPaths, ['/tmp/a']);
      await c.app.openConflictFile(upload('video/mp4'), existing: false);
      expect(host.openedInPlayerCalls.last.$1, '/tmp/a');
      await c.app.openConflictFile(upload('video/mp4'), existing: true);
      expect(lib.markedOpenedIds, ['vid_root_4k']);
      const mislabelled = NameConflict(
        name: 'b.MOV',
        destFolderId: 'root',
        existingId: 'x',
        existingIsFolder: false,
        incomingIsFolder: false,
        incomingPath: '/tmp/b.MOV',
        existingMimeType: 'application/octet-stream',
        remaining: 0,
      );
      await c.app.openConflictFile(mislabelled, existing: false);
      expect(host.openedInPlayerCalls.last.$1, '/tmp/b.MOV');
    });

    test('one conflict gets the dialog, several get the review', () async {
      NameConflict named(String id) => NameConflict(
        id: id,
        name: id,
        destFolderId: 'root',
        existingId: 'x',
        existingIsFolder: false,
        incomingIsFolder: false,
        remaining: 0,
      );
      c.conflictPrompt = (_) async => (
        action: ConflictDialogAction.rename,
        applyToAll: false,
        customName: 'b',
      );
      c.app.conflictReviewPrompt = (all) async => {
        for (final n in all) n.id: ConflictAction.skip,
      };
      final one = await c.app.resolveConflicts([named('1')]);
      expect(one!.perConflict['1']!.customName, 'b');
      final two = await c.app.resolveConflicts([named('1'), named('2')]);
      expect(two!.perConflict.values.map((r) => r.action), [
        ConflictAction.skip,
        ConflictAction.skip,
      ]);
      c.app.conflictReviewPrompt = (_) async => null;
      expect(await c.app.resolveConflicts([named('1'), named('2')]), isNull);
    });

    const conflict = NameConflict(
      name: 'a.mov',
      destFolderId: 'root',
      existingId: 'x',
      existingIsFolder: false,
      incomingIsFolder: false,
      remaining: 2,
    );

    test('dialog answers map to op and upload actions', () async {
      final unprompted = await c.resolveConflict(conflict);
      expect(unprompted?.action, ConflictAction.keepBoth);
      expect(unprompted?.applyToAll, isTrue);

      NameConflict? asked;
      ConflictPromptAnswer? answer = (
        action: ConflictDialogAction.replace,
        applyToAll: true,
        customName: null,
      );
      c.conflictPrompt = (n) async {
        asked = n;
        return answer;
      };
      final replace = await c.resolveConflict(conflict);
      expect(replace?.action, ConflictAction.replace);
      expect(replace?.applyToAll, isTrue);

      answer = (
        action: ConflictDialogAction.rename,
        applyToAll: false,
        customName: 'b2',
      );
      final up = await c.resolveUploadConflict(
        const UploadConflict(
          name: 'b',
          existingId: 'y',
          existingIsFolder: true,
          incomingIsFolder: true,
          remaining: 0,
        ),
        'folder_trips',
      );
      expect(up?.action, UploadConflictAction.rename);
      expect(up?.applyToAll, isFalse);
      expect(up?.customName, 'b2');
      expect(asked?.destFolderId, 'folder_trips');
      expect(asked?.existingIsFolder, isTrue);

      answer = null;
      expect(await c.resolveConflict(conflict), isNull);
    });
  });

  group('filters', () {
    test(
      'Videos drops another type filter; All files stays in Videos',
      () async {
        c.setKindFilter(FileKindFilter.images);
        await settle();
        c.selectScope(LibraryScope.allVideos);
        await settle();
        expect(lib.recordedQueries.last.kind, FileKindFilter.all);

        c.setKindFilter(FileKindFilter.all);
        await settle();
        expect(c.query.scope, LibraryScope.allVideos);
        c.setKindFilter(FileKindFilter.pdfs);
        await settle();
        expect(c.query.scope, LibraryScope.myDrive);
      },
    );

    test('a tab duplicated mid-query runs its own query', () async {
      final before = lib.recordedQueries.length;
      c.navigateToFolder('folder_trips');
      c.duplicateTab(0);
      await settle();
      await settle();
      expect(lib.recordedQueries.skip(before).map((q) => q.folderId), <String>[
        'folder_trips',
        'folder_trips',
      ]);
    });

    test('type and modified chips reach the query', () async {
      c.setKindFilter(FileKindFilter.pdfs);
      await settle();
      expect(lib.recordedQueries.last.kind, FileKindFilter.pdfs);

      final now = DateTime(2026, 11, 27, 15);
      c.setModifiedFilter(HeaderModifiedFilter.last7, now: now);
      await settle();
      expect(
        lib.recordedQueries.last.modifiedAfter,
        DateTime(2026, 11, 20, 15),
      );
      c.setModifiedFilter(HeaderModifiedFilter.today, now: now);
      expect(c.query.modifiedAfter, DateTime(2026, 11, 27));
      c.setModifiedFilter(HeaderModifiedFilter.thisYear, now: now);
      expect(c.query.modifiedAfter, DateTime(2026));
      c.setModifiedFilter(HeaderModifiedFilter.any, now: now);
      await settle();
      expect(lib.recordedQueries.last.modifiedAfter, isNull);
      expect(c.modifiedFilter, HeaderModifiedFilter.any);
    });
  });
}
