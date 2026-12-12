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

/// `transient_artifacts` columns (besides `id`) and their defaults.
const Map<String, Object?> transientColumnDefaults = <String, Object?>{
  'name': 'Untitled',
  'mime_type': null,
  'parent_id': null,
  'rel_path': null,
  'in_my_drive': 0,
  'size': 0,
  'created_time': null,
  'modified_time': null,
  'trashed': 0,
};

/// Synced `folders` columns (besides `id`) and their defaults.
const Map<String, Object?> folderColumnDefaults = <String, Object?>{
  'name': 'Untitled',
  'parent_id': null,
  'rel_path': null,
  'in_my_drive': 0,
  'modified_time': null,
  'trashed': 0,
  'drive_id': null,
};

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

int _upsertRows(
  Database db,
  String table,
  Map<String, Object?> defaults,
  Iterable<Map<String, Object?>> rows,
) {
  final cols = defaults.keys.toList();
  return _runEach(db, upsertSql(table, 'id', cols), [
    for (final r in rows)
      [r['id'], for (final c in cols) r.containsKey(c) ? r[c] : defaults[c]],
  ]);
}

/// Upserts `files` rows keyed by `id`; keys missing from a row take
/// [fileColumnDefaults]. Returns rows written.
int upsertFiles(Database db, Iterable<Map<String, Object?>> rows) =>
    _upsertRows(db, 'files', fileColumnDefaults, rows);

/// Upserts `folders` rows keyed by `id`; keys missing from a row take
/// [folderColumnDefaults]. Returns rows written.
int upsertFolders(Database db, Iterable<Map<String, Object?>> rows) =>
    _upsertRows(db, 'folders', folderColumnDefaults, rows);

/// Upserts `transient_artifacts` rows keyed by `id`; keys missing from a row
/// take [transientColumnDefaults]. Returns rows written.
int upsertTransientArtifacts(
  Database db,
  Iterable<Map<String, Object?>> rows,
) => _upsertRows(db, 'transient_artifacts', transientColumnDefaults, rows);

/// Sets `rel_path`/`in_my_drive` on [table] rows where they differ, e.g.
/// after a folder rename or move. Returns rows written.
int updatePaths(
  Database db,
  String table,
  Iterable<(String id, String relPath, int inMyDrive)> rows,
) => _runEach(
  db,
  'UPDATE $table SET rel_path = ?2, in_my_drive = ?3 '
  'WHERE id = ?1 AND (rel_path, in_my_drive) IS NOT (?2, ?3)',
  [
    for (final (id, relPath, inMyDrive) in rows) [id, relPath, inMyDrive],
  ],
);

/// Sets `meta` keys, writing only values that differ. Returns rows written.
int upsertMeta(Database db, Map<String, String> values) =>
    _runEach(db, upsertSql('meta', 'key', ['value']), [
      for (final e in values.entries) [e.key, e.value],
    ]);

/// Sets thumbnail state per file id; never touches `last_opened`. A new
/// `thumb_modified` means a new image, so its score and phash are cleared.
/// Returns rows written.
int upsertThumbStates(
  Database db,
  Iterable<(String id, String status, String? modified)> rows,
) => _runEach(
  db,
  'INSERT INTO file_local(file_id, thumb_status, thumb_modified) '
  'VALUES(?, ?, ?) ON CONFLICT(file_id) DO UPDATE SET '
  'thumb_status = excluded.thumb_status, '
  'thumb_modified = excluded.thumb_modified, '
  'thumb_score = IIF(thumb_modified IS excluded.thumb_modified, thumb_score, NULL), '
  'phash = IIF(thumb_modified IS excluded.thumb_modified, phash, NULL) '
  'WHERE (thumb_status, thumb_modified) IS NOT '
  '(excluded.thumb_status, excluded.thumb_modified) '
  // A custom pick's state is the picker's: a background fetch that failed
  // must not mark it failed. Release a lost lock first (thumbnail_fetcher).
  'AND is_custom_thumb = 0',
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

/// Deletes rows of [table] by `id`. Returns rows deleted.
int deleteIds(Database db, String table, Iterable<String> ids) =>
    _runEach(db, 'DELETE FROM $table WHERE id = ?', [
      for (final id in ids) [id],
    ]);

/// Deletes rows of [table] whose `id` is not in [keep]. The diff is done in
/// Dart (not a temp `seen` table) so an unchanged listing writes nothing,
/// not even to temp. Returns rows deleted.
int deleteMissing(Database db, String table, Iterable<String> keep) {
  final keepSet = keep.toSet();
  return deleteIds(db, table, [
    for (final r in db.select('SELECT id FROM $table'))
      if (!keepSet.contains(r['id'])) r['id'] as String,
  ]);
}
