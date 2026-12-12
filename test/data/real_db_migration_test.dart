import 'dart:io';

import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/transient_artifacts.dart';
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

    // Same five numbers: legacy `videos` table before, files after. Upload
    // temporaries are left out of both, because migrating them out of the
    // library is the point of the change under test.
    Map<String, Object?> fingerprint(Database db, {required bool legacy}) {
      final rows = db.select(
        legacy
            ? 'SELECT name, size, last_opened AS opened, thumb_status '
                  'FROM videos'
            : 'SELECT f.name, f.size, COALESCE(l.last_opened, 0) AS opened, '
                  'COALESCE(l.thumb_status, \'pending\') AS thumb_status '
                  'FROM files f LEFT JOIN file_local l ON l.file_id = f.id '
                  "WHERE f.mime_type LIKE 'video/%' AND f.trashed = 0",
      );
      var videos = 0, opened = 0, thumbs = 0, bytes = 0;
      for (final r in rows) {
        if (isTransientArtifactName(r['name'] as String)) continue;
        videos++;
        opened += (r['opened'] as int?) ?? 0;
        if (r['thumb_status'] == 'ok') thumbs++;
        bytes += (r['size'] as int?) ?? 0;
      }
      return <String, Object?>{
        'folders': db.select('SELECT COUNT(*) AS c FROM folders').first['c'],
        'videos': videos,
        'opened': opened,
        'thumbs': thumbs,
        'bytes': bytes,
      };
    }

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
