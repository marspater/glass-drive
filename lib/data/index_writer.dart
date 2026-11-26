import 'package:sqlite3/sqlite3.dart';

/// Synced `files` columns (besides `id`) and the value written when a listing
/// does not supply one. NOT NULL columns default to 0, never NULL.
const Map<String, Object?> fileColumnDefaults = <String, Object?>{
  'name': 'Untitled',
  'mime_type': null,
  'parent_id': null,
  'rel_path': null,
  'in_my_drive': 0,
  'drive_id': null,
  'size': 0,
  'created_time': null,
  'modified_time': null,
  'md5': null,
  'sha1': null,
  'sha256': null,
  'starred': 0,
  'trashed': 0,
  'owned_by_me': 0,
  'owner_email': null,
  'shared': 0,
  'width': 0,
  'height': 0,
  'duration_ms': 0,
  'version': null,
  'head_revision_id': null,
};

/// Synced `folders` columns (besides `id`). `trashed`/`drive_id` are left
/// alone until the listing supplies them.
const List<String> folderColumns = <String>[
  'name',
  'parent_id',
  'rel_path',
  'in_my_drive',
  'modified_time',
];

/// `INSERT … ON CONFLICT DO UPDATE … WHERE (old) IS NOT (new)`: an unchanged
/// row is not written at all, so it fires no trigger and dirties no page.
String upsertSql(String table, String key, List<String> cols) {
  final all = [key, ...cols];
  return 'INSERT INTO $table(${all.join(', ')}) '
      'VALUES(${List.filled(all.length, '?').join(', ')}) '
      'ON CONFLICT($key) DO UPDATE SET '
      '${cols.map((c) => '$c = excluded.$c').join(', ')} '
      'WHERE (${cols.map((c) => '$table.$c').join(', ')}) IS NOT '
      '(${cols.map((c) => 'excluded.$c').join(', ')})';
}

/// Runs [sql] once per row of [params]; returns rows actually written.
///
/// Counts `sqlite3_changes()` per statement, not a `total_changes()` delta:
/// the latter also counts FTS5 shadow-table writes made by triggers (~10 per
/// file row), so it overstates writes, though it is still 0 when nothing changed.
int _runEach(Database db, String sql, Iterable<List<Object?>> params) {
  final stmt = db.prepare(sql);
  var written = 0;
  try {
    for (final p in params) {
      stmt.execute(p);
      written += db.updatedRows;
    }
  } finally {
    stmt.close();
  }
  return written;
}

/// Upserts `files` rows keyed by `id`; keys missing from a row take
/// [fileColumnDefaults]. Returns rows written.
int upsertFiles(Database db, Iterable<Map<String, Object?>> rows) {
  final cols = fileColumnDefaults.keys.toList();
  return _runEach(db, upsertSql('files', 'id', cols), [
    for (final r in rows)
      [
        r['id'],
        for (final c in cols) r.containsKey(c) ? r[c] : fileColumnDefaults[c],
      ],
  ]);
}

/// Upserts `folders` rows keyed by `id` with [folderColumns]. Returns rows written.
int upsertFolders(Database db, Iterable<Map<String, Object?>> rows) =>
    _runEach(db, upsertSql('folders', 'id', folderColumns), [
      for (final r in rows) [r['id'], for (final c in folderColumns) r[c]],
    ]);

/// Sets thumbnail state per file id; never touches `last_opened`.
/// Returns rows written.
int upsertThumbStates(
  Database db,
  Iterable<(String id, String status, String? modified)> rows,
) => _runEach(
  db,
  upsertSql('file_local', 'file_id', ['thumb_status', 'thumb_modified']),
  [
    for (final (id, status, modified) in rows) [id, status, modified],
  ],
);

/// Records that [fileId] was opened at [epochSeconds].
void markFileOpened(Database db, String fileId, int epochSeconds) {
  db.execute(
    'INSERT INTO file_local(file_id, last_opened) VALUES(?, ?) '
    'ON CONFLICT(file_id) DO UPDATE SET last_opened = excluded.last_opened',
    [fileId, epochSeconds],
  );
}

/// Deletes rows of [table] whose `id` is not in [keep]. The diff is done in
/// Dart (not a temp `seen` table) so an unchanged listing writes nothing,
/// not even to temp. Returns rows deleted.
int deleteMissing(Database db, String table, Iterable<String> keep) {
  final keepSet = keep.toSet();
  return _runEach(db, 'DELETE FROM $table WHERE id = ?', [
    for (final r in db.select('SELECT id FROM $table'))
      if (!keepSet.contains(r['id'])) [r['id']],
  ]);
}
