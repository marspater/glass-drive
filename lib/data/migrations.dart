import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import 'library_database.dart' show inImmediateTransaction;
import 'transient_artifacts.dart' show isTransientArtifactName;

/// One schema step: brings the DB to [toVersion]. Runs inside a transaction.
typedef Migration = ({int toVersion, void Function(Database db) apply});

const int _keepBackups = 3;

/// Ordered, append-only. Version 1 is the original unversioned schema; it is
/// all `IF NOT EXISTS`, so it is a no-op on legacy databases.
final List<Migration> libraryMigrations = [
  (toVersion: 1, apply: _v1),
  (toVersion: 2, apply: _v2),
  (toVersion: 3, apply: _v3),
  (toVersion: 4, apply: _v4),
  (toVersion: 5, apply: _v5),
  (toVersion: 6, apply: _v6),
];

int get latestLibrarySchemaVersion => libraryMigrations.last.toVersion;

bool _hasTable(Database db, String name) => db.select(
  "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
  [name],
).isNotEmpty;

bool _hasColumn(Database db, String table, String column) =>
    db.select('PRAGMA table_info($table)').any((row) => row['name'] == column);

void _v1(Database db) {
  // A database already reshaped by v2+ must never get the legacy videos DDL:
  // CREATE INDEX on the videos view fails ("views may not be indexed").
  if (_hasTable(db, 'files')) return;
  db.execute('''
    CREATE TABLE IF NOT EXISTS meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS folders (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      parent_id TEXT,
      rel_path TEXT,
      in_my_drive INTEGER NOT NULL DEFAULT 0,
      modified_time TEXT
    );

    CREATE TABLE IF NOT EXISTS videos (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      parent_id TEXT,
      rel_path TEXT,
      in_my_drive INTEGER NOT NULL DEFAULT 0,
      mime_type TEXT,
      size INTEGER DEFAULT 0,
      modified_time TEXT,
      duration_ms INTEGER DEFAULT 0,
      width INTEGER DEFAULT 0,
      height INTEGER DEFAULT 0,
      thumb_status TEXT DEFAULT 'pending',
      thumb_modified TEXT,
      last_opened INTEGER DEFAULT 0
    );

    CREATE INDEX IF NOT EXISTS idx_folders_parent ON folders(parent_id);
    CREATE INDEX IF NOT EXISTS idx_videos_parent ON videos(parent_id);
    CREATE INDEX IF NOT EXISTS idx_videos_rel_path ON videos(rel_path);
    CREATE INDEX IF NOT EXISTS idx_videos_in_my_drive ON videos(in_my_drive);
    CREATE INDEX IF NOT EXISTS idx_videos_modified ON videos(modified_time DESC);
    CREATE INDEX IF NOT EXISTS idx_videos_last_opened ON videos(last_opened DESC);

    CREATE VIRTUAL TABLE IF NOT EXISTS videos_fts USING fts5(
      video_id UNINDEXED,
      name,
      rel_path,
      tokenize='unicode61 remove_diacritics 2'
    );
  ''');
}

/// Unified `files` index plus local state and side tables. `videos` becomes a
/// view with the old 14 columns so existing reads keep working.
/// The compat `videos` view from v2 is no longer read by any code.
void _v3(Database db) => db.execute('DROP VIEW IF EXISTS videos;');

/// Marks thumbnails explicitly chosen or fixed by the user so future Drive
/// syncs never overwrite them when `modified_time` changes.
void _v4(Database db) {
  if (!_hasColumn(db, 'file_local', 'is_custom_thumb')) {
    db.execute(
      'ALTER TABLE file_local ADD COLUMN is_custom_thumb INTEGER NOT NULL DEFAULT 0;',
    );
  }
}

/// Upload temporaries (`name.temp.mp4`, `name.partial`, `~$lock.docx`) that a
/// client left on Drive stop being library items: the sync no longer writes
/// them to `files`, and the rows an earlier build indexed move to
/// `transient_artifacts` so the grid, search and counts never show them while
/// the cleanup view can still move them to the Trash.
void _v5(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS transient_artifacts (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      mime_type TEXT,
      parent_id TEXT,
      rel_path TEXT,
      in_my_drive INTEGER NOT NULL DEFAULT 0,
      size INTEGER NOT NULL DEFAULT 0,
      created_time TEXT,
      modified_time TEXT,
      trashed INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX IF NOT EXISTS idx_transient_trashed
      ON transient_artifacts(trashed);
  ''');
  final moved = <String>[
    for (final r in db.select('SELECT id, name FROM files WHERE trashed = 0'))
      if (isTransientArtifactName(r['name'] as String)) r['id'] as String,
  ];
  if (moved.isEmpty) return;
  // One statement per row keeps the DDL portable across SQLite versions.
  for (final id in moved) {
    db.execute(
      'INSERT OR REPLACE INTO transient_artifacts'
      '(id, name, mime_type, parent_id, rel_path, in_my_drive, size, '
      'created_time, modified_time, trashed) '
      'SELECT id, name, mime_type, parent_id, rel_path, in_my_drive, size, '
      'created_time, modified_time, trashed FROM files WHERE id = ?',
      [id],
    );
  }
  db.execute('DELETE FROM files WHERE id IN (SELECT value FROM json_each(?))', [
    jsonEncode(moved),
  ]);
}

/// Adds covering and partial indexes for folder browsing, pending/unscored
/// thumbnail lookups, tag deletion, and relink/duplicate lookups.
void _v6(Database db) {
  db.execute('''
    CREATE INDEX IF NOT EXISTS idx_folders_scope
      ON folders(in_my_drive, trashed, parent_id);
    CREATE INDEX IF NOT EXISTS idx_files_parent_scope
      ON files(parent_id, in_my_drive, trashed, mime_type);
    CREATE INDEX IF NOT EXISTS idx_files_md5
      ON files(md5 COLLATE NOCASE) WHERE md5 IS NOT NULL;
    CREATE INDEX IF NOT EXISTS idx_files_name_nocase
      ON files(name COLLATE NOCASE);
    CREATE INDEX IF NOT EXISTS idx_file_local_pending
      ON file_local(file_id) WHERE thumb_status = 'pending';
    CREATE INDEX IF NOT EXISTS idx_file_local_unscored
      ON file_local(file_id) WHERE thumb_status = 'ok' AND thumb_score IS NULL;
    CREATE INDEX IF NOT EXISTS idx_file_tags_tag
      ON file_tags(tag_id);
  ''');
}

void _v2(Database db) {
  db.execute('''
    CREATE TABLE files (
      rid INTEGER PRIMARY KEY,
      id TEXT NOT NULL UNIQUE,
      name TEXT NOT NULL,
      mime_type TEXT,
      parent_id TEXT,
      rel_path TEXT,
      in_my_drive INTEGER NOT NULL DEFAULT 0,
      drive_id TEXT,
      size INTEGER DEFAULT 0,
      created_time TEXT,
      modified_time TEXT,
      md5 TEXT,
      sha1 TEXT,
      sha256 TEXT,
      starred INTEGER NOT NULL DEFAULT 0,
      trashed INTEGER NOT NULL DEFAULT 0,
      owned_by_me INTEGER NOT NULL DEFAULT 0,
      owner_email TEXT,
      shared INTEGER NOT NULL DEFAULT 0,
      width INTEGER DEFAULT 0,
      height INTEGER DEFAULT 0,
      duration_ms INTEGER DEFAULT 0,
      version INTEGER,
      head_revision_id TEXT
    );
    CREATE INDEX idx_files_parent ON files(parent_id);
    CREATE INDEX idx_files_rel_path ON files(rel_path);
    CREATE INDEX idx_files_scope ON files(in_my_drive, trashed, mime_type);
    CREATE INDEX idx_files_modified ON files(modified_time DESC);
    CREATE INDEX idx_files_starred ON files(starred) WHERE starred = 1;

    -- No FK to files: local state survives a file leaving the index.
    CREATE TABLE file_local (
      file_id TEXT PRIMARY KEY,
      last_opened INTEGER NOT NULL DEFAULT 0,
      thumb_status TEXT NOT NULL DEFAULT 'pending',
      thumb_modified TEXT,
      thumb_score REAL,
      phash INTEGER,
      rating INTEGER,
      color_label TEXT
    );
    CREATE INDEX idx_file_local_opened ON file_local(last_opened DESC)
      WHERE last_opened > 0;

    CREATE TABLE tags (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL UNIQUE COLLATE NOCASE,
      color TEXT
    );
    CREATE TABLE file_tags (
      file_id TEXT NOT NULL,
      tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
      PRIMARY KEY (file_id, tag_id)
    ) WITHOUT ROWID;
    CREATE TABLE smart_folders (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL,
      query TEXT NOT NULL,
      sort TEXT,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE snapshots (
      id INTEGER PRIMARY KEY,
      created_at INTEGER NOT NULL,
      label TEXT,
      data TEXT
    );
    CREATE TABLE operations (
      id INTEGER PRIMARY KEY,
      created_at INTEGER NOT NULL,
      kind TEXT NOT NULL,
      file_id TEXT,
      payload TEXT NOT NULL,
      undo_payload TEXT,
      state TEXT NOT NULL DEFAULT 'pending',
      error TEXT,
      finished_at INTEGER
    );
    CREATE TABLE tasks (
      id INTEGER PRIMARY KEY,
      kind TEXT NOT NULL,
      state TEXT NOT NULL DEFAULT 'queued',
      progress REAL,
      payload TEXT,
      created_at INTEGER NOT NULL,
      updated_at INTEGER
    );

    ALTER TABLE folders ADD COLUMN trashed INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE folders ADD COLUMN drive_id TEXT;

    CREATE VIRTUAL TABLE files_fts USING fts5(
      name,
      rel_path,
      tokenize='unicode61 remove_diacritics 2'
    );
    CREATE TRIGGER files_ai AFTER INSERT ON files BEGIN
      INSERT INTO files_fts(rowid, name, rel_path)
        VALUES (new.rid, new.name, COALESCE(new.rel_path, ''));
    END;
    CREATE TRIGGER files_ad AFTER DELETE ON files BEGIN
      DELETE FROM files_fts WHERE rowid = old.rid;
    END;
    CREATE TRIGGER files_au AFTER UPDATE OF name, rel_path ON files BEGIN
      DELETE FROM files_fts WHERE rowid = old.rid;
      INSERT INTO files_fts(rowid, name, rel_path)
        VALUES (new.rid, new.name, COALESCE(new.rel_path, ''));
    END;

    INSERT INTO files(id, name, mime_type, parent_id, rel_path, in_my_drive,
                      size, modified_time, duration_ms, width, height)
      SELECT id, name, mime_type, parent_id, rel_path, in_my_drive,
             size, modified_time, duration_ms, width, height
      FROM videos ORDER BY rowid;
    INSERT INTO file_local(file_id, last_opened, thumb_status, thumb_modified)
      SELECT id, COALESCE(last_opened, 0), COALESCE(thumb_status, 'pending'),
             thumb_modified
      FROM videos;

    DROP TABLE videos;
    DROP TABLE videos_fts;

    CREATE VIEW videos AS
      SELECT f.id, f.name, f.parent_id, f.rel_path, f.in_my_drive, f.mime_type,
             f.size, f.modified_time, f.duration_ms, f.width, f.height,
             COALESCE(l.thumb_status, 'pending') AS thumb_status,
             l.thumb_modified,
             COALESCE(l.last_opened, 0) AS last_opened
      FROM files f LEFT JOIN file_local l ON l.file_id = f.id
      WHERE f.mime_type LIKE 'video/%' AND f.trashed = 0;
  ''');
}

/// An unversioned database that already has the v2+ shape (written by a
/// newer build, version lost) is treated as v2, v3, or v4 instead of v0.
int _inferVersion(Database db, int recorded) {
  if (recorded != 0 || !_hasTable(db, 'files')) return recorded;
  final hasView = db
      .select(
        "SELECT 1 FROM sqlite_master WHERE type = 'view' AND name = 'videos'",
      )
      .isNotEmpty;
  final int inferred;
  if (hasView) {
    inferred = 2;
  } else if (_hasTable(db, 'transient_artifacts')) {
    inferred = 5;
  } else if (_hasColumn(db, 'file_local', 'is_custom_thumb')) {
    inferred = 4;
  } else {
    inferred = 3;
  }
  db.execute('PRAGMA user_version = $inferred;');
  return inferred;
}

int _userVersion(Database db) =>
    db.select('PRAGMA user_version').first.values.first as int;

/// Brings [db] to the latest schema version. Safe to call from several
/// isolates at once: each step re-checks the version under `BEGIN IMMEDIATE`.
/// Throws [StateError] if the DB was written by a newer app.
void runLibraryMigrations(Database db) {
  final latest = latestLibrarySchemaVersion;
  var current = _inferVersion(db, _userVersion(db));
  if (current > latest) {
    throw StateError(
      'Library database is schema version $current but this app only knows '
      'version $latest. Update the app; refusing to open it.',
    );
  }
  if (current == latest) return;

  _backupBeforeMigrating(db, current);

  for (final m in libraryMigrations) {
    if (m.toVersion <= current) continue;
    inImmediateTransaction(db, () {
      // Another isolate may have migrated while we waited for the lock.
      current = _userVersion(db);
      if (current > latest) {
        throw StateError(
          'Library database is schema version $current but this app only knows '
          'version $latest. Update the app; refusing to open it.',
        );
      }
      if (current < m.toVersion) {
        m.apply(db);
        db.execute('PRAGMA user_version = ${m.toVersion};');
        current = m.toVersion;
      }
    });
  }
}

String _two(int n) => n.toString().padLeft(2, '0');
int _backupSeq = 0;

void _backupBeforeMigrating(Database db, int from) {
  // `videos` is a table before v2 and a view after; `files` exists from v2.
  final hasData = db
      .select("SELECT 1 FROM sqlite_master WHERE name IN ('videos', 'files')")
      .isNotEmpty;
  if (!hasData) return;
  final path = db.select('PRAGMA database_list').first['file'] as String?;
  if (path == null || path.isEmpty) return; // in-memory

  final t = DateTime.now();
  final stamp =
      '${t.year}${_two(t.month)}${_two(t.day)}${_two(t.hour)}${_two(t.minute)}${_two(t.second)}';
  final backup = '$path.bak-v$from-$stamp';
  // Write via a unique temp file so concurrent isolates never collide inside
  // VACUUM INTO; a same-second backup already present covers this state.
  if (!File(backup).existsSync()) {
    final tmp =
        '$backup.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}-${_backupSeq++}';
    try {
      db.execute('VACUUM INTO ?', [tmp]);
      if (!File(backup).existsSync()) {
        File(tmp).renameSync(backup);
      }
    } on FileSystemException {
      if (!File(backup).existsSync()) rethrow;
    } finally {
      final tmpFile = File(tmp);
      if (tmpFile.existsSync()) {
        try {
          tmpFile.deleteSync();
        } on FileSystemException catch (e) {
          AppLogger.instance.warn(
            'Migrations',
            'Failed to delete temp backup file $tmp',
            e,
          );
        }
      }
    }
  }
  _pruneBackups(path);
}

void _pruneBackups(String dbPath) {
  final pattern = RegExp(
    '^${RegExp.escape(p.basename(dbPath))}\\.bak-v\\d+-(\\d{14})\$',
  );
  final backups = <(String, File)>[
    for (final e in Directory(p.dirname(dbPath)).listSync())
      if (e is File)
        if (pattern.firstMatch(p.basename(e.path)) case final m?) (m[1]!, e),
  ]..sort((a, b) => b.$1.compareTo(a.$1)); // newest timestamp first
  for (final (_, f) in backups.skip(_keepBackups)) {
    try {
      f.deleteSync();
    } on FileSystemException {
      // Best effort; a stale backup is harmless.
    }
  }
}
