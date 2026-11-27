import 'dart:io';

import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late String dbPath;

  LibraryDatabase open() =>
      LibraryDatabase(dbPath: dbPath, thumbsDirPath: p.join(tmp.path, 'thumbs'))
        ..initialize();

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_view_prefs_');
    dbPath = p.join(tmp.path, 'library.db');
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    db.close();
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('view prefs round-trip through the meta table across reopen', () {
    final first = open();
    expect(first.getViewPrefs(), isEmpty);
    first.saveViewPrefs(<String, Object?>{
      'density': 'compact',
      'cardMinWidth': 300.0,
      'viewMode': 'list',
    });
    first.close();

    final second = open();
    addTearDown(second.close);
    expect(second.getViewPrefs(), <String, Object?>{
      'density': 'compact',
      'cardMinWidth': 300.0,
      'viewMode': 'list',
    });
  });

  test('malformed view prefs read as empty', () {
    final db = openLibraryDatabase(dbPath);
    db.execute(
      "INSERT OR REPLACE INTO meta(key, value) VALUES('view_prefs', '[1')",
    );
    db.close();
    final lib = open();
    addTearDown(lib.close);
    expect(lib.getViewPrefs(), isEmpty);
  });
}
