import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import 'duplicate_finder.dart';
import 'library_database.dart';

/// Builds a safe, index-only cleanup report combining duplicates, empty
/// folders, Drive trash size, local caches, and informational-only
/// largest/oldest file lists.
///
/// Never triggers Drive rescans and never auto-deletes files.
class CleanupAssistant {
  CleanupAssistant(this._db, {required this.thumbsDirPath});

  final Database _db;
  final String thumbsDirPath;

  Future<CleanupReport> buildReport({
    int vfsCacheBytes = 0,
    int topInformationalLimit = 20,
  }) async {
    final sw = Stopwatch()..start();
    final dbData = withSqliteBusyRetry(() {
      final lastSyncRows = _db.select(
        "SELECT value FROM meta WHERE key = 'last_sync'",
      );
      final lastSync = lastSyncRows.isEmpty
          ? null
          : lastSyncRows.first['value'] as String?;

      final duplicates = DuplicateFinder(_db).scan();
      final emptyFolders = _findEmptyFolders();

      final trashRow = _db
          .select(
            'SELECT COUNT(*) AS cnt, COALESCE(SUM(size), 0) AS bytes '
            'FROM files WHERE trashed = 1',
          )
          .first;
      final driveTrashCount = (trashRow['cnt'] as int?) ?? 0;
      final driveTrashBytes = (trashRow['bytes'] as int?) ?? 0;

      final liveIds = <String>{
        for (final r in _db.select('SELECT id FROM files')) r['id'] as String,
      };

      final transientArtifacts = _transientArtifacts();

      final largestFiles = _queryTopFiles(
        orderBy: 'f.size DESC, f.name COLLATE NOCASE ASC',
        whereExtra: 'f.size > 0',
        limit: topInformationalLimit,
      );
      final oldestFiles = _queryTopFiles(
        orderBy: "COALESCE(NULLIF(f.created_time, ''), f.modified_time) ASC, f.name COLLATE NOCASE ASC",
        whereExtra:
            "COALESCE(NULLIF(f.created_time, ''), f.modified_time) != ''",
        limit: topInformationalLimit,
      );

      return (
        lastSync: lastSync,
        duplicates: duplicates,
        emptyFolders: emptyFolders,
        driveTrashCount: driveTrashCount,
        driveTrashBytes: driveTrashBytes,
        liveIds: liveIds,
        transientArtifacts: transientArtifacts,
        largestFiles: largestFiles,
        oldestFiles: oldestFiles,
      );
    });

    final lastSync = dbData.lastSync;
    final duplicates = dbData.duplicates;
    final emptyFolders = dbData.emptyFolders;
    final driveTrashCount = dbData.driveTrashCount;
    final driveTrashBytes = dbData.driveTrashBytes;
    final largestFiles = dbData.largestFiles;
    final oldestFiles = dbData.oldestFiles;
    final transientArtifacts = dbData.transientArtifacts;

    final thumbStats = await _scanThumbnails(dbData.liveIds);

    final suggestions = <CleanupSuggestion>[];

    final confirmed = duplicates.groups
        .where(
          (g) =>
              g.confidence == DuplicateConfidence.confirmedIdentical &&
              g.checksumVerified,
        )
        .toList();
    final confirmedBytes = confirmed.fold<int>(
      0,
      (sum, g) => sum + g.reclaimableBytes,
    );
    if (duplicates.groups.isNotEmpty) {
      final removable = <CleanupItemRef>[];
      final ids = <String>[];
      for (final g in confirmed) {
        for (final f in g.removableFiles) {
          ids.add(f.id);
          removable.add(_fileRef(f));
        }
      }
      suggestions.add(
        CleanupSuggestion(
          id: 'cleanup_duplicates',
          category: CleanupCategory.duplicates,
          title: 'Duplicate files (${duplicates.groups.length} groups)',
          reason:
              '${duplicates.confirmedCount} confirmed identical, '
              '${duplicates.probableCount} probable, '
              '${duplicates.visuallySimilarCount} visually similar. '
              'Only confirmed identical non-keepers are eligible for cleanup.',
          reclaimableBytes: confirmedBytes,
          totalBytes: confirmedBytes,
          itemCount: removable.length,
          isInformationalOnly: removable.isEmpty,
          canMoveToTrash: removable.isNotEmpty,
          targetFileIds: ids,
          targetItems: removable,
        ),
      );
    }

    if (emptyFolders.isNotEmpty) {
      suggestions.add(
        CleanupSuggestion(
          id: 'cleanup_empty_folders',
          category: CleanupCategory.emptyFolders,
          title: 'Empty folders (${emptyFolders.length})',
          reason: 'These folders contain no indexed files or subfolders.',
          reclaimableBytes: 0,
          totalBytes: 0,
          itemCount: emptyFolders.length,
          isInformationalOnly: false,
          canMoveToTrash: true,
          targetFileIds: <String>[for (final f in emptyFolders) f.id],
          targetItems: <CleanupItemRef>[
            for (final f in emptyFolders)
              CleanupItemRef(
                id: f.id,
                name: f.name,
                relPath: f.relPath,
                size: 0,
                modifiedTime: '',
                mimeType: 'application/vnd.google-apps.folder',
                isFolder: true,
              ),
          ],
        ),
      );
    }

    if (transientArtifacts.isNotEmpty) {
      suggestions.add(
        CleanupSuggestion(
          id: 'cleanup_transient_artifacts',
          category: CleanupCategory.transientArtifacts,
          title:
              'Stale upload temporaries (${transientArtifacts.length} '
              '${transientArtifacts.length == 1 ? 'item' : 'items'})',
          reason:
              'Incomplete uploads another client left on Drive, such as a '
              '"….temp.mp4" beside the real file. They are hidden from the '
              'library and its search; moving them to the Trash is the only '
              'way to get rid of them.',
          reclaimableBytes: 0,
          totalBytes: transientArtifacts.fold<int>(0, (s, a) => s + a.size),
          itemCount: transientArtifacts.length,
          isInformationalOnly: false,
          canMoveToTrash: true,
          targetFileIds: <String>[for (final a in transientArtifacts) a.id],
          targetItems: transientArtifacts,
        ),
      );
    }

    if (vfsCacheBytes > 0) {
      suggestions.add(
        CleanupSuggestion(
          id: 'cleanup_vfs_cache',
          category: CleanupCategory.rcloneVfsCache,
          title: 'rclone VFS streaming cache',
          reason: 'Local cached video chunks on your Mac. Clearing re-downloads only when replayed.',
          reclaimableBytes: vfsCacheBytes,
          totalBytes: vfsCacheBytes,
          itemCount: 1,
          isInformationalOnly: false,
          canClearLocalCache: true,
        ),
      );
    }

    if (thumbStats.totalBytes > 0 || thumbStats.totalFiles > 0) {
      final orphanNote = thumbStats.orphanedFiles > 0
          ? ' (${thumbStats.orphanedFiles} orphaned from deleted files)'
          : '';
      suggestions.add(
        CleanupSuggestion(
          id: 'cleanup_thumb_cache',
          category: CleanupCategory.thumbnailCache,
          title: 'Local thumbnail cache (${thumbStats.totalFiles} files)',
          reason:
              'Cached JPEG thumbnails on disk$orphanNote. Missing thumbnails re-fetch on demand.',
          reclaimableBytes: thumbStats.totalBytes,
          totalBytes: thumbStats.totalBytes,
          itemCount: thumbStats.totalFiles,
          isInformationalOnly: false,
          canClearLocalCache: true,
        ),
      );
    }

    if (driveTrashCount > 0 || driveTrashBytes > 0) {
      suggestions.add(
        CleanupSuggestion(
          id: 'cleanup_drive_trash',
          category: CleanupCategory.driveTrash,
          title: 'Google Drive Trash ($driveTrashCount items)',
          reason: 'Trashed items still count toward Drive quota until permanently emptied in Google Drive.',
          reclaimableBytes: 0,
          totalBytes: driveTrashBytes,
          itemCount: driveTrashCount,
          isInformationalOnly: true,
        ),
      );
    }

    if (largestFiles.isNotEmpty) {
      final totalLarge = largestFiles.fold<int>(0, (s, f) => s + f.size);
      suggestions.add(
        CleanupSuggestion(
          id: 'info_largest_files',
          category: CleanupCategory.largestFiles,
          title: 'Largest files (top ${largestFiles.length})',
          reason: 'Informational overview of your largest files. Never recommended for automatic removal.',
          reclaimableBytes: 0,
          totalBytes: totalLarge,
          itemCount: largestFiles.length,
          isInformationalOnly: true,
          targetItems: <CleanupItemRef>[
            for (final f in largestFiles) _fileRef(f),
          ],
        ),
      );
    }

    if (oldestFiles.isNotEmpty) {
      final totalOld = oldestFiles.fold<int>(0, (s, f) => s + f.size);
      suggestions.add(
        CleanupSuggestion(
          id: 'info_oldest_files',
          category: CleanupCategory.oldestFiles,
          title: 'Oldest files (top ${oldestFiles.length})',
          reason: 'Informational overview of your oldest indexed files. Never recommended for automatic removal.',
          reclaimableBytes: 0,
          totalBytes: totalOld,
          itemCount: oldestFiles.length,
          isInformationalOnly: true,
          targetItems: <CleanupItemRef>[
            for (final f in oldestFiles) _fileRef(f),
          ],
        ),
      );
    }

    final totalReclaimable =
        confirmedBytes + vfsCacheBytes + thumbStats.totalBytes;

    sw.stop();
    return CleanupReport(
      suggestions: suggestions,
      duplicates: duplicates,
      emptyFolders: emptyFolders,
      driveTrashBytes: driveTrashBytes,
      driveTrashCount: driveTrashCount,
      vfsCacheBytes: vfsCacheBytes,
      thumbnailCacheBytes: thumbStats.totalBytes,
      thumbnailCacheFiles: thumbStats.totalFiles,
      orphanedThumbnailBytes: thumbStats.orphanedBytes,
      orphanedThumbnailFiles: thumbStats.orphanedFiles,
      largestFiles: largestFiles,
      oldestFiles: oldestFiles,
      transientArtifacts: transientArtifacts,
      totalReclaimableBytes: totalReclaimable,
      lastSync: lastSync,
      elapsedMs: sw.elapsedMilliseconds,
    );
  }

  /// Safely deletes cached `.jpg` files inside [thumbsDirPath].
  ///
  /// When [orphanedOnly] is true, deletes only `.jpg` files whose file ID is
  /// no longer present in `files`. Never deletes Drive data or `file_local`
  /// ratings/tags/last_opened.
  Future<int> clearThumbnailCache({bool orphanedOnly = false}) async {
    if (thumbsDirPath.isEmpty) return 0;
    final dir = Directory(thumbsDirPath);
    if (!await dir.exists()) return 0;

    final liveIds = withSqliteBusyRetry(
      () => <String>{
        for (final r in _db.select('SELECT id FROM files')) r['id'] as String,
      },
    );
    var freed = 0;
    final candidates = <(File, String, bool)>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.startsWith('.') || !name.endsWith('.jpg')) continue;
        final fileId = name.substring(0, name.length - 4);
        final isOrphan = !liveIds.contains(fileId);
        if (orphanedOnly && !isOrphan) continue;
        candidates.add((entity, fileId, isOrphan));
      }
    } on FileSystemException catch (e) {
      // Process any files enumerated before the directory became unavailable.
      AppLogger.instance.warn(
        'CleanupAssistant',
        'Failed to list thumbnail directory $thumbsDirPath',
        e,
      );
    }

    for (final (file, fileId, isOrphan) in candidates) {
      if (!isOrphan) {
        // Invalidate metadata before deleting its JPEG. Retrying a database
        // write must never rescan files that have already been removed.
        withSqliteBusyRetry(
          () => _db.execute(
            "UPDATE file_local SET thumb_status = 'pending', thumb_score = NULL, "
            'phash = NULL, is_custom_thumb = 0 WHERE file_id = ?',
            [fileId],
          ),
        );
      }
      try {
        final len = await file.length();
        await file.delete();
        freed += len;
      } on FileSystemException catch (e) {
        // A retained JPEG can be reused or refreshed on the next fetch.
        AppLogger.instance.warn(
          'CleanupAssistant',
          'Failed to delete cached thumbnail ${file.path}',
          e,
        );
      }
    }
    return freed;
  }

  List<DriveFolder> _findEmptyFolders() {
    final rootRows = _db.select("SELECT value FROM meta WHERE key = 'root_id'");
    final rootId = rootRows.isEmpty
        ? 'root'
        : ((rootRows.first['value'] as String?) ?? 'root');

    final rows = _db.select(
      '''
      SELECT fo.id, fo.name, fo.parent_id, fo.rel_path
      FROM folders fo
      WHERE fo.trashed = 0
        AND fo.in_my_drive = 1
        AND fo.id != ?
        AND NOT EXISTS (
          SELECT 1 FROM files fi
          WHERE fi.parent_id = fo.id AND fi.trashed = 0
        )
        AND NOT EXISTS (
          SELECT 1 FROM folders sub
          WHERE sub.parent_id = fo.id AND sub.trashed = 0
        )
      ORDER BY fo.rel_path COLLATE NOCASE ASC
      ''',
      [rootId],
    );

    return <DriveFolder>[
      for (final r in rows)
        DriveFolder(
          id: r['id'] as String,
          name: r['name'] as String,
          parentId: r['parent_id'] as String?,
          relPath: (r['rel_path'] as String?) ?? '',
          directCount: 0,
          totalCount: 0,
        ),
    ];
  }

  Future<
    ({int totalFiles, int totalBytes, int orphanedFiles, int orphanedBytes})
  >
  _scanThumbnails(Set<String> liveIds) async {
    if (thumbsDirPath.isEmpty) {
      return (totalFiles: 0, totalBytes: 0, orphanedFiles: 0, orphanedBytes: 0);
    }
    final dir = Directory(thumbsDirPath);
    if (!await dir.exists()) {
      return (totalFiles: 0, totalBytes: 0, orphanedFiles: 0, orphanedBytes: 0);
    }

    var totalFiles = 0;
    var totalBytes = 0;
    var orphanedFiles = 0;
    var orphanedBytes = 0;

    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.startsWith('.') || !name.endsWith('.jpg')) continue;
        final fileId = name.substring(0, name.length - 4);
        var len = 0;
        try {
          len = await entity.length();
        } on FileSystemException catch (e) {
          AppLogger.instance.warn(
            'CleanupAssistant',
            'Failed to stat cached thumbnail ${entity.path}',
            e,
          );
          continue;
        }
        totalFiles++;
        totalBytes += len;
        if (!liveIds.contains(fileId)) {
          orphanedFiles++;
          orphanedBytes += len;
        }
      }
    } on FileSystemException catch (e) {
      AppLogger.instance.warn(
        'CleanupAssistant',
        'Failed to scan thumbnail directory $thumbsDirPath',
        e,
      );
    }

    return (
      totalFiles: totalFiles,
      totalBytes: totalBytes,
      orphanedFiles: orphanedFiles,
      orphanedBytes: orphanedBytes,
    );
  }

  List<DriveFile> _queryTopFiles({
    required String orderBy,
    required String whereExtra,
    required int limit,
  }) {
    if (limit <= 0) return const <DriveFile>[];
    final rows = _db.select(
      '''
      SELECT f.id, f.name, f.parent_id, f.rel_path, f.in_my_drive, f.mime_type,
             f.size, f.modified_time, f.duration_ms, f.width, f.height,
             f.created_time, f.starred, f.trashed, f.md5, f.sha1, f.sha256,
             f.owner_email, f.shared, f.drive_id,
             COALESCE(l.thumb_status, 'pending') AS thumb_status,
             COALESCE(l.last_opened, 0) AS last_opened,
             l.thumb_score, l.phash
      FROM files f
      LEFT JOIN file_local l ON l.file_id = f.id
      WHERE f.trashed = 0 AND $whereExtra
      ORDER BY $orderBy
      LIMIT ?
      ''',
      [limit],
    );
    return <DriveFile>[
      for (final r in rows)
        DriveFile(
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
          md5: r['md5'] as String?,
          sha1: r['sha1'] as String?,
          sha256: r['sha256'] as String?,
          ownerEmail: r['owner_email'] as String?,
          shared: ((r['shared'] as int?) ?? 0) == 1,
          driveId: r['drive_id'] as String?,
          thumbScore: (r['thumb_score'] as num?)?.toDouble(),
          phash: r['phash'] as int?,
        ),
    ];
  }

  /// Live upload temporaries recorded by the sync. They are deliberately not
  /// in `files`, so this table is the only place that lists them.
  List<CleanupItemRef> _transientArtifacts() => [
    for (final r in _db.select(
      'SELECT id, name, rel_path, size, modified_time, mime_type '
      'FROM transient_artifacts WHERE trashed = 0 '
      'ORDER BY size DESC, name COLLATE NOCASE ASC',
    ))
      CleanupItemRef(
        id: r['id'] as String,
        name: r['name'] as String,
        relPath: (r['rel_path'] as String?) ?? '',
        size: (r['size'] as int?) ?? 0,
        modifiedTime: (r['modified_time'] as String?) ?? '',
        mimeType: (r['mime_type'] as String?) ?? '',
      ),
  ];

  static CleanupItemRef _fileRef(DriveFile f) => CleanupItemRef(
    id: f.id,
    name: f.name,
    relPath: f.relPath,
    size: f.size,
    modifiedTime: f.modifiedTime,
    mimeType: f.mimeType,
  );
}
