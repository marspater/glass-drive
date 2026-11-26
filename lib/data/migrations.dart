import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// One schema step: brings the DB to [toVersion]. Runs inside a transaction.
typedef Migration = ({int toVersion, void Function(Database db) apply});

const int _keepBackups = 3;

/// Ordered, append-only. Version 1 is the original unversioned schema; it is
/// all `IF NOT EXISTS`, so it is a no-op on legacy databases.
final List<Migration> libraryMigrations = [(toVersion: 1, apply: _v1)];

int get latestLibrarySchemaVersion => libraryMigrations.last.toVersion;

void _v1(Database db) {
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

int _userVersion(Database db) =>
    db.select('PRAGMA user_version').first.values.first as int;

/// Brings [db] to the latest schema version. Safe to call from several
/// isolates at once: each step re-checks the version under `BEGIN IMMEDIATE`.
/// Throws [StateError] if the DB was written by a newer app.
void runLibraryMigrations(Database db) {
  final latest = latestLibrarySchemaVersion;
  var current = _userVersion(db);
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
    db.execute('BEGIN IMMEDIATE;');
    try {
      // Another isolate may have migrated while we waited for the lock.
      current = _userVersion(db);
      if (current < m.toVersion) {
        m.apply(db);
        db.execute('PRAGMA user_version = ${m.toVersion};');
        current = m.toVersion;
      }
      db.execute('COMMIT;');
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

void _backupBeforeMigrating(Database db, int from) {
  final hasData = db
      .select(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='videos'",
      )
      .isNotEmpty;
  if (!hasData) return;
  final path = db.select('PRAGMA database_list').first['file'] as String?;
  if (path == null || path.isEmpty) return; // in-memory

  final t = DateTime.now();
  final stamp =
      '${t.year}${_two(t.month)}${_two(t.day)}${_two(t.hour)}${_two(t.minute)}${_two(t.second)}';
  final backup = '$path.bak-v$from-$stamp';
  // A same-second backup from another isolate already covers this state.
  if (!File(backup).existsSync()) {
    db.execute('VACUUM INTO ?', [backup]);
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
