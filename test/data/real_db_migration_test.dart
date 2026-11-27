import 'dart:io';

import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Upgrades a snapshot of the real library. Opt-in: set GD_REAL_DB to the
/// live library.db path. The live file is only opened read-only.
void main() {
  final realPath = Platform.environment['GD_REAL_DB'];

  test('migrating a snapshot of the real library loses no data', () {
    final dir = Directory.systemTemp.createTempSync('gd_real_db_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final copy = p.join(dir.path, 'library.db');

    final source = sqlite3.open(realPath!, mode: OpenMode.readOnly);
    source.execute('VACUUM INTO ?', [copy]);
    source.close();

    // Same five numbers: legacy `videos` table before, files after.
    Map<String, Object?> fingerprint(Database db, {required bool legacy}) => db
        .select(
          legacy
              ? '''
        SELECT (SELECT COUNT(*) FROM folders) AS folders,
               (SELECT COUNT(*) FROM videos) AS videos,
               (SELECT COALESCE(SUM(last_opened), 0) FROM videos) AS opened,
               (SELECT COUNT(*) FROM videos WHERE thumb_status = 'ok') AS thumbs,
               (SELECT COALESCE(SUM(size), 0) FROM videos) AS bytes
      '''
              : '''
        WITH v AS (
          SELECT f.size, l.last_opened, l.thumb_status
          FROM files f LEFT JOIN file_local l ON l.file_id = f.id
          WHERE f.mime_type LIKE 'video/%' AND f.trashed = 0)
        SELECT (SELECT COUNT(*) FROM folders) AS folders,
               (SELECT COUNT(*) FROM v) AS videos,
               (SELECT COALESCE(SUM(COALESCE(last_opened, 0)), 0) FROM v) AS opened,
               (SELECT COUNT(*) FROM v WHERE thumb_status = 'ok') AS thumbs,
               (SELECT COALESCE(SUM(size), 0) FROM v) AS bytes
      ''',
        )
        .first;

    final before = sqlite3.open(copy);
    // The live library may already be migrated; read whichever shape it has.
    final legacy = before
        .select(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'videos'",
        )
        .isNotEmpty;
    final expected = fingerprint(before, legacy: legacy);
    before.close();

    final db = openLibraryDatabase(copy);
    ensureLibrarySchema(db);
    expect(fingerprint(db, legacy: false), expected);
    expect(db.select('PRAGMA user_version').first.values.first, isPositive);
    db.close();
  }, skip: realPath == null ? 'set GD_REAL_DB to run' : false);
}
