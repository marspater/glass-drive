import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/models/drive_models.dart';
import 'index_writer.dart' as iw;
import 'migrations.dart';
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

/// Brings the schema to the latest version (see migrations.dart), backing up
/// existing data first. Throws [StateError] for a DB from a newer app.
void ensureLibrarySchema(Database db) => runLibraryMigrations(db);

/// Rebuilds `files_fts` from `files` inside the caller's transaction (or
/// standalone). Triggers keep it in sync normally; this repairs drift.
void rebuildFilesFts(Database db) {
  db.execute('DELETE FROM files_fts;');
  db.execute(
    "INSERT INTO files_fts(rowid, name, rel_path) SELECT rid, name, COALESCE(rel_path, '') FROM files;",
  );
}

const _lastOpened = 'COALESCE(l.last_opened, 0)';
const _thumbStatus = "COALESCE(l.thumb_status, 'pending')";
const _fileFrom = 'files f LEFT JOIN file_local l ON l.file_id = f.id';
const _fileCols =
    'f.id, f.name, f.parent_id, f.rel_path, f.in_my_drive, f.mime_type, f.size, '
    'f.modified_time, f.duration_ms, f.width, f.height, f.created_time, f.starred, '
    'f.trashed, f.md5, f.owner_email, f.shared, f.drive_id, '
    "$_thumbStatus AS thumb_status, $_lastOpened AS last_opened";
// Videos that are not in the trash: what Home, Videos and Recent count.
const _liveVideo = "f.mime_type LIKE 'video/%' AND f.trashed = 0";

// Every file that is not in the trash: what All files counts.
const _liveFile = 'f.trashed = 0';

/// SQL for the Type chip; null for [FileKindFilter.all].
String? _kindSql(FileKindFilter kind) => switch (kind) {
  FileKindFilter.all => null,
  FileKindFilter.videos => "f.mime_type LIKE 'video/%'",
  FileKindFilter.images => "f.mime_type LIKE 'image/%'",
  FileKindFilter.audio => "f.mime_type LIKE 'audio/%'",
  FileKindFilter.pdfs => "f.mime_type = 'application/pdf'",
  FileKindFilter.documents =>
    "(f.mime_type LIKE 'text/%' OR f.mime_type LIKE 'application/vnd.google-apps.%' "
        "OR f.mime_type LIKE 'application/vnd.openxmlformats-officedocument.%' "
        "OR f.mime_type LIKE 'application/vnd.oasis.opendocument.%' "
        "OR f.mime_type IN ('application/msword', 'application/rtf', 'application/vnd.ms-excel', 'application/vnd.ms-powerpoint'))",
};

bool _hasFuzzyTerms(ParsedSmartSearch parsed) =>
    parsed.freeTerms.any((t) => t.length >= 3);

/// True when [query] can reach the fuzzy fallback, which scans every row.
bool needsFuzzy(FileQuery query) {
  final parsed = SmartSearchParser.parse(query.searchQuery);
  return parsed.buildFtsMatchQuery() != null && _hasFuzzyTerms(parsed);
}

/// Counts the `.jpg` thumbnails in [dirPath] and their total size.
({int files, int bytes}) scanThumbsDir(String dirPath) {
  var files = 0;
  var bytes = 0;
  final dir = Directory(dirPath);
  if (dir.existsSync()) {
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (!name.startsWith('.') && name.endsWith('.jpg')) {
            files++;
            try {
              bytes += entity.lengthSync();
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
  return (files: files, bytes: bytes);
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

  /// Rebuilds `files_fts` if its row count differs from `files`.
  void ensureFtsSynced([Database? database]) {
    final db = database ?? _conn;
    final counts = db.select(
      'SELECT (SELECT COUNT(*) FROM files) AS vc, (SELECT COUNT(*) FROM files_fts) AS fc',
    );
    final vc = (counts.first['vc'] as int?) ?? 0;
    final fc = (counts.first['fc'] as int?) ?? 0;
    if (vc != fc) {
      db.execute('BEGIN IMMEDIATE;');
      try {
        rebuildFilesFts(db);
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
        'WHERE in_my_drive = 1 AND trashed = 0 ORDER BY name COLLATE NOCASE',
      );

      final directCounts = <String, int>{};
      for (final row in db.select(
        'SELECT f.parent_id, COUNT(*) AS cnt FROM files f '
        'WHERE f.in_my_drive = 1 AND $_liveVideo GROUP BY f.parent_id',
      )) {
        final pid = (row['parent_id'] as String?) ?? rootId;
        directCounts[pid] = (row['cnt'] as int?) ?? 0;
      }

      final totalMyDrive =
          (db
                  .select(
                    'SELECT COUNT(*) AS c FROM files f WHERE f.in_my_drive = 1 AND $_liveVideo',
                  )
                  .first['c']
              as int?) ??
          0;
      final totalShared =
          (db
                  .select(
                    'SELECT COUNT(*) AS c FROM files f WHERE f.in_my_drive = 0 AND $_liveVideo',
                  )
                  .first['c']
              as int?) ??
          0;
      final totalRecent =
          (db
                  .select(
                    'SELECT COUNT(*) AS c FROM $_fileFrom WHERE $_lastOpened > 0 AND $_liveVideo',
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

  /// [fuzzy] false skips the slow typo-tolerant fallback (see [needsFuzzy]).
  FileQueryResult queryFiles(FileQuery query, {bool fuzzy = true}) {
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

      // Type/trash/star filters that hold for the scope even when searching all Drive.
      where.add(switch (query.scope) {
        LibraryScope.myDrive ||
        LibraryScope.allVideos ||
        LibraryScope.recentlyWatched => _liveVideo,
        LibraryScope.trash => 'f.trashed = 1',
        LibraryScope.favorites => 'f.starred = 1 AND f.trashed = 0',
        // Mounted files only; other roots (e.g. "Computers" backups) stay out.
        LibraryScope.allFiles => 'f.in_my_drive = 1 AND f.trashed = 0',
        LibraryScope.sharedWebOnly => 'f.trashed = 0',
      });

      // Folder browsing over the My Drive tree; [live] decides which files count.
      void browse(String rootName, String live) {
        where.add('f.in_my_drive = 1');
        final targetFolder = query.folderId.trim().isEmpty
            ? rootId
            : query.folderId.trim();
        var folderRelPath = '';

        if (targetFolder == rootId) {
          breadcrumbs = <BreadcrumbItem>[
            BreadcrumbItem(id: rootId, name: rootName),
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
            BreadcrumbItem(id: rootId, name: rootName),
            ...chain.reversed,
          ];
        }

        if (query.recursive &&
            targetFolder != rootId &&
            folderRelPath.isNotEmpty) {
          where.add("f.rel_path LIKE ? ESCAPE '\\'");
          args.add('${escapeSqlLike(folderRelPath)}/%');
        } else if (query.recursive && targetFolder == rootId) {
          // All My Drive videos already filtered by f.in_my_drive = 1.
        } else {
          where.add('f.parent_id = ?');
          args.add(targetFolder);
        }

        if (!isSearching && !query.recursive) {
          final subRows = db.select(
            'SELECT id, name, rel_path FROM folders '
            'WHERE parent_id = ? AND in_my_drive = 1 AND trashed = 0 ORDER BY name COLLATE NOCASE',
            [targetFolder],
          );
          for (final sf in subRows) {
            final sfId = sf['id'] as String;
            final sfName = sf['name'] as String;
            final prefix = (sf['rel_path'] as String?) ?? '';
            final likePrefix = '${escapeSqlLike(prefix)}/%';

            final cntRow = db.select(
              'SELECT COUNT(*) AS c FROM files f '
              "WHERE f.in_my_drive = 1 AND $live AND (f.parent_id = ? OR (f.rel_path != '' AND f.rel_path LIKE ? ESCAPE '\\'))",
              [sfId, likePrefix],
            ).first;
            final cnt = (cntRow['c'] as int?) ?? 0;

            {
              final previewRows = db.select(
                'SELECT f.id FROM $_fileFrom '
                "WHERE f.in_my_drive = 1 AND $live AND $_thumbStatus = 'ok' "
                "AND (f.parent_id = ? OR (f.rel_path != '' AND f.rel_path LIKE ? ESCAPE '\\')) "
                'ORDER BY f.modified_time DESC LIMIT 4',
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

      // Scope & folder filtering
      if (isSearching && query.searchAllDrive) {
        if (query.scope == LibraryScope.sharedWebOnly) {
          where.add('f.in_my_drive = 0');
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
            where.add('f.in_my_drive = 0');
            breadcrumbs = const <BreadcrumbItem>[
              BreadcrumbItem(id: '', name: 'Shared with me (Web Only)'),
            ];
          case LibraryScope.allFiles:
            if (isSearching) {
              breadcrumbs = const <BreadcrumbItem>[
                BreadcrumbItem(id: '', name: 'All Files'),
              ];
            } else {
              browse('All Files', _liveFile);
            }
          case LibraryScope.favorites:
            breadcrumbs = const <BreadcrumbItem>[
              BreadcrumbItem(id: '', name: 'Favorites'),
            ];
          case LibraryScope.trash:
            breadcrumbs = const <BreadcrumbItem>[
              BreadcrumbItem(id: '', name: 'Trash'),
            ];
            if (!isSearching) {
              // Only the folder that was trashed, not the folders inside it.
              for (final sf in db.select(
                'SELECT id, name, rel_path FROM folders WHERE trashed = 1 '
                'AND (parent_id IS NULL OR parent_id NOT IN '
                '(SELECT id FROM folders WHERE trashed = 1)) '
                'ORDER BY name COLLATE NOCASE',
              )) {
                final prefix = (sf['rel_path'] as String?) ?? '';
                final cnt =
                    (db.select(
                          'SELECT COUNT(*) AS c FROM files f '
                          "WHERE f.parent_id = ? OR (f.rel_path != '' AND f.rel_path LIKE ? ESCAPE '\\')",
                          [sf['id'], '${escapeSqlLike(prefix)}/%'],
                        ).first['c']
                        as int?) ??
                    0;
                subfolders.add(
                  SubfolderCard(
                    id: sf['id'] as String,
                    name: sf['name'] as String,
                    relPath: prefix,
                    videoCount: cnt,
                  ),
                );
              }
            }
          case LibraryScope.recentlyWatched:
            where.add('$_lastOpened > 0');
            breadcrumbs = const <BreadcrumbItem>[
              BreadcrumbItem(id: '', name: 'Recently Watched'),
            ];
            sortSql = '$_lastOpened DESC';
          case LibraryScope.allVideos:
            where.add('f.in_my_drive = 1');
            breadcrumbs = const <BreadcrumbItem>[
              BreadcrumbItem(id: '', name: 'All Videos'),
            ];
          case LibraryScope.myDrive:
            browse('Home', _liveVideo);
        }
      }

      final kindSql = _kindSql(query.kind);
      if (kindSql != null) where.add(kindSql);
      final after = query.modifiedAfter;
      if (after != null) {
        where.add('f.modified_time >= ?');
        // Drive stores whole seconds ("...T10:00:00Z").
        args.add(
          after.toUtc().toIso8601String().replaceFirst(RegExp(r'\.\d+'), ''),
        );
      }

      // Structured smart search filters
      _appendSmartFilters(parsed, where, args);

      final baseWhereClause = where.isEmpty ? '1=1' : where.join(' AND ');
      final ftsQuery = parsed.buildFtsMatchQuery();

      List<DriveFile> videos;
      int total;

      if (ftsQuery != null) {
        // Primary FTS5 query
        final ftsRows = db.select(
          '''
          SELECT $_fileCols
          FROM $_fileFrom
          WHERE $baseWhereClause AND f.id IN (
            -- Subquery keeps FTS as the driving lookup without ANALYZE stats.
            SELECT f.id FROM files_fts fts JOIN files f ON f.rid = fts.rowid
            WHERE files_fts MATCH ?
          )
          ORDER BY $sortSql
          ''',
          [...args, ftsQuery],
        );

        final matched = <({DriveFile video, int score})>[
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
        if (fuzzy && matched.isEmpty && _hasFuzzyTerms(parsed)) {
          final seenIds = <String>{for (final m in matched) m.video.id};
          final candidateRows = db.select('''
            SELECT $_fileCols
          FROM $_fileFrom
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
            ? <DriveFile>[for (var i = offset; i < end; i++) matched[i].video]
            : const <DriveFile>[];
      } else if (parsed.exactPhrases.isNotEmpty) {
        final rows = db.select('''
          SELECT $_fileCols
          FROM $_fileFrom
          WHERE $baseWhereClause
          ORDER BY $sortSql
          ''', args);
        final matched = <({DriveFile video, int score})>[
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
            ? <DriveFile>[for (var i = offset; i < end; i++) matched[i].video]
            : const <DriveFile>[];
      } else {
        total =
            (db
                    .select(
                      'SELECT COUNT(*) AS c FROM $_fileFrom WHERE $baseWhereClause',
                      args,
                    )
                    .first['c']
                as int?) ??
            0;

        final rows = db.select(
          '''
          SELECT $_fileCols
          FROM $_fileFrom
          WHERE $baseWhereClause
          ORDER BY $sortSql
          LIMIT ? OFFSET ?
          ''',
          [...args, limit, offset],
        );
        videos = <DriveFile>[for (final r in rows) _videoFromRow(r)];
      }

      stopwatch.stop();
      return FileQueryResult(
        breadcrumbs: breadcrumbs,
        subfolders: subfolders,
        files: videos,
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
              '(MAX(f.width, f.height) >= 3840 OR MIN(f.width, f.height) >= 2160)',
            );
          case '1080p':
            resClauses.add(
              '((MAX(f.width, f.height) >= 1920 OR MIN(f.width, f.height) >= 1080) '
              'AND MAX(f.width, f.height) < 3840 AND MIN(f.width, f.height) < 2160)',
            );
          case '720p':
            resClauses.add(
              '((MAX(f.width, f.height) >= 1280 OR MIN(f.width, f.height) >= 720) '
              'AND MAX(f.width, f.height) < 1920 AND MIN(f.width, f.height) < 1080)',
            );
          case 'hd':
            resClauses.add(
              '(MAX(f.width, f.height) >= 1280 OR MIN(f.width, f.height) >= 720)',
            );
        }
      }
      if (resClauses.isNotEmpty) {
        where.add('(${resClauses.join(' OR ')})');
      }
    }

    if (parsed.orientations.contains('portrait') &&
        !parsed.orientations.contains('landscape')) {
      where.add('(f.height > f.width AND f.width > 0)');
    } else if (parsed.orientations.contains('landscape') &&
        !parsed.orientations.contains('portrait')) {
      where.add('(f.width >= f.height AND f.width > 0)');
    }

    if (parsed.minDurationMs != null) {
      where.add('f.duration_ms >= ?');
      args.add(parsed.minDurationMs);
    }
    if (parsed.maxDurationMs != null) {
      where.add('(f.duration_ms > 0 AND f.duration_ms <= ?)');
      args.add(parsed.maxDurationMs);
    }

    if (parsed.minSizeBytes != null) {
      where.add('f.size >= ?');
      args.add(parsed.minSizeBytes);
    }
    if (parsed.maxSizeBytes != null) {
      where.add('(f.size > 0 AND f.size <= ?)');
      args.add(parsed.maxSizeBytes);
    }

    for (final folder in parsed.folderFilters) {
      where.add("f.rel_path LIKE ? ESCAPE '\\'");
      args.add('%${escapeSqlLike(folder)}%');
    }

    if (parsed.extensions.isNotEmpty) {
      final extClauses = <String>[];
      for (final ext in parsed.extensions) {
        extClauses.add("LOWER(f.name) LIKE ? ESCAPE '\\'");
        args.add('%.${escapeSqlLike(ext)}');
      }
      where.add('(${extClauses.join(' OR ')})');
    }

    if (parsed.years.isNotEmpty) {
      final yrClauses = <String>[];
      for (final yr in parsed.years) {
        yrClauses.add("f.modified_time LIKE ? ESCAPE '\\'");
        args.add('${escapeSqlLike(yr)}-%');
      }
      where.add('(${yrClauses.join(' OR ')})');
    }

    if (parsed.watchedFilter == true) {
      where.add('$_lastOpened > 0');
    } else if (parsed.watchedFilter == false) {
      where.add('$_lastOpened = 0');
    }

    for (final phrase in parsed.exactPhrases) {
      where.add("(f.name LIKE ? ESCAPE '\\' OR f.rel_path LIKE ? ESCAPE '\\')");
      final like = '%${escapeSqlLike(phrase)}%';
      args.add(like);
      args.add(like);
    }

    for (final neg in parsed.negatedTerms) {
      where.add(
        "(f.name NOT LIKE ? ESCAPE '\\' AND COALESCE(f.rel_path, '') NOT LIKE ? ESCAPE '\\')",
      );
      final like = '%${escapeSqlLike(neg)}%';
      args.add(like);
      args.add(like);
    }
  }

  DriveFile _videoFromRow(Row r) => DriveFile(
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
    createdTime: r['created_time'] as String?,
    starred: ((r['starred'] as int?) ?? 0) == 1,
    trashed: ((r['trashed'] as int?) ?? 0) == 1,
    md5: r['md5'] as String?,
    ownerEmail: r['owner_email'] as String?,
    shared: ((r['shared'] as int?) ?? 0) == 1,
    driveId: r['drive_id'] as String?,
  );

  /// [thumbScan] lets a caller run the slow directory scan off this isolate.
  LibraryStats getLibraryStats({({int files, int bytes})? thumbScan}) {
    return withSqliteBusyRetry(() {
      final db = _conn;
      final total =
          (db
                  .select('SELECT COUNT(*) AS c FROM files f WHERE $_liveVideo')
                  .first['c']
              as int?) ??
          0;
      final myDrive =
          (db
                  .select(
                    'SELECT COUNT(*) AS c FROM files f WHERE f.in_my_drive = 1 AND $_liveVideo',
                  )
                  .first['c']
              as int?) ??
          0;
      final thumbsOk =
          (db
                  .select(
                    "SELECT COUNT(*) AS c FROM $_fileFrom WHERE $_thumbStatus = 'ok' AND $_liveVideo",
                  )
                  .first['c']
              as int?) ??
          0;
      final thumbsFailed =
          (db
                  .select(
                    "SELECT COUNT(*) AS c FROM $_fileFrom WHERE $_thumbStatus = 'failed' AND $_liveVideo",
                  )
                  .first['c']
              as int?) ??
          0;
      final thumbsNone =
          (db
                  .select(
                    "SELECT COUNT(*) AS c FROM $_fileFrom WHERE $_thumbStatus = 'none' AND $_liveVideo",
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

      final scan = thumbScan ?? scanThumbsDir(thumbsDirPath);

      return LibraryStats(
        totalVideos: total,
        myDriveVideos: myDrive,
        sharedOnlyVideos: total - myDrive,
        thumbsOk: thumbsOk,
        thumbsFailed: thumbsFailed,
        thumbsNone: thumbsNone,
        thumbFiles: scan.files,
        thumbDiskBytes: scan.bytes,
        lastSync: lastSync,
      );
    });
  }

  void markFileOpened(String videoId) {
    withSqliteBusyRetry(() {
      final epochSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      iw.markFileOpened(_conn, videoId, epochSeconds);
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

  Map<String, Object?> getViewPrefs() {
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        "SELECT value FROM meta WHERE key = 'view_prefs'",
      );
      final raw = rows.isEmpty ? null : rows.first['value'] as String?;
      if (raw == null || raw.isEmpty) return const <String, Object?>{};
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, Object?>) return decoded;
      } catch (_) {
        // Ignore malformed JSON.
      }
      return const <String, Object?>{};
    });
  }

  void saveViewPrefs(Map<String, Object?> prefs) {
    withSqliteBusyRetry(() {
      _conn.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES('view_prefs', ?)",
        [jsonEncode(prefs)],
      );
    });
  }

  UiPreferences getUiPreferences() {
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        "SELECT value FROM meta WHERE key = 'ui_preferences'",
      );
      if (rows.isEmpty) return const UiPreferences();
      final raw = rows.first['value'] as String?;
      if (raw == null || raw.isEmpty) return const UiPreferences();
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          return UiPreferences.fromJson(decoded);
        }
      } catch (_) {
        // Ignore malformed JSON and fall back to defaults.
      }
      return const UiPreferences();
    });
  }

  void saveUiPreferences(UiPreferences prefs) {
    withSqliteBusyRetry(() {
      _conn.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES('ui_preferences', ?)",
        [jsonEncode(prefs.toJson())],
      );
    });
  }

  DriveFile? findFileByRelPath(String relPath) {
    if (relPath.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final exact = _conn.select(
        'SELECT $_fileCols FROM $_fileFrom '
        'WHERE f.rel_path = ? AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
        [relPath],
      );
      if (exact.isNotEmpty) return _videoFromRow(exact.first);
      final nocase = _conn.select(
        'SELECT $_fileCols FROM $_fileFrom '
        'WHERE f.rel_path = ? COLLATE NOCASE AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
        [relPath],
      );
      return nocase.isNotEmpty ? _videoFromRow(nocase.first) : null;
    });
  }

  DriveFile? findFileByMd5(String md5) {
    if (md5.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        'SELECT $_fileCols FROM $_fileFrom '
        'WHERE f.md5 = ? COLLATE NOCASE AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
        [md5],
      );
      return rows.isNotEmpty ? _videoFromRow(rows.first) : null;
    });
  }

  DriveFile? findFileByNameAndSizeOrModTime(
    String name, {
    int? size,
    String? modifiedTime,
  }) {
    if (name.isEmpty) return null;
    return withSqliteBusyRetry(() {
      if (modifiedTime != null && modifiedTime.isNotEmpty) {
        final byMod = _conn.select(
          'SELECT $_fileCols FROM $_fileFrom '
          'WHERE f.name = ? COLLATE NOCASE AND f.modified_time = ? '
          'AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
          [name, modifiedTime],
        );
        if (byMod.isNotEmpty) return _videoFromRow(byMod.first);
      }
      if (size != null && size > 0) {
        final bySize = _conn.select(
          'SELECT $_fileCols FROM $_fileFrom '
          'WHERE f.name = ? COLLATE NOCASE AND f.size = ? '
          'AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
          [name, size],
        );
        if (bySize.isNotEmpty) return _videoFromRow(bySize.first);
      }
      return null;
    });
  }

  DriveFile? findFileById(String fileId) {
    if (fileId.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        'SELECT $_fileCols FROM $_fileFrom WHERE f.id = ? LIMIT 1',
        [fileId],
      );
      return rows.isNotEmpty ? _videoFromRow(rows.first) : null;
    });
  }

  void updateFileExternalMetadata({
    required String fileId,
    String? relPath,
    int? size,
    String? modifiedTime,
    String? md5,
  }) {
    if (fileId.isEmpty) return;
    withSqliteBusyRetry(() {
      final sets = <String>[];
      final args = <Object?>[];
      if (relPath != null && relPath.isNotEmpty) {
        sets.add('rel_path = ?');
        args.add(relPath);
        sets.add('name = ?');
        args.add(p.basename(relPath));
      }
      if (size != null) {
        sets.add('size = ?');
        args.add(size);
      }
      if (modifiedTime != null && modifiedTime.isNotEmpty) {
        sets.add('modified_time = ?');
        args.add(modifiedTime);
      }
      if (md5 != null && md5.isNotEmpty) {
        sets.add('md5 = ?');
        args.add(md5);
      }
      if (sets.isEmpty) return;
      args.add(fileId);
      _conn.execute(
        'UPDATE files SET ${sets.join(', ')} WHERE id = ?',
        args,
      );
    });
  }

  void close() {
    _db?.close();
    _db = null;
  }

  static String _sortSqlFor(VideoSort sort) {
    switch (sort) {
      case VideoSort.modifiedDesc:
        return 'f.modified_time DESC, f.name COLLATE NOCASE ASC';
      case VideoSort.modifiedAsc:
        return 'f.modified_time ASC, f.name COLLATE NOCASE ASC';
      case VideoSort.nameAsc:
        return 'f.name COLLATE NOCASE ASC';
      case VideoSort.nameDesc:
        return 'f.name COLLATE NOCASE DESC';
      case VideoSort.durationDesc:
        return 'f.duration_ms DESC, f.name COLLATE NOCASE ASC';
      case VideoSort.durationAsc:
        return 'f.duration_ms ASC, f.name COLLATE NOCASE ASC';
      case VideoSort.sizeDesc:
        return 'f.size DESC, f.name COLLATE NOCASE ASC';
      case VideoSort.sizeAsc:
        return 'f.size ASC, f.name COLLATE NOCASE ASC';
      case VideoSort.resolutionDesc:
        return '(f.width * f.height) DESC, f.duration_ms DESC';
      case VideoSort.openedDesc:
        return '$_lastOpened DESC, f.modified_time DESC';
      case VideoSort.kindAsc:
        return 'f.mime_type COLLATE NOCASE ASC, f.name COLLATE NOCASE ASC';
      case VideoSort.kindDesc:
        return 'f.mime_type COLLATE NOCASE DESC, f.name COLLATE NOCASE ASC';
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
