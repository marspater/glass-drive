import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/duplicate_finder.dart';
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
    tmp = Directory.systemTemp.createTempSync('dg_ext_md5_');
    final dbPath = p.join(tmp.path, 'library.db');
    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    upsertFiles(db, [
      for (final id in ['a', 'b'])
        {
          'id': id,
          'name': '$id.mp4',
          'size': 5000,
          'md5': 'ABC123',
          'sha1': 'def456',
          'sha256': 'fed789',
          'owned_by_me': 1,
        },
    ]);
    lib = LibraryDatabase(
      dbPath: dbPath,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
    )..initialize();
  });

  tearDown(() {
    lib.close();
    db.close();
    tmp.deleteSync(recursive: true);
  });

  List<Object?> hashesOfA() => db
      .select("SELECT md5, sha1, sha256 FROM files WHERE id = 'a'")
      .first
      .values;

  bool confirmedIdentical() =>
      DuplicateFinder(db)
          .scan()
          .groups
          .any((g) => g.confidence == DuplicateConfidence.confirmedIdentical);

  void edit({String? md5}) => lib.updateFileExternalMetadata(
    fileId: 'a',
    size: 5000,
    modifiedTime: '2026-12-27T00:00:00Z',
    md5: md5,
  );

  test('an edit of unknown content drops the old checksums', () {
    expect(confirmedIdentical(), isTrue);
    edit();
    expect(hashesOfA(), [null, null, null]);
    expect(confirmedIdentical(), isFalse);
  });

  test('a new md5 replaces all old checksums', () {
    edit(md5: '999999');
    expect(hashesOfA(), ['999999', null, null]);
  });

  test('the same md5 (a pure move) keeps sha1 and sha256', () {
    edit(md5: 'abc123');
    expect(hashesOfA(), ['abc123', 'def456', 'fed789']);
  });
}
