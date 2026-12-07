import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/duplicate_finder.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../data/fake_drive.dart';
import 'fakes.dart';

const String _folderMime = 'application/vnd.google-apps.folder';

/// Fake library service that routes Phase 7 background tasks onto the real
/// [TaskCentre] so UI acceptance tests verify end-to-end TaskCentre queuing.
class _TaskCentreAwareFakeLibrary extends FakeDriveLibraryService {
  _TaskCentreAwareFakeLibrary({required this.centre, super.videos});

  final TaskCentre centre;
  bool failCandidateSampling = false;
  void Function(bool Function()?)? onCandidateSampling;

  @override
  Future<TaskRecord> queueDuplicateHashVerification(
    List<String> fileIds, {
    TaskClass cls = TaskClass.maintenance,
    int priority = 0,
  }) async {
    queuedHashVerifications.add(List<String>.of(fileIds));
    return enqueueContentHashVerification(
      centre,
      fileIds,
      cls: cls,
      priority: priority,
    );
  }

  @override
  Future<List<ThumbnailCandidate>> extractThumbnailCandidates(
    String fileId, {
    List<double> positions = const <double>[0.1, 0.25, 0.5, 0.75, 0.9],
    bool Function()? isCancelled,
  }) async {
    onCandidateSampling?.call(isCancelled);
    if (failCandidateSampling) return const <ThumbnailCandidate>[];
    return super.extractThumbnailCandidates(
      fileId,
      positions: positions,
      isCancelled: isCancelled,
    );
  }
}

class _NoopRunner implements TaskRunner {
  _NoopRunner(this.kind);
  @override
  final String kind;
  final List<TaskRecord> ran = <TaskRecord>[];

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    ran.add(t);
    ctx.progress(1.0);
  }

  @override
  Future<void> cancel(TaskRecord t) async {}

  @override
  Future<TaskState> reattach(TaskRecord t) async => TaskState.cancelled;
}

void main() {
  Future<
    ({
      Directory tmp,
      Database db,
      FakeDrive fakeDrive,
      OperationJournal journal,
      FileOperationsService fileOps,
      TaskCentre centre,
      _NoopRunner hashRunner,
      _TaskCentreAwareFakeLibrary library,
      FakeHostPlatformBridge host,
      FakeMountController mount,
      GalleryController controller,
    })
  >
  pumpAcceptanceApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final tmp = Directory.systemTemp.createTempSync('dg_p7_ui_accept_');
    final db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    ensureLibrarySchema(db);
    upsertMeta(db, {
      'root_id': 'root',
      'last_sync': '2026-11-27T05:15:00Z',
      'last_full_sync': '1764220500',
    });
    upsertFolders(db, const <Map<String, Object?>>[
      {
        'id': 'folder_trips',
        'name': 'Trips',
        'parent_id': 'root',
        'rel_path': 'Trips',
        'in_my_drive': 1,
      },
      {
        'id': 'folder_empty',
        'name': 'Old_Empty_Folder',
        'parent_id': 'root',
        'rel_path': 'Old_Empty_Folder',
        'in_my_drive': 1,
      },
    ]);
    upsertFiles(db, const <Map<String, Object?>>[
      {
        'id': 'dup_keep',
        'name': 'Vacation_Master.mp4',
        'parent_id': 'root',
        'rel_path': 'Vacation_Master.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 80 * 1024 * 1024,
        'modified_time': '2026-01-10T10:00:00Z',
        'duration_ms': 60000,
        'width': 3840,
        'height': 2160,
        'md5': 'abc999',
        'shared': 1,
      },
      {
        'id': 'dup_copy',
        'name': 'Vacation_Master_copy.mp4',
        'parent_id': 'folder_trips',
        'rel_path': 'Trips/Vacation_Master_copy.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 80 * 1024 * 1024,
        'modified_time': '2026-02-10T10:00:00Z',
        'duration_ms': 60000,
        'width': 3840,
        'height': 2160,
        'md5': 'abc999',
      },
    ]);

    final fakeDrive = FakeDrive()
      ..storageQuota = <String, Object?>{
        'limit': '${200 * 1024 * 1024 * 1024}', // 200 GiB
        'usage': '${85 * 1024 * 1024 * 1024}', // 85 GiB
        'usageInDrive': '${80 * 1024 * 1024 * 1024}',
        'usageInDriveTrash': '${5 * 1024 * 1024 * 1024}',
      }
      ..items['folder_trips'] = FakeItem(name: 'Trips', mimeType: _folderMime)
      ..items['folder_empty'] = FakeItem(
        name: 'Old_Empty_Folder',
        mimeType: _folderMime,
      )
      ..items['dup_keep'] = FakeItem(
        name: 'Vacation_Master.mp4',
        parents: ['root'],
      )
      ..items['dup_copy'] = FakeItem(
        name: 'Vacation_Master_copy.mp4',
        parents: ['folder_trips'],
      );

    final api = DriveApiClient(
      tokens: fakeDrive.tokens(tmp),
      gate: SpyGate(),
      client: fakeDrive.client,
    );
    final opRunner = FileOpRunner();
    final hashRunner = _NoopRunner(contentHashKind);
    final centre = TaskCentre(runners: <TaskRunner>[opRunner, hashRunner]);
    final journal = OperationJournal(db);
    final fileOps = FileOperationsService(
      db: db,
      journal: journal,
      drive: api,
      tasks: centre,
      runner: opRunner,
      onIndexChanged: () {},
      kickSync: () async => true,
    );

    const keepFile = DriveFile(
      id: 'dup_keep',
      name: 'Vacation_Master.mp4',
      parentId: 'root',
      relPath: 'Vacation_Master.mp4',
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: 80 * 1024 * 1024,
      modifiedTime: '2026-01-10T10:00:00Z',
      durationMs: 60000,
      width: 3840,
      height: 2160,
      thumbStatus: 'ok',
      lastOpened: 0,
      md5: 'abc999',
      shared: true,
      thumbScore: 0.14,
    );
    const dupFile = DriveFile(
      id: 'dup_copy',
      name: 'Vacation_Master_copy.mp4',
      parentId: 'folder_trips',
      relPath: 'Trips/Vacation_Master_copy.mp4',
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: 80 * 1024 * 1024,
      modifiedTime: '2026-02-10T10:00:00Z',
      durationMs: 60000,
      width: 3840,
      height: 2160,
      thumbStatus: 'ok',
      lastOpened: 0,
      md5: 'abc999',
    );
    const probA = DriveFile(
      id: 'prob_a',
      name: 'Raw_Clip.mov',
      parentId: 'root',
      relPath: 'Raw_Clip.mov',
      inMyDrive: true,
      mimeType: 'video/quicktime',
      size: 40 * 1024 * 1024,
      modifiedTime: '2026-03-01T10:00:00Z',
      durationMs: 45000,
      width: 1920,
      height: 1080,
      thumbStatus: 'ok',
      lastOpened: 0,
    );
    const probB = DriveFile(
      id: 'prob_b',
      name: 'Raw_Clip (1).mov',
      parentId: 'folder_trips',
      relPath: 'Trips/Raw_Clip (1).mov',
      inMyDrive: true,
      mimeType: 'video/quicktime',
      size: 40 * 1024 * 1024,
      modifiedTime: '2026-03-05T10:00:00Z',
      durationMs: 45000,
      width: 1920,
      height: 1080,
      thumbStatus: 'ok',
      lastOpened: 0,
    );
    const visA = DriveFile(
      id: 'vis_a',
      name: 'Beach_4K.mp4',
      parentId: 'root',
      relPath: 'Beach_4K.mp4',
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: 90 * 1024 * 1024,
      modifiedTime: '2026-04-01T10:00:00Z',
      durationMs: 30000,
      width: 3840,
      height: 2160,
      thumbStatus: 'ok',
      lastOpened: 0,
      phash: 0x1111111111111110,
    );
    const visB = DriveFile(
      id: 'vis_b',
      name: 'Beach_720p.mp4',
      parentId: 'folder_trips',
      relPath: 'Trips/Beach_720p.mp4',
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: 18 * 1024 * 1024,
      modifiedTime: '2026-04-02T10:00:00Z',
      durationMs: 30000,
      width: 1280,
      height: 720,
      thumbStatus: 'ok',
      lastOpened: 0,
      phash: 0x1111111111111113,
    );

    final lib = _TaskCentreAwareFakeLibrary(
      centre: centre,
      videos: const <DriveFile>[keepFile, dupFile, probA, probB, visA, visB],
    );
    final quota = (await tester.runAsync(api.getStorageQuota))!;
    fakeDrive.log.clear(); // Baseline after initial quota load.
    lib.driveQuota = quota;
    lib.duplicateScanOverride = const DuplicateScanResult(
      groups: <DuplicateGroup>[
        DuplicateGroup(
          id: 'g_confirmed',
          confidence: DuplicateConfidence.confirmedIdentical,
          files: <DriveFile>[keepFile, dupFile],
          recommendedKeeperId: 'dup_keep',
          keeperReason: 'Shared with others',
          reclaimableBytes: 80 * 1024 * 1024,
          matchReason: 'Matching MD5 checksum',
          checksumVerified: true,
        ),
        DuplicateGroup(
          id: 'g_probable',
          confidence: DuplicateConfidence.probable,
          files: <DriveFile>[probA, probB],
          recommendedKeeperId: 'prob_a',
          keeperReason: 'Oldest copy',
          reclaimableBytes: 40 * 1024 * 1024,
          matchReason: 'Same size, media specs & similar name',
        ),
        DuplicateGroup(
          id: 'g_visual',
          confidence: DuplicateConfidence.visuallySimilar,
          files: <DriveFile>[visA, visB],
          recommendedKeeperId: 'vis_a',
          keeperReason: 'Oldest copy',
          reclaimableBytes: 18 * 1024 * 1024,
          matchReason: 'Visually similar (Hamming distance 2)',
          hammingDistance: 2,
        ),
      ],
      totalReclaimableBytes: 138 * 1024 * 1024,
      scannedFiles: 5000,
      elapsedMs: 145,
      lastSync: '2026-11-27T05:15:00Z',
    );
    lib.cleanupOverride = CleanupReport(
      suggestions: const <CleanupSuggestion>[
        CleanupSuggestion(
          id: 'cleanup_empty_folders',
          category: CleanupCategory.emptyFolders,
          title: 'Empty folders (1)',
          reason: 'Contains no files or subfolders.',
          reclaimableBytes: 0,
          totalBytes: 0,
          itemCount: 1,
          isInformationalOnly: false,
          canMoveToTrash: true,
          targetFileIds: <String>['folder_empty'],
        ),
        CleanupSuggestion(
          id: 'info_largest_files',
          category: CleanupCategory.largestFiles,
          title: 'Largest files',
          reason: 'Informational overview.',
          reclaimableBytes: 0,
          totalBytes: 90 * 1024 * 1024,
          itemCount: 1,
          isInformationalOnly: true,
        ),
      ],
      duplicates: lib.duplicateScanOverride!,
      emptyFolders: const <DriveFolder>[
        DriveFolder(
          id: 'folder_empty',
          name: 'Old_Empty_Folder',
          parentId: 'root',
          relPath: 'Old_Empty_Folder',
          directCount: 0,
          totalCount: 0,
        ),
      ],
      driveTrashBytes: 5 * 1024 * 1024 * 1024,
      driveTrashCount: 3,
      vfsCacheBytes: 64 * 1024 * 1024,
      thumbnailCacheBytes: 12 * 1024 * 1024,
      thumbnailCacheFiles: 25,
      orphanedThumbnailBytes: 0,
      orphanedThumbnailFiles: 0,
      largestFiles: const <DriveFile>[visA],
      oldestFiles: const <DriveFile>[keepFile],
      totalReclaimableBytes: 214 * 1024 * 1024,
      lastSync: '2026-11-27T05:15:00Z',
      elapsedMs: 18,
    );
    lib.snapshots
      ..clear()
      ..addAll(<StorageSnapshot>[
        StorageSnapshot(
          id: 1,
          createdAt: DateTime.utc(2026, 11, 25),
          label: '2026-11-25',
          totalBytes: 78 * 1024 * 1024 * 1024,
          totalFiles: 4990,
        ),
        StorageSnapshot(
          id: 2,
          createdAt: DateTime.utc(2026, 11, 26),
          label: '2026-11-26',
          totalBytes: 80 * 1024 * 1024 * 1024,
          totalFiles: 5000,
        ),
      ]);

    final host = FakeHostPlatformBridge();
    final mount = FakeMountController();
    final controller = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: mount,
      taskCentre: centre,
      createFileServices: () => (ops: fileOps, uploads: null, drive: api),
      chooseCustomThumbnailImage: () async => '/tmp/custom.jpg',
    );

    addTearDown(() async {
      // controller.dispose() disposes fileOps.
      controller.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
      db.close();
      tmp.deleteSync(recursive: true);
    });

    unawaited(controller.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: MotionScope(
          child: DriveGlassShell(controller: controller, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();

    return (
      tmp: tmp,
      db: db,
      fakeDrive: fakeDrive,
      journal: journal,
      fileOps: fileOps,
      centre: centre,
      hashRunner: hashRunner,
      library: lib,
      host: host,
      mount: mount,
      controller: controller,
    );
  }

  testWidgets(
    'Duplicates flow: shows all 3 confidence labels, queues hash check on TaskCentre, requires named confirmation, trashes via FileOperationsService + OperationJournal, and undoes',
    (tester) async {
      final env = await pumpAcceptanceApp(tester);

      // Navigate to Duplicates — zero Drive syncs or mutations.
      await tester.tap(find.byKey(const Key('nav_duplicates')));
      await tester.pumpAndSettle();
      expect(env.library.startSyncCalls, 0);
      expect(env.fakeDrive.log, isEmpty);
      expect(find.byKey(const Key('duplicates_freshness')), findsOneWidget);

      // All 3 confidence filter chips are present with counts.
      expect(find.text('Confirmed Identical (1)'), findsOneWidget);
      expect(find.text('Probable (1)'), findsOneWidget);
      expect(find.text('Visually Similar (1)'), findsOneWidget);

      // Queue opt-in content hash check on Probable group -> runs on TaskCentre.
      await tester.tap(find.byKey(const Key('dup_filter_probable')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('dup_verify_hash_g_probable')));
      await tester.pumpAndSettle();
      expect(env.hashRunner.ran, hasLength(1));
      expect(env.hashRunner.ran.single.kind, contentHashKind);
      expect(env.hashRunner.ran.single.cls, TaskClass.maintenance);

      // Switch to Confirmed Identical and open Trash confirmation dialog.
      await tester.tap(find.byKey(const Key('dup_filter_confirmedIdentical')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('dup_trash_group_g_confirmed')));
      await tester.pumpAndSettle();

      // Confirmation explicitly names the file to trash; cancelling does nothing.
      expect(find.byKey(const Key('trash_confirm_dialog')), findsOneWidget);
      expect(
        find.byKey(const Key('trash_confirm_item_dup_copy')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('trash_confirm_item_dup_keep')),
        findsNothing,
      );
      expect(env.fakeDrive.log, isEmpty);

      await tester.tap(find.byKey(const Key('trash_confirm_cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('trash_confirm_dialog')), findsNothing);
      expect(env.fakeDrive.log, isEmpty);
      expect(env.fakeDrive.items['dup_copy']!.trashed, isFalse);

      // Re-open and confirm -> FileOperationsService.trash -> PATCH trashed:true + OperationJournal.
      await tester.tap(find.byKey(const Key('dup_trash_group_g_confirmed')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('trash_confirm_submit')));
      await tester.pumpAndSettle();

      expect(env.fakeDrive.log.any((r) => r.method == 'DELETE'), isFalse);
      final patch = env.fakeDrive.log.where((r) => r.method == 'PATCH').single;
      expect(jsonDecode(patch.body), <String, Object?>{'trashed': true});
      expect(env.fakeDrive.items['dup_copy']!.trashed, isTrue);
      expect(env.fakeDrive.items['dup_keep']!.trashed, isFalse);
      expect(env.fileOps.canUndo, isTrue);
      final journalRows = env.db.select(
        "SELECT kind, file_id, state FROM operations WHERE file_id = 'dup_copy'",
      );
      expect(journalRows, hasLength(1));
      expect(journalRows.single['kind'], 'trash');
      expect(journalRows.single['state'], 'done');

      // Tap Undo on the toast -> restores dup_copy in FakeDrive & SQLite.
      expect(find.text('Undo'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(env.fakeDrive.items['dup_copy']!.trashed, isFalse);
      expect(
        env.db
            .select("SELECT trashed FROM files WHERE id = 'dup_copy'")
            .single['trashed'],
        0,
      );
    },
  );

  testWidgets(
    'Analytics & Cleanup never call Drive sync/list, show freshness, match FakeDrive quota, and gate empty-folder trash behind named confirmation',
    (tester) async {
      final env = await pumpAcceptanceApp(tester);

      // Open Analytics from sidebar quota meter.
      expect(find.textContaining('85.0 GB / 200 GB'), findsOneWidget);
      await tester.tap(find.byKey(const Key('sidebar_storage_meter')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('workspace_analytics_view')), findsOneWidget);
      expect(find.byKey(const Key('analytics_freshness')), findsOneWidget);
      expect(find.byKey(const Key('analytics_sync_now')), findsOneWidget);
      expect(find.byKey(const Key('analytics_quota_headline')), findsOneWidget);
      expect(find.textContaining('85.0 GB of 200 GB'), findsOneWidget);
      expect(find.byKey(const Key('analytics_monthly_caveat')), findsOneWidget);
      expect(env.library.startSyncCalls, 0);
      expect(env.fakeDrive.log, isEmpty);

      // Open Smart Cleanup — zero Drive syncs/rescans.
      await tester.tap(find.byKey(const Key('nav_cleanup')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('workspace_cleanup_view')), findsOneWidget);
      expect(find.byKey(const Key('cleanup_freshness')), findsOneWidget);
      expect(env.library.startSyncCalls, 0);
      expect(env.fakeDrive.log, isEmpty);

      // Largest & Oldest cards are strictly informational-only (no Trash/Delete button).
      expect(find.byKey(const Key('cleanup_info_disclaimer')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('cleanup_largest_card')),
          matching: find.textContaining('Trash'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('cleanup_oldest_card')),
          matching: find.textContaining('Trash'),
        ),
        findsNothing,
      );

      // Empty folder trash requires explicit confirmation naming Old_Empty_Folder.
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('cleanup_trash_empty_folders'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cleanup_trash_empty_folders')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('trash_confirm_dialog')), findsOneWidget);
      expect(
        find.byKey(const Key('trash_confirm_item_folder_empty')),
        findsOneWidget,
      );
      expect(env.fakeDrive.items['folder_empty']!.trashed, isFalse);

      await tester.tap(find.byKey(const Key('trash_confirm_submit')));
      await tester.pumpAndSettle();

      expect(env.fakeDrive.log.any((r) => r.method == 'DELETE'), isFalse);
      expect(env.fakeDrive.items['folder_empty']!.trashed, isTrue);
      expect(env.fileOps.canUndo, isTrue);
    },
  );

  testWidgets(
    'CustomThumbnailSheet shows bad quality score and falls back cleanly when frame sampling fails',
    (tester) async {
      final env = await pumpAcceptanceApp(tester);
      env.library.failCandidateSampling = true;
      bool Function()? isSamplingCancelled;
      env.library.onCandidateSampling = (isCancelled) {
        isSamplingCancelled = isCancelled;
      };

      // Select dup_keep (thumbScore = 0.14 -> Low quality) and open Choose Thumbnail….
      // The docked details panel narrows the grid, so it sits below the fold.
      await tester.scrollUntilVisible(
        find.byKey(const Key('video_card_dup_keep')),
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('gallery_scroll_view')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('video_card_dup_keep')));
      env.controller.showDetails();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('details_choose_thumbnail')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('custom_thumbnail_sheet')), findsOneWidget);
      expect(find.text('14 / 100'), findsOneWidget);
      expect(find.text('Low quality'), findsOneWidget);

      // Sampling failure shows fallback status message instead of crashing or overwriting.
      await tester.tap(find.byKey(const Key('thumb_sample_frames')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('thumb_status_message')), findsOneWidget);
      expect(find.textContaining('using Drive thumbnail'), findsOneWidget);
      expect(env.library.customThumbnailCalls, isEmpty);
      expect(isSamplingCancelled!(), isFalse);

      await tester.tap(find.byKey(const Key('custom_thumb_close')));
      // The outgoing sheet has yet to unmount, so mounted alone is insufficient.
      expect(isSamplingCancelled!(), isTrue);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('custom_thumbnail_sheet')), findsNothing);
    },
  );
}
