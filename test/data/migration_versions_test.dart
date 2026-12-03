import 'dart:io';
import 'dart:isolate';

import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Opening a library at any schema version, including an unversioned one a
/// newer build already reshaped, must reach the latest version without
/// running legacy DDL against the videos view.
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('gd_versions_'));
  tearDown(() => dir.deleteSync(recursive: true));

  String dbAt(int version, {bool dropVersion = false}) {
    final path = p.join(dir.path, 'v$version.db');
    final db = sqlite3.open(path);
    for (final m in libraryMigrations.where((m) => m.toVersion <= version)) {
      m.apply(db);
    }
    if (version >= 1) {
      db.execute(
        "INSERT OR IGNORE INTO meta(key, value) VALUES ('root_id', 'root')",
      );
    }
    db.execute('PRAGMA user_version = ${dropVersion ? 0 : version};');
    db.close();
    return path;
  }

  int versionOf(Database db) =>
      db.select('PRAGMA user_version').first.values.first as int;

  for (final v in [0, 1, 2, 3, 4]) {
    test('a v$v database opens and upgrades to latest', () {
      final db = openLibraryDatabase(dbAt(v));
      ensureLibrarySchema(db);
      expect(versionOf(db), latestLibrarySchemaVersion);
      expect(
        db.select("SELECT 1 FROM sqlite_master WHERE name = 'files'"),
        isNotEmpty,
      );
      expect(
        db
            .select('PRAGMA table_info(file_local)')
            .any((r) => r['name'] == 'is_custom_thumb'),
        isTrue,
      );
      db.close();
    });
  }

  test('a v2-shaped database with a lost version (view videos) upgrades', () {
    final db = openLibraryDatabase(dbAt(2, dropVersion: true));
    ensureLibrarySchema(db);
    expect(versionOf(db), latestLibrarySchemaVersion);
    expect(
      db.select("SELECT 1 FROM sqlite_master WHERE name = 'videos'"),
      isEmpty,
    );
    db.close();
  });

  test('a v3-shaped database with a lost version upgrades to v4', () {
    final db = openLibraryDatabase(dbAt(3, dropVersion: true));
    ensureLibrarySchema(db);
    expect(versionOf(db), latestLibrarySchemaVersion);
    expect(
      db
          .select('PRAGMA table_info(file_local)')
          .any((r) => r['name'] == 'is_custom_thumb'),
      isTrue,
    );
    db.close();
  });

  test('a v4-shaped database with a lost version opens as is', () {
    final db = openLibraryDatabase(dbAt(4, dropVersion: true));
    ensureLibrarySchema(db);
    expect(versionOf(db), latestLibrarySchemaVersion);
    db.close();
  });

  test('a failed schema open is closed and its error cached', () {
    final path = dbAt(3);
    final raw = sqlite3.open(path)..execute('PRAGMA user_version = 99;');
    raw.close();
    final lib = LibraryDatabase(dbPath: path, thumbsDirPath: dir.path);
    Object? first, second;
    try {
      lib.database;
    } catch (e) {
      first = e;
    }
    try {
      lib.database;
    } catch (e) {
      second = e;
    }
    expect(first, isA<StateError>());
    expect(identical(first, second), isTrue);
  });

  test(
    'open waits out a brief write lock held by another connection',
    () async {
      final path = p.join(dir.path, 'locked.db');
      sqlite3.open(path)
        ..execute('CREATE TABLE t(x)')
        ..close();
      final locked = ReceivePort();
      final done = ReceivePort();
      await Isolate.spawn(
        (SendPort port) {
          final db = sqlite3.open(path)..execute('BEGIN EXCLUSIVE;');
          port.send(null);
          sleep(const Duration(milliseconds: 300));
          db
            ..execute('COMMIT;')
            ..close();
        },
        locked.sendPort,
        onExit: done.sendPort,
      );
      await locked.first;
      final db = openLibraryDatabase(path);
      expect(db.select('PRAGMA journal_mode').single.columnAt(0), 'wal');
      db.close();
      await done.first;
    },
    // Linux CI's bundled SQLite skips the busy handler while switching to WAL;
    // the macOS build the app ships with waits as expected.
    skip: Platform.isMacOS ? false : 'WAL switch busy wait is macOS-only',
  );
}
