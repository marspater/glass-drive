import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import 'index_writer.dart' as iw;
import 'migrations.dart';
import '../core/platform/path_utils.dart';
import '../core/models/smart_folder_rules.dart';
import 'smart_search_parser.dart';

/// How many thumbnails a subfolder card previews.
const int _previewLimit = 4;

/// Keeps the best [_previewLimit] thumbnails per card while chunks stream in,
/// so one subfolder with thousands of thumbnails never buffers them all.
void _keepPreview(
  Map<String, List<({String id, String modifiedTime})>> top,
  String subfolderId,
  ({String id, String modifiedTime}) item,
) {
  final list = top.putIfAbsent(
    subfolderId,
    () => <({String id, String modifiedTime})>[],
  );
  list.add(item);
  if (list.length > _previewLimit) {
    list.sort((a, b) => b.modifiedTime.compareTo(a.modifiedTime));
    list.length = _previewLimit;
  }
}

/// Maps a `files` row (joined with `file_local`) to a [DriveFile]. Columns a
/// caller does not select default to zero or empty, so queries can select only
/// the fields they need.
DriveFile driveFileFromRow(Row r, {List<String> tags = const <String>[]}) {
  int intOf(String column) =>
      r.containsKey(column) ? (r[column] as int?) ?? 0 : 0;
  String? textOf(String column) =>
      r.containsKey(column) ? r[column] as String? : null;

  return DriveFile(
    id: r['id'] as String,
    name: r['name'] as String,
    parentId: textOf('parent_id'),
    relPath: textOf('rel_path') ?? '',
    inMyDrive: intOf('in_my_drive') == 1,
    mimeType: textOf('mime_type') ?? '',
    size: intOf('size'),
    modifiedTime: textOf('modified_time') ?? '',
    durationMs: intOf('duration_ms'),
    width: intOf('width'),
    height: intOf('height'),
    thumbStatus: textOf('thumb_status') ?? 'pending',
    lastOpened: intOf('last_opened'),
    createdTime: textOf('created_time'),
    starred: intOf('starred') == 1,
    trashed: intOf('trashed') == 1,
    md5: textOf('md5'),
    sha1: textOf('sha1'),
    sha256: textOf('sha256'),
    ownerEmail: textOf('owner_email'),
    shared: intOf('shared') == 1,
    driveId: textOf('drive_id'),
    thumbScore: r.containsKey('thumb_score')
        ? (r['thumb_score'] as num?)?.toDouble()
        : null,
    phash: r.containsKey('phash') ? r['phash'] as int? : null,
    rating: intOf('rating'),
    colorLabel: textOf('color_label'),
    tags: tags,
  );
}

/// Opens a SQLite connection configured for WAL mode and safe concurrent access.
Database openLibraryDatabase(String dbPath) {
  final parent = Directory(p.dirname(dbPath));
  if (!parent.existsSync()) {
    parent.createSync(recursive: true);
  }
  final db = sqlite3.open(dbPath);
  // First: switching to WAL needs a lock another connection may briefly hold.
  db.execute('PRAGMA busy_timeout=5000;');
  withSqliteBusyRetry(() => db.execute('PRAGMA journal_mode=WAL;'));
  db.execute('PRAGMA synchronous=NORMAL;');
  db.execute('PRAGMA foreign_keys=ON;');
  registerSqlFold(db);
  return db;
}

/// Installs [sqlFoldFunction], which smart folder and search SQL call.
void registerSqlFold(Database db) => db.createFunction(
  functionName: sqlFoldFunction,
  argumentCount: const AllowedArgumentCount(1),
  deterministic: true,
  function: (args) => switch (args[0]) {
    final String s => s.toLowerCase(),
    final other => other,
  },
);

/// Returns true if [error] represents `SQLITE_BUSY` (5) or `SQLITE_LOCKED` (6).
bool isSqliteBusyError(Object error) {
  if (error is! SqliteException) return false;
  final code = error.resultCode;
  if (code == 5 || code == 6) return true;
  final msg = error.message.toLowerCase();
  return msg.contains('database is locked') || msg.contains('busy');
}

/// Live names in the folders of [ids], excluding [ids] themselves, even when
/// a view filters them out. Keyed by parent id ('' for none).
Map<String, Set<String>> siblingNamesIn(Database db, Set<String> ids) {
  final parents = <String?>{};
  for (final id in ids) {
    final row = db.select(
      'SELECT parent_id FROM files WHERE id = ?1 '
      'UNION ALL SELECT parent_id FROM folders WHERE id = ?1',
      [id],
    ).firstOrNull;
    if (row != null) parents.add(row['parent_id'] as String?);
  }
  return {
    for (final parent in parents)
      parent ?? '': {
        for (final row in db.select(
          'SELECT id, name FROM files WHERE parent_id IS ?1 AND trashed = 0 '
          'UNION ALL SELECT id, name FROM folders WHERE parent_id IS ?1 AND trashed = 0',
          [parent],
        ))
          if (!ids.contains(row['id'])) row['name'] as String,
      },
  };
}

/// Retries synchronous SQLite operations on `SQLITE_BUSY` / `SQLITE_LOCKED`
/// with jittered exponential backoff.
///
/// Uses synchronous [sleep], so avoid nesting retries or calling it inside
/// [inImmediateTransaction] bodies — retry only at the outer boundary.
T withSqliteBusyRetry<T>(
  T Function() action, {
  int maxAttempts = 5,
  int baseDelayMs = 10,
}) {
  final rng = math.Random();
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    try {
      return action();
    } catch (e) {
      if (!isSqliteBusyError(e) || attempt == maxAttempts - 1) {
        rethrow;
      }
      final backoffMs = baseDelayMs * (1 << attempt) + rng.nextInt(10);
      sleep(Duration(milliseconds: backoffMs));
    }
  }
  throw StateError('Unreachable');
}

/// Runs [body] inside `BEGIN IMMEDIATE`, committing on return and rolling
/// back on any throw. Wrap in [withSqliteBusyRetry] to retry when busy.
T inImmediateTransaction<T>(Database db, T Function() body) =>
    _inTransaction(db, 'BEGIN IMMEDIATE;', body);

/// Runs [body] inside a read transaction, so every statement in it sees one
/// snapshot even while the sync commits.
T inReadTransaction<T>(Database db, T Function() body) =>
    _inTransaction(db, 'BEGIN;', body);

T _inTransaction<T>(Database db, String begin, T Function() body) {
  db.execute(begin);
  try {
    final r = body();
    db.execute('COMMIT;');
    return r;
  } catch (_) {
    // SQLite may have rolled back already (e.g. SQLITE_FULL); a failing
    // ROLLBACK must not hide the original error from busy retry or callers.
    try {
      if (!db.autocommit) db.execute('ROLLBACK;');
    } on SqliteException {
      // Keep the original error.
    }
    rethrow;
  }
}

/// Exclusive end of an in-memory page. The sum saturates at [total], so a
/// [limit] near the int maximum cannot wrap negative.
int _pageEnd(int offset, int limit, int total) =>
    offset + math.min(limit, total - offset);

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
// [QualityFilter] bucket of a row, as DriveFile.resolutionLabel buckets it.
const _qualityBucket = """
(CASE
  WHEN COALESCE(f.width, 0) <= 0 OR COALESCE(f.height, 0) <= 0 THEN NULL
  WHEN MAX(f.width, f.height) >= 3840 OR MIN(f.width, f.height) >= 2160 THEN 'uhd'
  WHEN MAX(f.width, f.height) >= 2560 OR MIN(f.width, f.height) >= 1440 THEN 'qhd'
  WHEN MAX(f.width, f.height) >= 1920 OR MIN(f.width, f.height) >= 1080 THEN 'fullHd'
  WHEN MAX(f.width, f.height) >= 1280 OR MIN(f.width, f.height) >= 720 THEN 'hd'
  ELSE 'sd'
END)""";

// When a file reached Drive; older rows without created_time fall back.
const _added = "COALESCE(NULLIF(f.created_time, ''), f.modified_time, '')";
const _thumbStatus = "COALESCE(l.thumb_status, 'pending')";
const _ratingCol = 'COALESCE(l.rating, 0)';
const _fileFrom = 'files f LEFT JOIN file_local l ON l.file_id = f.id';
const _fileCols =
    'f.id, f.name, f.parent_id, f.rel_path, f.in_my_drive, f.mime_type, f.size, '
    'f.modified_time, f.duration_ms, f.width, f.height, f.created_time, f.starred, '
    'f.trashed, f.md5, f.sha1, f.sha256, f.owner_email, f.shared, f.drive_id, '
    "$_thumbStatus AS thumb_status, $_lastOpened AS last_opened, "
    'l.thumb_score, l.phash, '
    '$_ratingCol AS rating, l.color_label AS color_label';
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
///
/// Synchronous; call from a background isolate (e.g. [Isolate.run]) or use
/// [scanThumbsDirAsync] from the UI isolate.
({int files, int bytes}) scanThumbsDir(String dirPath) {
  var files = 0;
  var bytes = 0;
  final dir = Directory(dirPath);
  if (dir.existsSync()) {
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (!name.startsWith('.') && p.extension(name) == '.jpg') {
            files++;
            try {
              bytes += entity.lengthSync();
            } on FileSystemException catch (e) {
              AppLogger.instance.warn(
                'LibraryDatabase',
                'Failed to stat thumbnail ${entity.path}',
                e,
              );
            }
          }
        }
      }
    } on FileSystemException catch (e) {
      AppLogger.instance.warn(
        'LibraryDatabase',
        'Failed to scan thumbnails directory $dirPath',
        e,
      );
    }
  }
  return (files: files, bytes: bytes);
}

/// Counts the `.jpg` thumbnails in [dirPath] and their total size off the UI
/// isolate.
Future<({int files, int bytes})> scanThumbsDirAsync(String dirPath) async {
  var files = 0;
  var bytes = 0;
  final dir = Directory(dirPath);
  if (await dir.exists()) {
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (!name.startsWith('.') && p.extension(name) == '.jpg') {
            files++;
            try {
              bytes += await entity.length();
            } on FileSystemException catch (e) {
              AppLogger.instance.warn(
                'LibraryDatabase',
                'Failed to stat thumbnail ${entity.path}',
                e,
              );
            }
          }
        }
      }
    } on FileSystemException catch (e) {
      AppLogger.instance.warn(
        'LibraryDatabase',
        'Failed to scan thumbnails directory $dirPath',
        e,
      );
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
  Object? _openError;

  Database get _conn {
    final existing = _db;
    if (existing != null) return existing;
    if (_openError case final e?) throw e;
    final opened = openLibraryDatabase(dbPath);
    try {
      ensureLibrarySchema(opened);
    } catch (e) {
      opened.close();
      // Busy is transient; any other failure would repeat (and re-backup).
      if (!isSqliteBusyError(e)) _openError = e;
      rethrow;
    }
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
      _retryNonJpegThumbnailsOnce(db);
    });
  }

  /// Until fetch version 2, a PNG, GIF or WebP thumbnail from Drive counted as
  /// failed, and failed rows are retried only on request. Puts those image
  /// rows back to pending once so they are fetched again.
  static void _retryNonJpegThumbnailsOnce(Database db) {
    const key = 'thumb_fetch_version';
    const version = '2';
    if (db.select('SELECT value FROM meta WHERE key = ?', [
          key,
        ]).firstOrNull?['value'] ==
        version) {
      return;
    }
    db.execute(
      "UPDATE file_local SET thumb_status = 'pending' "
      "WHERE thumb_status = 'failed' AND file_id IN "
      "(SELECT id FROM files WHERE mime_type LIKE 'image/%')",
    );
    db.execute('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', [
      key,
      version,
    ]);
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
      inImmediateTransaction(db, () {
        rebuildFilesFts(db);
      });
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
      var totalMyDrive = 0;
      for (final row in db.select(
        'SELECT f.parent_id, COUNT(*) AS cnt FROM files f '
        'WHERE f.in_my_drive = 1 AND $_liveVideo GROUP BY f.parent_id',
      )) {
        final pid = (row['parent_id'] as String?) ?? rootId;
        final cnt = (row['cnt'] as int?) ?? 0;
        directCounts[pid] = cnt;
        totalMyDrive += cnt;
      }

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

  /// One scored search match: the row plus the tie-breaks the ranking needs.
  ({Row row, String name, int folderRank, int score, int ordinal})
  _matchedEntry(
    Row r, {
    required ParsedSmartSearch parsed,
    required bool foldersFirst,
    required int ordinal,
    bool fuzzy = false,
  }) {
    final name = r['name'] as String;
    return (
      row: r,
      name: name,
      folderRank: foldersFirst && r['mime_type'] == folderMimeType ? 0 : 1,
      ordinal: ordinal,
      score: SmartSearchParser.scoreVideo(
        name: name,
        relPath: (r['rel_path'] as String?) ?? '',
        parsed: parsed,
        isFuzzy: fuzzy,
      ),
    );
  }

  /// Ranks the scored matches, then returns their total and the requested page.
  ({List<DriveFile> videos, int total}) _rankedPage(
    List<({Row row, String name, int folderRank, int score, int ordinal})>
    matched,
    FileQuery query, {
    required bool isNaturalNameSort,
    required int offset,
    required int limit,
  }) {
    final descending = query.sort == VideoSort.nameDesc;
    matched.sort((a, b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) return scoreCmp;
      if (isNaturalNameSort) {
        return _compareNaturalEntry(
          a.folderRank,
          a.name,
          b.folderRank,
          b.name,
          descending: descending,
        );
      }
      return a.ordinal.compareTo(b.ordinal);
    });
    final total = matched.length;
    final end = _pageEnd(offset, limit, total);
    return (
      videos: offset < total
          ? <DriveFile>[
              for (var i = offset; i < end; i++) _videoFromRow(matched[i].row),
            ]
          : const <DriveFile>[],
      total: total,
    );
  }

  /// [fuzzy] false skips the slow typo-tolerant fallback (see [needsFuzzy]).
  FileQueryResult queryFiles(FileQuery query, {bool fuzzy = true}) {
    final stopwatch = Stopwatch()..start();
    return withSqliteBusyRetry(() {
      final db = _conn;
      final rootId = _readRootId(db);
      final limit = math.max(1, query.limit);
      final offset = math.max(0, query.offset);

      final parsed = SmartSearchParser.parse(query.searchQuery);
      final isSearching = query.searchQuery.trim().isNotEmpty;

      var sortSql = _sortSqlFor(query.sort, foldersFirst: query.foldersFirst);
      final isNaturalNameSort =
          (query.sort == VideoSort.nameAsc ||
              query.sort == VideoSort.nameDesc) &&
          query.scope != LibraryScope.recentlyWatched;
      final where = <String>[];
      final args = <Object?>[];
      var breadcrumbs = <BreadcrumbItem>[];
      final subfolders = <SubfolderCard>[];

      if (query.smartFolderId != null) {
        final sf = _getSmartFolderById(db, query.smartFolderId!);
        if (sf == null) {
          stopwatch.stop();
          return FileQueryResult(
            breadcrumbs: const <BreadcrumbItem>[],
            subfolders: const <SubfolderCard>[],
            files: const <DriveFile>[],
            total: 0,
            limit: limit,
            offset: offset,
            matchedTerms: parsed.matchedTerms,
            queryElapsedMs: stopwatch.elapsedMilliseconds,
          );
        }
        breadcrumbs = <BreadcrumbItem>[
          BreadcrumbItem(id: 'smart:${sf.id}', name: sf.name),
        ];
        where.add(_liveFile);
        final compiled = SmartFolderSqlCompiler.compile(sf.rules);
        where.add(compiled.whereClause);
        args.addAll(compiled.args);
      } else {
        // Type/trash/star filters that hold for the scope even when searching all Drive.
        where.add(switch (query.scope) {
          LibraryScope.allVideos => _liveVideo,
          LibraryScope.trash => 'f.trashed = 1',
          LibraryScope.favorites => 'f.starred = 1 AND f.trashed = 0',
          // Mounted files only; other roots (e.g. "Computers" backups) stay
          // out, unless the search asks for all of Drive.
          LibraryScope.myDrive || LibraryScope.allFiles =>
            isSearching && query.searchAllDrive
                ? _liveFile
                : 'f.in_my_drive = 1 AND f.trashed = 0',
          LibraryScope.recentlyWatched ||
          LibraryScope.sharedWebOnly => _liveFile,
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

          if (query.recursive && targetFolder != rootId) {
            // By parent id, not rel_path prefix: same-named siblings share a
            // rel_path, and a local move changes parent_id before rel_path.
            // A file whose parent has no folders row still counts by its path
            // (instr, not LIKE: LIKE ignores case).
            final orphans = folderRelPath.isNotEmpty;
            where.add(
              '(f.parent_id IN (WITH RECURSIVE sub(id) AS (SELECT ? '
              'UNION SELECT c.id FROM folders c JOIN sub ON c.parent_id = sub.id) '
              'SELECT id FROM sub)'
              '${orphans ? ' OR (instr(f.rel_path, ?) = 1 AND NOT EXISTS '
                        '(SELECT 1 FROM folders x WHERE x.id = f.parent_id))' : ''})',
            );
            args.add(targetFolder);
            if (orphans) args.add('$folderRelPath/');
          } else if (query.recursive && targetFolder == rootId) {
            // All My Drive videos already filtered by f.in_my_drive = 1.
          } else {
            where.add('f.parent_id = ?');
            args.add(targetFolder);
          }

          if (!isSearching && !query.recursive) {
            final subRows = db.select(
              'SELECT id, name, rel_path, modified_time FROM folders '
              'WHERE parent_id = ? AND in_my_drive = 1 AND trashed = 0 ORDER BY name COLLATE NOCASE',
              [targetFolder],
            );
            if (subRows.isNotEmpty) {
              // Walk the folder tree in Dart (tiny vs files) so counts and
              // previews hit idx_files_parent_scope without scanning root
              // files or joining `files` twice.
              // Every folder edge, trashed ones included: a live file can sit
              // under a trashed folder (restored on its own), and it still
              // belongs to this card. The `$live` file filters below drop the
              // trashed files themselves.
              final allFolderParents = <(String, String?)>[
                for (final r in db.select(
                  'SELECT id, parent_id FROM folders WHERE in_my_drive = 1',
                ))
                  (r['id'] as String, r['parent_id'] as String?),
              ];
              final childrenByParent = <String, List<String>>{};
              for (final (fid, pid) in allFolderParents) {
                if (pid != null && pid.isNotEmpty) {
                  (childrenByParent[pid] ??= <String>[]).add(fid);
                }
              }

              final descendantToSf = <String, String>{};
              final subPaths = <(String sfId, String prefix)>[];
              for (final sf in subRows) {
                final sfId = sf['id'] as String;
                final rp = (sf['rel_path'] as String?) ?? '';
                if (rp.isNotEmpty) subPaths.add((sfId, '$rp/'));
                final queue = <String>[sfId];
                descendantToSf[sfId] = sfId;
                while (queue.isNotEmpty) {
                  final cur = queue.removeLast();
                  for (final child
                      in childrenByParent[cur] ?? const <String>[]) {
                    if (!descendantToSf.containsKey(child)) {
                      descendantToSf[child] = sfId;
                      queue.add(child);
                    }
                  }
                }
              }

              final countBySubfolder = <String, int>{};
              final bytesBySubfolder = <String, int>{};
              final previewCandidates =
                  <String, List<({String id, String modifiedTime})>>{};

              final descendantIds = descendantToSf.keys.toList(growable: false);
              for (var i = 0; i < descendantIds.length; i += 500) {
                final chunk = descendantIds.sublist(
                  i,
                  math.min(i + 500, descendantIds.length),
                );
                final placeholders = List<String>.filled(
                  chunk.length,
                  '?',
                ).join(', ');

                for (final r in db.select(
                  'SELECT f.parent_id AS pid, COUNT(*) AS c, '
                  'COALESCE(SUM(f.size), 0) AS total_bytes FROM files f '
                  'WHERE f.parent_id IN ($placeholders) AND f.in_my_drive = 1 '
                  'AND $live GROUP BY f.parent_id',
                  chunk,
                )) {
                  final sfId = descendantToSf[r['pid'] as String];
                  if (sfId == null) continue;
                  countBySubfolder[sfId] =
                      (countBySubfolder[sfId] ?? 0) + ((r['c'] as int?) ?? 0);
                  bytesBySubfolder[sfId] =
                      (bytesBySubfolder[sfId] ?? 0) +
                      ((r['total_bytes'] as int?) ?? 0);
                }

                for (final r in db.select(
                  'SELECT f.parent_id AS pid, f.id AS file_id, '
                  'f.modified_time AS m FROM files f '
                  'JOIN file_local l ON l.file_id = f.id '
                  'WHERE f.parent_id IN ($placeholders) AND f.in_my_drive = 1 '
                  "AND $live AND l.thumb_status = 'ok'",
                  chunk,
                )) {
                  final sfId = descendantToSf[r['pid'] as String];
                  if (sfId == null) continue;
                  _keepPreview(previewCandidates, sfId, (
                    id: r['file_id'] as String,
                    modifiedTime: (r['m'] as String?) ?? '',
                  ));
                }
              }

              // Orphans whose parent has no folders row (e.g. partial sync)
              // still count by rel_path; root files never belong here.
              if (subPaths.isNotEmpty) {
                for (final r in db.select(
                  'SELECT f.id AS file_id, f.rel_path AS rp, f.size AS sz, '
                  'f.modified_time AS m, $_thumbStatus AS ts '
                  'FROM $_fileFrom '
                  'WHERE f.in_my_drive = 1 AND $live '
                  "AND f.rel_path != '' AND f.parent_id != ?1 "
                  'AND NOT EXISTS (SELECT 1 FROM folders x WHERE x.id = f.parent_id)',
                  [rootId],
                )) {
                  final rp = (r['rp'] as String?) ?? '';
                  for (final (sfId, prefix) in subPaths) {
                    if (rp.startsWith(prefix)) {
                      countBySubfolder[sfId] =
                          (countBySubfolder[sfId] ?? 0) + 1;
                      bytesBySubfolder[sfId] =
                          (bytesBySubfolder[sfId] ?? 0) +
                          ((r['sz'] as int?) ?? 0);
                      if (r['ts'] == 'ok') {
                        _keepPreview(previewCandidates, sfId, (
                          id: r['file_id'] as String,
                          modifiedTime: (r['m'] as String?) ?? '',
                        ));
                      }
                    }
                  }
                }
              }

              final previewsBySubfolder = <String, List<String>>{
                for (final MapEntry(key: sfId, value: items)
                    in previewCandidates.entries)
                  sfId: <String>[
                    for (final item
                        in (items.toList()..sort(
                              (a, b) =>
                                  b.modifiedTime.compareTo(a.modifiedTime),
                            ))
                            .take(_previewLimit))
                      item.id,
                  ],
              };

              for (final sf in subRows) {
                final sfId = sf['id'] as String;
                final sfName = sf['name'] as String;
                final prefix = (sf['rel_path'] as String?) ?? '';
                subfolders.add(
                  SubfolderCard(
                    id: sfId,
                    name: sfName,
                    relPath: prefix,
                    videoCount: countBySubfolder[sfId] ?? 0,
                    totalBytes: bytesBySubfolder[sfId] ?? 0,
                    modifiedTime: (sf['modified_time'] as String?) ?? '',
                    previewVideoIds:
                        previewsBySubfolder[sfId] ?? const <String>[],
                  ),
                );
              }
              subfolders.sort(
                (a, b) => query.sort == VideoSort.nameDesc
                    ? compareNatural(b.name, a.name)
                    : compareNatural(a.name, b.name),
              );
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
                final trashSubRows = db.select(
                  'SELECT id, name, rel_path, modified_time FROM folders WHERE trashed = 1 '
                  'AND (parent_id IS NULL OR parent_id NOT IN '
                  '(SELECT id FROM folders WHERE trashed = 1)) '
                  'ORDER BY name COLLATE NOCASE',
                );
                if (trashSubRows.isNotEmpty) {
                  final trashCounts = <String, int>{};
                  // Each tree by parent id: a live folder of the same name
                  // shares the rel_path, and its files are not in the Trash.
                  // A trashed file whose parent has no folders row still
                  // counts by its rel_path.
                  for (final r in db.select(
                    'WITH RECURSIVE sub(sf_id, id, rp) AS ('
                    "SELECT id, id, COALESCE(rel_path, '') FROM folders "
                    'WHERE trashed = 1 AND (parent_id IS NULL OR parent_id '
                    'NOT IN (SELECT id FROM folders WHERE trashed = 1)) '
                    'UNION SELECT sub.sf_id, c.id, sub.rp FROM folders c '
                    'JOIN sub ON c.parent_id = sub.id), '
                    'hit(sf_id, fid) AS ('
                    'SELECT sub.sf_id, f.id FROM sub '
                    'JOIN files f ON f.parent_id = sub.id '
                    'UNION ALL SELECT sub.sf_id, o.id FROM ('
                    'SELECT f.id, f.rel_path FROM files f '
                    "WHERE f.trashed = 1 AND f.rel_path != '' AND NOT EXISTS "
                    '(SELECT 1 FROM folders x WHERE x.id = f.parent_id)) o '
                    'JOIN sub ON sub.id = sub.sf_id AND '
                    "instr(o.rel_path, sub.rp || '/') = 1) "
                    'SELECT sf_id, COUNT(fid) AS c FROM hit GROUP BY sf_id',
                  )) {
                    trashCounts[r['sf_id'] as String] = (r['c'] as int?) ?? 0;
                  }
                  for (final sf in trashSubRows) {
                    final sfId = sf['id'] as String;
                    subfolders.add(
                      SubfolderCard(
                        id: sfId,
                        name: sf['name'] as String,
                        relPath: (sf['rel_path'] as String?) ?? '',
                        videoCount: trashCounts[sfId] ?? 0,
                        modifiedTime: (sf['modified_time'] as String?) ?? '',
                      ),
                    );
                  }
                }
              }
            case LibraryScope.recentlyWatched:
              where.add('$_lastOpened > 0');
              breadcrumbs = const <BreadcrumbItem>[
                BreadcrumbItem(id: '', name: 'Recent'),
              ];
              sortSql = '$_lastOpened DESC';
            case LibraryScope.allVideos:
              where.add('f.in_my_drive = 1');
              breadcrumbs = const <BreadcrumbItem>[
                BreadcrumbItem(id: '', name: 'All Videos'),
              ];
            case LibraryScope.myDrive:
              browse('Home', _liveFile);
          }
        }
      }

      final kindSql = _kindSql(query.kind);
      if (kindSql != null) where.add(kindSql);
      // By instant, not text: Drive times may carry fractional seconds
      // ("...T10:00:00.500Z" sorts before "...T10:00:00Z" as text).
      final after = query.modifiedAfter;
      if (after != null) {
        where.add('julianday(f.modified_time) >= julianday(?)');
        args.add(after.toUtc().toIso8601String());
      }
      final added = query.addedAfter;
      if (added != null) {
        where.add('julianday($_added) >= julianday(?)');
        args.add(added.toUtc().toIso8601String());
      }
      final duration = query.duration;
      if (duration != DurationFilter.any) {
        where.add('f.duration_ms >= ?');
        args.add(duration.minMs);
        if (duration.maxMs != null) {
          where.add('f.duration_ms < ?');
          args.add(duration.maxMs);
        }
      }
      if (query.quality != QualityFilter.any) {
        where.add('$_qualityBucket = ?');
        args.add(query.quality.name);
      }

      // Structured smart search filters
      _appendSmartFilters(parsed, where, args);

      final baseWhereClause = where.isEmpty ? '1=1' : where.join(' AND ');
      final ftsQuery = parsed.buildFtsMatchQuery();

      List<DriveFile> videos;
      int total;
      var tagsAttached = false;

      final needsLocalJoin = baseWhereClause.contains('l.');
      final lightFrom = needsLocalJoin ? _fileFrom : 'files f';
      if (ftsQuery != null) {
        // Primary FTS5 query; hydrate DriveFile only for the returned slice.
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

        final matched =
            <
              ({Row row, String name, int folderRank, int score, int ordinal})
            >[];
        for (final (ordinal, r) in ftsRows.indexed) {
          matched.add(
            _matchedEntry(
              r,
              parsed: parsed,
              foldersFirst: query.foldersFirst,
              ordinal: ordinal,
            ),
          );
        }

        // Typo-tolerant fuzzy fallback when FTS5 yields 0 hits
        if (fuzzy && matched.isEmpty && _hasFuzzyTerms(parsed)) {
          final candidateRows = db.select('''
            SELECT $_fileCols
          FROM $_fileFrom
            WHERE $baseWhereClause
            ORDER BY $sortSql
            ''', args);

          for (final r in candidateRows) {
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
              matched.add(
                _matchedEntry(
                  r,
                  parsed: parsed,
                  foldersFirst: query.foldersFirst,
                  ordinal: matched.length,
                  fuzzy: true,
                ),
              );
            }
          }
        }

        // Stable rank sort: higher score first, then the natural tie-break.
        final ranked = _rankedPage(
          matched,
          query,
          isNaturalNameSort: isNaturalNameSort,
          offset: offset,
          limit: limit,
        );
        videos = ranked.videos;
        total = ranked.total;
      } else if (parsed.exactPhrases.isNotEmpty) {
        final rows = db.select('''
          SELECT $_fileCols
          FROM $_fileFrom
          WHERE $baseWhereClause
          ORDER BY $sortSql
          ''', args);
        final matched =
            <
              ({Row row, String name, int folderRank, int score, int ordinal})
            >[];
        for (final (ordinal, r) in rows.indexed) {
          matched.add(
            _matchedEntry(
              r,
              parsed: parsed,
              foldersFirst: query.foldersFirst,
              ordinal: ordinal,
            ),
          );
        }
        final ranked = _rankedPage(
          matched,
          query,
          isNaturalNameSort: isNaturalNameSort,
          offset: offset,
          limit: limit,
        );
        videos = ranked.videos;
        total = ranked.total;
      } else if (isNaturalNameSort) {
        final descending = query.sort == VideoSort.nameDesc;
        if (limit <= 1000) {
          // Paginated natural sort: fetch only sort columns, then hydrate the
          // page. Both run in one read snapshot, so a delete between them
          // cannot surface an empty page with a non-zero total.
          final page = inReadTransaction(db, () {
            final lightRows = db.select('''
            SELECT f.id, f.name, f.mime_type
            FROM $lightFrom
            WHERE $baseWhereClause
            ''', args);
            final keys = <({String id, String name, int folderRank})>[
              for (final r in lightRows)
                (
                  id: r['id'] as String,
                  name: (r['name'] as String?) ?? '',
                  folderRank:
                      query.foldersFirst && r['mime_type'] == folderMimeType
                      ? 0
                      : 1,
                ),
            ];
            keys.sort(
              (a, b) => _compareNaturalEntry(
                a.folderRank,
                a.name,
                b.folderRank,
                b.name,
                descending: descending,
              ),
            );
            final total = keys.length;
            final end = _pageEnd(offset, limit, total);
            if (offset >= total) {
              return (videos: const <DriveFile>[], total: total);
            }
            final pageIds = <String>[
              for (var i = offset; i < end; i++) keys[i].id,
            ];
            final byId = <String, DriveFile>{};
            for (var i = 0; i < pageIds.length; i += 500) {
              final chunk = pageIds.sublist(
                i,
                math.min(i + 500, pageIds.length),
              );
              final placeholders = List<String>.filled(
                chunk.length,
                '?',
              ).join(', ');
              for (final r in db.select(
                'SELECT $_fileCols FROM $_fileFrom WHERE f.id IN ($placeholders)',
                chunk,
              )) {
                final v = _videoFromRow(r);
                byId[v.id] = v;
              }
            }
            return (
              videos: _attachTags(db, <DriveFile>[
                for (final id in pageIds) ?byId[id],
              ]),
              total: total,
            );
          });
          videos = page.videos;
          total = page.total;
          tagsAttached = true;
        } else {
          // Extract sort keys once to avoid O(N log N) SQLite row map lookups.
          final rows = db.select('''
            SELECT $_fileCols
            FROM $_fileFrom
            WHERE $baseWhereClause
            ''', args);
          final entries = <({Row row, String name, int folderRank})>[
            for (final r in rows)
              (
                row: r,
                name: (r['name'] as String?) ?? '',
                folderRank:
                    query.foldersFirst && r['mime_type'] == folderMimeType
                    ? 0
                    : 1,
              ),
          ];
          entries.sort(
            (a, b) => _compareNaturalEntry(
              a.folderRank,
              a.name,
              b.folderRank,
              b.name,
              descending: descending,
            ),
          );
          total = entries.length;
          final end = _pageEnd(offset, limit, total);
          videos = offset < total
              ? <DriveFile>[
                  for (var i = offset; i < end; i++)
                    _videoFromRow(entries[i].row),
                ]
              : const <DriveFile>[];
        }
      } else {
        total =
            (db
                    .select(
                      'SELECT COUNT(*) AS c FROM $lightFrom WHERE $baseWhereClause',
                      args,
                    )
                    .first['c']
                as int?) ??
            0;

        if (total == 0 || offset >= total) {
          videos = const <DriveFile>[];
        } else {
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
      }

      if (!tagsAttached) videos = _attachTags(db, videos);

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
        final sql = resolutionTierSql(res, exact: true);
        if (sql != null) resClauses.add(sql);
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
      where.add("${sqlFold(sqlParentPath)} LIKE ? ESCAPE '\\'");
      args.add('%${escapeSqlLike(folder.toLowerCase())}%');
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

    if (parsed.starredFilter == true) {
      where.add('f.starred = 1');
    }

    if (parsed.minRating != null) {
      where.add('$_ratingCol >= ?');
      args.add(parsed.minRating);
    }

    if (parsed.maxRating != null) {
      where.add('$_ratingCol BETWEEN 1 AND ?');
      args.add(parsed.maxRating);
    }

    if (parsed.sharedOnly) {
      where.add('(f.in_my_drive = 0 OR f.shared = 1)');
    }

    if (parsed.modifiedWithinDays != null) {
      final cutoff = DateTime.now()
          .toUtc()
          .subtract(Duration(days: parsed.modifiedWithinDays!))
          .toIso8601String();
      where.add('julianday(f.modified_time) >= julianday(?)');
      args.add(cutoff);
    }

    if (parsed.fileKinds.isNotEmpty) {
      final kindClauses = <String>[];
      for (final kind in parsed.fileKinds) {
        final sql = switch (kind) {
          'video' => _kindSql(FileKindFilter.videos),
          'image' => _kindSql(FileKindFilter.images),
          'audio' => _kindSql(FileKindFilter.audio),
          'pdf' => _kindSql(FileKindFilter.pdfs),
          'doc' => _kindSql(FileKindFilter.documents),
          _ => null,
        };
        if (sql != null) kindClauses.add(sql);
      }
      if (kindClauses.isNotEmpty) {
        where.add('(${kindClauses.join(' OR ')})');
      }
    }

    final name = sqlFold('f.name');
    final path = sqlFold("COALESCE(f.rel_path, '')");
    for (final phrase in parsed.exactPhrases) {
      where.add("($name LIKE ? ESCAPE '\\' OR $path LIKE ? ESCAPE '\\')");
      final like = '%${escapeSqlLike(phrase.toLowerCase())}%';
      args.add(like);
      args.add(like);
    }

    for (final neg in parsed.negatedTerms) {
      where.add(
        "($name NOT LIKE ? ESCAPE '\\' AND $path NOT LIKE ? ESCAPE '\\')",
      );
      final like = '%${escapeSqlLike(neg.toLowerCase())}%';
      args.add(like);
      args.add(like);
    }
  }

  DriveFile _videoFromRow(Row r, {List<String> tags = const <String>[]}) =>
      driveFileFromRow(r, tags: tags);

  List<DriveFile> _attachTags(Database db, List<DriveFile> files) {
    if (files.isEmpty) return files;
    final tagsByFile = <String, List<String>>{};
    final ids = <String>[for (final f in files) f.id];
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, math.min(i + 500, ids.length));
      final placeholders = List<String>.filled(chunk.length, '?').join(', ');
      final rows = db.select(
        'SELECT ft.file_id, t.name FROM file_tags ft '
        'JOIN tags t ON t.id = ft.tag_id '
        'WHERE ft.file_id IN ($placeholders) '
        'ORDER BY t.name COLLATE NOCASE ASC',
        chunk,
      );
      for (final row in rows) {
        final fid = row['file_id'] as String;
        final name = row['name'] as String;
        tagsByFile.putIfAbsent(fid, () => <String>[]).add(name);
      }
    }
    if (tagsByFile.isEmpty) return files;
    return <DriveFile>[
      for (final f in files)
        if (tagsByFile.containsKey(f.id))
          f.copyWith(tags: List<String>.unmodifiable(tagsByFile[f.id]!))
        else
          f,
    ];
  }

  DriveFile _hydrateSingleRow(Database db, Row row) {
    final base = _videoFromRow(row);
    final hydrated = _attachTags(db, <DriveFile>[base]);
    return hydrated.first;
  }

  Map<String, Set<String>> siblingNamesExcluding(Set<String> ids) =>
      withSqliteBusyRetry(() => siblingNamesIn(_conn, ids));

  /// The folder mime type, so a row can be tested without being parsed.
  static const String folderMimeType = 'application/vnd.google-apps.folder';

  /// Natural-name comparison over pre-extracted folder rank and name.
  static int _compareNaturalEntry(
    int aFolderRank,
    String aName,
    int bFolderRank,
    String bName, {
    required bool descending,
  }) {
    if (aFolderRank != bFolderRank) return aFolderRank.compareTo(bFolderRank);
    final cmp = compareNatural(aName, bName);
    return descending ? -cmp : cmp;
  }

  /// [thumbScan] lets a caller run the slow directory scan off this isolate.
  LibraryStats getLibraryStats({({int files, int bytes})? thumbScan}) {
    return withSqliteBusyRetry(() {
      final db = _conn;
      final counts = db.select('''
        SELECT
          COUNT(*) AS total,
          COALESCE(SUM(CASE WHEN f.in_my_drive = 1 THEN 1 ELSE 0 END), 0) AS my_drive,
          COALESCE(SUM(CASE WHEN $_thumbStatus = 'ok' THEN 1 ELSE 0 END), 0) AS thumbs_ok,
          COALESCE(SUM(CASE WHEN $_thumbStatus = 'failed' THEN 1 ELSE 0 END), 0) AS thumbs_failed,
          COALESCE(SUM(CASE WHEN $_thumbStatus = 'none' THEN 1 ELSE 0 END), 0) AS thumbs_none
        FROM $_fileFrom
        WHERE $_liveVideo
      ''').first;
      final total = (counts['total'] as int?) ?? 0;
      final myDrive = (counts['my_drive'] as int?) ?? 0;
      final thumbsOk = (counts['thumbs_ok'] as int?) ?? 0;
      final thumbsFailed = (counts['thumbs_failed'] as int?) ?? 0;
      final thumbsNone = (counts['thumbs_none'] as int?) ?? 0;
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
        AppLogger.instance.warn(
          'LibraryDatabase',
          'Unexpected recent_searches JSON type: ${decoded.runtimeType}',
        );
      } catch (e) {
        AppLogger.instance.warn(
          'LibraryDatabase',
          'Corrupt recent_searches JSON in meta table',
          e,
        );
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
        AppLogger.instance.warn(
          'LibraryDatabase',
          'Unexpected view_prefs JSON type: ${decoded.runtimeType}',
        );
      } catch (e) {
        AppLogger.instance.warn(
          'LibraryDatabase',
          'Corrupt view_prefs JSON in meta table',
          e,
        );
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

  /// Exposes the initialized SQLite connection for read-only analytics and
  /// cleanup modules.
  Database get database => _conn;

  String? getMeta(String key) {
    return withSqliteBusyRetry(() {
      final rows = _conn.select('SELECT value FROM meta WHERE key = ?', [key]);
      return rows.isEmpty ? null : rows.first['value'] as String?;
    });
  }

  void setMeta(String key, String value) {
    withSqliteBusyRetry(() {
      _conn.execute('INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?)', [
        key,
        value,
      ]);
    });
  }

  void deleteMeta(String key) {
    withSqliteBusyRetry(() {
      _conn.execute('DELETE FROM meta WHERE key = ?', [key]);
    });
  }

  void upsertThumbQuality(
    String fileId, {
    String? thumbStatus,
    String? thumbModified,
    double? thumbScore,
    int? phash,
    bool? isCustomThumb,
  }) {
    final customFlag = isCustomThumb == null ? null : (isCustomThumb ? 1 : 0);
    withSqliteBusyRetry(() {
      _conn.execute(
        '''
        INSERT INTO file_local(
          file_id, thumb_status, thumb_modified, thumb_score, phash,
          is_custom_thumb
        ) VALUES (
          ?, COALESCE(?, 'pending'), ?, ?, ?, COALESCE(?, 0)
        )
        ON CONFLICT(file_id) DO UPDATE SET
          thumb_status = COALESCE(?, file_local.thumb_status),
          thumb_modified = COALESCE(?, file_local.thumb_modified),
          thumb_score = COALESCE(?, file_local.thumb_score),
          phash = COALESCE(?, file_local.phash),
          is_custom_thumb = COALESCE(?, file_local.is_custom_thumb)
        ''',
        [
          fileId,
          thumbStatus,
          thumbModified,
          thumbScore,
          phash,
          customFlag,
          thumbStatus,
          thumbModified,
          thumbScore,
          phash,
          customFlag,
        ],
      );
    });
  }

  /// Forgets every stored thumbnail score so the quality scan runs again.
  void clearThumbnailScores() {
    withSqliteBusyRetry(
      () => _conn.execute(
        "UPDATE file_local SET thumb_score = NULL WHERE thumb_status = 'ok'",
      ),
    );
  }

  List<String> getUnscoredThumbnailIds({int limit = 5000}) {
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        '''
        SELECT f.id
        FROM files f
        JOIN file_local l ON l.file_id = f.id
        WHERE f.trashed = 0
          AND l.thumb_status = 'ok'
          AND l.thumb_score IS NULL
        ORDER BY f.modified_time DESC
        LIMIT ?
        ''',
        [limit],
      );
      return <String>[for (final r in rows) r['id'] as String];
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
        AppLogger.instance.warn(
          'LibraryDatabase',
          'Unexpected ui_preferences JSON type: ${decoded.runtimeType}',
        );
      } catch (e) {
        AppLogger.instance.warn(
          'LibraryDatabase',
          'Corrupt ui_preferences JSON in meta table',
          e,
        );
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

  String? getTabsSessionJson() {
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        "SELECT value FROM meta WHERE key = 'tabs_session'",
      );
      if (rows.isEmpty) return null;
      final raw = rows.first['value'] as String?;
      if (raw == null || raw.isEmpty) return null;
      return raw;
    });
  }

  void saveTabsSessionJson(String json) {
    withSqliteBusyRetry(() {
      _conn.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES('tabs_session', ?)",
        [json],
      );
    });
  }

  /// Updates `files.starred` immediately and returns the previous value (or null
  /// if [fileId] is not in `files`).
  bool? setFileStarred(String fileId, bool starred) {
    if (fileId.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final db = _conn;
      return inImmediateTransaction(db, () {
        final rows = db.select(
          'SELECT starred FROM files WHERE id = ? LIMIT 1',
          [fileId],
        );
        if (rows.isEmpty) {
          return null;
        }
        final prev = ((rows.first['starred'] as int?) ?? 0) == 1;
        db.execute('UPDATE files SET starred = ? WHERE id = ?', [
          starred ? 1 : 0,
          fileId,
        ]);
        return prev;
      });
    });
  }

  List<TagItem> getAllTags() {
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        'SELECT id, name, color FROM tags ORDER BY name COLLATE NOCASE ASC',
      );
      return <TagItem>[
        for (final r in rows)
          TagItem(
            id: r['id'] as int,
            name: r['name'] as String,
            color: r['color'] as String?,
          ),
      ];
    });
  }

  TagItem createTag(String name, {String? color}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Tag name must not be empty.');
    }
    final normalizedColor = color != null && color.trim().isNotEmpty
        ? color.trim()
        : null;
    return withSqliteBusyRetry(() {
      final db = _conn;
      return inImmediateTransaction(db, () {
        db.execute(
          'INSERT INTO tags(name, color) VALUES(?, ?) '
          'ON CONFLICT(name) DO UPDATE SET color = COALESCE(excluded.color, tags.color)',
          [trimmed, normalizedColor],
        );
        final row = db.select(
          'SELECT id, name, color FROM tags WHERE name = ? COLLATE NOCASE LIMIT 1',
          [trimmed],
        ).first;
        return TagItem(
          id: row['id'] as int,
          name: row['name'] as String,
          color: row['color'] as String?,
        );
      });
    });
  }

  void deleteTag(int id) {
    withSqliteBusyRetry(() {
      final db = _conn;
      inImmediateTransaction(db, () {
        db.execute('DELETE FROM file_tags WHERE tag_id = ?', [id]);
        db.execute('DELETE FROM tags WHERE id = ?', [id]);
      });
    });
  }

  void setFilesTags(
    List<String> fileIds, {
    List<String> addTags = const <String>[],
    List<String> removeTags = const <String>[],
  }) {
    final cleanIds = <String>[
      for (final id in fileIds)
        if (id.isNotEmpty) id,
    ];
    final toAdd = <String>[
      for (final t in addTags)
        if (t.trim().isNotEmpty) t.trim(),
    ];
    final toRemove = <String>[
      for (final t in removeTags)
        if (t.trim().isNotEmpty) t.trim(),
    ];
    if (cleanIds.isEmpty || (toAdd.isEmpty && toRemove.isEmpty)) return;

    withSqliteBusyRetry(() {
      final db = _conn;
      inImmediateTransaction(db, () {
        if (toAdd.isNotEmpty) {
          final insertTagStmt = db.prepare(
            'INSERT INTO tags(name) VALUES(?) ON CONFLICT(name) DO NOTHING',
          );
          final lookupTagStmt = db.prepare(
            'SELECT id FROM tags WHERE name = ? COLLATE NOCASE LIMIT 1',
          );
          final addFileTagStmt = db.prepare(
            'INSERT OR IGNORE INTO file_tags(file_id, tag_id) VALUES(?, ?)',
          );
          try {
            for (final tagName in toAdd) {
              insertTagStmt.execute([tagName]);
              final tagId = lookupTagStmt.select([tagName]).first['id'] as int;
              for (final fid in cleanIds) {
                addFileTagStmt.execute([fid, tagId]);
              }
            }
          } finally {
            insertTagStmt.close();
            lookupTagStmt.close();
            addFileTagStmt.close();
          }
        }

        if (toRemove.isNotEmpty) {
          final lookupTagStmt = db.prepare(
            'SELECT id FROM tags WHERE name = ? COLLATE NOCASE LIMIT 1',
          );
          final removeFileTagStmt = db.prepare(
            'DELETE FROM file_tags WHERE file_id = ? AND tag_id = ?',
          );
          try {
            for (final tagName in toRemove) {
              final rows = lookupTagStmt.select([tagName]);
              if (rows.isEmpty) continue;
              final tagId = rows.first['id'] as int;
              for (final fid in cleanIds) {
                removeFileTagStmt.execute([fid, tagId]);
              }
            }
          } finally {
            lookupTagStmt.close();
            removeFileTagStmt.close();
          }
        }
      });
    });
  }

  void setFilesRating(List<String> fileIds, int rating) {
    final cleanIds = <String>[
      for (final id in fileIds)
        if (id.isNotEmpty) id,
    ];
    if (cleanIds.isEmpty) return;
    final clamped = rating.clamp(0, 5);
    withSqliteBusyRetry(() {
      final db = _conn;
      inImmediateTransaction(db, () {
        final stmt = db.prepare(
          'INSERT INTO file_local(file_id, rating) VALUES(?, ?) '
          'ON CONFLICT(file_id) DO UPDATE SET rating = excluded.rating',
        );
        try {
          for (final fid in cleanIds) {
            stmt.execute([fid, clamped]);
          }
        } finally {
          stmt.close();
        }
      });
    });
  }

  void setFilesColorLabel(List<String> fileIds, String? colorLabel) {
    final cleanIds = <String>[
      for (final id in fileIds)
        if (id.isNotEmpty) id,
    ];
    if (cleanIds.isEmpty) return;
    final normalized = colorLabel != null && colorLabel.trim().isNotEmpty
        ? colorLabel.trim()
        : null;
    withSqliteBusyRetry(() {
      final db = _conn;
      inImmediateTransaction(db, () {
        final stmt = db.prepare(
          'INSERT INTO file_local(file_id, color_label) VALUES(?, ?) '
          'ON CONFLICT(file_id) DO UPDATE SET color_label = excluded.color_label',
        );
        try {
          for (final fid in cleanIds) {
            stmt.execute([fid, normalized]);
          }
        } finally {
          stmt.close();
        }
      });
    });
  }

  SmartFolder? _smartFolderFromRow(Row r) {
    final rawQuery = r['query'] as String? ?? '{}';
    SmartFolderGroup group = const SmartFolderGroup();
    try {
      final decoded = jsonDecode(rawQuery);
      if (decoded is Map<String, dynamic>) {
        group = SmartFolderGroup.fromJson(decoded);
      } else {
        AppLogger.instance.warn(
          'LibraryDatabase',
          'Unexpected smart folder query JSON type for folder ${r['id']}: '
              '${decoded.runtimeType}',
        );
      }
    } catch (e) {
      AppLogger.instance.warn(
        'LibraryDatabase',
        'Corrupt smart folder query JSON for folder ${r['id']}',
        e,
      );
    }
    return SmartFolder(
      id: r['id'] as int,
      name: r['name'] as String,
      rules: group,
      sort: VideoSort.fromApiKey(r['sort'] as String?),
      createdAt: (r['created_at'] as int?) ?? 0,
    );
  }

  SmartFolder? _getSmartFolderById(Database db, int id) {
    final rows = db.select(
      'SELECT id, name, query, sort, created_at FROM smart_folders WHERE id = ? LIMIT 1',
      [id],
    );
    if (rows.isEmpty) return null;
    return _smartFolderFromRow(rows.first);
  }

  List<SmartFolder> getSmartFolders() {
    return withSqliteBusyRetry(() {
      final rows = _conn.select(
        'SELECT id, name, query, sort, created_at FROM smart_folders '
        'ORDER BY name COLLATE NOCASE ASC, id ASC',
      );
      return <SmartFolder>[for (final r in rows) ?_smartFolderFromRow(r)];
    });
  }

  SmartFolder saveSmartFolder(SmartFolder folder) {
    final trimmedName = folder.name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError.value(
        folder.name,
        'name',
        'Smart folder name must not be empty.',
      );
    }
    if (!folder.rules.isValidDepth) {
      throw ArgumentError('SmartFolderGroup supports at most 1 nesting level.');
    }
    final queryJson = jsonEncode(folder.rules.toJson());
    final nowEpoch = folder.createdAt > 0
        ? folder.createdAt
        : DateTime.now().millisecondsSinceEpoch ~/ 1000;

    return withSqliteBusyRetry(() {
      final db = _conn;
      return inImmediateTransaction(db, () {
        late final int savedId;
        if (folder.id == null) {
          db.execute(
            'INSERT INTO smart_folders(name, query, sort, created_at) VALUES(?, ?, ?, ?)',
            [trimmedName, queryJson, folder.sort.apiKey, nowEpoch],
          );
          savedId = db.lastInsertRowId;
        } else {
          db.execute(
            'INSERT INTO smart_folders(id, name, query, sort, created_at) VALUES(?, ?, ?, ?, ?) '
            'ON CONFLICT(id) DO UPDATE SET name = excluded.name, query = excluded.query, sort = excluded.sort',
            [folder.id, trimmedName, queryJson, folder.sort.apiKey, nowEpoch],
          );
          savedId = folder.id!;
        }
        final saved = _getSmartFolderById(db, savedId)!;
        return saved;
      });
    });
  }

  void deleteSmartFolder(int id) {
    withSqliteBusyRetry(() {
      _conn.execute('DELETE FROM smart_folders WHERE id = ?', [id]);
    });
  }

  /// Updates `files.name` and `files.rel_path` locally after a Drive rename,
  /// returning the previous file name (or null if [fileId] was not found).
  String? renameFileLocally(String fileId, String newName) {
    if (fileId.isEmpty || newName.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final db = _conn;
      return inImmediateTransaction(db, () {
        final rows = db.select(
          'SELECT name, rel_path, in_my_drive FROM files WHERE id = ? LIMIT 1',
          [fileId],
        );
        if (rows.isEmpty) {
          return null;
        }
        final row = rows.first;
        final oldName = row['name'] as String;
        final oldRelPath = (row['rel_path'] as String?) ?? '';
        final inMyDrive = ((row['in_my_drive'] as int?) ?? 0) == 1;
        final sanitized = rcloneSanitizeName(newName);
        final String newRelPath;
        if (!inMyDrive && oldRelPath.isEmpty) {
          newRelPath = '';
        } else {
          final slash = oldRelPath.lastIndexOf('/');
          newRelPath = slash >= 0
              ? '${oldRelPath.substring(0, slash)}/$sanitized'
              : sanitized;
        }
        db.execute('UPDATE files SET name = ?, rel_path = ? WHERE id = ?', [
          newName,
          newRelPath,
          fileId,
        ]);
        return oldName;
      });
    });
  }

  DriveFile? findFileByRelPath(String relPath) {
    if (relPath.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final db = _conn;
      final exact = db.select(
        'SELECT $_fileCols FROM $_fileFrom '
        'WHERE f.rel_path = ? AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
        [relPath],
      );
      if (exact.isNotEmpty) return _hydrateSingleRow(db, exact.first);
      final nocase = db.select(
        'SELECT $_fileCols FROM $_fileFrom '
        'WHERE f.rel_path = ? COLLATE NOCASE AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
        [relPath],
      );
      return nocase.isNotEmpty ? _hydrateSingleRow(db, nocase.first) : null;
    });
  }

  DriveFile? findFileByMd5(String md5) {
    if (md5.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final db = _conn;
      final rows = db.select(
        'SELECT $_fileCols FROM $_fileFrom '
        'WHERE f.md5 = ? COLLATE NOCASE AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
        [md5],
      );
      return rows.isNotEmpty ? _hydrateSingleRow(db, rows.first) : null;
    });
  }

  DriveFile? findFileByNameAndSizeOrModTime(
    String name, {
    int? size,
    String? modifiedTime,
  }) {
    if (name.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final db = _conn;
      if (modifiedTime != null && modifiedTime.isNotEmpty) {
        final byMod = db.select(
          'SELECT $_fileCols FROM $_fileFrom '
          'WHERE f.name = ? COLLATE NOCASE AND f.modified_time = ? '
          'AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
          [name, modifiedTime],
        );
        if (byMod.isNotEmpty) return _hydrateSingleRow(db, byMod.first);
      }
      if (size != null && size > 0) {
        final bySize = db.select(
          'SELECT $_fileCols FROM $_fileFrom '
          'WHERE f.name = ? COLLATE NOCASE AND f.size = ? '
          'AND f.in_my_drive = 1 AND f.trashed = 0 LIMIT 1',
          [name, size],
        );
        if (bySize.isNotEmpty) return _hydrateSingleRow(db, bySize.first);
      }
      return null;
    });
  }

  DriveFile? findFileById(String fileId) {
    if (fileId.isEmpty) return null;
    return withSqliteBusyRetry(() {
      final db = _conn;
      final rows = db.select(
        'SELECT $_fileCols FROM $_fileFrom WHERE f.id = ? LIMIT 1',
        [fileId],
      );
      return rows.isNotEmpty ? _hydrateSingleRow(db, rows.first) : null;
    });
  }

  static void _addChecksumSets(
    List<String> sets,
    List<Object?> args, {
    required String? md5,
    required bool edited,
  }) {
    final newMd5 = md5 == null || md5.isEmpty ? null : md5;
    if (edited) {
      // Old checksums no longer describe the content, unless the md5 proves
      // it is unchanged. SET expressions read the row's old md5.
      sets.add('sha1 = CASE WHEN LOWER(md5) = LOWER(?) THEN sha1 END');
      sets.add('sha256 = CASE WHEN LOWER(md5) = LOWER(?) THEN sha256 END');
      sets.add('md5 = ?');
      args.addAll(<Object?>[newMd5, newMd5, newMd5]);
    } else if (newMd5 != null) {
      sets.add('md5 = ?');
      args.add(newMd5);
    }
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
      _addChecksumSets(
        sets,
        args,
        md5: md5,
        edited:
            size != null || (modifiedTime != null && modifiedTime.isNotEmpty),
      );
      if (sets.isEmpty) return;
      args.add(fileId);
      _conn.execute('UPDATE files SET ${sets.join(', ')} WHERE id = ?', args);
    });
  }

  void close() {
    _db?.close();
    _db = null;
  }

  static String _sortSqlFor(VideoSort sort, {bool foldersFirst = true}) {
    final base = switch (sort) {
      VideoSort.modifiedDesc =>
        'f.modified_time DESC, f.name COLLATE NOCASE ASC',
      VideoSort.modifiedAsc => 'f.modified_time ASC, f.name COLLATE NOCASE ASC',
      VideoSort.nameAsc => 'f.name COLLATE NOCASE ASC',
      VideoSort.nameDesc => 'f.name COLLATE NOCASE DESC',
      VideoSort.durationDesc => 'f.duration_ms DESC, f.name COLLATE NOCASE ASC',
      VideoSort.durationAsc => 'f.duration_ms ASC, f.name COLLATE NOCASE ASC',
      VideoSort.sizeDesc => 'f.size DESC, f.name COLLATE NOCASE ASC',
      VideoSort.sizeAsc => 'f.size ASC, f.name COLLATE NOCASE ASC',
      VideoSort.resolutionDesc =>
        '(f.width * f.height) DESC, f.duration_ms DESC',
      VideoSort.openedDesc => '$_lastOpened DESC, f.modified_time DESC',
      VideoSort.ratingDesc =>
        'COALESCE(l.rating, 0) DESC, f.name COLLATE NOCASE ASC',
      VideoSort.createdDesc => '$_added DESC, f.name COLLATE NOCASE ASC',
      VideoSort.createdAsc => '$_added ASC, f.name COLLATE NOCASE ASC',
      VideoSort.kindAsc =>
        "LOWER(COALESCE(f.mime_type, '')) ASC, f.name COLLATE NOCASE ASC",
      VideoSort.kindDesc =>
        "LOWER(COALESCE(f.mime_type, '')) DESC, f.name COLLATE NOCASE ASC",
    };
    if (!foldersFirst) return base;
    return "(CASE WHEN f.mime_type = 'application/vnd.google-apps.folder' THEN 0 ELSE 1 END) ASC, $base";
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

typedef _DbWorkerInitArgs = ({
  String dbPath,
  String thumbsDirPath,
  SendPort port,
});

typedef _DbWorkerRequest = ({int id, String op, Object? arg, SendPort replyTo});

typedef _DbWorkerReply = ({int id, Object? result, Object? error});

/// Persistent background isolate hosting a [LibraryDatabase] connection for
/// non-blocking library reads and writes off the UI isolate.
class LibraryDbWorker {
  LibraryDbWorker._(this._isolate, this._workerPort, this._responses) {
    _responses.listen(_handleResponse, onDone: _responsesDone.complete);
  }

  final Isolate _isolate;
  final SendPort _workerPort;
  final ReceivePort _responses;
  final _pending = <int, Completer<Object?>>{};
  int _nextId = 0;
  final _responsesDone = Completer<void>();
  bool _closed = false;

  /// Whether this worker has been closed or its background isolate has exited.
  bool get isClosed => _closed;

  static Future<LibraryDbWorker> spawn({
    required String dbPath,
    required String thumbsDirPath,
  }) async {
    final handshake = ReceivePort();
    final responses = ReceivePort();
    final Isolate isolate;
    try {
      isolate = await Isolate.spawn<_DbWorkerInitArgs>(
        _workerMain,
        (
          dbPath: dbPath,
          thumbsDirPath: thumbsDirPath,
          port: handshake.sendPort,
        ),
        // A null message on [responses] means the worker is gone.
        onExit: responses.sendPort,
      );
    } catch (_) {
      handshake.close();
      responses.close();
      rethrow;
    }
    try {
      // Without a timeout a worker that dies before it answers hangs this.
      final workerPort = await handshake.first.timeout(
        const Duration(seconds: 10),
      ) as SendPort;
      return LibraryDbWorker._(isolate, workerPort, responses);
    } catch (_) {
      isolate.kill(priority: Isolate.immediate);
      responses.close();
      rethrow;
    } finally {
      handshake.close();
    }
  }

  @visibleForTesting
  void killForTest() => _isolate.kill(priority: Isolate.immediate);

  @visibleForTesting
  Future<void> get responsesClosedForTest => _responsesDone.future;

  void _handleResponse(Object? message) {
    // The worker exited: fail every pending request instead of hanging it.
    if (message == null) {
      for (final c in _pending.values) {
        if (!c.isCompleted) c.completeError(StateError('LibraryDbWorker died'));
      }
      _pending.clear();
      _closed = true;
      _responses.close(); // close() returns early now, so it never gets here
      return;
    }
    if (message is! ({int id, Object? result, Object? error})) return;
    final completer = _pending.remove(message.id);
    if (completer == null || completer.isCompleted) return;
    if (message.error != null) {
      completer.completeError(message.error!);
    } else {
      completer.complete(message.result);
    }
  }

  Future<T> _request<T>(String op, [Object? arg]) async {
    if (_closed) {
      throw StateError('LibraryDbWorker is closed');
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _workerPort.send((id: id, op: op, arg: arg, replyTo: _responses.sendPort));
    final result = await completer.future;
    return result as T;
  }

  Future<void> initialize() => _request<void>('initialize');

  Future<FolderTreeResult> getFolderTree() =>
      _request<FolderTreeResult>('getFolderTree');

  Future<FileQueryResult> queryFiles(FileQuery query) =>
      _request<FileQueryResult>('queryFiles', query);

  Future<LibraryStats> getLibraryStats() =>
      _request<LibraryStats>('getLibraryStats');

  Future<DriveFile?> findFileById(String fileId) =>
      _request<DriveFile?>('findFileById', fileId);

  Future<DriveFile?> findFileByRelPath(String relPath) =>
      _request<DriveFile?>('findFileByRelPath', relPath);

  Future<DriveFile?> findFileByMd5(String md5) =>
      _request<DriveFile?>('findFileByMd5', md5);

  Future<DriveFile?> findFileByNameAndSizeOrModTime(
    String name, {
    int? size,
    String? modifiedTime,
  }) => _request<DriveFile?>('findFileByNameAndSizeOrModTime', (
    name: name,
    size: size,
    modifiedTime: modifiedTime,
  ));

  Future<void> markFileOpened(String videoId) =>
      _request<void>('markFileOpened', videoId);

  Future<List<String>> getRecentSearches() =>
      _request<List<String>>('getRecentSearches');

  Future<void> saveRecentSearch(String query) =>
      _request<void>('saveRecentSearch', query);

  Future<void> clearRecentSearches() => _request<void>('clearRecentSearches');

  Future<Map<String, Set<String>>> siblingNamesExcluding(Set<String> ids) =>
      _request<Map<String, Set<String>>>('siblingNamesExcluding', ids);

  Future<Map<String, Object?>> getViewPrefs() =>
      _request<Map<String, Object?>>('getViewPrefs');

  Future<void> saveViewPrefs(Map<String, Object?> prefs) =>
      _request<void>('saveViewPrefs', prefs);

  Future<UiPreferences> getUiPreferences() =>
      _request<UiPreferences>('getUiPreferences');

  Future<void> saveUiPreferences(UiPreferences prefs) =>
      _request<void>('saveUiPreferences', prefs);

  Future<String?> getTabsSessionJson() =>
      _request<String?>('getTabsSessionJson');

  Future<void> saveTabsSessionJson(String json) =>
      _request<void>('saveTabsSessionJson', json);

  Future<bool?> setFileStarred(String fileId, bool starred) =>
      _request<bool?>('setFileStarred', (fileId: fileId, starred: starred));

  Future<List<TagItem>> getAllTags() => _request<List<TagItem>>('getAllTags');

  Future<TagItem> createTag(String name, {String? color}) =>
      _request<TagItem>('createTag', (name: name, color: color));

  Future<void> deleteTag(int id) => _request<void>('deleteTag', id);

  Future<void> setFilesTags(
    List<String> fileIds, {
    List<String> addTags = const <String>[],
    List<String> removeTags = const <String>[],
  }) => _request<void>('setFilesTags', (
    fileIds: fileIds,
    addTags: addTags,
    removeTags: removeTags,
  ));

  Future<void> setFilesRating(List<String> fileIds, int rating) =>
      _request<void>('setFilesRating', (fileIds: fileIds, rating: rating));

  Future<void> setFilesColorLabel(List<String> fileIds, String? colorLabel) =>
      _request<void>('setFilesColorLabel', (
        fileIds: fileIds,
        colorLabel: colorLabel,
      ));

  Future<List<SmartFolder>> getSmartFolders() =>
      _request<List<SmartFolder>>('getSmartFolders');

  Future<SmartFolder> saveSmartFolder(SmartFolder folder) =>
      _request<SmartFolder>('saveSmartFolder', folder);

  Future<void> deleteSmartFolder(int id) =>
      _request<void>('deleteSmartFolder', id);

  Future<String?> getMeta(String key) => _request<String?>('getMeta', key);

  Future<void> setMeta(String key, String value) =>
      _request<void>('setMeta', (key: key, value: value));

  Future<void> deleteMeta(String key) => _request<void>('deleteMeta', key);

  Future<bool> hasChangesToken() => _request<bool>('hasChangesToken');

  Future<void> clearThumbnailScores() => _request<void>('clearThumbnailScores');

  Future<List<String>> getUnscoredThumbnailIds({int limit = 5000}) =>
      _request<List<String>>('getUnscoredThumbnailIds', limit);

  Future<String?> renameFileLocally(String fileId, String newName) =>
      _request<String?>('renameFileLocally', (
        fileId: fileId,
        newName: newName,
      ));

  Future<void> updateFileExternalMetadata({
    required String fileId,
    String? relPath,
    int? size,
    String? modifiedTime,
    String? md5,
  }) => _request<void>('updateFileExternalMetadata', (
    fileId: fileId,
    relPath: relPath,
    size: size,
    modifiedTime: modifiedTime,
    md5: md5,
  ));

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _workerPort.send((
      id: id,
      op: 'close',
      arg: null,
      replyTo: _responses.sendPort,
    ));
    try {
      await completer.future.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      _isolate.kill(priority: Isolate.immediate);
    } on Object {
      _isolate.kill(priority: Isolate.immediate);
    }
    for (final pending in _pending.values) {
      if (!pending.isCompleted) {
        pending.completeError(StateError('LibraryDbWorker closed'));
      }
    }
    _pending.clear();
    _responses.close();
  }

  static Future<void> _workerMain(_DbWorkerInitArgs args) async {
    final requests = ReceivePort();
    args.port.send(requests.sendPort);
    final db = LibraryDatabase(
      dbPath: args.dbPath,
      thumbsDirPath: args.thumbsDirPath,
    );
    await for (final message in requests) {
      if (message is! ({int id, String op, Object? arg, SendPort replyTo})) {
        continue;
      }
      final _DbWorkerRequest req = message;
      try {
        switch (req.op) {
          case 'initialize':
            db.initialize();
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'getFolderTree':
            req.replyTo.send((
              id: req.id,
              result: db.getFolderTree(),
              error: null,
            ));
          case 'queryFiles':
            req.replyTo.send((
              id: req.id,
              result: db.queryFiles(req.arg! as FileQuery),
              error: null,
            ));
          case 'getLibraryStats':
            req.replyTo.send((
              id: req.id,
              result: db.getLibraryStats(),
              error: null,
            ));
          case 'findFileById':
            req.replyTo.send((
              id: req.id,
              result: db.findFileById(req.arg! as String),
              error: null,
            ));
          case 'findFileByRelPath':
            req.replyTo.send((
              id: req.id,
              result: db.findFileByRelPath(req.arg! as String),
              error: null,
            ));
          case 'findFileByMd5':
            req.replyTo.send((
              id: req.id,
              result: db.findFileByMd5(req.arg! as String),
              error: null,
            ));
          case 'findFileByNameAndSizeOrModTime':
            final a =
                req.arg! as ({String name, int? size, String? modifiedTime});
            req.replyTo.send((
              id: req.id,
              result: db.findFileByNameAndSizeOrModTime(
                a.name,
                size: a.size,
                modifiedTime: a.modifiedTime,
              ),
              error: null,
            ));
          case 'markFileOpened':
            db.markFileOpened(req.arg! as String);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'getRecentSearches':
            req.replyTo.send((
              id: req.id,
              result: db.getRecentSearches(),
              error: null,
            ));
          case 'saveRecentSearch':
            db.saveRecentSearch(req.arg! as String);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'clearRecentSearches':
            db.clearRecentSearches();
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'siblingNamesExcluding':
            req.replyTo.send((
              id: req.id,
              result: db.siblingNamesExcluding(req.arg! as Set<String>),
              error: null,
            ));
          case 'getViewPrefs':
            req.replyTo.send((
              id: req.id,
              result: db.getViewPrefs(),
              error: null,
            ));
          case 'saveViewPrefs':
            db.saveViewPrefs(req.arg! as Map<String, Object?>);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'getUiPreferences':
            req.replyTo.send((
              id: req.id,
              result: db.getUiPreferences(),
              error: null,
            ));
          case 'saveUiPreferences':
            db.saveUiPreferences(req.arg! as UiPreferences);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'getTabsSessionJson':
            req.replyTo.send((
              id: req.id,
              result: db.getTabsSessionJson(),
              error: null,
            ));
          case 'saveTabsSessionJson':
            db.saveTabsSessionJson(req.arg! as String);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'setFileStarred':
            final a = req.arg! as ({String fileId, bool starred});
            req.replyTo.send((
              id: req.id,
              result: db.setFileStarred(a.fileId, a.starred),
              error: null,
            ));
          case 'getAllTags':
            req.replyTo.send((
              id: req.id,
              result: db.getAllTags(),
              error: null,
            ));
          case 'createTag':
            final a = req.arg! as ({String name, String? color});
            req.replyTo.send((
              id: req.id,
              result: db.createTag(a.name, color: a.color),
              error: null,
            ));
          case 'deleteTag':
            db.deleteTag(req.arg! as int);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'setFilesTags':
            final a =
                req.arg!
                    as ({
                      List<String> fileIds,
                      List<String> addTags,
                      List<String> removeTags,
                    });
            db.setFilesTags(
              a.fileIds,
              addTags: a.addTags,
              removeTags: a.removeTags,
            );
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'setFilesRating':
            final a = req.arg! as ({List<String> fileIds, int rating});
            db.setFilesRating(a.fileIds, a.rating);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'setFilesColorLabel':
            final a = req.arg! as ({List<String> fileIds, String? colorLabel});
            db.setFilesColorLabel(a.fileIds, a.colorLabel);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'getSmartFolders':
            req.replyTo.send((
              id: req.id,
              result: db.getSmartFolders(),
              error: null,
            ));
          case 'saveSmartFolder':
            req.replyTo.send((
              id: req.id,
              result: db.saveSmartFolder(req.arg! as SmartFolder),
              error: null,
            ));
          case 'deleteSmartFolder':
            db.deleteSmartFolder(req.arg! as int);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'getMeta':
            req.replyTo.send((
              id: req.id,
              result: db.getMeta(req.arg! as String),
              error: null,
            ));
          case 'setMeta':
            final a = req.arg! as ({String key, String value});
            db.setMeta(a.key, a.value);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'deleteMeta':
            db.deleteMeta(req.arg! as String);
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'hasChangesToken':
            req.replyTo.send((
              id: req.id,
              result: db.getMeta('changes_token') != null,
              error: null,
            ));
          case 'clearThumbnailScores':
            db.clearThumbnailScores();
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'getUnscoredThumbnailIds':
            req.replyTo.send((
              id: req.id,
              result: db.getUnscoredThumbnailIds(limit: req.arg! as int),
              error: null,
            ));
          case 'renameFileLocally':
            final a = req.arg! as ({String fileId, String newName});
            req.replyTo.send((
              id: req.id,
              result: db.renameFileLocally(a.fileId, a.newName),
              error: null,
            ));
          case 'updateFileExternalMetadata':
            final a =
                req.arg!
                    as ({
                      String fileId,
                      String? relPath,
                      int? size,
                      String? modifiedTime,
                      String? md5,
                    });
            db.updateFileExternalMetadata(
              fileId: a.fileId,
              relPath: a.relPath,
              size: a.size,
              modifiedTime: a.modifiedTime,
              md5: a.md5,
            );
            req.replyTo.send((id: req.id, result: null, error: null));
          case 'close':
            db.close();
            requests.close();
            req.replyTo.send((id: req.id, result: null, error: null));
            return;
          default:
            req.replyTo.send((
              id: req.id,
              result: null,
              error: ArgumentError('Unknown DB worker op: ${req.op}'),
            ));
        }
      } on Object catch (e) {
        final _DbWorkerReply reply = (id: req.id, result: null, error: e);
        try {
          req.replyTo.send(reply);
        } on ArgumentError {
          req.replyTo.send((
            id: req.id,
            result: null,
            error: StateError(e.toString()),
          ));
        }
      }
    }
  }
}
