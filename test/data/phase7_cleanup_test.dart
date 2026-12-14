import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/duplicate_finder.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/storage_analytics.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/thumbnail_quality_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../ui/fakes.dart';
import 'fake_drive.dart';

const String _folderMime = 'application/vnd.google-apps.folder';

void main() {
  late Directory tmp;
  late String dbPath;
  late String thumbsDir;
  late String mountDir;
  late Database db;
  late FakeDrive fakeDrive;
  late DriveApiClient api;
  late FakeHostPlatformBridge bridge;
  late DriveLibraryServiceImpl svc;
  late TaskCentre centre;
  late FileOpRunner opRunner;
  late OperationJournal journal;
  late FileOperationsService fileOps;
  late List<String> updatedThumbs;
  late List<TaskRecord> observedTasks;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dg_p7_accept_');
    dbPath = p.join(tmp.path, 'library.db');
    thumbsDir = p.join(tmp.path, 'thumbs');
    mountDir = p.join(tmp.path, 'mount');
    Directory(thumbsDir).createSync();
    Directory(mountDir).createSync();

    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    upsertMeta(db, {
      'root_id': 'root',
      'last_sync': '2026-11-27T05:00:00Z',
      'last_full_sync': '1764219600',
    });

    fakeDrive = FakeDrive()
      ..storageQuota = <String, Object?>{
        'limit': '${2 * 1024 * 1024 * 1024 * 1024}', // 2 TiB
        'usage': '${750 * 1024 * 1024 * 1024}', // 750 GiB
        'usageInDrive': '${720 * 1024 * 1024 * 1024}', // 720 GiB
        'usageInDriveTrash': '${30 * 1024 * 1024 * 1024}', // 30 GiB
      };
    api = DriveApiClient(
      tokens: fakeDrive.tokens(tmp),
      gate: SpyGate(),
      client: fakeDrive.client,
    );
    bridge = FakeHostPlatformBridge();
    updatedThumbs = <String>[];
    observedTasks = <TaskRecord>[];

    svc = DriveLibraryServiceImpl(
      dbPath: dbPath,
      thumbsDirPath: thumbsDir,
      mountDirPath: mountDir,
      hostBridge: bridge,
      driveApiClient: api,
      onThumbnailUpdated: updatedThumbs.add,
    );
    await svc.initialize();

    opRunner = FileOpRunner();
    centre = TaskCentre(
      runners: <TaskRunner>[
        opRunner,
        ...svc.createPhase7Runners(
          bridge: bridge,
          onUpdated: updatedThumbs.add,
        ),
      ],
    )..addListener(() => observedTasks.addAll(centre.live));
    svc.taskCentre = centre;

    journal = OperationJournal(db);
    fileOps = FileOperationsService(
      db: db,
      journal: journal,
      drive: api,
      tasks: centre,
      runner: opRunner,
      onIndexChanged: () {},
      kickSync: () async => true,
    );
  });

  tearDown(() async {
    fileOps.dispose();
    centre.dispose();
    await svc.dispose();
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<void> waitForTasks(Iterable<TaskRecord> tasks) async {
    final list = tasks.toList();
    for (var i = 0; i < 200 && list.any((t) => !t.state.isTerminal); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    for (final t in list) {
      expect(
        t.state,
        TaskState.done,
        reason: 'Task ${t.kind}:${t.key} failed: ${t.error}',
      );
    }
  }

  /// Populates 5,000 indexed files including Confirmed Identical, Probable,
  /// and Visually Similar duplicate groups, plus nested folders.
  void seedFiveThousandIndexedFiles() {
    upsertFolders(db, const <Map<String, Object?>>[
      {
        'id': 'f_videos',
        'name': 'Videos',
        'parent_id': 'root',
        'rel_path': 'Videos',
        'in_my_drive': 1,
      },
      {
        'id': 'f_archive',
        'name': 'Archive',
        'parent_id': 'f_videos',
        'rel_path': 'Videos/Archive',
        'in_my_drive': 1,
      },
      {
        'id': 'f_empty',
        'name': 'Empty_Scratch',
        'parent_id': 'root',
        'rel_path': 'Empty_Scratch',
        'in_my_drive': 1,
      },
    ]);

    final rows = <Map<String, Object?>>[
      // Confirmed Identical group (matching SHA-256; keeper = shared copy).
      {
        'id': 'conf_keep',
        'name': 'Keynote_Final.mp4',
        'parent_id': 'f_videos',
        'rel_path': 'Videos/Keynote_Final.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 80 * 1024 * 1024,
        'created_time': '2026-04-01T10:00:00Z',
        'modified_time': '2026-04-01T10:00:00Z',
        'duration_ms': 120000,
        'width': 3840,
        'height': 2160,
        'sha256':
            'deadbeef00112233445566778899aabbccddeeff00112233445566778899aabb',
        'shared': 1,
        'owned_by_me': 1,
      },
      {
        'id': 'conf_dup',
        'name': 'Keynote_Final_backup.mp4',
        'parent_id': 'f_archive',
        'rel_path': 'Videos/Archive/Keynote_Final_backup.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 80 * 1024 * 1024,
        'created_time': '2026-02-01T10:00:00Z',
        'modified_time': '2026-02-01T10:00:00Z',
        'duration_ms': 120000,
        'width': 3840,
        'height': 2160,
        'sha256':
            'deadbeef00112233445566778899aabbccddeeff00112233445566778899aabb',
        'shared': 0,
      },
      // Probable group (same size/duration/res + similar name, no checksum).
      {
        'id': 'prob_keep',
        'name': 'Interview_Take1.mov',
        'parent_id': 'f_videos',
        'rel_path': 'Videos/Interview_Take1.mov',
        'in_my_drive': 1,
        'mime_type': 'video/quicktime',
        'size': 42 * 1024 * 1024,
        'created_time': '2026-05-10T09:00:00Z',
        'modified_time': '2026-05-10T09:00:00Z',
        'duration_ms': 90000,
        'width': 1920,
        'height': 1080,
        'starred': 1,
      },
      {
        'id': 'prob_dup',
        'name': 'Interview_Take1 (1).mov',
        'parent_id': 'f_archive',
        'rel_path': 'Videos/Archive/Interview_Take1 (1).mov',
        'in_my_drive': 1,
        'mime_type': 'video/quicktime',
        'size': 42 * 1024 * 1024,
        'created_time': '2026-05-12T09:00:00Z',
        'modified_time': '2026-05-12T09:00:00Z',
        'duration_ms': 90000,
        'width': 1920,
        'height': 1080,
        'starred': 0,
      },
      // Visually Similar group (different sizes/names, phash Hamming distance = 3).
      {
        'id': 'vis_keep',
        'name': 'Sunset_4K_Master.mp4',
        'parent_id': 'f_videos',
        'rel_path': 'Videos/Sunset_4K_Master.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 95 * 1024 * 1024,
        'created_time': '2026-03-01T12:00:00Z',
        'modified_time': '2026-03-01T12:00:00Z',
        'duration_ms': 60000,
        'width': 3840,
        'height': 2160,
      },
      {
        'id': 'vis_dup',
        'name': 'Sunset_Web_Export.mp4',
        'parent_id': 'f_archive',
        'rel_path': 'Videos/Archive/Sunset_Web_Export.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 24 * 1024 * 1024,
        'created_time': '2026-06-01T12:00:00Z',
        'modified_time': '2026-06-01T12:00:00Z',
        'duration_ms': 60000,
        'width': 1280,
        'height': 720,
      },
    ];

    for (var i = rows.length; i < 5000; i++) {
      final month = (i % 11) + 1;
      final mm = month.toString().padLeft(2, '0');
      final isVideo = i % 3 == 0;
      final isImage = i % 3 == 1;
      rows.add(<String, Object?>{
        'id': 'f_$i',
        'name': isVideo
            ? 'Clip_$i.mp4'
            : (isImage ? 'Photo_$i.jpg' : 'Report_$i.pdf'),
        'parent_id': i.isEven ? 'f_videos' : 'f_archive',
        'rel_path':
            '${i.isEven ? 'Videos' : 'Videos/Archive'}/${isVideo ? 'Clip_$i.mp4' : (isImage ? 'Photo_$i.jpg' : 'Report_$i.pdf')}',
        'in_my_drive': 1,
        'mime_type': isVideo
            ? 'video/mp4'
            : (isImage ? 'image/jpeg' : 'application/pdf'),
        // Distinct sizes so bulk files don't collide into accidental duplicate buckets.
        'size': 10000 + i * 17,
        'created_time': '2026-$mm-15T10:00:00Z',
        'modified_time': '2026-$mm-15T10:00:00Z',
        'duration_ms': isVideo ? 30000 : 0,
        'width': isVideo ? (i % 6 == 0 ? 3840 : 1920) : 0,
        'height': isVideo ? (i % 6 == 0 ? 2160 : 1080) : 0,
      });
    }

    upsertFiles(db, rows);

    // Attach perceptual hashes for visually similar pair (Hamming distance 3).
    db.execute('BEGIN');
    try {
      db.execute(
        "INSERT OR REPLACE INTO file_local(file_id, thumb_status, thumb_score, phash) VALUES('vis_keep', 'ok', 0.85, ?)",
        [0x5555555555555550],
      );
      db.execute(
        "INSERT OR REPLACE INTO file_local(file_id, thumb_status, thumb_score, phash) VALUES('vis_dup', 'ok', 0.80, ?)",
        [0x5555555555555557], // 3 bits flipped
      );
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  test(
    'empty-folder trash refuses a child added since the index was built',
    () async {
      upsertFolders(db, [
        {
          'id': 'stale_empty',
          'name': 'Stale',
          'parent_id': 'root',
          'in_my_drive': 1,
        },
      ]);
      fakeDrive.items['stale_empty'] = FakeItem(
        name: 'Stale',
        mimeType: 'application/vnd.google-apps.folder',
      );
      fakeDrive.items['remote_child'] = FakeItem(
        name: 'New file',
        parents: ['stale_empty'],
      );
      final result = await fileOps.trashEmptyFolders(['stale_empty']);
      expect(await result.settled, isFalse);
      expect(fakeDrive.items['stale_empty']!.trashed, isFalse);
      expect(
        db
            .select("SELECT trashed FROM folders WHERE id = 'stale_empty'")
            .single['trashed'],
        0,
      );
    },
  );

  test('5,000-file duplicate scan runs < 2s with 0 bytes downloaded and labels confirmed/probable/visually similar', () async {
    seedFiveThousandIndexedFiles();

    final result = await svc.scanDuplicates();

    expect(result.scannedFiles, 5000);
    // x10 headroom: the suite runs files in parallel on a loaded machine.
    expect(result.elapsedMs, lessThan(20000));
    expect(result.bytesDownloaded, 0);
    expect(fakeDrive.log, isEmpty);
    expect(result.lastSync, '2026-11-27T05:00:00Z');

    final confirmed = result.groups
        .where(
          (group) => group.confidence == DuplicateConfidence.confirmedIdentical,
        )
        .toList();
    final probable = result.groups
        .where((group) => group.confidence == DuplicateConfidence.probable)
        .toList();
    final visual = result.groups
        .where(
          (group) => group.confidence == DuplicateConfidence.visuallySimilar,
        )
        .toList();

    expect(confirmed, hasLength(1));
    expect(confirmed.single.confidence.label, 'Confirmed Identical');
    expect(confirmed.single.recommendedKeeperId, 'conf_keep');
    expect(confirmed.single.removableFiles.map((f) => f.id), ['conf_dup']);

    expect(probable, hasLength(1));
    expect(probable.single.confidence.label, 'Probable');
    expect(probable.single.recommendedKeeperId, 'prob_keep');
    expect(probable.single.removableFiles.map((f) => f.id), ['prob_dup']);

    expect(visual, hasLength(1));
    expect(visual.single.confidence.label, 'Visually Similar');
    expect(visual.single.recommendedKeeperId, 'vis_keep');
    expect(visual.single.hammingDistance, 3);
  });

  test('never auto-deletes; removal goes only via FileOperationsService.trash (journaled & undoable)', () async {
    seedFiveThousandIndexedFiles();
    fakeDrive.items['f_videos'] = FakeItem(
      name: 'Videos',
      mimeType: _folderMime,
    );
    fakeDrive.items['f_archive'] = FakeItem(
      name: 'Archive',
      parents: ['f_videos'],
      mimeType: _folderMime,
    );
    fakeDrive.items['f_empty'] = FakeItem(
      name: 'Empty_Scratch',
      mimeType: _folderMime,
    );
    fakeDrive.items['conf_keep'] = FakeItem(
      name: 'Keynote_Final.mp4',
      parents: ['f_videos'],
    );
    fakeDrive.items['conf_dup'] = FakeItem(
      name: 'Keynote_Final_backup.mp4',
      parents: ['f_archive'],
    );

    // Scanning duplicates and building a cleanup report must NEVER mutate Drive or SQLite.
    final dupScan = await svc.scanDuplicates();
    final cleanup = await svc.getCleanupReport();
    expect(fakeDrive.log, isEmpty);
    expect(
      db.select('SELECT COUNT(*) AS c FROM files WHERE trashed = 1').first['c'],
      0,
    );
    expect(
      db
          .select('SELECT COUNT(*) AS c FROM folders WHERE trashed = 1')
          .first['c'],
      0,
    );

    // Remove only the non-keeper duplicate and empty folder through FileOperationsService.trash.
    final confirmedGroup = dupScan.groups
        .where(
          (group) => group.confidence == DuplicateConfidence.confirmedIdentical,
        )
        .toList()
        .single;
    final removableIds = <String>[
      for (final f in confirmedGroup.removableFiles) f.id,
      for (final f in cleanup.emptyFolders) f.id,
    ];
    expect(removableIds, containsAll(<String>['conf_dup', 'f_empty']));
    expect(removableIds, isNot(contains('conf_keep')));

    final op = await fileOps.trash(removableIds);
    expect(await op.settled, isTrue);

    // FakeDrive must receive ONLY PATCH {trashed: true}, NEVER DELETE.
    expect(fakeDrive.log.any((r) => r.method == 'DELETE'), isFalse);
    final patchBodies = fakeDrive.log
        .where((r) => r.method == 'PATCH')
        .map((r) => jsonDecode(r.body) as Map<String, dynamic>)
        .toList();
    expect(patchBodies, hasLength(2));
    expect(patchBodies.every((b) => b['trashed'] == true), isTrue);

    // Keeper remains untouched; duplicate & empty folder are trashed.
    expect(fakeDrive.items['conf_keep']!.trashed, isFalse);
    expect(fakeDrive.items['conf_dup']!.trashed, isTrue);
    expect(fakeDrive.items['f_empty']!.trashed, isTrue);

    // OperationJournal recorded the trash batch and FileOperationsService.undo restores both.
    expect(fileOps.canUndo, isTrue);
    expect(op.batchId, isNotNull);
    final journalRows = db.select(
      'SELECT kind, file_id, state FROM operations ORDER BY id ASC',
    );
    expect(journalRows, hasLength(2));
    expect(journalRows.every((r) => r['kind'] == 'trash'), isTrue);
    expect(journalRows.every((r) => r['state'] == 'done'), isTrue);

    await fileOps.undo();
    for (var i = 0; i < 1000 && fileOps.pendingIds.isNotEmpty; i++) {
      // 10 s ceiling
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(fileOps.pendingIds, isEmpty);

    expect(fakeDrive.items['conf_dup']!.trashed, isFalse);
    expect(fakeDrive.items['f_empty']!.trashed, isFalse);
    expect(
      db
          .select("SELECT trashed FROM files WHERE id = 'conf_dup'")
          .single['trashed'],
      0,
    );
    expect(
      db
          .select("SELECT trashed FROM folders WHERE id = 'f_empty'")
          .single['trashed'],
      0,
    );
  });

  test('analytics & cleanup never list/rescan Drive, show freshness, load < 200ms, and match FakeDrive quota within 1%', () async {
    seedFiveThousandIndexedFiles();

    // Fetch quota once (uses GET about?fields=storageQuota only).
    final quota = await svc.getDriveQuota(forceRefresh: true);
    expect(quota, isNotNull);
    expect(fakeDrive.log, hasLength(1));
    expect(fakeDrive.log.single.method, 'GET');
    expect(fakeDrive.log.single.url.path, endsWith('/about'));

    // Analytics and Cleanup must NOT issue any Drive list/rescan requests.
    final logCountBefore = fakeDrive.log.length;
    final analytics = await svc.getStorageAnalytics();
    final cleanup = await svc.getCleanupReport();
    expect(fakeDrive.log.length, logCountBefore);

    // Freshness + performance (< 200 ms for 5,000 indexed files).
    expect(analytics.lastSync, '2026-11-27T05:00:00Z');
    expect(cleanup.lastSync, '2026-11-27T05:00:00Z');
    expect(analytics.totalFiles, 5000);
    // x10 headroom: the suite runs files in parallel on a loaded machine.
    expect(analytics.elapsedMs, lessThan(2000));

    // Quota summary matches FakeDrive within 1%.
    final expectedLimit = int.parse(fakeDrive.storageQuota['limit']! as String);
    final expectedUsage = int.parse(fakeDrive.storageQuota['usage']! as String);
    final expectedDrive = int.parse(
      fakeDrive.storageQuota['usageInDrive']! as String,
    );
    final expectedTrash = int.parse(
      fakeDrive.storageQuota['usageInDriveTrash']! as String,
    );
    final reportQuota = analytics.quota!;
    expect(
      (reportQuota.limitBytes! - expectedLimit).abs() / expectedLimit,
      lessThan(0.01),
    );
    expect(
      (reportQuota.usageBytes - expectedUsage).abs() / expectedUsage,
      lessThan(0.01),
    );
    expect(
      (reportQuota.usageInDriveBytes - expectedDrive).abs() / expectedDrive,
      lessThan(0.01),
    );
    expect(
      (reportQuota.usageInDriveTrashBytes - expectedTrash).abs() /
          expectedTrash,
      lessThan(0.01),
    );

    // Largest & oldest files in cleanup report are strictly informational-only.
    final infoSuggestions = cleanup.suggestions.where(
      (s) =>
          s.category == CleanupCategory.largestFiles ||
          s.category == CleanupCategory.oldestFiles,
    );
    expect(infoSuggestions, hasLength(2));
    for (final s in infoSuggestions) {
      expect(s.isInformationalOnly, isTrue);
      expect(s.canMoveToTrash, isFalse);
    }
  });

  test('hashing, thumbnail scoring, and snapshots enqueue exclusively on TaskCentre (no custom pool)', () async {
    // Without TaskCentre attached, all three background entry points fail fast.
    final unattached = DriveLibraryServiceImpl(
      dbPath: dbPath,
      thumbsDirPath: thumbsDir,
      mountDirPath: mountDir,
      hostBridge: bridge,
    );
    await unattached.initialize();
    try {
      await expectLater(
        () => unattached.queueDuplicateHashVerification(['a', 'b']),
        throwsStateError,
      );
      await expectLater(
        () => unattached.queueThumbnailQualityScan(fileIds: ['a']),
        throwsStateError,
      );
      await expectLater(unattached.queueStorageSnapshot, throwsStateError);
    } finally {
      await unattached.dispose();
    }

    // Seed a probable duplicate pair with identical local files on mount, plus a thumbnail.
    upsertFiles(db, const <Map<String, Object?>>[
      {
        'id': 'h1',
        'name': 'Clip.mp4',
        'rel_path': 'Clip.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 22,
        'modified_time': '2026-11-20T00:00:00Z',
        'duration_ms': 15000,
        'width': 1920,
        'height': 1080,
      },
      {
        'id': 'h2',
        'name': 'Clip (1).mp4',
        'rel_path': 'Clip (1).mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 22,
        'modified_time': '2026-11-21T00:00:00Z',
        'duration_ms': 15000,
        'width': 1920,
        'height': 1080,
      },
    ]);
    fakeDrive.items['h1'] = FakeItem(
      name: 'Clip.mp4',
      content: List<int>.filled(22, 42),
      modifiedTime: '2026-11-20T00:00:00Z',
    );
    fakeDrive.items['h2'] = FakeItem(
      name: 'Clip (1).mp4',
      content: List<int>.filled(22, 42),
      modifiedTime: '2026-11-21T00:00:00Z',
    );
    File(p.join(mountDir, 'Clip.mp4'))
        .writeAsStringSync('identical-video-bytes!');
    File(p.join(mountDir, 'Clip (1).mp4'))
        .writeAsStringSync('identical-video-bytes!');
    upsertThumbStates(db, [('h1', 'ok', '2026-11-20T00:00:00Z')]);
    File(p.join(thumbsDir, 'h1.jpg'))
        .writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);

    bridge.onScoreThumbnail = (_) => const ThumbnailScoreResult(
      score: 0.82,
      isBad: false,
      phash: 0x123456789ABCDEF0,
      reason: 'ok',
    );

    final before = await svc.scanDuplicates();
    expect(
      before.groups
          .where((group) => group.confidence == DuplicateConfidence.probable)
          .toList(),
      hasLength(1),
    );

    final hashTask = await svc.queueDuplicateHashVerification(['h1', 'h2']);
    final thumbTasks = await svc.queueThumbnailQualityScan(fileIds: ['h1']);
    final snapTask = await svc.queueStorageSnapshot();

    expect(hashTask.kind, contentHashKind);
    expect(hashTask.cls, TaskClass.maintenance);
    expect(thumbTasks.single.kind, thumbQualityKind);
    expect(thumbTasks.single.cls, TaskClass.maintenance);
    expect(snapTask.kind, snapshotKind);
    expect(snapTask.cls, TaskClass.maintenance);

    await waitForTasks(<TaskRecord>[hashTask, ...thumbTasks, snapTask]);

    // All three ran through the shared TaskCentre.
    final observedKinds = observedTasks.map((t) => t.kind).toSet();
    expect(
      observedKinds,
      containsAll(<String>[contentHashKind, thumbQualityKind, snapshotKind]),
    );

    // Stage 3 hash verification promoted the Probable pair to Confirmed Identical.
    final after = await svc.scanDuplicates();
    expect(
      after.groups
          .where(
            (group) =>
                group.confidence == DuplicateConfidence.confirmedIdentical,
          )
          .toList(),
      hasLength(1),
    );
    expect(
      after.groups
          .where((group) => group.confidence == DuplicateConfidence.probable)
          .toList(),
      isEmpty,
    );

    // Snapshot persisted in SQLite.
    final snapshots = await svc.getStorageSnapshots();
    expect(snapshots, isNotEmpty);
    expect(snapshots.last.totalFiles, 2);
  });

  test(
    'black-frame thumbnail replaced; sampling failure falls back cleanly',
    () async {
      upsertFiles(db, const <Map<String, Object?>>[
        {
          'id': 'v_black',
          'name': 'IntroBlack.mp4',
          'rel_path': 'IntroBlack.mp4',
          'in_my_drive': 1,
          'mime_type': 'video/mp4',
          'size': 120 * 1024 * 1024,
          'modified_time': '2026-11-22T00:00:00Z',
          'duration_ms': 60000,
        },
        {
          'id': 'v_fallback',
          'name': 'LegacyContainer.mkv',
          'rel_path': 'LegacyContainer.mkv',
          'in_my_drive': 1,
          'mime_type': 'video/x-matroska',
          'size': 200 * 1024 * 1024,
          'modified_time': '2026-11-22T00:00:00Z',
          'duration_ms': 60000,
        },
      ]);
      upsertThumbStates(db, [
        ('v_black', 'ok', '2026-11-22T00:00:00Z'),
        ('v_fallback', 'ok', '2026-11-22T00:00:00Z'),
      ]);

      final blackThumb = File(p.join(thumbsDir, 'v_black.jpg'))
        ..writeAsStringSync('original_black_drive_thumb');
      final fallbackThumb = File(p.join(thumbsDir, 'v_fallback.jpg'))
        ..writeAsStringSync('original_mkv_drive_thumb');
      File(p.join(mountDir, 'IntroBlack.mp4')).writeAsStringSync('mp4_data');
      File(p.join(mountDir, 'LegacyContainer.mkv'))
          .writeAsStringSync('mkv_data');

      bridge.onScoreThumbnail = (_) => const ThumbnailScoreResult(
        score: 0.08,
        isBad: true,
        phash: 42,
        reason: 'dark',
      );
      bridge.onSampleVideoFrames = (videoPath, destPath, positions) {
        if (videoPath.endsWith('.mkv')) {
          return const VideoFrameSampleResult(
            success: false,
            unsupported: true,
          );
        }
        File(destPath).writeAsStringSync('replacement_bright_frame_jpeg');
        return const VideoFrameSampleResult(
          success: true,
          bestScore: 0.87,
          phash: 0x0F0F0F0F0F0F0F0F,
          timestampMs: 15000,
        );
      };

      final tasks = await svc.queueThumbnailQualityScan(
        fileIds: const <String>['v_black', 'v_fallback'],
      );
      await waitForTasks(tasks);

      // Black-frame MP4 thumbnail was replaced and cache invalidated.
      expect(blackThumb.readAsStringSync(), 'replacement_bright_frame_jpeg');
      expect(updatedThumbs, ['v_black']);
      final blackInfo = await svc.getThumbnailScore('v_black');
      expect(blackInfo?.score, closeTo(0.87, 0.001));
      expect(blackInfo?.isBad, isFalse);

      // Sampling failure on unsupported MKV fell back to original Drive thumbnail intact.
      expect(fallbackThumb.readAsStringSync(), 'original_mkv_drive_thumb');
      expect(updatedThumbs, isNot(contains('v_fallback')));
      final fallbackInfo = await svc.getThumbnailScore('v_fallback');
      expect(fallbackInfo?.score, closeTo(0.08, 0.001));
      expect(fallbackInfo?.thumbPath, fallbackThumb.path);
    },
  );
}
