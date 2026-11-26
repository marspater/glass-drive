import 'dart:io';

import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Upgrades a snapshot of the real library. Opt-in: set GD_REAL_DB to the
/// live library.db path. The live file is only opened read-only.
void main() {
  final realPath = Platform.environment['GD_REAL_DB'];

  test(
    'migrating a snapshot of the real library loses no data',
    () {
      final dir = Directory.systemTemp.createTempSync('gd_real_db_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final copy = p.join(dir.path, 'library.db');

      final source = sqlite3.open(realPath!, mode: OpenMode.readOnly);
      source.execute('VACUUM INTO ?', [copy]);
      source.dispose();

      Map<String, Object?> fingerprint(Database db) => db.select('''
        SELECT (SELECT COUNT(*) FROM folders) AS folders,
               (SELECT COUNT(*) FROM videos) AS videos,
               (SELECT COALESCE(SUM(last_opened), 0) FROM videos) AS opened,
               (SELECT COUNT(*) FROM videos WHERE thumb_status = 'ready') AS thumbs,
               (SELECT COALESCE(SUM(size), 0) FROM videos) AS bytes
      ''').first;

      final before = sqlite3.open(copy);
      final expected = fingerprint(before);
      before.dispose();

      final db = openLibraryDatabase(copy);
      ensureLibrarySchema(db);
      expect(fingerprint(db), expected);
      expect(db.select('PRAGMA user_version').first.values.first, isPositive);
      db.dispose();
    },
    skip: realPath == null ? 'set GD_REAL_DB to run' : false,
  );
}
