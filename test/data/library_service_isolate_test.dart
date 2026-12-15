import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/core/platform/path_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late DriveLibraryServiceImpl service;
  late String dbPath;
  late String thumbs;
  late String mount;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('isolate_test_');
    dbPath = p.join(tmp.path, 'library.db');
    thumbs = p.join(tmp.path, 'thumbs');
    mount = p.join(tmp.path, 'mount');
    Directory(p.join(mount, 'Docs')).createSync(recursive: true);
    File(p.join(mount, 'Docs', 'Notes.PDF')).writeAsStringSync('x');
    service = DriveLibraryServiceImpl(
      dbPath: dbPath,
      thumbsDirPath: thumbs,
      mountDirPath: mount,
      rcloneConfPath: p.join(tmp.path, 'rclone.conf'),
      downloadsDirPath: p.join(tmp.path, 'dl'),
    );
    await service.initialize();
    final db = openLibraryDatabase(dbPath);
    db.execute("""
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type)
      VALUES ('v1', 'Tokyo_Night.mp4', 'root', 'Tokyo_Night.mp4', 1, 'video/mp4')
    """);
    db.close();
    for (var i = 0; i < 5; i++) {
      File(p.join(thumbs, 't$i.jpg')).writeAsBytesSync(List.filled(10, 1));
    }
    File(p.join(thumbs, '.hidden.jpg')).writeAsBytesSync([1]);
  });

  tearDown(() async {
    await service.dispose();
    tmp.deleteSync(recursive: true);
  });

  test(
    'path resolution off-isolate matches the sync version for any file',
    () async {
      for (final rel in [
        'Docs/Notes.PDF',
        'docs/notes.pdf',
        'Docs/none.txt',
        '../x',
        '',
      ]) {
        expect(
          await service.resolveLocalFilePath(rel),
          resolveLocalFilePathSync(mount, rel),
        );
      }
      expect(await service.resolveLocalFilePath('Docs/Notes.PDF'), isNotNull);
    },
  );

  test('stats from the isolate scan equal the synchronous stats', () async {
    final stats = await service.getLibraryStats();
    final direct = LibraryDatabase(dbPath: dbPath, thumbsDirPath: thumbs);
    final sync = direct.getLibraryStats();
    direct.close();
    expect(stats.thumbFiles, 5);
    expect(stats.thumbDiskBytes, 50);
    expect(stats.thumbFiles, sync.thumbFiles);
    expect(stats.thumbDiskBytes, sync.thumbDiskBytes);
    expect(stats.totalVideos, sync.totalVideos);
  });

  test('fuzzy fallback in the isolate equals the synchronous result', () async {
    const q = FileQuery(scope: LibraryScope.allVideos, searchQuery: 'tokio');
    final off = await service.queryFiles(q);
    final direct = LibraryDatabase(dbPath: dbPath, thumbsDirPath: thumbs);
    final sync = direct.queryFiles(q);
    direct.close();
    expect(needsFuzzy(q), isTrue);
    expect(off.files.map((v) => v.id), sync.files.map((v) => v.id));
    expect(off.total, sync.total);
  });

  test('getFolderTree and non-fuzzy queryFiles match synchronous DB', () async {
    final tree = await service.getFolderTree();
    final files = await service.queryFiles(
      const FileQuery(scope: LibraryScope.allVideos),
    );
    final direct = LibraryDatabase(dbPath: dbPath, thumbsDirPath: thumbs);
    final syncTree = direct.getFolderTree();
    final syncFiles = direct.queryFiles(
      const FileQuery(scope: LibraryScope.allVideos),
    );
    direct.close();

    expect(tree.totalMyDrive, syncTree.totalMyDrive);
    expect(files.total, syncFiles.total);
    expect(files.files.map((v) => v.id), syncFiles.files.map((v) => v.id));
  });

  test('quiet poll backs off 1, 2, 4, 8, then 15 minutes', () {
    expect(
      [for (var i = 0; i <= 6; i++) quietPollIntervalMinutes(i)],
      [1, 2, 4, 8, 15, 15, 15],
    );
  });
}
