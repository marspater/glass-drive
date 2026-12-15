import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('Natural sort & paginated query parity', () {
    test(
      'compareNatural handles ASCII case, numbers, leading zeros, and Unicode',
      () {
        final input = <String>[
          'clip10.mp4',
          'Clip2.mp4',
          'clip02.mp4',
          'clip1.mp4',
          'café.mp4',
          'Café_2.mp4',
          'ALPHA.mp4',
          'alpha.mp4',
        ];
        final sorted = List<String>.of(input)..sort(compareNatural);
        expect(sorted, <String>[
          'ALPHA.mp4',
          'alpha.mp4',
          'café.mp4',
          'Café_2.mp4',
          'clip1.mp4',
          'Clip2.mp4',
          'clip02.mp4',
          'clip10.mp4',
        ]);
      },
    );

    test(
      'paginated natural sort (limit <= 1000) matches full-result natural sort',
      () {
        final lib = _openLibrary('gd_natsort_').lib;
        final db = lib.database;
        db.execute('BEGIN IMMEDIATE');
        _seedRoot(db);
        _seedFolders(db, [
          (id: 'f1', name: 'Folder 10', parentId: 'root'),
          (id: 'f2', name: 'folder 2', parentId: 'root'),
        ]);
        final stmt = db.prepare('''
          INSERT INTO files(
            id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time
          ) VALUES (?, ?, 'root', ?, 1, ?, ?, '2026-06-01T00:00:00Z')
        ''');
        stmt.execute([
          'f1',
          'Folder 10',
          'Folder 10',
          LibraryDatabase.folderMimeType,
          0,
        ]);
        stmt.execute([
          'f2',
          'folder 2',
          'folder 2',
          LibraryDatabase.folderMimeType,
          0,
        ]);
        for (var i = 1; i <= 45; i++) {
          final name = i.isEven ? 'Clip $i.mp4' : 'clip ${46 - i}.mp4';
          stmt.execute(['v$i', name, name, 'video/mp4', i * 100]);
        }
        stmt.close();
        db.execute('COMMIT');

        for (final sort in <VideoSort>[VideoSort.nameAsc, VideoSort.nameDesc]) {
          for (final foldersFirst in <bool>[true, false]) {
            final full = lib.queryFiles(
              FileQuery(sort: sort, foldersFirst: foldersFirst, limit: 5000),
            );
            final page1 = lib.queryFiles(
              FileQuery(sort: sort, foldersFirst: foldersFirst, limit: 15),
            );
            final page2 = lib.queryFiles(
              FileQuery(
                sort: sort,
                foldersFirst: foldersFirst,
                limit: 15,
                offset: 15,
              ),
            );
            final page3 = lib.queryFiles(
              FileQuery(
                sort: sort,
                foldersFirst: foldersFirst,
                limit: 15,
                offset: 30,
              ),
            );
            final combined = <String>[
              ...page1.files.map((f) => f.id),
              ...page2.files.map((f) => f.id),
              ...page3.files.map((f) => f.id),
            ];
            expect(page1.total, full.total);
            expect(combined, full.files.take(45).map((f) => f.id).toList());
          }
        }
      },
    );
  });

  group('Schema v6 indexes, stats/tree aggregation & batch tags', () {
    test('v6 creates expected indexes and queries use them', () {
      final tmp = Directory.systemTemp.createTempSync('gd_v6_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final dbPath = p.join(tmp.path, 'lib.db');
      final db = openLibraryDatabase(dbPath);
      addTearDown(db.close);
      ensureLibrarySchema(db);

      expect(latestLibrarySchemaVersion, greaterThanOrEqualTo(6));
      final indexNames = <String>{
        for (final r in db.select(
          "SELECT name FROM sqlite_master WHERE type = 'index'",
        ))
          r['name'] as String,
      };
      expect(
        indexNames,
        containsAll(<String>[
          'idx_folders_scope',
          'idx_files_parent_scope',
          'idx_files_md5',
          'idx_files_name_nocase',
          'idx_file_local_pending',
          'idx_file_local_unscored',
          'idx_file_tags_tag',
        ]),
      );

      final planPending = db
          .select(
            "EXPLAIN QUERY PLAN SELECT file_id FROM file_local WHERE thumb_status = 'pending'",
          )
          .map((r) => '${r['detail']}')
          .join(' ');
      expect(planPending, contains('idx_file_local_pending'));

      final planTagDelete = db
          .select('EXPLAIN QUERY PLAN DELETE FROM file_tags WHERE tag_id = 1')
          .map((r) => '${r['detail']}')
          .join(' ');
      expect(planTagDelete, contains('idx_file_tags_tag'));
    });

    test('getLibraryStats, getFolderTree, and setFilesTags remain exact', () {
      final lib = _openLibrary('gd_stats_').lib;
      final db = lib.database;
      _seedRoot(db);
      _seedFolders(db, [(id: 'f1', name: 'Sub', parentId: 'root')]);
      _seedFiles(db, [
        (
          id: 'v1',
          name: 'a.mp4',
          parentId: 'root',
          relPath: 'a.mp4',
          inMyDrive: true,
          mime: 'video/mp4',
          trashed: 0,
        ),
        (
          id: 'v2',
          name: 'b.mp4',
          parentId: 'f1',
          relPath: 'Sub/b.mp4',
          inMyDrive: true,
          mime: 'video/mp4',
          trashed: 0,
        ),
        (
          id: 'v3',
          name: 'c.mp4',
          parentId: 'f1',
          relPath: 'Sub/c.mp4',
          inMyDrive: true,
          mime: 'video/mp4',
          trashed: 0,
        ),
        (
          id: 'v4',
          name: 's.mp4',
          parentId: 'other',
          relPath: '',
          inMyDrive: false,
          mime: 'video/mp4',
          trashed: 0,
        ),
        (
          id: 'v5',
          name: 't.mp4',
          parentId: 'root',
          relPath: 't.mp4',
          inMyDrive: true,
          mime: 'video/mp4',
          trashed: 1,
        ),
        (
          id: 'i1',
          name: 'p.jpg',
          parentId: 'root',
          relPath: 'p.jpg',
          inMyDrive: true,
          mime: 'image/jpeg',
          trashed: 0,
        ),
      ]);
      _seedLocal(db, [
        (fileId: 'v1', status: 'ok', lastOpened: 100),
        (fileId: 'v2', status: 'failed', lastOpened: 0),
        (fileId: 'v3', status: 'none', lastOpened: 0),
        (fileId: 'v4', status: 'ok', lastOpened: 200),
      ]);

      final stats = lib.getLibraryStats(thumbScan: (files: 2, bytes: 512));
      expect(stats.totalVideos, 4);
      expect(stats.myDriveVideos, 3);
      expect(stats.sharedOnlyVideos, 1);
      expect(stats.thumbsOk, 2);
      expect(stats.thumbsFailed, 1);
      expect(stats.thumbsNone, 1);
      expect(stats.thumbFiles, 2);
      expect(stats.thumbDiskBytes, 512);

      final tree = lib.getFolderTree();
      expect(tree.rootDirectCount, 1);
      expect(tree.totalMyDrive, 3);
      expect(tree.totalShared, 1);
      expect(tree.totalRecent, 2);
      expect(tree.folders.single.totalCount, 2);

      lib.setFilesTags(['v1', 'v2', 'v3'], addTags: ['Travel', '4K']);
      lib.setFilesTags(['v2'], removeTags: ['travel']);
      final all = lib.queryFiles(
        const FileQuery(scope: LibraryScope.allVideos, sort: VideoSort.nameAsc),
      );
      final byId = {for (final f in all.files) f.id: f};
      expect(byId['v1']!.tags, <String>['4K', 'Travel']);
      expect(byId['v2']!.tags, <String>['4K']);
      expect(byId['v3']!.tags, <String>['4K', 'Travel']);
    });
  });

  group('LibraryDbWorker isolation, death recovery & spawn retry', () {
    test(
      'DriveLibraryServiceImpl respawns a killed LibraryDbWorker transparently',
      () async {
        final service = _openService('gd_respawn_').service;

        await service.initialize();
        await service.saveRecentSearch('tokyo');
        expect(await service.getRecentSearches(), <String>['tokyo']);

        final deadWorker = await service.debugEnsureDbWorker();
        deadWorker.killForTest();
        await deadWorker.responsesClosedForTest.timeout(
          const Duration(seconds: 5),
        );
        expect(deadWorker.isClosed, isTrue);

        // Next calls automatically respawn a healthy worker and succeed.
        final searches = await service.getRecentSearches();
        expect(searches, <String>['tokyo']);
        final freshWorker = await service.debugEnsureDbWorker();
        expect(identical(freshWorker, deadWorker), isFalse);
        expect(freshWorker.isClosed, isFalse);

        final tree = await service.getFolderTree();
        expect(tree.totalMyDrive, 0);
      },
    );

    test(
      'two callers that meet the same dead worker share one replacement',
      () async {
        final service = _openService('gd_respawn_race_').service;
        await service.initialize();

        final deadWorker = await service.debugEnsureDbWorker();
        deadWorker.killForTest();
        await deadWorker.responsesClosedForTest.timeout(
          const Duration(seconds: 5),
        );

        // Both calls start before either one stores its replacement.
        final results = await Future.wait(<Future<LibraryDbWorker>>[
          service.debugEnsureDbWorker(),
          service.debugEnsureDbWorker(),
        ]);

        expect(results.first.isClosed, isFalse);
        expect(identical(results.first, results.last), isTrue);
        // The cached worker is the one both callers got, so dispose closes it.
        expect(
          identical(await service.debugEnsureDbWorker(), results.first),
          isTrue,
        );
      },
    );

    test('DriveLibraryServiceImpl exercises worker-backed preferences, tags, smart folders, and thumb cache clear', () async {
      final (:service, :dbPath, :thumbsDir) = _openService('gd_worker_ops_');
      await service.initialize();

      final db = openLibraryDatabase(dbPath);
      _seedFiles(db, [
        (
          id: 'f1',
          name: 'Test.mp4',
          parentId: 'root',
          relPath: 'Test.mp4',
          inMyDrive: true,
          mime: 'video/mp4',
          trashed: 0,
        ),
      ]);
      db.close();
      _writeThumb(thumbsDir, 'f1.jpg', 1);
      _writeThumb(thumbsDir, 'orphan.jpg', 2);

      await service.markFileOpened('f1');
      final file = await service.getFile('f1');
      expect(file?.lastOpened, greaterThan(0));

      await service.saveUiPreferences(
        const UiPreferences(sidebarWidth: 310, foldersFirst: false),
      );
      expect((await service.getUiPreferences()).sidebarWidth, 310);

      await service.saveViewPrefs(<String, Object?>{'mode': 'list'});
      expect((await service.getViewPrefs())['mode'], 'list');

      await service.saveTabsSessionJson('{"tabs":[]}');
      expect(await service.getTabsSessionJson(), '{"tabs":[]}');

      final tag = await service.createTag('Action');
      expect((await service.getAllTags()).map((t) => t.name), <String>[
        'Action',
      ]);
      await service.setFilesTags(['f1'], addTags: ['Action']);
      await service.setFilesRating(['f1'], 5);
      await service.setFilesColorLabel(['f1'], 'blue');
      final updated = await service.getFile('f1');
      expect(updated?.tags, <String>['Action']);
      expect(updated?.rating, 5);
      expect(updated?.colorLabel, 'blue');
      await service.deleteTag(tag.id);
      expect(await service.getAllTags(), isEmpty);

      final sf = await service.saveSmartFolder(
        const SmartFolder(
          name: '4K Clips',
          rules: SmartFolderGroup(
            rules: <SmartFolderRule>[
              SmartFolderRule(
                field: SmartRuleField.resolution,
                operator: SmartRuleOperator.equals,
                value: '4K',
              ),
            ],
          ),
        ),
      );
      expect((await service.getSmartFolders()).single.id, sf.id);
      await service.deleteSmartFolder(sf.id!);
      expect(await service.getSmartFolders(), isEmpty);

      final freed = await service.clearThumbnailCache(orphanedOnly: true);
      expect(freed, 300);
      expect(File(p.join(thumbsDir, 'orphan.jpg')).existsSync(), isFalse);
      expect(File(p.join(thumbsDir, 'f1.jpg')).existsSync(), isTrue);

      final stats = await service.getLibraryStats();
      expect(stats.thumbFiles, 1);
      expect(stats.thumbDiskBytes, 300);
    });

    test('a failed initialize does not poison the next one', () async {
      final tmp = Directory.systemTemp.createTempSync('gd_spawn_fail_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      // Put a regular file where the parent directory of dbPath would be so
      // openLibraryDatabase fails during initialize(), then replace it.
      final blocker = File(p.join(tmp.path, 'slot'))..writeAsStringSync('x');
      final dbPath = p.join(blocker.path, 'library.db');
      final service = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
        mountDirPath: p.join(tmp.path, 'mount'),
      );
      addTearDown(service.dispose);

      await expectLater(service.initialize(), throwsA(anything));

      blocker.deleteSync();
      await service.initialize();
      expect((await service.getFolderTree()).totalMyDrive, 0);
    });

    test('a failed worker spawn is retried by the next call', () async {
      final (:service, dbPath: _, thumbsDir: _) = _openService(
        'gd_spawn_retry_',
      );
      await service.initialize();
      // Kill the worker initialize spawned, so the next call has to spawn one.
      final worker = await service.debugEnsureDbWorker();
      worker.killForTest();
      await worker.responsesClosedForTest.timeout(const Duration(seconds: 5));

      var attempts = 0;
      DriveLibraryServiceImpl.debugSpawn =
          ({required String dbPath, required String thumbsDirPath}) {
            if (attempts++ == 0) throw StateError('spawn refused');
            return LibraryDbWorker.spawn(
              dbPath: dbPath,
              thumbsDirPath: thumbsDirPath,
            );
          };
      addTearDown(() => DriveLibraryServiceImpl.debugSpawn = null);

      await expectLater(service.getFolderTree(), throwsA(isA<StateError>()));
      expect(attempts, 1);
      // The failed attempt is not cached: the next call spawns a fresh worker.
      expect((await service.getFolderTree()).totalMyDrive, 0);
      expect(attempts, 2);
    });
  });
}

extension<T> on T {
  void let(void Function(T) fn) => fn(this);
}

typedef _SeedFile = ({
  String id,
  String name,
  String parentId,
  String relPath,
  bool inMyDrive,
  String mime,
  int trashed,
});

/// Points the index at My Drive's root.
void _seedRoot(Database db) =>
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root')");

/// Adds untrashed folders straight to the index, named after themselves.
void _seedFolders(
  Database db,
  List<({String id, String name, String parentId})> rows,
) {
  final stmt = db.prepare(
    'INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) '
    'VALUES (?, ?, ?, ?, 1, 0)',
  );
  for (final r in rows) {
    stmt.execute([r.id, r.name, r.parentId, r.name]);
  }
  stmt.close();
}

/// Adds files straight to the index, without touching the FTS mirror.
void _seedFiles(Database db, List<_SeedFile> rows) {
  final stmt = db.prepare(
    'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, '
    'trashed) VALUES (?, ?, ?, ?, ?, ?, ?)',
  );
  for (final r in rows) {
    stmt.execute([
      r.id,
      r.name,
      r.parentId,
      r.relPath,
      r.inMyDrive ? 1 : 0,
      r.mime,
      r.trashed,
    ]);
  }
  stmt.close();
}

/// Adds local thumbnail state straight to the index.
void _seedLocal(
  Database db,
  List<({String fileId, String status, int lastOpened})> rows,
) {
  final stmt = db.prepare(
    'INSERT INTO file_local(file_id, thumb_status, last_opened) VALUES (?, ?, ?)',
  );
  for (final r in rows) {
    stmt.execute([r.fileId, r.status, r.lastOpened]);
  }
  stmt.close();
}

/// Writes a 300-byte thumbnail of [fill] bytes, as the fetcher would.
void _writeThumb(String thumbsDir, String name, int fill) =>
    File(p.join(thumbsDir, name)).writeAsBytesSync(List<int>.filled(300, fill));

/// Opens a [LibraryDatabase] on a fresh temp directory; the test's teardown
/// closes it and removes the directory.
({LibraryDatabase lib, String thumbsDir}) _openLibrary(String prefix) {
  final tmp = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() => tmp.deleteSync(recursive: true));
  final thumbsDir = p.join(tmp.path, 'thumbs')
    ..let((d) => Directory(d).createSync());
  final lib = LibraryDatabase(
    dbPath: p.join(tmp.path, 'lib.db'),
    thumbsDirPath: thumbsDir,
  )..initialize();
  addTearDown(lib.close);
  return (lib: lib, thumbsDir: thumbsDir);
}

/// Opens a [DriveLibraryServiceImpl] on a fresh temp directory; the test's
/// teardown disposes it and removes the directory.
({DriveLibraryServiceImpl service, String dbPath, String thumbsDir})
_openService(String prefix) {
  final tmp = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() => tmp.deleteSync(recursive: true));
  final dbPath = p.join(tmp.path, 'library.db');
  final thumbsDir = p.join(tmp.path, 'thumbs')
    ..let((d) => Directory(d).createSync());
  final service = DriveLibraryServiceImpl(
    dbPath: dbPath,
    thumbsDirPath: thumbsDir,
    mountDirPath: p.join(tmp.path, 'mount'),
  );
  addTearDown(service.dispose);
  return (service: service, dbPath: dbPath, thumbsDir: thumbsDir);
}
