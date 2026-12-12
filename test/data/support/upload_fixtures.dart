import 'package:sqlite3/sqlite3.dart';

const _trashTreeRows = [
  "('F1', 'Work', 'ROOT', 'Work', 1, 0)",
  "('TR', 'Old', 'ROOT', 'Old', 1, 1)",
  "('IN', 'Inner', 'TR', 'Old/Inner', 1, 0)",
  "('DEEP', 'Deep', 'IN', 'Old/Inner/Deep', 1, 0)",
  "('CA', 'A', 'CB', 'A', 1, 0)",
  "('CB', 'B', 'CA', 'B', 1, 0)",
];

/// A library with root ROOT, a Work folder (F1), a trashed folder (TR) with
/// a chain below it, and a two-folder parent cycle (CA, CB). [extraRows] are
/// more `folders` rows, as SQL value tuples.
void seedUploadFolders(Database db, {List<String> extraRows = const []}) {
  db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'ROOT')");
  db.execute('''
    INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
      ${[..._trashTreeRows, ...extraRows].join(',\n      ')}
  ''');
}
