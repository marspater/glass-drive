import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory tmp;
  late LibraryDatabase lib;
  late Database db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gd_page_');
    final thumbs = p.join(tmp.path, 'thumbs')
      ..let((d) => Directory(d).createSync());
    lib = LibraryDatabase(
      dbPath: p.join(tmp.path, 'lib.db'),
      thumbsDirPath: thumbs,
    )..initialize();
    db = lib.database;
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root')");
  });

  tearDown(() {
    lib.close();
    tmp.deleteSync(recursive: true);
  });

  test(
    'a limit near the int maximum pages from an offset without wrapping',
    () {
      upsertFiles(db, [
        for (final name in <String>['a', 'b', 'c'])
          {
            'id': name,
            'name': '$name.mp4',
            'size': 10,
            'in_my_drive': 1,
            'mime_type': 'video/mp4',
          },
      ]);

      final res = lib.queryFiles(
        const FileQuery(
          scope: LibraryScope.allVideos,
          sort: VideoSort.nameAsc,
          offset: 1,
          limit: 0x7FFFFFFFFFFFFFFF,
        ),
      );

      // `offset + limit` would overflow negative and return an empty page.
      expect(res.total, 3);
      expect(res.files.map((f) => f.id), <String>['b', 'c']);
    },
  );

  test('a live file under a trashed folder still counts for its card', () {
    upsertFolders(db, [
      {
        'id': 'f_keep',
        'name': 'Keep',
        'parent_id': 'root',
        'rel_path': 'Keep',
        'in_my_drive': 1,
      },
      {
        'id': 'f_trashed',
        'name': 'Gone',
        'parent_id': 'f_keep',
        'rel_path': 'Keep/Gone',
        'in_my_drive': 1,
        'trashed': 1,
      },
    ]);
    upsertFiles(db, [
      {
        'id': 'v1',
        'name': 'clip.mp4',
        'parent_id': 'f_trashed',
        'rel_path': 'Keep/Gone/clip.mp4',
        'in_my_drive': 1,
        'mime_type': 'video/mp4',
        'size': 100,
      },
    ]);

    final res = lib.queryFiles(const FileQuery(folderId: 'root'));

    final card = res.subfolders.firstWhere((s) => s.id == 'f_keep');
    expect(card.videoCount, 1);
    expect(card.totalBytes, 100);
  });
}

extension<T> on T {
  void let(void Function(T) fn) => fn(this);
}
