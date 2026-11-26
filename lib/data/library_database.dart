import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/models/drive_models.dart';
import 'path_utils.dart';

/// Opens a SQLite connection configured for WAL mode and safe concurrent access.
Database openLibraryDatabase(String dbPath) {
  final parent = Directory(p.dirname(dbPath));
  if (!parent.existsSync()) {
    parent.createSync(recursive: true);
  }
  final db = sqlite3.open(dbPath);
  db.execute('PRAGMA journal_mode=WAL;');
  db.execute('PRAGMA synchronous=NORMAL;');
  db.execute('PRAGMA busy_timeout=30000;');
  return db;
}

/// Ensures the permanent schema and indexes exist without dropping or migrating existing data.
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
  ''');
}

/// SQLite repository for querying and updating the Drive video library.
class LibraryDatabase {
  LibraryDatabase({
    required this.dbPath,
    required this.thumbsDirPath,
  });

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
    // Touch connection to ensure WAL + schema are ready.
    _conn;
  }

  String _readRootId(Database db) {
    final rows = db.select("SELECT value FROM meta WHERE key = 'root_id'");
    if (rows.isEmpty) return 'root';
    return (rows.first['value'] as String?) ?? 'root';
  }

  FolderTreeResult getFolderTree() {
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
        (db.select('SELECT COUNT(*) AS c FROM videos WHERE in_my_drive = 1').first['c']
                as int?) ??
            0;
    final totalShared =
        (db.select('SELECT COUNT(*) AS c FROM videos WHERE in_my_drive = 0').first['c']
                as int?) ??
            0;
    final totalRecent =
        (db.select('SELECT COUNT(*) AS c FROM videos WHERE last_opened > 0').first['c']
                as int?) ??
            0;

    final childrenMap = <String, List<_FolderStub>>{};
    for (final row in folderRows) {
      final id = row['id'] as String;
      final name = row['name'] as String;
      final parentId = row['parent_id'] as String?;
      final relPath = (row['rel_path'] as String?) ?? '';
      final key = (parentId == null || parentId.isEmpty) ? rootId : parentId;
      childrenMap.putIfAbsent(key, () => <_FolderStub>[]).add(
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
  }

  VideoQueryResult queryVideos(VideoQuery query) {
    final db = _conn;
    final rootId = _readRootId(db);
    final limit = query.limit.clamp(1, 5000);
    final offset = math.max(0, query.offset);

    var sortSql = _sortSqlFor(query.sort);
    final where = <String>[];
    final args = <Object?>[];
    var breadcrumbs = <BreadcrumbItem>[];
    final subfolders = <SubfolderCard>[];

    switch (query.scope) {
      case LibraryScope.sharedWebOnly:
        where.add('in_my_drive = 0');
        breadcrumbs = const [
          BreadcrumbItem(id: '', name: 'Shared with me (Web Only)'),
        ];
      case LibraryScope.recentlyWatched:
        where.add('last_opened > 0');
        breadcrumbs = const [
          BreadcrumbItem(id: '', name: 'Recently Watched'),
        ];
        sortSql = 'last_opened DESC';
      case LibraryScope.allVideos:
        where.add('in_my_drive = 1');
        breadcrumbs = const [
          BreadcrumbItem(id: '', name: 'All Videos'),
        ];
      case LibraryScope.myDrive:
        where.add('in_my_drive = 1');
        final targetFolder =
            query.folderId.trim().isEmpty ? rootId : query.folderId.trim();
        var folderRelPath = '';

        if (targetFolder == rootId) {
          breadcrumbs = [BreadcrumbItem(id: rootId, name: 'My Drive')];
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
          breadcrumbs = [
            BreadcrumbItem(id: rootId, name: 'My Drive'),
            ...chain.reversed,
          ];
        }

        if (query.recursive &&
            targetFolder != rootId &&
            folderRelPath.isNotEmpty) {
          where.add("rel_path LIKE ? ESCAPE '\\'");
          args.add('${escapeSqlLike(folderRelPath)}/%');
        } else if (query.recursive && targetFolder == rootId) {
          // All My Drive videos already filtered by in_my_drive = 1.
        } else {
          where.add('parent_id = ?');
          args.add(targetFolder);
        }

        if (query.searchQuery.trim().isEmpty && !query.recursive) {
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
                  previewVideoIds: [
                    for (final r in previewRows) r['id'] as String,
                  ],
                ),
              );
            }
          }
        }
    }

    final q = query.searchQuery.trim();
    if (q.isNotEmpty) {
      for (final token in q.split(RegExp(r'\s+'))) {
        if (token.isEmpty) continue;
        where.add("(name LIKE ? ESCAPE '\\' OR rel_path LIKE ? ESCAPE '\\')");
        final like = '%${escapeSqlLike(token)}%';
        args.add(like);
        args.add(like);
      }
    }

    final whereClause = where.isEmpty ? '1=1' : where.join(' AND ');
    final total = (db.select(
          'SELECT COUNT(*) AS c FROM videos WHERE $whereClause',
          args,
        ).first['c'] as int?) ??
        0;

    final rows = db.select(
      '''
      SELECT id, name, parent_id, rel_path, in_my_drive, mime_type, size,
             modified_time, duration_ms, width, height, thumb_status, last_opened
      FROM videos
      WHERE $whereClause
      ORDER BY $sortSql
      LIMIT ? OFFSET ?
      ''',
      [...args, limit, offset],
    );

    final videos = [
      for (final r in rows)
        DriveVideo(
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
        ),
    ];

    return VideoQueryResult(
      breadcrumbs: breadcrumbs,
      subfolders: subfolders,
      videos: videos,
      total: total,
      limit: limit,
      offset: offset,
    );
  }

  LibraryStats getLibraryStats() {
    final db = _conn;
    final total =
        (db.select('SELECT COUNT(*) AS c FROM videos').first['c'] as int?) ?? 0;
    final myDrive =
        (db.select('SELECT COUNT(*) AS c FROM videos WHERE in_my_drive = 1')
                .first['c'] as int?) ??
            0;
    final thumbsOk =
        (db.select("SELECT COUNT(*) AS c FROM videos WHERE thumb_status = 'ok'")
                .first['c'] as int?) ??
            0;
    final thumbsFailed = (db
            .select("SELECT COUNT(*) AS c FROM videos WHERE thumb_status = 'failed'")
            .first['c'] as int?) ??
        0;
    final thumbsNone = (db
            .select("SELECT COUNT(*) AS c FROM videos WHERE thumb_status = 'none'")
            .first['c'] as int?) ??
        0;
    final lastSyncRows =
        db.select("SELECT value FROM meta WHERE key = 'last_sync'");
    final lastSync =
        lastSyncRows.isNotEmpty ? lastSyncRows.first['value'] as String? : null;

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
  }

  void markVideoOpened(String videoId) {
    final epochSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _conn.execute(
      'UPDATE videos SET last_opened = ? WHERE id = ?',
      [epochSeconds, videoId],
    );
  }

  void close() {
    _db?.close();
    _db = null;
  }

  static String _sortSqlFor(VideoSort sort) {
    switch (sort) {
      case VideoSort.modifiedDesc:
        return 'modified_time DESC, name COLLATE NOCASE ASC';
      case VideoSort.modifiedAsc:
        return 'modified_time ASC, name COLLATE NOCASE ASC';
      case VideoSort.nameAsc:
        return 'name COLLATE NOCASE ASC';
      case VideoSort.nameDesc:
        return 'name COLLATE NOCASE DESC';
      case VideoSort.durationDesc:
        return 'duration_ms DESC, name COLLATE NOCASE ASC';
      case VideoSort.durationAsc:
        return 'duration_ms ASC, name COLLATE NOCASE ASC';
      case VideoSort.sizeDesc:
        return 'size DESC, name COLLATE NOCASE ASC';
      case VideoSort.sizeAsc:
        return 'size ASC, name COLLATE NOCASE ASC';
      case VideoSort.resolutionDesc:
        return '(width * height) DESC, duration_ms DESC';
      case VideoSort.openedDesc:
        return 'last_opened DESC, modified_time DESC';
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
