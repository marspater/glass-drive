import 'dart:convert';
import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../core/models/drive_models.dart';
import '../core/tasks/task_models.dart';
import 'library_database.dart';
import 'task_centre.dart';

const String snapshotKind = 'snapshot';
const String driveQuotaMetaKey = 'drive_storage_quota';

/// Clears of the cached quota row still in flight. The delete runs on the DB
/// worker, so a synchronous reader — a report built on the UI isolate — must
/// ignore the row until the last clear lands, never serve the old remote's
/// numbers.
var driveQuotaCacheClears = 0;

/// Whether a remote switch is still dropping the cached quota row.
bool get driveQuotaCacheInvalidated => driveQuotaCacheClears > 0;

String snapshotDateLabel(DateTime dt) {
  final u = dt.toUtc();
  final m = u.month.toString().padLeft(2, '0');
  final d = u.day.toString().padLeft(2, '0');
  return '${u.year}-$m-$d';
}

String snapshotTaskKey(DateTime now) => 'snapshot:${snapshotDateLabel(now)}';

/// Queues a daily storage snapshot on [TaskCentre] (Maintenance class).
TaskRecord enqueueStorageSnapshot(
  TaskCentre centre, {
  DateTime? now,
  TaskClass cls = TaskClass.maintenance,
  int priority = 0,
}) {
  final stamp = now ?? DateTime.now();
  return centre.enqueue(
    snapshotKind,
    key: snapshotTaskKey(stamp),
    cls: cls,
    priority: priority,
    persistent: false,
    args: <String, Object?>{'label': snapshotDateLabel(stamp)},
  );
}

/// Computes storage analytics strictly from the local SQLite index (`< 200 ms`
/// for 5,000 files) without rescanning Drive.
class StorageAnalyticsService {
  StorageAnalyticsService(this._db, {this._quotaInvalidated = false});

  final Database _db;
  final bool _quotaInvalidated;

  static final RegExp _ymRegex = RegExp(r'^\d{4}-\d{2}$');

  StorageAnalyticsReport loadReport({int topFoldersLimit = 10}) {
    final sw = Stopwatch()..start();
    return withSqliteBusyRetry(() {
      final lastSync = _readMeta('last_sync');
      final quota = getCachedQuota();

      final totals = _db.select('''
        SELECT
          COUNT(*) FILTER (WHERE trashed = 0) AS total_files,
          COALESCE(SUM(size) FILTER (WHERE trashed = 0), 0) AS total_bytes,
          COUNT(*) FILTER (WHERE trashed = 0 AND in_my_drive = 1) AS my_files,
          COALESCE(SUM(size) FILTER (WHERE trashed = 0 AND in_my_drive = 1), 0) AS my_bytes,
          COUNT(*) FILTER (WHERE trashed = 0 AND in_my_drive = 0) AS shared_files,
          COALESCE(SUM(size) FILTER (WHERE trashed = 0 AND in_my_drive = 0), 0) AS shared_bytes,
          COUNT(*) FILTER (WHERE trashed = 1) AS trash_files,
          COALESCE(SUM(size) FILTER (WHERE trashed = 1), 0) AS trash_bytes,
          COUNT(*) FILTER (WHERE trashed = 0 AND mime_type LIKE 'video/%') AS video_files,
          COALESCE(SUM(size) FILTER (WHERE trashed = 0 AND mime_type LIKE 'video/%'), 0) AS video_bytes
        FROM files
      ''').first;

      final totalFiles = (totals['total_files'] as int?) ?? 0;
      final totalBytes = (totals['total_bytes'] as int?) ?? 0;
      final myDriveFiles = (totals['my_files'] as int?) ?? 0;
      final myDriveBytes = (totals['my_bytes'] as int?) ?? 0;
      final sharedFiles = (totals['shared_files'] as int?) ?? 0;
      final sharedBytes = (totals['shared_bytes'] as int?) ?? 0;
      final trashedFiles = (totals['trash_files'] as int?) ?? 0;
      final trashedBytes = (totals['trash_bytes'] as int?) ?? 0;
      final videoCount = (totals['video_files'] as int?) ?? 0;
      final videoBytes = (totals['video_bytes'] as int?) ?? 0;

      final catRows = _db.select('''
        SELECT
          CASE
            WHEN mime_type LIKE 'video/%' THEN 'videos'
            WHEN mime_type LIKE 'image/%' THEN 'images'
            WHEN mime_type LIKE 'audio/%' THEN 'audio'
            WHEN mime_type = 'application/pdf' THEN 'pdfs'
            WHEN mime_type LIKE 'text/%'
              OR mime_type LIKE 'application/vnd.google-apps.%'
              OR mime_type LIKE 'application/vnd.openxmlformats-officedocument.%'
              OR mime_type LIKE 'application/vnd.oasis.opendocument.%'
              OR mime_type IN (
                'application/msword', 'application/rtf',
                'application/vnd.ms-excel', 'application/vnd.ms-powerpoint'
              ) THEN 'documents'
            WHEN mime_type IN (
              'application/zip', 'application/x-zip-compressed',
              'application/x-tar', 'application/gzip',
              'application/x-7z-compressed', 'application/x-rar-compressed',
              'application/vnd.rar'
            ) THEN 'archives'
            ELSE 'other'
          END AS cat,
          COUNT(*) AS cnt,
          COALESCE(SUM(size), 0) AS bytes
        FROM files
        WHERE trashed = 0
        GROUP BY cat
      ''');

      final categories = <StorageCategoryStat>[];
      for (final r in catRows) {
        final key = r['cat'] as String;
        final cat =
            StorageCategory.values.asNameMap()[key] ?? StorageCategory.other;
        final bytes = (r['bytes'] as int?) ?? 0;
        final cnt = (r['cnt'] as int?) ?? 0;
        categories.add(
          StorageCategoryStat(
            category: cat,
            label: cat.label,
            fileCount: cnt,
            totalBytes: bytes,
            fraction: totalBytes > 0 ? bytes / totalBytes : 0.0,
          ),
        );
      }
      categories.sort((a, b) => b.totalBytes.compareTo(a.totalBytes));

      final resRows = _db.select('''
        SELECT
          CASE
            WHEN MAX(width, height) >= 3840 OR MIN(width, height) >= 2160 THEN '4K'
            WHEN MAX(width, height) >= 2560 OR MIN(width, height) >= 1440 THEN '1440p'
            WHEN MAX(width, height) >= 1920 OR MIN(width, height) >= 1080 THEN '1080p'
            WHEN MAX(width, height) >= 1280 OR MIN(width, height) >= 720 THEN '720p'
            WHEN width > 0 AND height > 0 THEN 'SD'
            ELSE 'Unknown'
          END AS tier,
          COUNT(*) AS cnt,
          COALESCE(SUM(size), 0) AS bytes
        FROM files
        WHERE trashed = 0 AND mime_type LIKE 'video/%'
        GROUP BY tier
      ''');

      const tierOrder = <String, int>{
        '4K': 0,
        '1440p': 1,
        '1080p': 2,
        '720p': 3,
        'SD': 4,
        'Unknown': 5,
      };
      final resolutionTiers =
          <ResolutionTierStat>[
            for (final r in resRows)
              () {
                final tier = r['tier'] as String;
                final cnt = (r['cnt'] as int?) ?? 0;
                final bytes = (r['bytes'] as int?) ?? 0;
                return ResolutionTierStat(
                  tier: tier,
                  fileCount: cnt,
                  totalBytes: bytes,
                  fraction: videoBytes > 0 ? bytes / videoBytes : 0.0,
                );
              }(),
          ]..sort(
            (a, b) =>
                (tierOrder[a.tier] ?? 9).compareTo(tierOrder[b.tier] ?? 9),
          );

      final topFolders = _computeTopFolders(topFoldersLimit);

      final monthRows = _db.select('''
        SELECT
          SUBSTR(COALESCE(NULLIF(created_time, ''), modified_time), 1, 7) AS ym,
          COUNT(*) AS cnt,
          COALESCE(SUM(size), 0) AS bytes
        FROM files
        WHERE trashed = 0
          AND LENGTH(COALESCE(NULLIF(created_time, ''), modified_time)) >= 7
        GROUP BY ym
        ORDER BY ym ASC
      ''');
      final monthlyGrowth = <MonthlyGrowthPoint>[];
      var cumulative = 0;
      for (final r in monthRows) {
        final ym = r['ym'] as String?;
        if (ym == null || !_ymRegex.hasMatch(ym)) continue;
        final cnt = (r['cnt'] as int?) ?? 0;
        final added = (r['bytes'] as int?) ?? 0;
        cumulative += added;
        monthlyGrowth.add(
          MonthlyGrowthPoint(
            month: ym,
            fileCount: cnt,
            addedBytes: added,
            cumulativeBytes: cumulative,
          ),
        );
      }

      sw.stop();
      return StorageAnalyticsReport(
        totalFolders:
            _db
                    .select(
                      'SELECT COUNT(*) AS c FROM folders WHERE trashed = 0',
                    )
                    .first['c']
                as int,
        totalBytes: totalBytes,
        totalFiles: totalFiles,
        myDriveBytes: myDriveBytes,
        myDriveFiles: myDriveFiles,
        sharedBytes: sharedBytes,
        sharedFiles: sharedFiles,
        trashedBytes: trashedBytes,
        trashedFiles: trashedFiles,
        videoCount: videoCount,
        videoBytes: videoBytes,
        categories: categories,
        resolutionTiers: resolutionTiers,
        topFolders: topFolders,
        monthlyGrowth: monthlyGrowth,
        quota: quota,
        lastSync: lastSync,
        elapsedMs: sw.elapsedMilliseconds,
      );
    });
  }

  List<FolderStorageStat> _computeTopFolders(int limit) {
    if (limit <= 0) return const <FolderStorageStat>[];
    final rootId = _readMeta('root_id') ?? 'root';

    final folderRows = _db.select(
      'SELECT id, name, parent_id, rel_path FROM folders '
      'WHERE trashed = 0 AND in_my_drive = 1',
    );
    if (folderRows.isEmpty) return const <FolderStorageStat>[];

    final directStats = <String, ({int files, int bytes})>{};
    for (final r in _db.select('''
      SELECT parent_id, COUNT(*) AS cnt, COALESCE(SUM(size), 0) AS bytes
      FROM files
      WHERE trashed = 0 AND in_my_drive = 1 AND parent_id IS NOT NULL
      GROUP BY parent_id
    ''')) {
      final pid = r['parent_id'] as String;
      directStats[pid] = (
        files: (r['cnt'] as int?) ?? 0,
        bytes: (r['bytes'] as int?) ?? 0,
      );
    }

    final nodes = <String, _FolderNode>{};
    final children = <String, List<String>>{};
    for (final r in folderRows) {
      final id = r['id'] as String;
      if (id == rootId) continue;
      final name = r['name'] as String;
      final pid = r['parent_id'] as String?;
      final relPath = (r['rel_path'] as String?) ?? '';
      final direct = directStats[id] ?? (files: 0, bytes: 0);
      nodes[id] = _FolderNode(
        id: id,
        name: name,
        relPath: relPath,
        directFiles: direct.files,
        directBytes: direct.bytes,
      );
      if (pid != null && pid.isNotEmpty) {
        children.putIfAbsent(pid, () => <String>[]).add(id);
      }
    }

    final rolled = <String, FolderStorageStat>{};
    final visiting = <String>{};

    ({int files, int bytes}) rollup(String id) {
      final cached = rolled[id];
      if (cached != null) {
        return (files: cached.totalFiles, bytes: cached.totalBytes);
      }
      final node = nodes[id];
      if (node == null || !visiting.add(id)) {
        return (files: 0, bytes: 0);
      }
      var files = node.directFiles;
      var bytes = node.directBytes;
      for (final childId in children[id] ?? const <String>[]) {
        final sub = rollup(childId);
        files += sub.files;
        bytes += sub.bytes;
      }
      visiting.remove(id);
      rolled[id] = FolderStorageStat(
        folderId: node.id,
        name: node.name,
        relPath: node.relPath,
        directFiles: node.directFiles,
        directBytes: node.directBytes,
        totalFiles: files,
        totalBytes: bytes,
      );
      return (files: files, bytes: bytes);
    }

    for (final id in nodes.keys) {
      rollup(id);
    }

    final list =
        rolled.values
            .where((s) => s.totalBytes > 0 || s.totalFiles > 0)
            .toList()
          ..sort((a, b) {
            final cmp = b.totalBytes.compareTo(a.totalBytes);
            if (cmp != 0) return cmp;
            return b.totalFiles.compareTo(a.totalFiles);
          });
    if (list.length > limit) {
      list.removeRange(limit, list.length);
    }
    return list;
  }

  DriveStorageQuota? getCachedQuota() {
    if (_quotaInvalidated || driveQuotaCacheInvalidated) return null;
    final raw = _readMeta(driveQuotaMetaKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return switch (jsonDecode(raw)) {
        final Map<String, dynamic> m => DriveStorageQuota.fromJson(m),
        final Map<Object?, Object?> m => DriveStorageQuota.fromJson(
          m.cast<String, dynamic>(),
        ),
        _ => null,
      };
    } catch (_) {
      // Ignore malformed cached quota.
    }
    return null;
  }

  void saveCachedQuota(DriveStorageQuota quota) {
    withSqliteBusyRetry(() {
      _db.execute('INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?)', [
        driveQuotaMetaKey,
        jsonEncode(quota.toJson()),
      ]);
    });
  }

  List<StorageSnapshot> getSnapshots({int limit = 90}) {
    return withSqliteBusyRetry(() {
      final rows = _db.select(
        'SELECT id, created_at, label, data FROM snapshots '
        'ORDER BY created_at DESC, id DESC LIMIT ?',
        [limit],
      );
      final out = <StorageSnapshot>[];
      for (final r in rows.reversed) {
        final parsed = _parseSnapshot(r);
        if (parsed != null) out.add(parsed);
      }
      return out;
    });
  }

  StorageSnapshot recordDailySnapshot({DateTime? now}) {
    final stamp = (now ?? DateTime.now()).toUtc();
    final label = snapshotDateLabel(stamp);
    final report = loadReport();
    final categoryMap = <String, int>{
      for (final c in report.categories) c.category.name: c.totalBytes,
    };
    final payload = jsonEncode(<String, Object?>{
      'totalBytes': report.totalBytes,
      'totalFiles': report.totalFiles,
      'myDriveBytes': report.myDriveBytes,
      'sharedBytes': report.sharedBytes,
      'trashedBytes': report.trashedBytes,
      'quotaUsedBytes': report.quota?.usageBytes,
      'quotaLimitBytes': report.quota?.limitBytes,
      'categoryBytes': categoryMap,
    });
    final createdMs = stamp.millisecondsSinceEpoch;

    // Read and write in one transaction: two runs of the same day must not
    // both insert.
    return withSqliteBusyRetry(
      () => inImmediateTransaction(_db, () {
        final existing = _db.select(
          'SELECT id FROM snapshots WHERE label = ? LIMIT 1',
          [label],
        );
        final int id;
        if (existing.isNotEmpty) {
          id = existing.first['id'] as int;
          _db.execute(
            'UPDATE snapshots SET created_at = ?, data = ? WHERE id = ?',
            [createdMs, payload, id],
          );
        } else {
          _db.execute(
            'INSERT INTO snapshots(created_at, label, data) VALUES(?, ?, ?)',
            [createdMs, label, payload],
          );
          id = _db.lastInsertRowId;
        }
        return StorageSnapshot(
          id: id,
          createdAt: stamp,
          label: label,
          totalBytes: report.totalBytes,
          totalFiles: report.totalFiles,
          myDriveBytes: report.myDriveBytes,
          sharedBytes: report.sharedBytes,
          trashedBytes: report.trashedBytes,
          quotaUsedBytes: report.quota?.usageBytes,
          quotaLimitBytes: report.quota?.limitBytes,
          categoryBytes: categoryMap,
        );
      }),
    );
  }

  StorageSnapshot? _parseSnapshot(Row r) {
    final raw = r['data'] as String?;
    if (raw == null || raw.isEmpty) return null;
    try {
      final d = jsonDecode(raw);
      if (d is! Map) return null;
      final cats = <String, int>{};
      final rawCats = d['categoryBytes'];
      if (rawCats is Map) {
        for (final MapEntry(:key, :value) in rawCats.entries) {
          if (value is num) cats['$key'] = value.toInt();
        }
      }
      return StorageSnapshot(
        id: r['id'] as int,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          r['created_at'] as int,
          isUtc: true,
        ),
        label: (r['label'] as String?) ?? '',
        totalBytes: (d['totalBytes'] as num?)?.toInt() ?? 0,
        totalFiles: (d['totalFiles'] as num?)?.toInt() ?? 0,
        myDriveBytes: (d['myDriveBytes'] as num?)?.toInt() ?? 0,
        sharedBytes: (d['sharedBytes'] as num?)?.toInt() ?? 0,
        trashedBytes: (d['trashedBytes'] as num?)?.toInt() ?? 0,
        quotaUsedBytes: (d['quotaUsedBytes'] as num?)?.toInt(),
        quotaLimitBytes: (d['quotaLimitBytes'] as num?)?.toInt(),
        categoryBytes: cats,
      );
    } catch (_) {
      return null;
    }
  }

  String? _readMeta(String key) {
    final rows = _db.select('SELECT value FROM meta WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }
}

class _FolderNode {
  const _FolderNode({
    required this.id,
    required this.name,
    required this.relPath,
    required this.directFiles,
    required this.directBytes,
  });

  final String id;
  final String name;
  final String relPath;
  final int directFiles;
  final int directBytes;
}

/// Runs daily `snapshots` persistence through [TaskCentre].
class SnapshotRunner implements TaskRunner {
  SnapshotRunner({required this.dbPath, this.now, this.onRecorded});

  final String dbPath;
  final DateTime Function()? now;
  void Function(StorageSnapshot snapshot)? onRecorded;

  bool _closed = false;

  @override
  String get kind => snapshotKind;

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    if (ctx.isCancelled) throw const TaskError('Cancelled');
    if (_closed) throw const TaskError('Closed');
    // Opening SQLite and aggregating the whole library must not block the UI
    // isolate. Only locals are captured, so the closure stays sendable.
    final path = dbPath;
    final at = now?.call();
    final quotaInvalidated = driveQuotaCacheInvalidated;
    final snap = await Isolate.run(() {
      final db = openLibraryDatabase(path);
      try {
        return StorageAnalyticsService(
          db,
          quotaInvalidated: quotaInvalidated,
        ).recordDailySnapshot(now: at);
      } finally {
        db.close();
      }
    });
    // Close() may have landed while the isolate ran: record nothing then.
    if (_closed) return;
    ctx.progress(1.0);
    onRecorded?.call(snap);
  }

  @override
  Future<void> cancel(TaskRecord t) async {}

  @override
  Future<TaskState> reattach(TaskRecord t) async => TaskState.queued;

  void close() => _closed = true;
}
