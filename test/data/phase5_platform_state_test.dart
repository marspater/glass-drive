import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';

import '../tasks/fakes.dart';
import '../ui/fakes.dart';

void main() {
  group('UiPreferences & SQLite meta persistence', () {
    late Directory tempDir;
    late String dbPath;
    late String thumbsDir;
    late String mountDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('dg_phase5_db_');
      dbPath = p.join(tempDir.path, 'library.db');
      thumbsDir = p.join(tempDir.path, 'thumbs');
      mountDir = p.join(tempDir.path, 'mount');
      Directory(thumbsDir).createSync();
      Directory(mountDir).createSync();
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('persists themeMode, sidebarWidth, cardMinWidth, sort, recursive across launches', () async {
      final service1 = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: mountDir,
      );
      await service1.initialize();
      expect(await service1.getUiPreferences(), const UiPreferences());

      const custom = UiPreferences(
        themeMode: AppThemeMode.light,
        sidebarWidth: 312.0,
        cardMinWidth: 280.0,
        defaultSort: VideoSort.nameAsc,
        recursiveDefault: true,
      );
      await service1.saveUiPreferences(custom);
      await service1.dispose();

      final service2 = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: mountDir,
      );
      await service2.initialize();
      final loaded = await service2.getUiPreferences();
      expect(loaded, custom);
      expect(loaded.themeMode, AppThemeMode.light);
      expect(loaded.sidebarWidth, 312.0);
      expect(loaded.cardMinWidth, 280.0);
      expect(loaded.defaultSort, VideoSort.nameAsc);
      expect(loaded.recursiveDefault, isTrue);
      await service2.dispose();
    });

    test(
      'clamps out-of-range sidebarWidth and cardMinWidth in UiPreferences',
      () {
        final clamped = UiPreferences.fromJson(const <String, dynamic>{
          'themeMode': 'dark',
          'sidebarWidth': 50.0,
          'cardMinWidth': 900.0,
          'defaultSort': 'size_desc',
          'recursiveDefault': true,
        });
        expect(clamped.themeMode, AppThemeMode.dark);
        expect(clamped.sidebarWidth, UiPreferences.minSidebarWidth);
        expect(clamped.cardMinWidth, UiPreferences.maxCardWidth);
        expect(clamped.defaultSort, VideoSort.sizeDesc);
        expect(clamped.recursiveDefault, isTrue);
      },
    );

    test('checkExternalEdit & relinkLocalFile detect modified file by path, md5, and modTime', () async {
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
      final sampleFile = File(p.join(mountDir, 'edit_me.mp4'))
        ..writeAsBytesSync(List<int>.filled(64, 7));
      final initialStat = sampleFile.statSync();
      final initialIso = initialStat.modified.toUtc().toIso8601String();

      String? initialMd5;
      if (File('/sbin/md5').existsSync()) {
        final md5Res = Process.runSync('/sbin/md5', <String>[
          '-q',
          sampleFile.path,
        ]);
        if (md5Res.exitCode == 0) {
          initialMd5 = (md5Res.stdout as String).trim();
        }
      }

      db.execute(
        '''
        INSERT INTO files(
          id, name, parent_id, rel_path, in_my_drive, mime_type, size,
          modified_time, md5
        ) VALUES(?, ?, 'root_1', ?, 1, 'video/mp4', ?, ?, ?)
        ''',
        ['f1', 'edit_me.mp4', 'edit_me.mp4', 64, initialIso, initialMd5],
      );
      db.close();

      final service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: mountDir,
      );
      await service.initialize();
      addTearDown(service.dispose);

      final initialRes = await service.queryFiles(const FileQuery());
      final fileBefore = initialRes.files.single;

      // Unchanged on disk -> modifiedExternally false.
      final cleanCheck = await service.checkExternalEdit(fileBefore);
      expect(cleanCheck, isNotNull);
      expect(cleanCheck!.modifiedExternally, isFalse);

      // Modify file externally -> size & md5 change -> checkExternalEdit updates DB.
      sampleFile.writeAsBytesSync(List<int>.filled(128, 9));
      final dirtyCheck = await service.checkExternalEdit(fileBefore);
      expect(dirtyCheck, isNotNull);
      expect(dirtyCheck!.modifiedExternally, isTrue);
      expect(dirtyCheck.relinked, isTrue);
      expect(dirtyCheck.localSize, 128);

      final afterEditRes = await service.queryFiles(const FileQuery());
      expect(afterEditRes.files.single.size, 128);

      // Re-link via external copy matching md5 (if /sbin/md5 available) or name+modTime.
      final relinked = await service.relinkLocalFile(sampleFile.path);
      expect(relinked, isNotNull);
      expect(relinked!.id, 'f1');
    });

    test('relinking a touched file by path keeps an md5 baseline', () async {
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
      final file = File(p.join(mountDir, 'touched.mp4'))
        ..writeAsBytesSync(List<int>.filled(64, 7));
      db.execute(
        'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, size, '
        "modified_time, md5) VALUES('f1', 'touched.mp4', 'root_1', "
        "'touched.mp4', 1, 64, '2020-01-01T00:00:00Z', 'stale')",
      );
      db.close();
      final service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: mountDir,
        // No /sbin/md5 on the Linux runner.
        localDigest: (_) => 'fresh',
      );
      await service.initialize();
      addTearDown(service.dispose);

      final relinked = await service.relinkLocalFile(file.path);

      expect(relinked!.md5, 'fresh');
    });
  });

  group('GalleryController Phase 5 behaviors', () {
    late FakeDriveLibraryService library;
    late FakeHostPlatformBridge host;
    late FakeMountController mount;
    late FakeRunner transferRunner;
    late TaskCentre taskCentre;
    late GalleryController controller;

    setUp(() async {
      library = FakeDriveLibraryService(
        initialUiPreferences: const UiPreferences(
          themeMode: AppThemeMode.dark,
          sidebarWidth: 288.0,
          cardMinWidth: 220.0,
          defaultSort: VideoSort.nameAsc,
          recursiveDefault: true,
        ),
      );
      host = FakeHostPlatformBridge();
      mount = FakeMountController();
      transferRunner = FakeRunner(TransferRunner.kindName);
      taskCentre = TaskCentre(runners: [transferRunner]);
      controller = GalleryController(
        libraryService: library,
        hostBridge: host,
        mountController: mount,
        taskCentre: taskCentre,
      );
      await controller.initialize();
    });

    tearDown(() async {
      controller.dispose();
      taskCentre.dispose();
      await library.dispose();
      await host.dispose();
    });

    test('loads persisted UiPreferences and persists live updates', () async {
      expect(controller.themeMode, ThemeMode.dark);
      expect(controller.sidebarWidth, 288.0);
      expect(controller.cardMinWidth, 220.0);
      expect(controller.query.sort, VideoSort.nameAsc);
      expect(controller.query.recursive, isTrue);

      await controller.setThemeMode(ThemeMode.light);
      controller.setSidebarWidth(340.0);
      controller.app.flushViewPrefs(); // resizes are saved on a debounce
      await Future<void>.delayed(Duration.zero);
      expect(controller.themeMode, ThemeMode.light);
      expect(controller.sidebarWidth, 340.0);

      final saved = await library.getUiPreferences();
      expect(saved.themeMode, AppThemeMode.light);
      expect(saved.sidebarWidth, 340.0);
    });

    test(
      'navigates folders with Back, Forward, and Enclosing Folder history',
      () async {
        expect(controller.canGoBack, isFalse);
        expect(controller.canGoForward, isFalse);
        expect(controller.canGoToEnclosingFolder, isFalse);

        controller.navigateToFolder('folder_trips');
        await pumpEventQueue();
        expect(controller.canGoBack, isTrue);
        expect(controller.canGoToEnclosingFolder, isTrue);

        controller.navigateToFolder('folder_kyoto');
        await pumpEventQueue();
        expect(controller.query.folderId, 'folder_kyoto');

        controller.goToEnclosingFolder();
        await pumpEventQueue();
        expect(controller.query.folderId, 'folder_trips');

        controller.goBack();
        await pumpEventQueue();
        expect(controller.query.folderId, 'folder_kyoto');
        expect(controller.canGoForward, isTrue);

        controller.goForward();
        await pumpEventQueue();
        expect(controller.query.folderId, 'folder_trips');
      },
    );

    test('handles Open With for mounted files, Google Docs web fallback, and missing app', () async {
      final mountedVideo = FakeDriveLibraryService.sampleVideos.first;
      final apps = await controller.getOpenWithApps(mountedVideo);
      expect(apps.length, 2);
      expect(apps.first.isDefault, isTrue);

      final ok = await controller.openWithApp(
        mountedVideo,
        '/Applications/IINA.app',
      );
      expect(ok, isTrue);
      expect(host.openWithAppCalls.length, 1);

      host.failOpenWithApp = true;
      final failed = await controller.openWithApp(
        mountedVideo,
        '/Applications/MissingApp.app',
      );
      expect(failed, isFalse);
      expect(controller.toasts.last.isError, isTrue);
      expect(controller.toasts.last.message, contains('MissingApp'));

      const googleDoc = DriveFile(
        id: 'gdoc_1',
        name: 'Project Spec',
        parentId: 'root',
        relPath: 'Project Spec.gdoc',
        inMyDrive: true,
        mimeType: 'application/vnd.google-apps.document',
        size: 0,
        modifiedTime: '2026-11-26T10:00:00Z',
        durationMs: 0,
        width: 0,
        height: 0,
        thumbStatus: 'none',
        lastOpened: 0,
      );
      expect(await controller.getOpenWithApps(googleDoc), isEmpty);
      final webOk = await controller.openWithApp(
        googleDoc,
        '/Applications/Preview.app',
      );
      expect(webOk, isTrue);
      expect(host.openedUrls, contains(googleDoc.driveWebUrl));
    });

    test('supports multi-selection Quick Look, drag-out, Finder copy/paste, and drop upload', () async {
      controller.selectAll();
      expect(controller.selectedFiles.length, controller.videos.length);

      await controller.quickLookSelection();
      expect(host.quickLookFilesCalls.length, 1);
      expect(host.quickLookFilesCalls.single.filePaths.length, greaterThan(1));

      final dragged = await controller.startFileDrag(controller.selectedFiles);
      expect(dragged, isTrue);
      expect(host.fileDragCalls.single.length, greaterThan(1));

      final copied = await controller.copySelectedFilesToPasteboard();
      expect(copied, isTrue);
      expect(host.copiedPasteboardFiles.single.length, greaterThan(1));

      host.pasteboardFiles = <String>['/tmp/external_clip.mov'];
      final pasted = await controller.pasteFilesFromPasteboard();
      expect(pasted, isTrue);
      expect(library.uploadedFileBatches.single.localPaths, <String>[
        '/tmp/external_clip.mov',
      ]);

      host.emitDroppedFiles(<String>[
        '/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov',
      ]);
      await pumpEventQueue();
      expect(
        library.relinkedLocalPaths,
        contains('/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov'),
      );
    });

    test('triggers sendTaskNotification on sync and download completion only when in background', () async {
      // Foreground -> no notification.
      library.emitSyncStatus(
        const SyncStatus(running: true, phase: SyncPhase.listing),
      );
      library.emitSyncStatus(
        const SyncStatus(phase: SyncPhase.done, rowsWritten: 2),
      );
      await pumpEventQueue();
      expect(host.sentNotifications, isEmpty);

      // Background -> notifies on sync completion & download completion.
      controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
      expect(controller.isAppInBackground, isTrue);

      library.emitSyncStatus(
        const SyncStatus(running: true, phase: SyncPhase.downloading),
      );
      library.emitSyncStatus(
        const SyncStatus(
          phase: SyncPhase.done,
          message: 'Indexed 3 new files',
          rowsWritten: 3,
        ),
      );
      await pumpEventQueue();
      expect(host.sentNotifications.length, 1);
      expect(host.sentNotifications.last.identifier, 'sync_done');

      final vid = FakeDriveLibraryService.sampleVideos.first;
      await controller.startDownload(vid);
      await pumpEventQueue();
      expect(transferRunner.started, hasLength(1));
      transferRunner.complete(transferRunner.started.single);
      await pumpEventQueue();
      expect(host.sentNotifications.length, 2);
      expect(host.sentNotifications.last.identifier, 'download_${vid.id}');
    });

    test(
      'automatic syncs in the background notify as one digest per interval',
      () async {
        var now = DateTime(2026, 11, 29, 10);
        controller.app.clock = () => now;
        controller.didChangeAppLifecycleState(AppLifecycleState.hidden);
        void quietSync(int rows) {
          library.emitSyncStatus(
            const SyncStatus(
              running: true,
              phase: SyncPhase.listing,
              quiet: true,
            ),
          );
          library.emitSyncStatus(
            SyncStatus(phase: SyncPhase.done, rowsWritten: rows, quiet: true),
          );
        }

        // The digest clock starts on the first use, so nothing is due yet.
        quietSync(2);
        now = now.add(const Duration(minutes: 30));
        quietSync(1);
        await pumpEventQueue();
        expect(host.sentNotifications, isEmpty);

        now = now.add(const Duration(hours: 2));
        quietSync(4);
        await pumpEventQueue();
        expect(host.sentNotifications, hasLength(1));
        expect(host.sentNotifications.single.identifier, 'sync_digest');
        expect(host.sentNotifications.single.body, contains('7 changes'));
        expect(
          host.sentNotifications.single.body,
          contains('3 automatic syncs'),
        );

        // A change left pending is flushed by a later unchanged poll.
        quietSync(5);
        now = now.add(const Duration(hours: 3));
        quietSync(0);
        await pumpEventQueue();
        expect(host.sentNotifications, hasLength(2));
        expect(
          host.sentNotifications.last.body,
          contains('5 changes across 1 automatic sync'),
        );

        // A failure is never held back.
        library.emitSyncStatus(
          const SyncStatus(running: true, phase: SyncPhase.listing),
        );
        library.emitSyncStatus(
          const SyncStatus(phase: SyncPhase.error, error: 'offline'),
        );
        await pumpEventQueue();
        expect(host.sentNotifications.last.identifier, 'sync_error');
      },
    );

    test('re-checks external edits when app returns to foreground', () async {
      final mountedVideo = FakeDriveLibraryService.sampleVideos.first;
      library = FakeDriveLibraryService(
        externalEditResults: <String, ExternalEditStatus>{
          mountedVideo.id: ExternalEditStatus(
            fileId: mountedVideo.id,
            localPath: '/Users/marspater/RcloneDrive/${mountedVideo.relPath}',
            modifiedExternally: true,
            localSize: mountedVideo.size + 512,
            relinked: true,
          ),
        },
      );
      final ctrl = GalleryController(
        libraryService: library,
        hostBridge: host,
        mountController: mount,
        taskCentre: taskCentre,
      );
      await ctrl.initialize();
      addTearDown(ctrl.dispose);

      await ctrl.openWithApp(mountedVideo, '/Applications/IINA.app');
      ctrl.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();

      expect(library.checkedExternalEditIds, contains(mountedVideo.id));
      expect(
        ctrl.toasts.any((t) => t.message.contains('after external edit')),
        isTrue,
      );
    });
  });

  group('DriveGlassApp themeMode persistence wiring', () {
    testWidgets(
      'DriveGlassApp adopts persisted UiPreferences.themeMode when themeMode arg is omitted',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final lib = FakeDriveLibraryService(
          initialUiPreferences: const UiPreferences(
            themeMode: AppThemeMode.light,
          ),
        );
        final host = FakeHostPlatformBridge();
        final mount = FakeMountController();
        addTearDown(() async {
          await lib.dispose();
          await host.dispose();
        });

        await tester.pumpWidget(
          DriveGlassApp(
            libraryService: lib,
            hostBridge: host,
            mountController: mount,
          ),
        );
        await tester.pumpAndSettle();

        final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(app.themeMode, ThemeMode.light);
      },
    );
  });
}
