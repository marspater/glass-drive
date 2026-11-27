import 'dart:io';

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

  for (final v in [0, 1, 2, 3]) {
    test('a v$v database opens and upgrades to latest', () {
      final db = openLibraryDatabase(dbAt(v));
      ensureLibrarySchema(db);
      expect(versionOf(db), latestLibrarySchemaVersion);
      expect(
        db.select("SELECT 1 FROM sqlite_master WHERE name = 'files'"),
        isNotEmpty,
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

  test('a v3-shaped database with a lost version opens as is', () {
    final db = openLibraryDatabase(dbAt(3, dropVersion: true));
    ensureLibrarySchema(db);
    expect(versionOf(db), latestLibrarySchemaVersion);
    db.close();
  });
}
