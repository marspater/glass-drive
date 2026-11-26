import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/models/drive_models.dart';
import 'path_utils.dart';
import 'smart_search_parser.dart';

/// Opens a SQLite connection configured for WAL mode and safe concurrent access.
Database openLibraryDatabase(String dbPath) {
  final parent = Directory(p.dirname(dbPath));
  if (!parent.existsSync()) {
    parent.createSync(recursive: true);
  }
  final db = sqlite3.open(dbPath);
  db.execute('PRAGMA journal_mode=WAL;');
  db.execute('PRAGMA synchronous=NORMAL;');
  db.execute('PRAGMA busy_timeout=5000;');
  return db;
}

/// Returns true if [error] represents `SQLITE_BUSY` (5) or `SQLITE_LOCKED` (6).
bool isSqliteBusyError(Object error) {
  if (error is! SqliteException) return false;
  final code = error.resultCode;
  if (code == 5 || code == 6) return true;
  final msg = error.message.toLowerCase();
  return msg.contains('database is locked') || msg.contains('busy');
}

/// Retries synchronous SQLite operations on `SQLITE_BUSY` / `SQLITE_LOCKED` with jittered backoff.
T withSqliteBusyRetry<T>(
  T Function() action, {
  int maxAttempts = 5,
  int baseDelayMs = 15,
}) {
  final rng = math.Random();
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    try {
      return action();
    } catch (e) {
      if (!isSqliteBusyError(e) || attempt == maxAttempts - 1) {
        rethrow;
      }
      final backoffMs = baseDelayMs * (1 << attempt) + rng.nextInt(15);
      sleep(Duration(milliseconds: backoffMs));
    }
  }
  throw StateError('Unreachable');
}

/// Ensures the permanent schema, indexes, and FTS5 table exist without dropping existing data.
void ensureLibrarySchema(Database db) {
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

/// Rebuilds `videos_fts` from `videos` inside the caller's transaction (or standalone).
void rebuildVideosFts(Database db) {
  db.execute('DELETE FROM videos_fts;');
  db.execute(
    "INSERT INTO videos_fts(video_id, name, rel_path) SELECT id, name, COALESCE(rel_path, '') FROM videos;",
  );
}

/// SQLite repository for querying and updating the Drive video library.
class LibraryDatabase {
  LibraryDatabase({required this.dbPath, required this.thumbsDirPath});

  final String dbPath;
  final String thumbsDirPath;

  Database? _db;

  Database get _conn {
    final existing = _db;
    if (existing != null) return existing;
    final opened = openLibraryDatabase(dbPath);
    ensureLibrarySchema(opened);
    _db = opened;
    return opened;
  }

  void initialize() {
    final thumbsDir = Directory(thumbsDirPath);
    if (!thumbsDir.existsSync()) {
      thumbsDir.createSync(recursive: true);
    }
    withSqliteBusyRetry(() {
      final db = _conn;
      ensureFtsSynced(db);
    });
  }

  /// Automatically populates `videos_fts` if empty or out-of-sync with `videos`.
  void ensureFtsSynced([Database? database]) {
    final db = database ?? _conn;
    final counts = db.select(
      'SELECT (SELECT COUNT(*) FROM videos) AS vc, (SELECT COUNT(*) FROM videos_fts) AS fc',
    );
    final vc = (counts.first['vc'] as int?) ?? 0;
    final fc = (counts.first['fc'] as int?) ?? 0;
    if (vc != fc) {
      db.execute('BEGIN IMMEDIATE;');
      try {
        rebuildVideosFts(db);
        db.execute('COMMIT;');
      } catch (_) {
        db.execute('ROLLBACK;');
        rethrow;
      }
    }
  }

  String _readRootId(Database db) {
    final rows = db.select("SELECT value FROM meta WHERE key = 'root_id'");
    if (rows.isEmpty) return 'root';
    return (rows.first['value'] as String?) ?? 'root';
  }

  FolderTreeResult getFolderTree() {
    return withSqliteBusyRetry(() {
      final db = _conn;
      final rootId = _readRootId(db);

      final folderRows = db.select(
        'SELECT id, name, parent_id, rel_path FROM folders '
        'WHERE in_my_drive = 1 ORDER BY name COLLATE NOCASE',
      );

      final directCounts = <String, int>{};
      for (final row in db.select(
        'SELECT parent_id, COUNT(*) AS cnt FROM videos '
        'WHERE in_my_drive = 1 GROUP BY parent_id',
      )) {
        final pid = (row['parent_id'] as String?) ?? rootId;
        directCounts[pid] = (row['cnt'] as int?) ?? 0;
      }

      final totalMyDrive =
          (db
                  .select(
                    'SELECT COUNT(*) AS c FROM videos WHERE in_my_drive = 1',
                  )
                  .first['c']
              as int?) ??
          0;
      final totalShared =
          (db
                  .select(
                    'SELECT COUNT(*) AS c FROM videos WHERE in_my_drive = 0',
                  )
                  .first['c']
              as int?) ??
          0;
      final totalRecent =
          (db
                  .select(
                    'SELECT COUNT(*) AS c FROM videos WHERE last_opened > 0',
                  )
                  .first['c']
              as int?) ??
          0;

      final childrenMap = <String, List<_FolderStub>>{};
      for (final row in folderRows) {
        final id = row['id'] as String;
        final name = row['name'] as String;
        final parentId = row['parent_id'] as String?;
        final relPath = (row['rel_path'] as String?) ?? '';
        final key = (parentId == null || parentId.isEmpty) ? rootId : parentId;
        childrenMap
            .putIfAbsent(key, () => <_FolderStub>[])
            .add(
              _FolderStub(
                id: id,
                name: name,
                parentId: parentId,
                relPath: relPath,
                directCount: directCounts[id] ?? 0,
              ),
            );
      }

      (List<DriveFolder>, int) attach(String parentId, Set<String> visiting) {
        final nodes = childrenMap[parentId] ?? const <_FolderStub>[];
        final kept = <DriveFolder>[];
        var subtotal = 0;
        for (final node in nodes) {
          if (visiting.contains(node.id)) continue;
          visiting.add(node.id);
          final (kids, kidTotal) = attach(node.id, visiting);
          visiting.remove(node.id);
          final totalCount = node.directCount + kidTotal;
          subtotal += totalCount;
          if (totalCount > 0) {
            kept.add(
              DriveFolder(
                id: node.id,
                name: node.name,
                parentId: node.parentId,
                relPath: node.relPath,
                directCount: node.directCount,
                totalCount: totalCount,
                children: kids,
              ),
            );
          }
        }
        return (kept, subtotal);
      }

      final (topFolders, _) = attach(rootId, <String>{rootId});

      return FolderTreeResult(
        rootId: rootId,
        rootDirectCount: directCounts[rootId] ?? 0,
        totalMyDrive: totalMyDrive,
        totalShared: totalShared,
        totalRecent: totalRecent,
        folders: topFolders,
      );
    });
  }

  VideoQueryResult queryVideos(VideoQuery query) {
    final stopwatch = Stopwatch()..start();
    return withSqliteBusyRetry(() {
      final db = _conn;
      final rootId = _readRootId(db);
      final limit = query.limit.clamp(1, 5000);
      final offset = math.max(0, query.offset);

      final parsed = SmartSearchParser.parse(query.searchQuery);
      final isSearching = query.searchQuery.trim().isNotEmpty;

      var sortSql = _sortSqlFor(query.sort);
      final where = <String>[];
      final args = <Object?>[];
      var breadcrumbs = <BreadcrumbItem>[];
      final subfolders = <SubfolderCard>[];

      // Scope & folder filtering
      if (isSearching && query.searchAllDrive) {
        if (query.scope == LibraryScope.sharedWebOnly) {
          where.add('v.in_my_drive = 0');
          breadcrumbs = const <BreadcrumbItem>[
            BreadcrumbItem(id: '', name: 'Shared with me (Web Only)'),
          ];
        } else {
          breadcrumbs = const <BreadcrumbItem>[
            BreadcrumbItem(id: '', name: 'All Drive'),
          ];
        }
      } else {
        switch (query.scope) {
          case LibraryScope.sharedWebOnly:
            where.add('v.in_my_drive = 0');
            breadcrumbs = const <BreadcrumbItem>[
              BreadcrumbItem(id: '', name: 'Shared with me (Web Only)'),
            ];
          case LibraryScope.recentlyWatched:
            where.add('v.last_opened > 0');
            breadcrumbs = const <BreadcrumbItem>[
              BreadcrumbItem(id: '', name: 'Recently Watched'),
            ];
            sortSql = 'v.last_opened DESC';
          case LibraryScope.allVideos:
            where.add('v.in_my_drive = 1');
            breadcrumbs = const <BreadcrumbItem>[
              BreadcrumbItem(id: '', name: 'All Videos'),
            ];
          case LibraryScope.myDrive:
            where.add('v.in_my_drive = 1');
            final targetFolder = query.folderId.trim().isEmpty
                ? rootId
                : query.folderId.trim();
            var folderRelPath = '';

            if (targetFolder == rootId) {
              breadcrumbs = <BreadcrumbItem>[
                BreadcrumbItem(id: rootId, name: 'My Drive'),
              ];
            } else {
              final fRows = db.select(
                'SELECT id, name, parent_id, rel_path FROM folders WHERE id = ?',
                [targetFolder],
              );
              final fRow = fRows.isNotEmpty ? fRows.first : null;
              folderRelPath = (fRow?['rel_path'] as String?) ?? '';

              final chain = <BreadcrumbItem>[];
              var cur = fRow;
              final seen = <String>{};
              while (cur != null) {
                final cid = cur['id'] as String;
                if (!seen.add(cid)) break;
                chain.add(BreadcrumbItem(id: cid, name: cur['name'] as String));
                final pid = cur['parent_id'] as String?;
                if (pid == null || pid.isEmpty || pid == rootId) break;
                final nextRows = db.select(
                  'SELECT id, name, parent_id, rel_path FROM folders WHERE id = ?',
                  [pid],
                );
                cur = nextRows.isNotEmpty ? nextRows.first : null;
              }
              breadcrumbs = <BreadcrumbItem>[
                BreadcrumbItem(id: rootId, name: 'My Drive'),
                ...chain.reversed,
              ];
            }

            if (query.recursive &&
                targetFolder != rootId &&
                folderRelPath.isNotEmpty) {
              where.add("v.rel_path LIKE ? ESCAPE '\\'");
              args.add('${escapeSqlLike(folderRelPath)}/%');
            } else if (query.recursive && targetFolder == rootId) {
              // All My Drive videos already filtered by v.in_my_drive = 1.
            } else {
              where.add('v.parent_id = ?');
              args.add(targetFolder);
            }

            if (!isSearching && !query.recursive) {
              final subRows = db.select(
                'SELECT id, name, rel_path FROM folders '
                'WHERE parent_id = ? AND in_my_drive = 1 ORDER BY name COLLATE NOCASE',
                [targetFolder],
              );
              for (final sf in subRows) {
                final sfId = sf['id'] as String;
                final sfName = sf['name'] as String;
                final prefix = (sf['rel_path'] as String?) ?? '';
                final likePrefix = '${escapeSqlLike(prefix)}/%';

                final cntRow = db.select(
                  'SELECT COUNT(*) AS c FROM videos '
                  "WHERE in_my_drive = 1 AND (parent_id = ? OR (rel_path != '' AND rel_path LIKE ? ESCAPE '\\'))",
                  [sfId, likePrefix],
                ).first;
                final cnt = (cntRow['c'] as int?) ?? 0;

                if (cnt > 0) {
                  final previewRows = db.select(
                    'SELECT id FROM videos '
                    "WHERE in_my_drive = 1 AND thumb_status = 'ok' "
                    "AND (parent_id = ? OR (rel_path != '' AND rel_path LIKE ? ESCAPE '\\')) "
                    'ORDER BY modified_time DESC LIMIT 4',
                    [sfId, likePrefix],
                  );
                  subfolders.add(
                    SubfolderCard(
                      id: sfId,
                      name: sfName,
                      relPath: prefix,
                      videoCount: cnt,
                      previewVideoIds: <String>[
                        for (final r in previewRows) r['id'] as String,
                      ],
                    ),
                  );
                }
              }
            }
        }
      }

      // Structured smart search filters
      _appendSmartFilters(parsed, where, args);

      final baseWhereClause = where.isEmpty ? '1=1' : where.join(' AND ');
      final ftsQuery = parsed.buildFtsMatchQuery();

      List<DriveVideo> videos;
      int total;

      if (ftsQuery != null) {
        // Primary FTS5 query
        final ftsRows = db.select(
          '''
          SELECT v.id, v.name, v.parent_id, v.rel_path, v.in_my_drive, v.mime_type, v.size,
                 v.modified_time, v.duration_ms, v.width, v.height, v.thumb_status, v.last_opened
          FROM videos v
          JOIN videos_fts fts ON fts.video_id = v.id
          WHERE $baseWhereClause AND videos_fts MATCH ?
          ORDER BY $sortSql
          ''',
          [...args, ftsQuery],
        );

        final matched = <({DriveVideo video, int score})>[
          for (final r in ftsRows)
            () {
              final v = _videoFromRow(r);
              return (
                video: v,
                score: SmartSearchParser.scoreVideo(
                  name: v.name,
                  relPath: v.relPath,
                  parsed: parsed,
                ),
              );
            }(),
        ];

        // Typo-tolerant fuzzy fallback when FTS5 yields 0 hits
        if (matched.isEmpty && parsed.freeTerms.any((t) => t.length >= 3)) {
          final seenIds = <String>{for (final m in matched) m.video.id};
          final candidateRows = db.select('''
            SELECT v.id, v.name, v.parent_id, v.rel_path, v.in_my_drive, v.mime_type, v.size,
                   v.modified_time, v.duration_ms, v.width, v.height, v.thumb_status, v.last_opened
            FROM videos v
            WHERE $baseWhereClause
            ORDER BY $sortSql
            ''', args);

          for (final r in candidateRows) {
            final vid = r['id'] as String;
            if (seenIds.contains(vid)) continue;
            final name = r['name'] as String;
            final relPath = (r['rel_path'] as String?) ?? '';
            final allTermsFuzzy = parsed.freeTerms.every(
              (term) => SmartSearchParser.fuzzyMatches(
                term: term,
                name: name,
                relPath: relPath,
              ),
            );
            if (allTermsFuzzy) {
              final v = _videoFromRow(r);
              matched.add((
                video: v,
                score: SmartSearchParser.scoreVideo(
                  name: v.name,
                  relPath: v.relPath,
                  parsed: parsed,
                  isFuzzy: true,
                ),
              ));
            }
          }
        }

        // Stable rank sort (higher score first; preserve SQL tie-break order)
        matched.sort((a, b) => b.score.compareTo(a.score));
        total = matched.length;
        final end = math.min(offset + limit, total);
        videos = offset < total
            ? <DriveVideo>[for (var i = offset; i < end; i++) matched[i].video]
            : const <DriveVideo>[];
      } else if (parsed.exactPhrases.isNotEmpty) {
        final rows = db.select('''
          SELECT v.id, v.name, v.parent_id, v.rel_path, v.in_my_drive, v.mime_type, v.size,
                 v.modified_time, v.duration_ms, v.width, v.height, v.thumb_status, v.last_opened
          FROM videos v
          WHERE $baseWhereClause
          ORDER BY $sortSql
          ''', args);
        final matched = <({DriveVideo video, int score})>[
          for (final r in rows)
            () {
              final v = _videoFromRow(r);
              return (
                video: v,
                score: SmartSearchParser.scoreVideo(
                  name: v.name,
                  relPath: v.relPath,
                  parsed: parsed,
                ),
              );
            }(),
        ];
        matched.sort((a, b) => b.score.compareTo(a.score));
        total = matched.length;
        final end = math.min(offset + limit, total);
        videos = offset < total
            ? <DriveVideo>[for (var i = offset; i < end; i++) matched[i].video]
            : const <DriveVideo>[];
      } else {
        total =
            (db
                    .select(
                      'SELECT COUNT(*) AS c FROM videos v WHERE $baseWhereClause',
                      args,
                    )
                    .first['c']
                as int?) ??
            0;

        final rows = db.select(
          '''
          SELECT v.id, v.name, v.parent_id, v.rel_path, v.in_my_drive, v.mime_type, v.size,
                 v.modified_time, v.duration_ms, v.width, v.height, v.thumb_status, v.last_opened
          FROM videos v
          WHERE $baseWhereClause
          ORDER BY $sortSql
          LIMIT ? OFFSET ?
          ''',
          [...args, limit, offset],
        );
        videos = <DriveVideo>[for (final r in rows) _videoFromRow(r)];
      }

      stopwatch.stop();
      return VideoQueryResult(
        breadcrumbs: breadcrumbs,
        subfolders: subfolders,
        videos: videos,
        total: total,
        limit: limit,
        offset: offset,
        matchedTerms: parsed.matchedTerms,
        queryElapsedMs: stopwatch.elapsedMilliseconds,
      );
    });
  }

  void _appendSmartFilters(
    ParsedSmartSearch parsed,
    List<String> where,
    List<Object?> args,
  ) {
    if (parsed.resolutions.isNotEmpty) {
      final resClauses = <String>[];
      for (final res in parsed.resolutions) {
        switch (res) {
          case '4k':
            resClauses.add(
              '(MAX(v.width, v.height) >= 3840 OR MIN(v.width, v.height) >= 2160)',
            );
          case '1080p':
            resClauses.add(
              '((MAX(v.width, v.height) >= 1920 OR MIN(v.width, v.height) >= 1080) '
              'AND MAX(v.width, v.height) < 3840 AND MIN(v.width, v.height) < 2160)',
            );
          case '720p':
            resClauses.add(
              '((MAX(v.width, v.height) >= 1280 OR MIN(v.width, v.height) >= 720) '
              'AND MAX(v.width, v.height) < 1920 AND MIN(v.width, v.height) < 1080)',
            );
          case 'hd':
            resClauses.add(
              '(MAX(v.width, v.height) >= 1280 OR MIN(v.width, v.height) >= 720)',
            );
        }
      }
      if (resClauses.isNotEmpty) {
        where.add('(${resClauses.join(' OR ')})');
      }
    }

    if (parsed.orientations.contains('portrait') &&
        !parsed.orientations.contains('landscape')) {
      where.add('(v.height > v.width AND v.width > 0)');
    } else if (parsed.orientations.contains('landscape') &&
        !parsed.orientations.contains('portrait')) {
      where.add('(v.width >= v.height AND v.width > 0)');
    }

    if (parsed.minDurationMs != null) {
      where.add('v.duration_ms >= ?');
      args.add(parsed.minDurationMs);
    }
    if (parsed.maxDurationMs != null) {
      where.add('(v.duration_ms > 0 AND v.duration_ms <= ?)');
      args.add(parsed.maxDurationMs);
    }

    if (parsed.minSizeBytes != null) {
      where.add('v.size >= ?');
      args.add(parsed.minSizeBytes);
    }
    if (parsed.maxSizeBytes != null) {
      where.add('(v.size > 0 AND v.size <= ?)');
      args.add(parsed.maxSizeBytes);
    }

    for (final folder in parsed.folderFilters) {
      where.add("v.rel_path LIKE ? ESCAPE '\\'");
      args.add('%${escapeSqlLike(folder)}%');
    }

    if (parsed.extensions.isNotEmpty) {
      final extClauses = <String>[];
      for (final ext in parsed.extensions) {
        extClauses.add("LOWER(v.name) LIKE ? ESCAPE '\\'");
        args.add('%.${escapeSqlLike(ext)}');
      }
      where.add('(${extClauses.join(' OR ')})');
    }

    if (parsed.years.isNotEmpty) {
      final yrClauses = <String>[];
      for (final yr in parsed.years) {
        yrClauses.add("v.modified_time LIKE ? ESCAPE '\\'");
        args.add('${escapeSqlLike(yr)}-%');
      }
      where.add('(${yrClauses.join(' OR ')})');
    }

    if (parsed.watchedFilter == true) {
      where.add('v.last_opened > 0');
    } else if (parsed.watchedFilter == false) {
      where.add('v.last_opened = 0');
    }

    for (final phrase in parsed.exactPhrases) {
      where.add("(v.name LIKE ? ESCAPE '\\' OR v.rel_path LIKE ? ESCAPE '\\')");
      final like = '%${escapeSqlLike(phrase)}%';
      args.add(like);
      args.add(like);
    }

    for (final neg in parsed.negatedTerms) {
      where.add(
        "(v.name NOT LIKE ? ESCAPE '\\' AND COALESCE(v.rel_path, '') NOT LIKE ? ESCAPE '\\')",
      );
      final like = '%${escapeSqlLike(neg)}%';
      args.add(like);
      args.add(like);
    }
  }

  DriveVideo _videoFromRow(Row r) => DriveVideo(
    id: r['id'] as String,
    name: r['name'] as String,
    parentId: r['parent_id'] as String?,
    relPath: (r['rel_path'] as String?) ?? '',
    inMyDrive: ((r['in_my_drive'] as int?) ?? 0) == 1,
    mimeType: (r['mime_type'] as String?) ?? '',
    size: (r['size'] as int?) ?? 0,
    modifiedTime: (r['modified_time'] as String?) ?? '',
    durationMs: (r['duration_ms'] as int?) ?? 0,
    width: (r['width'] as int?) ?? 0,
    height: (r['height'] as int?) ?? 0,
    thumbStatus: (r['thumb_status'] as String?) ?? 'pending',
    lastOpened: (r['last_opened'] as int?) ?? 0,
  );

  LibraryStats getLibraryStats() {
    return withSqliteBusyRetry(() {
      final db = _conn;
      final total =
          (db.select('SELECT COUNT(*) AS c FROM videos').first['c'] as int?) ??
          0;
      final myDrive =
          (db
                  .select(
                    'SELECT COUNT(*) AS c FROM videos WHERE in_my_drive = 1',
                  )
                  .first['c']
              as int?) ??
          0;
      final thumbsOk =
          (db
                  .select(
                    "SELECT COUNT(*) AS c FROM videos WHERE thumb_status = 'ok'",
                  )
                  .first['c']
              as int?) ??
          0;
      final thumbsFailed =
          (db
                  .select(
                    "SELECT COUNT(*) AS c FROM videos WHERE thumb_status = 'failed'",
                  )
                  .first['c']
              as int?) ??
          0;
      final thumbsNone =
          (db
                  .select(
                    "SELECT COUNT(*) AS c FROM videos WHERE thumb_status = 'none'",
                  )
                  .first['c']
              as int?) ??
          0;
      final lastSyncRows = db.select(
        "SELECT value FROM meta WHERE key = 'last_sync'",
      );
      final lastSync = lastSyncRows.isNotEmpty
          ? lastSyncRows.first['value'] as String?
          : null;

      var thumbFiles = 0;
      var thumbDiskBytes = 0;
      final dir = Directory(thumbsDirPath);
      if (dir.existsSync()) {
        try {
          for (final entity in dir.listSync(followLinks: false)) {
            if (entity is File) {
              final name = p.basename(entity.path);
              if (!name.startsWith('.') && name.endsWith('.jpg')) {
                thumbFiles++;
                try {
                  thumbDiskBytes += entity.lengthSync();
                } on FileSystemException {
                  // Ignore transient file stat error.
                }
              }
            }
          }
        } on FileSystemException {
          // Ignore directory scan error.
        }
      }

      return LibraryStats(
        totalVideos: total,
        myDriveVideos: myDrive,
        sharedOnlyVideos: total - myDrive,
        thumbsOk: thumbsOk,
        thumbsFailed: thumbsFailed,
        thumbsNone: thumbsNone,
        thumbFiles: thumbFiles,
        thumbDiskBytes: thumbDiskBytes,
        lastSync: lastSync,
      );
    });
  }

  void markVideoOpened(String videoId) {
    withSqliteBusyRetry(() {
      final epochSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      _conn.execute('UPDATE videos SET last_opened = ? WHERE id = ?', [
        epochSeconds,
        videoId,
      ]);
    });
  }

  List<String> getRecentSearches() {
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        "SELECT value FROM meta WHERE key = 'recent_searches'",
      );
      if (rows.isEmpty) return const <String>[];
      final raw = rows.first['value'] as String?;
      if (raw == null || raw.isEmpty) return const <String>[];
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded.whereType<String>().toList();
        }
      } catch (_) {
        // Ignore malformed JSON.
      }
      return const <String>[];
    });
  }

  void saveRecentSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    withSqliteBusyRetry(() {
      final existing = getRecentSearches();
      final lower = trimmed.toLowerCase();
      final updated = <String>[
        trimmed,
        for (final item in existing)
          if (item.toLowerCase() != lower) item,
      ];
      if (updated.length > 12) {
        updated.removeRange(12, updated.length);
      }
      _conn.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES('recent_searches', ?)",
        [jsonEncode(updated)],
      );
    });
  }

  void clearRecentSearches() {
    withSqliteBusyRetry(() {
      _conn.execute("DELETE FROM meta WHERE key = 'recent_searches'");
    });
  }

  void close() {
    _db?.close();
    _db = null;
  }

  static String _sortSqlFor(VideoSort sort) {
    switch (sort) {
      case VideoSort.modifiedDesc:
        return 'v.modified_time DESC, v.name COLLATE NOCASE ASC';
      case VideoSort.modifiedAsc:
        return 'v.modified_time ASC, v.name COLLATE NOCASE ASC';
      case VideoSort.nameAsc:
        return 'v.name COLLATE NOCASE ASC';
      case VideoSort.nameDesc:
        return 'v.name COLLATE NOCASE DESC';
      case VideoSort.durationDesc:
        return 'v.duration_ms DESC, v.name COLLATE NOCASE ASC';
      case VideoSort.durationAsc:
        return 'v.duration_ms ASC, v.name COLLATE NOCASE ASC';
      case VideoSort.sizeDesc:
        return 'v.size DESC, v.name COLLATE NOCASE ASC';
      case VideoSort.sizeAsc:
        return 'v.size ASC, v.name COLLATE NOCASE ASC';
      case VideoSort.resolutionDesc:
        return '(v.width * v.height) DESC, v.duration_ms DESC';
      case VideoSort.openedDesc:
        return 'v.last_opened DESC, v.modified_time DESC';
    }
  }
}

class _FolderStub {
  const _FolderStub({
    required this.id,
    required this.name,
    required this.parentId,
    required this.relPath,
    required this.directCount,
  });

  final String id;
  final String name;
  final String? parentId;
  final String relPath;
  final int directCount;
}
