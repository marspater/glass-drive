import 'dart:io';

import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const _legacySchema = '''
  CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
  CREATE TABLE folders (
    id TEXT PRIMARY KEY, name TEXT NOT NULL, parent_id TEXT, rel_path TEXT,
    in_my_drive INTEGER NOT NULL DEFAULT 0, modified_time TEXT);
  CREATE TABLE videos (
    id TEXT PRIMARY KEY, name TEXT NOT NULL, parent_id TEXT, rel_path TEXT,
    in_my_drive INTEGER NOT NULL DEFAULT 0, mime_type TEXT,
    size INTEGER DEFAULT 0, modified_time TEXT, duration_ms INTEGER DEFAULT 0,
    width INTEGER DEFAULT 0, height INTEGER DEFAULT 0,
    thumb_status TEXT DEFAULT 'pending', thumb_modified TEXT,
    last_opened INTEGER DEFAULT 0);
  CREATE VIRTUAL TABLE videos_fts USING fts5(
    video_id UNINDEXED, name, rel_path,
    tokenize='unicode61 remove_diacritics 2');
''';

int _version(Database db) =>
    db.select('PRAGMA user_version').first.values.first as int;

List<String> _backups(Directory dir) =>
    dir
        .listSync()
        .map((e) => p.basename(e.path))
        .where((n) => n.contains('.bak-v'))
        .toList()
      ..sort();

List<Map<String, Object?>> _dump(Database db, String sql) => [
  for (final r in db.select(sql)) Map<String, Object?>.of(r),
];

void main() {
  late Directory tmp;
  late String dbPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_migrate_');
    dbPath = p.join(tmp.path, 'library.db');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void seedLegacy() {
    final db = sqlite3.open(dbPath);
    db.execute(_legacySchema);
    db.execute("INSERT INTO meta VALUES('root_id','r1')");
    db.execute(
      "INSERT INTO folders VALUES('f1','Trips','r1','Trips',1,'2026-01-01')",
    );
    db.execute(
      "INSERT INTO videos VALUES('v1','Tokyo sunrise.mp4','f1','Trips/Tokyo sunrise.mp4',1,'video/mp4',123,'2026-01-02',5000,1920,1080,'ok','2026-01-03',1700000000)",
    );
    db.execute(
      "INSERT INTO videos VALUES('v2','Other.mov',NULL,'',0,'video/quicktime',9,'2025-05-05',0,0,0,'failed',NULL,0)",
    );
    db.execute(
      "INSERT INTO videos_fts(video_id,name,rel_path) SELECT id,name,COALESCE(rel_path,'') FROM videos",
    );
    db.close();
  }

  const rowsSql = 'SELECT * FROM videos ORDER BY id';
  // The same columns after v2/v3, when `videos` is gone and rows live in files.
  const filesSql = '''
    SELECT f.id, f.name, f.parent_id, f.rel_path, f.in_my_drive, f.mime_type,
           f.size, f.modified_time, f.duration_ms, f.width, f.height,
           l.thumb_status, l.thumb_modified, l.last_opened
    FROM files f JOIN file_local l ON l.file_id = f.id ORDER BY f.id''';
  // v2 appends trashed/drive_id to folders; the original columns must match.
  const foldersSql =
      'SELECT id, name, parent_id, rel_path, in_my_drive, modified_time FROM folders';

  test('legacy unversioned DB upgrades with data preserved and a backup', () {
    seedLegacy();
    final raw = sqlite3.open(dbPath);
    final before = _dump(raw, rowsSql);
    final foldersBefore = _dump(raw, foldersSql);
    raw.close();

    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);

    expect(_version(db), latestLibrarySchemaVersion);
    expect(_dump(db, filesSql), before);
    expect(_dump(db, foldersSql), foldersBefore);
    expect(
      db
          .select(
            'SELECT f.id FROM files_fts JOIN files f ON f.rid = files_fts.rowid '
            "WHERE files_fts MATCH 'tokyo'",
          )
          .single['id'],
      'v1',
    );

    final names = _backups(tmp);
    expect(names, hasLength(1));
    expect(names.single, matches(RegExp(r'^library\.db\.bak-v0-\d{14}$')));
    final bak = sqlite3.open(p.join(tmp.path, names.single));
    expect(_dump(bak, rowsSql), before);
    expect(_dump(bak, foldersSql), foldersBefore);
    bak.close();
    db.close();
  });

  test('v2 keeps local state in file_local and indexes every file', () {
    seedLegacy();
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);

    expect(
      _dump(
        db,
        'SELECT file_id, last_opened, thumb_status, thumb_modified '
        'FROM file_local ORDER BY file_id',
      ),
      [
        {
          'file_id': 'v1',
          'last_opened': 1700000000,
          'thumb_status': 'ok',
          'thumb_modified': '2026-01-03',
        },
        {
          'file_id': 'v2',
          'last_opened': 0,
          'thumb_status': 'failed',
          'thumb_modified': null,
        },
      ],
    );
    for (final t in [
      'tags',
      'file_tags',
      'smart_folders',
      'snapshots',
      'operations',
      'tasks',
    ]) {
      expect(db.select('SELECT COUNT(*) AS c FROM $t').first['c'], 0);
    }
    expect(
      db.select("SELECT type FROM sqlite_master WHERE name = 'videos'"),
      isEmpty,
    );
    final cols = {
      for (final r in db.select('PRAGMA table_info(folders)')) r['name'],
    };
    expect(cols, containsAll(<String>['trashed', 'drive_id']));
    expect(
      db.select('SELECT COUNT(*) AS c FROM files_fts').first['c'],
      db.select('SELECT COUNT(*) AS c FROM files').first['c'],
    );
    expect(
      db
          .select(
            'SELECT f.id FROM files_fts JOIN files f ON f.rid = files_fts.rowid '
            "WHERE files_fts MATCH 'other'",
          )
          .single['id'],
      'v2',
    );
    db.close();
  });

  test('a latest-schema DB still gets a backup before a later migration', () {
    seedLegacy();
    var db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.close();
    expect(_backups(tmp), hasLength(1));

    final prevVersion = latestLibrarySchemaVersion;
    final nextVersion = prevVersion + 1;
    final extra = (toVersion: nextVersion, apply: (Database _) {});
    libraryMigrations.add(extra);
    addTearDown(() => libraryMigrations.remove(extra));

    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    expect(_version(db), nextVersion);
    db.close();
    final prevBak = _backups(tmp)
        .where((n) => n.contains('.bak-v$prevVersion-'))
        .toList();
    expect(prevBak, hasLength(1));
    final bak = sqlite3.open(p.join(tmp.path, prevBak.single));
    expect(_dump(bak, filesSql), hasLength(2));
    bak.close();
  });

  test('fresh DB goes straight to latest with no backup', () {
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    expect(_version(db), latestLibrarySchemaVersion);
    expect(_backups(tmp), isEmpty);
    db.close();

    final mem = sqlite3.openInMemory();
    ensureLibrarySchema(mem);
    expect(_version(mem), latestLibrarySchemaVersion);
    mem.close();
  });

  test('re-opening is a no-op', () {
    seedLegacy();
    var db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.close();
    final first = _backups(tmp);

    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    expect(_backups(tmp), first);
    db.close();
  });

  test('newer-than-known version throws StateError', () {
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.execute('PRAGMA user_version = ${latestLibrarySchemaVersion + 1};');
    expect(() => ensureLibrarySchema(db), throwsStateError);
    db.close();
  });

  test('keeps only the 3 newest backups', () {
    seedLegacy();
    for (final stamp in [
      '20240101000000',
      '20240102000000',
      '20240103000000',
      '20240104000000',
    ]) {
      File('$dbPath.bak-v0-$stamp').writeAsStringSync('old');
    }
    File(p.join(tmp.path, 'unrelated.bak-v0-20200101000000'))
        .writeAsStringSync('x');

    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.close();

    final names = _backups(tmp)
        .where((n) => n.startsWith('library.db'))
        .toList();
    expect(names, hasLength(3));
    expect(names.contains('library.db.bak-v0-20240101000000'), isFalse);
    expect(names.contains('library.db.bak-v0-20240102000000'), isFalse);
    expect(
      File(p.join(tmp.path, 'unrelated.bak-v0-20200101000000')).existsSync(),
      isTrue,
    );
  });
}
