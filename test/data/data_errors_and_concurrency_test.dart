import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/thumbnail_quality_runner.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../ui/fakes.dart' show FakeHostPlatformBridge;

class _FailingCancelRunner implements TaskRunner {
  bool cancelCalled = false;

  @override
  String get kind => 'failing_cancel';

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    await Completer<void>().future;
  }

  @override
  Future<void> cancel(TaskRecord t) async {
    cancelCalled = true;
    throw StateError('cancel failed');
  }

  @override
  Future<TaskState> reattach(TaskRecord t) async => TaskState.paused;
}

void main() {
  group('scanThumbsDirAsync & getLibraryStatsAsync', () {
    late Directory tmp;
    late String dbPath;
    late String thumbsDir;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('data_errors_test_');
      dbPath = p.join(tmp.path, 'library.db');
      thumbsDir = p.join(tmp.path, 'thumbs');
      Directory(thumbsDir).createSync(recursive: true);
    });

    tearDown(() {
      tmp.deleteSync(recursive: true);
    });

    test(
      'matches sync scanThumbsDir and ignores hidden/non-jpg files',
      () async {
        File(p.join(thumbsDir, 'a.jpg')).writeAsBytesSync([1, 2, 3]);
        File(p.join(thumbsDir, 'b.jpg')).writeAsBytesSync([4, 5, 6, 7]);
        File(p.join(thumbsDir, '.hidden.jpg')).writeAsBytesSync([8, 9]);
        File(p.join(thumbsDir, 'notes.txt')).writeAsStringSync('ignore');

        final syncScan = scanThumbsDir(thumbsDir);
        final asyncScan = await scanThumbsDirAsync(thumbsDir);

        expect(asyncScan.files, 2);
        expect(asyncScan.bytes, 7);
        expect(asyncScan, syncScan);
      },
    );

    test('returns zeroes when thumbs directory does not exist', () async {
      final missing = p.join(tmp.path, 'missing_thumbs');
      final scan = await scanThumbsDirAsync(missing);
      expect(scan, (files: 0, bytes: 0));
    });

    test('getLibraryStatsAsync matches synchronous getLibraryStats', () async {
      File(p.join(thumbsDir, 'thumb1.jpg'))
          .writeAsBytesSync(List.filled(12, 1));
      final db = LibraryDatabase(dbPath: dbPath, thumbsDirPath: thumbsDir);
      addTearDown(db.close);
      db.initialize();

      final syncStats = db.getLibraryStats();
      final asyncStats = await db.getLibraryStatsAsync();

      expect(asyncStats.thumbFiles, 1);
      expect(asyncStats.thumbDiskBytes, 12);
      expect(asyncStats.thumbFiles, syncStats.thumbFiles);
      expect(asyncStats.thumbDiskBytes, syncStats.thumbDiskBytes);
    });
  });

  group('LibraryDatabase corrupt JSON resilience', () {
    late Directory tmp;
    late LibraryDatabase db;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('db_corrupt_json_');
      db = LibraryDatabase(
        dbPath: p.join(tmp.path, 'library.db'),
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
      )..initialize();
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('returns safe defaults when persisted meta JSON is corrupt', () {
      final conn = openLibraryDatabase(p.join(tmp.path, 'library.db'));
      addTearDown(conn.close);
      conn.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES('recent_searches', '{not-json')",
      );
      conn.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES('view_prefs', '[1,2,3]')",
      );
      conn.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES('ui_preferences', '{broken')",
      );

      expect(db.getRecentSearches(), isEmpty);
      expect(db.getViewPrefs(), isEmpty);
      expect(db.getUiPreferences(), const UiPreferences());
    });

    test('returns empty rules when smart folder query JSON is corrupt', () {
      final conn = openLibraryDatabase(p.join(tmp.path, 'library.db'));
      addTearDown(conn.close);
      conn.execute(
        "INSERT INTO smart_folders(name, query, sort, created_at) VALUES('Broken', '{bad-json', 'name_asc', 1000)",
      );

      final folders = db.getSmartFolders();
      expect(folders, hasLength(1));
      expect(folders.first.name, 'Broken');
      expect(folders.first.rules.rules, isEmpty);
    });
  });

  group('TaskCentre cancel error handling', () {
    test(
      'does not throw unhandled async error when runner.cancel fails',
      () async {
        final runner = _FailingCancelRunner();
        final centre = TaskCentre(runners: [runner]);
        addTearDown(centre.dispose);

        final record = centre.enqueue(
          'failing_cancel',
          key: 'k1',
          cls: TaskClass.maintenance,
        );
        await Future<void>.delayed(Duration.zero);
        centre.cancel(record.id);
        await Future<void>.delayed(Duration.zero);

        expect(runner.cancelCalled, isTrue);
      },
    );
  });

  test('a dead DB worker fails pending requests instead of hanging', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_worker_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final worker = await LibraryDbWorker.spawn(
      dbPath: p.join(tmp.path, 'library.db'),
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
    );
    await worker.initialize();
    worker.killForTest();
    await expectLater(
      worker.getFolderTree().timeout(const Duration(seconds: 5)),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      worker.responsesClosedForTest.timeout(const Duration(seconds: 5)),
      completes,
    );
    await worker.close();
  });

  test('the VFS cache size scan stops at its entry cap', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_vfs_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    for (var i = 0; i < 10; i++) {
      File(p.join(tmp.path, 'f$i')).writeAsBytesSync(List.filled(100, 1));
    }
    final c = MacosMountController(homeDir: tmp.path);
    expect(await c.computeDirectoryBytes(tmp), 1000);
    expect(await c.computeDirectoryBytes(tmp, maxEntries: 3), lessThan(1000));
  });

  test('a held thumbnail-quality run waits, a forced one does not', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_hold_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final runner = ThumbnailQualityRunner(
      dbPath: p.join(tmp.path, 'x.db'),
      thumbsDirPath: tmp.path,
      mountDir: () => tmp.path,
      hostBridge: FakeHostPlatformBridge(),
    );
    addTearDown(runner.close);
    final ctx = _NeverCancelled();
    TaskRecord task({bool force = false}) => TaskRecord(
      kind: thumbQualityKind,
      key: 'k',
      cls: TaskClass.maintenance,
      args: {if (force) 'force': true},
      persistent: false,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    runner.holdFor(const Duration(milliseconds: 300));
    await runner.run(task(force: true), ctx);
    expect(
      runner.isHeld,
      isTrue,
      reason: 'a forced run never waits the hold out',
    );
    await runner.run(task(), ctx);
    expect(runner.isHeld, isFalse, reason: 'a background run waits it out');
  });
}

class _NeverCancelled implements TaskContext {
  @override
  bool get isCancelled => false;
  @override
  void progress(double fraction) {}
  @override
  void saveResume(Map<String, Object?> resume) {}
}
