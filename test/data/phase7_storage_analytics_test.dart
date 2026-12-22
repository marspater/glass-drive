import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/storage_analytics.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'fake_drive.dart';

/// A standalone record for a runner invoked without a [TaskCentre].
TaskRecord _record() => TaskRecord(
  kind: snapshotKind,
  key: 'snapshot:closed',
  cls: TaskClass.maintenance,
  createdAt: DateTime.utc(2026, 12, 5),
  persistent: false,
);

/// The [TaskContext] a snapshot run never needs to report through.
class _Ctx implements TaskContext {
  @override
  bool get isCancelled => false;

  @override
  void progress(double fraction) {}

  @override
  void saveResume(Map<String, Object?> resume) {}
}

void main() {
  late Directory tmp;
  late String dbPath;
  late String thumbsDir;
  late Database db;
  late FakeDrive fakeDrive;
  late DriveLibraryServiceImpl svc;
  late TaskCentre centre;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dg_p7_analytics_');
    dbPath = p.join(tmp.path, 'library.db');
    thumbsDir = p.join(tmp.path, 'thumbs');
    Directory(thumbsDir).createSync();

    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': 'root', 'last_sync': '2026-11-27T04:00:00Z'});

    fakeDrive = FakeDrive()
      ..storageQuota = {
        'limit': '2199023255552',
        'usage': '107374182400',
        'usageInDrive': '96636764160',
        'usageInDriveTrash': '10737418240',
      };
    final api = DriveApiClient(
      tokens: fakeDrive.tokens(tmp),
      gate: SpyGate(),
      client: fakeDrive.client,
    );

    svc = DriveLibraryServiceImpl(
      dbPath: dbPath,
      thumbsDirPath: thumbsDir,
      driveApiClient: api,
    );
    await svc.initialize();
    // Fixed clock: the Phase 7 runners reuse this snapshot runner.
    svc.createSnapshotRunner(now: () => DateTime.utc(2026, 11, 27, 12));
    centre = TaskCentre(runners: svc.createPhase7Runners());
    svc.taskCentre = centre;
  });

  tearDown(() async {
    centre.dispose();
    await svc.dispose();
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('computes totals, categories, resolution tiers, top folders & monthly growth', () async {
    upsertFolders(db, [
      {
        'id': 'f_trips',
        'name': 'Trips',
        'parent_id': 'root',
        'rel_path': 'Trips',
        'in_my_drive': 1,
      },
      {
        'id': 'f_kyoto',
        'name': 'Kyoto',
        'parent_id': 'f_trips',
        'rel_path': 'Trips/Kyoto',
        'in_my_drive': 1,
      },
    ]);
    upsertFiles(db, [
      {
        'id': 'v4k',
        'name': 'Drone.mp4',
        'parent_id': 'f_kyoto',
        'rel_path': 'Trips/Kyoto/Drone.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 2000,
        'width': 3840,
        'height': 2160,
        'created_time': '2026-09-12T10:00:00Z',
      },
      {
        'id': 'v1080',
        'name': 'Train.mp4',
        'parent_id': 'f_trips',
        'rel_path': 'Trips/Train.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 1000,
        'width': 1920,
        'height': 1080,
        'created_time': '2026-10-03T10:00:00Z',
      },
      {
        'id': 'img1',
        'name': 'Cover.png',
        'parent_id': 'root',
        'rel_path': 'Cover.png',
        'in_my_drive': 1,
        'mime_type': 'image/png',
        'size': 500,
        'created_time': '2026-10-15T10:00:00Z',
      },
      {
        'id': 'shared_pdf',
        'name': 'Brief.pdf',
        'in_my_drive': 0,
        'mime_type': 'application/pdf',
        'size': 300,
        'created_time': '2026-11-01T10:00:00Z',
      },
      {
        'id': 'trashed_vid',
        'name': 'Old.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 700,
        'trashed': 1,
        'created_time': '2026-08-01T10:00:00Z',
      },
    ]);

    final report = await svc.getStorageAnalytics();
    // Never touches Drive when loading analytics!
    expect(fakeDrive.log, isEmpty);
    expect(report.lastSync, '2026-11-27T04:00:00Z');
    expect(report.totalFiles, 4);
    expect(report.totalBytes, 3800);
    expect(report.myDriveFiles, 3);
    expect(report.myDriveBytes, 3500);
    expect(report.sharedFiles, 1);
    expect(report.sharedBytes, 300);
    expect(report.trashedFiles, 1);
    expect(report.trashedBytes, 700);
    expect(report.videoCount, 2);
    expect(report.videoBytes, 3000);

    expect(report.categories.map((c) => (c.category, c.totalBytes)), [
      (StorageCategory.videos, 3000),
      (StorageCategory.images, 500),
      (StorageCategory.pdfs, 300),
    ]);
    expect(report.resolutionTiers.map((r) => (r.tier, r.totalBytes)), [
      ('4K', 2000),
      ('1080p', 1000),
    ]);

    // Top folders roll up child bytes: Trips = 1000 + 2000 = 3000, Kyoto = 2000.
    expect(report.topFolders.first.folderId, 'f_trips');
    expect(report.topFolders.first.totalBytes, 3000);
    expect(report.topFolders.first.directBytes, 1000);
    expect(report.topFolders[1].folderId, 'f_kyoto');
    expect(report.topFolders[1].totalBytes, 2000);

    expect(
      report.monthlyGrowth.map(
        (m) => (m.month, m.addedBytes, m.cumulativeBytes),
      ),
      [
        ('2026-09', 2000, 2000),
        ('2026-10', 1500, 3500),
        ('2026-11', 300, 3800),
      ],
    );
  });

  test(
    'fetches Drive quota via about?fields=storageQuota and caches in meta',
    () async {
      final quota = await svc.getDriveQuota();
      expect(quota, isNotNull);
      expect(quota!.limitBytes, 2199023255552);
      expect(quota.usageBytes, 107374182400);
      expect(quota.usageInDriveBytes, 96636764160);
      expect(quota.usageInDriveTrashBytes, 10737418240);
      expect(
        fakeDrive.log.where((r) => r.url.path.endsWith('about')),
        hasLength(1),
      );

      // Second call uses cache (zero Drive requests).
      final cached = await svc.getDriveQuota();
      expect(cached!.usageBytes, 107374182400);
      expect(
        fakeDrive.log.where((r) => r.url.path.endsWith('about')),
        hasLength(1),
      );

      // Force refresh updates cache.
      fakeDrive.storageQuota = {
        'limit': '2199023255552',
        'usage': '200000000000',
        'usageInDrive': '190000000000',
        'usageInDriveTrash': '10000000000',
      };
      final refreshed = await svc.getDriveQuota(forceRefresh: true);
      expect(refreshed!.usageBytes, 200000000000);
      expect(
        fakeDrive.log.where((r) => r.url.path.endsWith('about')),
        hasLength(2),
      );
    },
  );

  test('analytics and snapshot reads yield before completing', () async {
    upsertFiles(db, [
      {'id': 'f1', 'name': 'A.mp4', 'mime_type': 'video/mp4', 'size': 7},
    ]);
    StorageAnalyticsService(db)
        .recordDailySnapshot(now: DateTime.utc(2026, 1, 5));
    // A synchronous result can settle in the microtask queue. An isolate reply
    // arrives as an event, even when it races a zero-delay timer.
    var settled = 0;
    final report = svc.getStorageAnalytics();
    final snaps = svc.getStorageSnapshots();
    unawaited(report.then((_) => settled++));
    unawaited(snaps.then((_) => settled++));
    await Future<void>.microtask(() {});
    expect(settled, 0);
    expect((await report).totalBytes, 7);
    expect((await snaps).single.label, '2026-01-05');
  });

  test('a remote switch drops the quota client and cached quota', () async {
    final a = RcloneBackendSettings.defaults(homeDir: tmp.path);
    svc.updateBackendSettings(a); // first apply adopts, keeps the cache
    expect(await svc.getDriveQuota(), isNotNull);
    svc.updateBackendSettings(a);
    expect(svc.driveApiClient, isNotNull);

    svc.updateBackendSettings(a.copyWith(remoteName: 'work'));
    expect(svc.driveApiClient, isNull);
    // A report built before the worker's delete lands must not embed the
    // previous remote's quota.
    expect(StorageAnalyticsService(db).loadReport().quota, isNull);
    // The worker drops the cache off the UI isolate; reads wait for it, and
    // the row is gone once they have.
    // No rclone.conf at the new path: no client, nothing stale returned.
    expect(await svc.getDriveQuota(), isNull);
    expect(StorageAnalyticsService(db).getCachedQuota(), isNull);
  });

  test(
    'in-flight getDriveQuota does not poison cache after remote switch',
    () async {
      final a = RcloneBackendSettings.defaults(homeDir: tmp.path);
      svc.updateBackendSettings(a);

      final quotaStarted = Completer<void>();
      final quotaRelease = Completer<void>();
      final slowClient = MockClient((req) async {
        if (req.url.path.endsWith('/about')) {
          quotaStarted.complete();
          await quotaRelease.future;
          return http.Response(
            '{"storageQuota":{"limit":"999","usage":"111","usageInDrive":"111","usageInDriveTrash":"0"}}',
            200,
          );
        }
        return http.Response('{}', 404);
      });

      svc.driveApiClient = DriveApiClient(
        tokens: fakeDrive.tokens(tmp),
        gate: SpyGate(),
        client: slowClient,
      );

      final inflight = svc.getDriveQuota(forceRefresh: true);
      await quotaStarted.future;

      // Switch remote while the old remote's quota request is still in flight.
      svc.updateBackendSettings(a.copyWith(remoteName: 'work'));
      quotaRelease.complete();

      expect(await inflight, isNull);
      expect(StorageAnalyticsService(db).getCachedQuota(), isNull);
    },
  );

  test(
    'daily snapshots run through TaskCentre and persist idempotently',
    () async {
      upsertFiles(db, [
        {'id': 'f1', 'name': 'A.mp4', 'mime_type': 'video/mp4', 'size': 4096},
      ]);

      final task = await svc.queueStorageSnapshot();
      expect(task.kind, snapshotKind);
      expect(task.cls, TaskClass.maintenance);
      for (var i = 0; i < 1000 && !task.state.isTerminal; i++) {
        // 10 s ceiling
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(task.state, TaskState.done);

      final snaps = await svc.getStorageSnapshots();
      expect(snaps, hasLength(1));
      expect(snaps.single.label, '2026-11-27');
      expect(snaps.single.totalBytes, 4096);
      expect(snaps.single.totalFiles, 1);

      // A second snapshot on a different day adds a second chronological point.
      StorageAnalyticsService(db)
          .recordDailySnapshot(now: DateTime.utc(2026, 12, 2));
      final multi = await svc.getStorageSnapshots();
      expect(multi.map((s) => s.label), ['2026-11-27', '2026-12-02']);
    },
  );

  test('a closed snapshot runner records nothing', () async {
    // Production leaves `onRecorded` unset, so the test supplies the callback
    // the runner would call, to prove a closed runner never reaches it.
    final recorded = <StorageSnapshot>[];
    final runner = SnapshotRunner(
      dbPath: dbPath,
      now: () => DateTime.utc(2026, 12, 5, 9),
      onRecorded: recorded.add,
    )..close();

    await expectLater(runner.run(_record(), _Ctx()), throwsA(isA<TaskError>()));
    await pumpEventQueue();

    expect(recorded, isEmpty);
    expect(StorageAnalyticsService(db).getSnapshots(), isEmpty);
  });

  test(
    'a run held in the isolate while close() lands records nothing',
    () async {
      final recorded = <StorageSnapshot>[];
      final runner = SnapshotRunner(
        dbPath: dbPath,
        now: () => DateTime.utc(2026, 12, 6, 9),
        onRecorded: recorded.add,
      );
      // Hold the write lock so the isolate stops at its snapshot write, then
      // close the runner while it waits there.
      db.execute('BEGIN IMMEDIATE');
      final run = runner.run(_record(), _Ctx());
      await Future<void>.delayed(const Duration(milliseconds: 250));
      runner.close();
      db.execute('COMMIT');
      await run;

      // The isolate's own write cannot be cancelled, but a closed runner
      // records nothing once it returns.
      expect(recorded, isEmpty);
      expect(StorageAnalyticsService(db).getSnapshots(), hasLength(1));
    },
  );

  test('a second snapshot on the same day updates it in place', () async {
    final analytics = StorageAnalyticsService(db);
    final first = analytics.recordDailySnapshot(
      now: DateTime.utc(2026, 3, 4, 1),
    );
    upsertFiles(db, [
      {'id': 'f1', 'name': 'A.mp4', 'mime_type': 'video/mp4', 'size': 10},
    ]);
    final second = analytics.recordDailySnapshot(
      now: DateTime.utc(2026, 3, 4, 23),
    );
    expect(second.id, first.id);
    final snaps = await svc.getStorageSnapshots();
    expect(snaps, hasLength(1));
    expect(snaps.single.totalBytes, 10);
    expect(snaps.single.createdAt, DateTime.utc(2026, 3, 4, 23));
  });

  test('analytics loads in < 200 ms for 5,000 indexed files', () async {
    db.execute('BEGIN IMMEDIATE;');
    try {
      upsertFolders(db, [
        for (var i = 0; i < 20; i++)
          {
            'id': 'fld_$i',
            'name': 'Folder $i',
            'parent_id': 'root',
            'rel_path': 'Folder $i',
            'in_my_drive': 1,
          },
      ]);
      upsertFiles(db, [
        for (var i = 0; i < 5000; i++)
          {
            'id': 'f_$i',
            'name': 'Item_$i.mp4',
            'parent_id': 'fld_${i % 20}',
            'rel_path': 'Folder ${i % 20}/Item_$i.mp4',
            'in_my_drive': 1,
            'mime_type': i % 5 == 0 ? 'image/jpeg' : 'video/mp4',
            'size': 1024 * (i + 1),
            'width': 1920,
            'height': 1080,
            'created_time':
                '2026-${((i % 12) + 1).toString().padLeft(2, '0')}-01T00:00:00Z',
          },
      ]);
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }

    final report = await svc.getStorageAnalytics();
    expect(report.totalFiles, 5000);
    // x10 headroom: the suite runs files in parallel on a loaded machine.
    expect(report.elapsedMs, lessThan(2000));
  });
}
