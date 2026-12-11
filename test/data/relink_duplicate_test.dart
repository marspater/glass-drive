import 'dart:io';

import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late String dbPath;
  late String mountDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_relink_dup_');
    dbPath = p.join(tmp.path, 'library.db');
    mountDir = p.join(tmp.path, 'mount');
    Directory(p.join(tmp.path, 'thumbs')).createSync();
    Directory(p.join(mountDir, 'dir')).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('a Finder duplicate in the same folder does not take over the row '
      'of a file that is still there', () async {
    final bytes = List<int>.filled(64, 7);
    File(p.join(mountDir, 'dir', 'a.mp4')).writeAsBytesSync(bytes);
    final copy = File(p.join(mountDir, 'dir', 'a copy.mp4'))
      ..writeAsBytesSync(bytes);

    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root_1')");
    db.execute(
      '''
      INSERT INTO files(
        id, name, parent_id, rel_path, in_my_drive, mime_type, size,
        modified_time, md5
      ) VALUES('f1', 'a.mp4', 'd1', 'dir/a.mp4', 1, 'video/mp4', 64, ?, ?)
      ''',
      // Drive's checksum of the 64 bytes above, as its API reports it.
      [
        DateTime.utc(2026).toIso8601String(),
        'c4b225676e9b7649158450d0af65e642',
      ],
    );
    db.close();

    final service = DriveLibraryServiceImpl(
      dbPath: dbPath,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
      mountDirPath: mountDir,
    );
    await service.initialize();
    addTearDown(service.dispose);

    expect(await service.relinkLocalFile(copy.path), isNull);
    expect((await service.getFile('f1'))!.relPath, 'dir/a.mp4');
  });
}
