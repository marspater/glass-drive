import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/cleanup_assistant.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'fake_drive.dart';

void main() {
  late Directory tmp;
  late String dbPath;
  late String thumbsDir;
  late Database db;
  late DriveLibraryServiceImpl svc;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dg_p7_cleanup_');
    dbPath = p.join(tmp.path, 'library.db');
    thumbsDir = p.join(tmp.path, 'thumbs');
    Directory(thumbsDir).createSync();

    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': 'root', 'last_sync': '2026-11-27T05:10:00Z'});
    svc = DriveLibraryServiceImpl(dbPath: dbPath, thumbsDirPath: thumbsDir);
    await svc.initialize();
  });

  tearDown(() async {
    await svc.dispose();
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test(
    'probable duplicate candidates are not actionable cleanup targets',
    () async {
      upsertFiles(db, [
        {'id': 'a', 'name': 'Clip.mp4', 'size': 100, 'mime_type': 'video/mp4'},
        {
          'id': 'b',
          'name': 'Clip (1).mp4',
          'size': 100,
          'mime_type': 'video/mp4',
        },
      ]);
      final report = await svc.getCleanupReport();
      expect(report.duplicates.probableCount, 1);
      final suggestion = report.suggestions.firstWhere(
        (s) => s.category == CleanupCategory.duplicates,
      );
      expect(suggestion.canMoveToTrash, isFalse);
      expect(suggestion.targetFileIds, isEmpty);
      expect(suggestion.reclaimableBytes, 0);
    },
  );

  test('combines duplicates, empty folders, caches, trash, and informational-only largest/oldest', () async {
    upsertFolders(db, [
      {
        'id': 'fld_nonempty',
        'name': 'KeepFolder',
        'parent_id': 'root',
        'rel_path': 'KeepFolder',
        'in_my_drive': 1,
      },
      {
        'id': 'fld_empty',
        'name': 'EmptyFolder',
        'parent_id': 'root',
        'rel_path': 'EmptyFolder',
        'in_my_drive': 1,
      },
    ]);
    upsertFiles(db, [
      {
        'id': 'd1',
        'name': 'Clip.mp4',
        'parent_id': 'fld_nonempty',
        'rel_path': 'KeepFolder/Clip.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 5000,
        'md5': 'same',
        'created_time': '2025-01-01T00:00:00Z',
      },
      {
        'id': 'd2',
        'name': 'Clip Copy.mp4',
        'parent_id': 'fld_nonempty',
        'rel_path': 'KeepFolder/Clip Copy.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 5000,
        'md5': 'same',
        'created_time': '2026-01-01T00:00:00Z',
      },
      {
        'id': 'big_unique',
        'name': 'Huge.mov',
        'parent_id': 'fld_nonempty',
        'rel_path': 'KeepFolder/Huge.mov',
        'in_my_drive': 1,
        'mime_type': 'video/quicktime',
        'size': 9000000,
        'md5': 'unique_big',
        'created_time': '2026-06-01T00:00:00Z',
      },
      {
        'id': 'trashed_item',
        'name': 'OldTrash.mp4',
        'size': 12345,
        'trashed': 1,
      },
    ]);

    File(p.join(thumbsDir, 'd1.jpg'))
        .writeAsBytesSync(List<int>.filled(400, 1));
    File(p.join(thumbsDir, 'orphan_gone.jpg'))
        .writeAsBytesSync(List<int>.filled(600, 2));

    final report = await svc.getCleanupReport(vfsCacheBytes: 2048);
    expect(report.lastSync, '2026-11-27T05:10:00Z');
    expect(report.duplicates.totalReclaimableBytes, 5000);
    expect(report.emptyFolders.map((f) => f.id), ['fld_empty']);
    expect(report.driveTrashCount, 1);
    expect(report.driveTrashBytes, 12345);
    expect(report.vfsCacheBytes, 2048);
    expect(report.thumbnailCacheFiles, 2);
    expect(report.thumbnailCacheBytes, 1000);
    expect(report.orphanedThumbnailFiles, 1);
    expect(report.orphanedThumbnailBytes, 600);
    expect(report.totalReclaimableBytes, 5000 + 2048 + 1000);

    // Largest & Oldest must NEVER be recommended for removal.
    final largestSugg = report.suggestions.firstWhere(
      (s) => s.category == CleanupCategory.largestFiles,
    );
    final oldestSugg = report.suggestions.firstWhere(
      (s) => s.category == CleanupCategory.oldestFiles,
    );
    expect(largestSugg.isInformationalOnly, isTrue);
    expect(largestSugg.canMoveToTrash, isFalse);
    expect(largestSugg.reclaimableBytes, 0);
    expect(largestSugg.targetFileIds, isEmpty);

    expect(oldestSugg.isInformationalOnly, isTrue);
    expect(oldestSugg.canMoveToTrash, isFalse);
    expect(oldestSugg.reclaimableBytes, 0);
    expect(oldestSugg.targetFileIds, isEmpty);

    expect(report.largestFiles.first.id, 'big_unique');
    expect(report.oldestFiles.first.id, 'd1');

    // Clearing orphaned thumbnails only leaves live thumbnail intact.
    final freedOrphans = await svc.clearThumbnailCache(orphanedOnly: true);
    expect(freedOrphans, 600);
    expect(File(p.join(thumbsDir, 'd1.jpg')).existsSync(), isTrue);
    expect(File(p.join(thumbsDir, 'orphan_gone.jpg')).existsSync(), isFalse);
  });

  test(
    'thumbnail clear retries metadata before deleting cached files',
    () async {
      upsertFiles(db, [
        {'id': 'busy', 'name': 'Clip.mp4', 'parent_id': 'root'},
      ]);
      db.execute(
        "INSERT INTO file_local(file_id, thumb_status, thumb_score, phash) "
        "VALUES('busy', 'ready', 0.9, 'hash')",
      );
      final jpeg = File(p.join(thumbsDir, 'busy.jpg'))
        ..writeAsBytesSync(List.filled(37, 0));
      var attempts = 0;
      db.createFunction(
        functionName: 'busy_once',
        directOnly: false,
        function: (_) {
          attempts++;
          expect(jpeg.existsSync(), isTrue);
          return attempts == 1 ? 1 : 0;
        },
      );
      db.execute("""
      CREATE TEMP TRIGGER busy_thumbnail BEFORE UPDATE ON file_local
      WHEN busy_once() = 1
      BEGIN SELECT RAISE(ABORT, 'database is locked'); END
    """);
      final freed = await CleanupAssistant(
        db,
        thumbsDirPath: thumbsDir,
      ).clearThumbnailCache();
      expect(attempts, 2);
      expect(freed, 37);
      expect(jpeg.existsSync(), isFalse);
      final row = db
          .select(
            "SELECT thumb_status, thumb_score, phash FROM file_local WHERE file_id = 'busy'",
          )
          .single;
      expect(row['thumb_status'], 'pending');
      expect(row['thumb_score'], isNull);
      expect(row['phash'], isNull);
    },
  );

  test(
    'cleanup trash routes through FileOperationsService.trash and is undoable',
    () async {
      final drive = FakeDrive()
        ..items['d1'] = FakeItem(name: 'Clip.mp4', parents: ['root'])
        ..items['d2'] = FakeItem(name: 'Clip Copy.mp4', parents: ['root']);

      upsertFiles(db, [
        {
          'id': 'd1',
          'name': 'Clip.mp4',
          'parent_id': 'root',
          'size': 5000,
          'md5': 'same',
          'created_time': '2025-01-01T00:00:00Z',
        },
        {
          'id': 'd2',
          'name': 'Clip Copy.mp4',
          'parent_id': 'root',
          'size': 5000,
          'md5': 'same',
          'created_time': '2026-01-01T00:00:00Z',
        },
      ]);

      final api = DriveApiClient(
        tokens: drive.tokens(tmp),
        gate: SpyGate(),
        client: drive.client,
      );
      final runner = FileOpRunner();
      final tasks = TaskCentre(runners: [runner]);
      final journal = OperationJournal(db);
      final ops = FileOperationsService(
        db: db,
        journal: journal,
        drive: api,
        tasks: tasks,
        runner: runner,
        onIndexChanged: () {},
        kickSync: () async => true,
      );

      final report = await CleanupAssistant(
        db,
        thumbsDirPath: thumbsDir,
      ).buildReport();
      final dupSugg = report.suggestions.firstWhere(
        (s) => s.category == CleanupCategory.duplicates,
      );
      expect(dupSugg.canMoveToTrash, isTrue);
      expect(dupSugg.targetFileIds, ['d2']);

      final res = await ops.trash(dupSugg.targetFileIds);
      expect(await res.settled, isTrue);
      expect(drive.items['d2']!.trashed, isTrue);
      expect(drive.items['d1']!.trashed, isFalse);
      // Never issued a DELETE on Drive files.
      expect(drive.log.where((r) => r.method == 'DELETE'), isEmpty);
      expect(ops.canUndo, isTrue);

      await ops.undo();
      for (var i = 0; i < 100 && !drive.items['d2']!.trashed == false; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(drive.items['d2']!.trashed, isFalse);

      ops.dispose();
      tasks.dispose();
    },
  );
}
