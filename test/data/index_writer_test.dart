import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Database db;

  setUp(() {
    db = sqlite3.openInMemory();
    ensureLibrarySchema(db);
  });
  tearDown(() => db.close());

  List<Map<String, Object?>> listing({
    String firstName = 'Tokyo sunrise.mp4',
  }) => [
    {
      'id': 'a',
      'name': firstName,
      'mime_type': 'video/mp4',
      'parent_id': 'f1',
      'rel_path': 'Trips/$firstName',
      'in_my_drive': 1,
      'size': 10,
      'modified_time': '2026-01-01',
      'duration_ms': 5000,
      'width': 1920,
      'height': 1080,
    },
    {
      'id': 'b',
      'name': 'Kyoto night.mov',
      'mime_type': 'video/quicktime',
      'rel_path': null,
      'size': 20,
    },
  ];

  final thumbs = [('a', 'ok', '2026-01-01'), ('b', 'none', '')];

  // The sync's full write: upsert listing, drop what vanished, set thumb state.
  int sync(List<Map<String, Object?>> rows) =>
      upsertFiles(db, rows) +
      deleteMissing(db, 'files', [for (final r in rows) r['id'] as String]) +
      upsertThumbStates(db, thumbs);

  int totalChanges() =>
      db.select('SELECT total_changes() AS c').first['c'] as int;

  List<String> ftsHits(String q) => [
    for (final r in db.select(
      'SELECT f.id FROM files_fts JOIN files f ON f.rid = files_fts.rowid '
      'WHERE files_fts MATCH ? ORDER BY f.id',
      [q],
    ))
      r['id'] as String,
  ];

  test('upsertSql compares every column with a row-value IS NOT', () {
    expect(
      upsertSql('t', 'id', ['a', 'b']),
      'INSERT INTO t(id, a, b) VALUES(?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET a = excluded.a, b = excluded.b '
      'WHERE (t.a, t.b) IS NOT (excluded.a, excluded.b)',
    );
  });

  test('same rows written twice cost zero writes', () {
    expect(sync(listing()), 2 + 2);
    final before = totalChanges();
    expect(sync(listing()), 0);
    expect(totalChanges() - before, 0);
    expect(db.select('SELECT COUNT(*) AS c FROM files_fts').first['c'], 2);
  });

  test('a rename writes exactly one row and FTS follows it', () {
    sync(listing());
    final rid = db.select("SELECT rid FROM files WHERE id = 'a'").single['rid'];

    expect(sync(listing(firstName: 'Osaka dusk.mp4')), 1);
    expect(ftsHits('osaka'), ['a']);
    expect(ftsHits('tokyo'), isEmpty);
    expect(ftsHits('kyoto'), ['b']);
    expect(
      db.select("SELECT rid FROM files WHERE id = 'a'").single['rid'],
      rid,
    );
  });

  test('missing NOT NULL columns default to 0, not NULL', () {
    sync(listing());
    final b = db.select("SELECT * FROM files WHERE id = 'b'").single;
    expect(b['in_my_drive'], 0);
    expect(b['starred'], 0);
    expect(b['trashed'], 0);
    expect(b['shared'], 0);
  });

  test('file_local keeps last_opened across syncs and file removal', () {
    sync(listing());
    markFileOpened(db, 'a', 1700000000);
    sync(listing());
    expect(
      db
          .select(
            "SELECT last_opened, thumb_status FROM file_local WHERE file_id = 'a'",
          )
          .single,
      {'last_opened': 1700000000, 'thumb_status': 'ok'},
    );

    expect(deleteMissing(db, 'files', ['b']), 1);
    expect(ftsHits('tokyo'), isEmpty);
    expect(
      db
          .select("SELECT last_opened FROM file_local WHERE file_id = 'a'")
          .single['last_opened'],
      1700000000,
    );
  });

  test('folders upsert is zero-write when unchanged', () {
    final rows = [
      {
        'id': 'f1',
        'name': 'Trips',
        'parent_id': 'r',
        'rel_path': 'Trips',
        'in_my_drive': 1,
        'modified_time': 'x',
      },
    ];
    expect(upsertFolders(db, rows), 1);
    expect(upsertFolders(db, rows), 0);
    expect(deleteMissing(db, 'folders', ['f1']), 0);
    expect(deleteMissing(db, 'folders', const <String>[]), 1);
  });

  test(
    'a new thumbnail drops the old score and phash, a same one keeps them',
    () {
      db.execute(
        "INSERT INTO file_local(file_id, thumb_status, thumb_modified, thumb_score, phash) "
        "VALUES ('a', 'ok', 'm1', 0.5, 7), ('b', 'pending', 'm1', 0.9, 8)",
      );
      expect(upsertThumbStates(db, [('a', 'ok', 'm2'), ('b', 'ok', 'm1')]), 2);
      Object? col(String id, String c) => db
          .select('SELECT $c FROM file_local WHERE file_id = ?', [id])
          .single
          .columnAt(0);
      expect([col('a', 'thumb_score'), col('a', 'phash')], [null, null]);
      expect([col('b', 'thumb_score'), col('b', 'phash')], [0.9, 8]);
      expect(upsertThumbStates(db, [('a', 'ok', 'm2')]), 0);
    },
  );
}
