import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/platform/host_platform_bridge.dart';
import '../core/tasks/task_models.dart';
import 'drive_write_client.dart' show DriveWriteClient;
import 'library_database.dart';
import '../core/platform/path_utils.dart';
import 'task_centre.dart';
import 'thumbnail_fetcher.dart' show isValidDriveId;

const String thumbQualityKind = 'thumb_quality';
const double badThumbnailScoreThreshold = 0.45;

/// Bumped when the native scoring formula changes: stored scores from an
/// older formula are cleared once so every thumbnail is scored again, which
/// also retries the poor ones.
const String thumbScoreVersion = '2';
const List<double> defaultSamplePositions = <double>[0.1, 0.25, 0.5, 0.75, 0.9];

String thumbQualityKey(String fileId) => 'thumb_quality:$fileId';

/// What a finished quality task did, left in [TaskRecord.resume] under
/// `outcome` so the UI can report a user-requested fix.
const String thumbFixReplaced = 'replaced';
const String thumbFixKept = 'kept';
const String thumbFixUnreadable = 'unreadable';
const String thumbFixOffline = 'offline';

/// Queues thumbnail quality scoring (and bad-frame replacement) on [TaskCentre].
TaskRecord enqueueThumbnailQuality(
  TaskCentre centre,
  String fileId, {
  TaskClass cls = TaskClass.maintenance,
  int priority = 0,
  bool force = false,
}) {
  final t = centre.enqueue(
    thumbQualityKind,
    key: thumbQualityKey(fileId),
    cls: cls,
    priority: priority,
    persistent: false,
    args: <String, Object?>{'fileId': fileId, if (force) 'force': true},
  );
  // A background scan already queued under this key keeps its own args.
  if (force) t.args['force'] = true;
  return t;
}

/// Scores cached thumbnails via [HostPlatformBridge.scoreThumbnail], persists
/// `thumb_score` & `phash` in `file_local`, and samples up to 5 frames
/// via `sampleVideoFrames` when a thumbnail scores below [badThumbnailScoreThreshold].
///
/// Falls back to the existing Drive thumbnail if the container is unsupported
/// or local video sampling fails.
class ThumbnailQualityRunner implements TaskRunner {
  ThumbnailQualityRunner({
    required this.dbPath,
    required this.thumbsDirPath,
    required this.mountDir,
    required this.hostBridge,
    this.onThumbnailUpdated,
    this.onSyncCustomThumbnail,
    this.resolveLocalPath,
  });

  final String dbPath;
  final String thumbsDirPath;
  final String Function() mountDir;
  final HostPlatformBridge hostBridge;
  void Function(String fileId)? onThumbnailUpdated;
  final Future<void> Function(String fileId, Uint8List jpegBytes)?
  onSyncCustomThumbnail;
  final Future<String?> Function(String fileId, String relPath)?
  resolveLocalPath;

  Database? _db;
  bool _closed = false;
  DateTime _holdUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// Background scans (not a user's Fix Thumbnail) wait out [d] before they
  /// start, so mounted-video seeks do not compete with a video that is opening.
  void holdFor(Duration d) => _holdUntil = DateTime.now().add(d);

  /// Whether a background scan would still be waiting out a hold. Read by the
  /// suite so it can assert the hold without measuring the clock.
  bool get isHeld => _holdUntil.isAfter(DateTime.now());

  static const _holdSlice = Duration(milliseconds: 100);

  @override
  String get kind => thumbQualityKind;

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    // Fix Thumbnail can promote this queued task (args['force']) mid-wait, so
    // wait in short slices and re-read it.
    while (t.args['force'] != true && !ctx.isCancelled && !_closed) {
      final left = _holdUntil.difference(DateTime.now());
      if (left <= Duration.zero) break;
      await Future<void>.delayed(left < _holdSlice ? left : _holdSlice);
    }
    final force = t.args['force'] == true;
    await _run(t, ctx, force);
    // Fix Thumbnail was asked for while the background scan ran.
    if (!force && t.args['force'] == true) await _run(t, ctx, true);
  }

  static int _tmpCounter = 0;

  Future<void> _run(TaskRecord t, TaskContext ctx, bool force) async {
    final fileId = t.args['fileId'] as String?;
    if (fileId == null || !isValidDriveId(fileId)) return;

    final thumbPath = p.join(thumbsDirPath, '$fileId.jpg');
    final thumbFile = File(thumbPath);
    // A user-requested fix samples the video even when the score passes: the
    // score cannot see every studio intro. With no thumbnail yet (a fresh
    // upload Drive has not rendered), it makes one from the video.
    var hasThumb = thumbFile.existsSync();
    if (!hasThumb && !force) return;

    final db = _conn();
    Row? readRowUnlocked() => db
        .select(
          '''
      SELECT f.rel_path, f.mime_type, f.modified_time, l.thumb_modified,
             COALESCE(l.is_custom_thumb, 0) AS is_custom_thumb
      FROM files f
      LEFT JOIN file_local l ON l.file_id = f.id
      WHERE f.id = ?
      ''',
          [fileId],
        )
        .firstOrNull;
    Row? readRow() => withSqliteBusyRetry(readRowUnlocked);
    // The image a score describes: a custom pick or a new download while
    // scoring changes it.
    String identity(Row? r) {
      final st = thumbFile.statSync();
      return '${r?['is_custom_thumb']}|${r?['thumb_modified']}|'
          '${r?['modified_time']}|${st.modified.microsecondsSinceEpoch}|'
          '${st.size}';
    }

    final row = readRow();
    if (row == null) return;
    final scored = identity(row);
    final isCustomThumb = ((row['is_custom_thumb'] as int?) ?? 0) != 0;

    if (ctx.isCancelled) throw const TaskError('Cancelled');

    var baseline = 0.0;
    var isBad = true;
    if (hasThumb) {
      final score = await hostBridge.scoreThumbnail(
        thumbPath,
        waitForTextModel: !force,
      );
      if (score == null) {
        if (!force) return;
        hasThumb = false; // an unreadable JPEG: a fix replaces it
      } else {
        final saved = withSqliteBusyRetry(
          () => inImmediateTransaction(db, () {
            if (identity(readRowUnlocked()) != scored) return false;
            _saveQualityUnlocked(
              db,
              fileId: fileId,
              score: score.score,
              phash: score.phash,
              status: 'ok',
            );
            return true;
          }),
        );
        // Stale: the score describes the image that was replaced. A forced fix
        // still samples, against the bar a replacement must clear, so it ends
        // with a real outcome.
        if (!saved && !force) {
          ctx.progress(1.0);
          return;
        }
        baseline = saved ? score.score : badThumbnailScoreThreshold;
        isBad =
            !saved || score.isBad || score.score < badThumbnailScoreThreshold;
      }
    }
    ctx.progress(0.5);

    // Background quality scans must never replace a user-chosen custom
    // thumbnail unless the user explicitly forced a fix.
    if (isCustomThumb && !force && hasThumb) {
      ctx.progress(1.0);
      return;
    }

    final mimeType = (row['mime_type'] as String?) ?? '';
    if ((!isBad && !force) || !mimeType.startsWith('video/')) {
      ctx.progress(1.0);
      return;
    }

    if (ctx.isCancelled) throw const TaskError('Cancelled');

    final relPath = (row['rel_path'] as String?) ?? '';
    final videoPath = await _resolve(fileId, relPath);
    if (videoPath == null ||
        videoPath.isEmpty ||
        !await File(videoPath).exists()) {
      ctx.saveResume(const <String, Object?>{'outcome': thumbFixOffline});
      ctx.progress(1.0);
      return;
    }

    final tmpSuffix =
        '${pid}_${DateTime.now().microsecondsSinceEpoch}_${_tmpCounter++}';
    final tmpPath = p.join(
      thumbsDirPath,
      '.$fileId.$tmpSuffix.quality.jpg.tmp',
    );
    final tmpFile = File(tmpPath);
    try {
      final sampled = await hostBridge.sampleVideoFrames(
        videoPath: videoPath,
        mountBacked: resolveLocalPath == null,
        destPath: tmpPath,
      );

      if (ctx.isCancelled) {
        _deleteIfExists(tmpFile);
        throw const TaskError('Cancelled');
      }

      if (sampled.success &&
          !sampled.unsupported &&
          tmpFile.existsSync() &&
          (!hasThumb ||
              sampled.bestScore > baseline ||
              (force && sampled.bestScore >= badThumbnailScoreThreshold))) {
        // Revalidate ownership right before the synchronous commit so a custom
        // thumbnail chosen while frame sampling ran is never overwritten by a
        // background quality scan.
        await _flushFile(tmpFile);
        // The guard, the lock, then the file, in one write transaction, as
        // the picker does: a failed lock write or COMMIT restores the old JPEG.
        final backupPath = p.join(
          thumbsDirPath,
          '.$fileId.$tmpSuffix.quality.jpg.bak',
        );
        final backupFile = File(backupPath);
        final destFile = File(thumbPath);
        var renamed = false;
        var backedUp = false;
        bool guardedCommit() {
          renamed = false;
          backedUp = false;
          try {
            return inImmediateTransaction(db, () {
              if (!force &&
                  _hasCustomThumbOnDiskUnlocked(db, fileId, thumbPath)) {
                return false;
              }
              _saveQualityUnlocked(
                db,
                fileId: fileId,
                score: sampled.bestScore,
                phash: sampled.phash,
                status: 'ok',
                modifiedTime: row['modified_time'] as String?,
                isCustomThumb: force ? true : null,
              );
              if (destFile.existsSync()) {
                destFile.renameSync(backupPath);
                backedUp = true;
              }
              tmpFile.renameSync(thumbPath);
              renamed = true;
              return true;
            });
          } catch (_) {
            // Preserve the new sample at tmpPath so a busy retry can re-apply
            // it, and restore the previous thumbnail if one existed.
            if (renamed) {
              try {
                if (destFile.existsSync()) {
                  destFile.renameSync(tmpPath);
                }
                if (backedUp && backupFile.existsSync()) {
                  backupFile.renameSync(thumbPath);
                }
              } on FileSystemException catch (e) {
                AppLogger.instance.warn(
                  'ThumbnailQuality',
                  'Failed to roll back thumbnail rename for $fileId',
                  e,
                );
              }
            } else if (backedUp &&
                backupFile.existsSync() &&
                !destFile.existsSync()) {
              try {
                backupFile.renameSync(thumbPath);
              } on FileSystemException catch (e) {
                AppLogger.instance.warn(
                  'ThumbnailQuality',
                  'Failed to restore backed-up thumbnail for $fileId',
                  e,
                );
              }
            }
            rethrow;
          }
        }

        final committed = withSqliteBusyRetry(guardedCommit);
        if (backedUp) {
          _deleteIfExists(backupFile);
        }
        if (!committed) {
          _deleteIfExists(tmpFile);
          ctx.progress(1.0);
          return;
        }
        onThumbnailUpdated?.call(fileId);
        if (force) {
          await _syncCustomThumbnailBestEffort(
            onSyncCustomThumbnail,
            fileId,
            thumbPath,
          );
        }
        ctx.saveResume(const <String, Object?>{'outcome': thumbFixReplaced});
      } else {
        // Unsupported container or no better frame: keep the Drive thumbnail
        // (or none, until Drive renders one).
        _deleteIfExists(tmpFile);
        ctx.saveResume(<String, Object?>{
          'outcome': sampled.success ? thumbFixKept : thumbFixUnreadable,
        });
      }
    } finally {
      _deleteIfExists(tmpFile);
    }
    ctx.progress(1.0);
  }

  Future<String?> _resolve(String fileId, String relPath) {
    final custom = resolveLocalPath;
    if (custom != null) return custom(fileId, relPath);
    final mount = mountDir();
    return Isolate.run(() => resolveLocalFilePathSync(mount, relPath));
  }

  /// Checks whether [fileId] has a valid custom thumbnail lock on disk.
  /// Must run inside an outer transaction / busy-retry boundary.
  bool _hasCustomThumbOnDiskUnlocked(
    Database db,
    String fileId,
    String thumbPath,
  ) {
    final row = db.select(
      'SELECT is_custom_thumb FROM file_local WHERE file_id = ?',
      [fileId],
    ).firstOrNull;
    if (((row?['is_custom_thumb'] as int?) ?? 0) == 0) return false;
    final f = File(thumbPath);
    return f.existsSync() && f.lengthSync() > 200;
  }

  /// Persists thumbnail quality metadata. Must run inside an outer transaction
  /// / busy-retry boundary.
  void _saveQualityUnlocked(
    Database db, {
    required String fileId,
    required double score,
    required int phash,
    required String status,
    String? modifiedTime,
    bool? isCustomThumb,
  }) {
    final customFlag = isCustomThumb == null ? null : (isCustomThumb ? 1 : 0);
    db.execute(
      '''
      INSERT INTO file_local(
        file_id, thumb_status, thumb_modified, thumb_score, phash,
        is_custom_thumb
      ) VALUES (?, ?, ?, ?, ?, COALESCE(?, 0))
      ON CONFLICT(file_id) DO UPDATE SET
        thumb_status = excluded.thumb_status,
        thumb_modified = COALESCE(excluded.thumb_modified, file_local.thumb_modified),
        thumb_score = excluded.thumb_score,
        phash = excluded.phash,
        is_custom_thumb = COALESCE(?, file_local.is_custom_thumb)
      ''',
      [fileId, status, modifiedTime, score, phash, customFlag, customFlag],
    );
  }

  Database _conn() {
    if (_closed) throw const TaskError('Closed');
    final existing = _db;
    if (existing != null) return existing;
    final opened = openLibraryDatabase(dbPath);
    try {
      // A restored task can run before the app's own migration succeeded.
      ensureLibrarySchema(opened);
    } catch (_) {
      opened.close();
      rethrow;
    }
    return _db = opened;
  }

  @override
  Future<void> cancel(TaskRecord t) async {}

  @override
  Future<TaskState> reattach(TaskRecord t) async => TaskState.queued;

  void close() {
    _closed = true;
    _db?.close();
    _db = null;
  }
}

/// Interactive custom thumbnail extraction and replacement service.
class ThumbnailQualityService {
  ThumbnailQualityService({
    required this.db,
    required this.thumbsDirPath,
    required this.mountDir,
    required this.hostBridge,
    this.onThumbnailUpdated,
    this.onSyncCustomThumbnail,
    this.resolveLocalPath,
  });

  final LibraryDatabase db;
  final String thumbsDirPath;
  final String Function() mountDir;
  final HostPlatformBridge hostBridge;
  void Function(String fileId)? onThumbnailUpdated;
  final Future<void> Function(String fileId, Uint8List jpegBytes)?
  onSyncCustomThumbnail;
  final Future<String?> Function(String fileId, String relPath)?
  resolveLocalPath;

  String get _candidatesDir => p.join(thumbsDirPath, '.candidates');
  static int _candidateSequence = 0;

  String _candidatePath(String fileId, int timestampMs) => p.join(
    _candidatesDir,
    '${fileId}_${timestampMs}_${pid}_${_candidateSequence++}.jpg',
  );

  /// Frames left by sheets that closed or crashed long ago. Age, not a
  /// once-flag: the app builds a new service for each call.
  void _pruneStaleCandidates() {
    final cutoff = DateTime.now().subtract(const Duration(days: 1));
    try {
      for (final e in Directory(_candidatesDir).listSync(followLinks: false)) {
        if (e is File && e.statSync().modified.isBefore(cutoff)) {
          _deleteIfExists(e);
        }
      }
    } on FileSystemException {
      // Missing or unreadable folder: nothing to prune.
    }
  }

  Future<ThumbnailScoreInfo?> getThumbnailScore(String fileId) async {
    if (!isValidDriveId(fileId)) return null;
    final row = withSqliteBusyRetry(
      () => db.database.select(
        '''
        SELECT f.id, COALESCE(l.thumb_status, 'pending') AS thumb_status,
               l.thumb_score, l.phash
        FROM files f
        LEFT JOIN file_local l ON l.file_id = f.id
        WHERE f.id = ?
        ''',
        [fileId],
      ),
    ).firstOrNull;
    if (row == null) return null;

    final status = (row['thumb_status'] as String?) ?? 'pending';
    var score = (row['thumb_score'] as num?)?.toDouble();
    var phash = row['phash'] as int?;
    final thumbPath = p.join(thumbsDirPath, '$fileId.jpg');
    final exists = File(thumbPath).existsSync();
    var reason = '';

    if (score == null && exists) {
      final scored = await hostBridge.scoreThumbnail(thumbPath);
      if (scored != null) {
        score = scored.score;
        phash = scored.phash;
        reason = scored.reason;
        db.upsertThumbQuality(
          fileId,
          thumbStatus: status,
          thumbScore: score,
          phash: phash,
        );
      }
    }

    return ThumbnailScoreInfo(
      fileId: fileId,
      thumbStatus: status,
      score: score,
      isBad: score != null && score < badThumbnailScoreThreshold,
      phash: phash,
      reason: reason,
      thumbPath: exists ? thumbPath : null,
    );
  }

  Future<List<ThumbnailCandidate>> extractThumbnailCandidates(
    String fileId, {
    List<double> positions = defaultSamplePositions,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) return const <ThumbnailCandidate>[];
    _pruneStaleCandidates();
    final row = withSqliteBusyRetry(
      () => db.database.select(
        'SELECT rel_path, duration_ms FROM files WHERE id = ?',
        [fileId],
      ),
    ).firstOrNull;
    if (row == null) return const <ThumbnailCandidate>[];

    final relPath = (row['rel_path'] as String?) ?? '';
    final durationMs = (row['duration_ms'] as int?) ?? 0;
    if (durationMs <= 0) return const <ThumbnailCandidate>[];

    final videoPath = await _resolve(fileId, relPath);
    if (videoPath == null ||
        videoPath.isEmpty ||
        !await File(videoPath).exists()) {
      return const <ThumbnailCandidate>[];
    }

    final dir = Directory(_candidatesDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }

    final out = <ThumbnailCandidate>[];
    for (final pos in positions) {
      if (isCancelled?.call() ?? false) break;
      final clamped = pos.clamp(0.0, 1.0);
      final tsMs = (durationMs * clamped).round();
      final dest = _candidatePath(fileId, tsMs);
      final ok = await hostBridge.extractFrameAt(
        videoPath: videoPath,
        mountBacked: resolveLocalPath == null,
        timestampMs: tsMs,
        destPath: dest,
      );
      if (isCancelled?.call() ?? false) {
        if (File(dest).existsSync()) await File(dest).delete();
        break;
      }
      if (!ok || !File(dest).existsSync()) continue;
      final scored = await hostBridge.scoreThumbnail(dest);
      if (isCancelled?.call() ?? false) {
        if (File(dest).existsSync()) await File(dest).delete();
        break;
      }
      out.add(
        ThumbnailCandidate(
          timestampMs: tsMs,
          position: clamped,
          filePath: dest,
          score: scored?.score,
          phash: scored?.phash,
        ),
      );
    }
    return out;
  }

  Future<ThumbnailCandidate?> extractThumbnailAt(
    String fileId,
    int timestampMs,
  ) async {
    _pruneStaleCandidates();
    final row = withSqliteBusyRetry(
      () => db.database.select(
        'SELECT rel_path, duration_ms FROM files WHERE id = ?',
        [fileId],
      ),
    ).firstOrNull;
    if (row == null) return null;

    final relPath = (row['rel_path'] as String?) ?? '';
    final durationMs = (row['duration_ms'] as int?) ?? 0;
    final videoPath = await _resolve(fileId, relPath);
    if (videoPath == null ||
        videoPath.isEmpty ||
        !await File(videoPath).exists()) {
      return null;
    }

    final dir = Directory(_candidatesDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final dest = _candidatePath(fileId, timestampMs);
    final ok = await hostBridge.extractFrameAt(
      videoPath: videoPath,
      mountBacked: resolveLocalPath == null,
      timestampMs: timestampMs,
      destPath: dest,
    );
    if (!ok || !File(dest).existsSync()) return null;

    final scored = await hostBridge.scoreThumbnail(dest);
    return ThumbnailCandidate(
      timestampMs: timestampMs,
      position: durationMs > 0
          ? (timestampMs / durationMs).clamp(0.0, 1.0)
          : 0.0,
      filePath: dest,
      score: scored?.score,
      phash: scored?.phash,
    );
  }

  Future<ThumbnailScoreInfo?> setCustomThumbnail(
    String fileId, {
    String? sourceImagePath,
    int? timestampMs,
  }) async {
    if (!isValidDriveId(fileId)) return null;
    if ((sourceImagePath == null || sourceImagePath.isEmpty) &&
        timestampMs == null) {
      throw ArgumentError(
        'Either sourceImagePath or timestampMs must be provided.',
      );
    }

    final thumbsDir = Directory(thumbsDirPath);
    if (!thumbsDir.existsSync()) {
      thumbsDir.createSync(recursive: true);
    }

    final destPath = p.join(thumbsDirPath, '$fileId.jpg');
    // Ends in .jpg so the scorer sees an image type; the leading dot keeps
    // the cache prune and cleanup scans away from it.
    final tmpSuffix =
        '${pid}_${DateTime.now().microsecondsSinceEpoch}_${_candidateSequence++}';
    final tmpPath = p.join(thumbsDirPath, '.$fileId.$tmpSuffix.custom.tmp.jpg');
    final tmpFile = File(tmpPath);

    try {
      if (sourceImagePath != null && sourceImagePath.isNotEmpty) {
        final src = File(sourceImagePath);
        if (!src.existsSync()) {
          throw FileSystemException(
            'Custom thumbnail not found',
            sourceImagePath,
          );
        }
        // The cache file is always `<id>.jpg`; the picker transcodes to JPEG.
        if (!_isJpeg(src)) return null;
        await src.copy(tmpPath);
      } else {
        final row = withSqliteBusyRetry(
          () => db.database.select('SELECT rel_path FROM files WHERE id = ?', [
            fileId,
          ]),
        ).firstOrNull;
        if (row == null) return null;
        final relPath = (row['rel_path'] as String?) ?? '';
        final videoPath = await _resolve(fileId, relPath);
        if (videoPath == null ||
            videoPath.isEmpty ||
            !await File(videoPath).exists()) {
          return null;
        }
        final ok = await hostBridge.extractFrameAt(
          videoPath: videoPath,
          mountBacked: resolveLocalPath == null,
          timestampMs: timestampMs!,
          destPath: tmpPath,
        );
        if (!ok || !tmpFile.existsSync()) {
          _deleteIfExists(tmpFile);
          return null;
        }
      }

      final scored = await hostBridge.scoreThumbnail(tmpPath);
      if (scored == null) {
        _deleteIfExists(tmpFile);
        return null;
      }
      await _flushFile(tmpFile);
      // The lock, then the file, in one write transaction: a download in
      // any isolate checks the lock and renames under the same write lock,
      // and a lock write that fails leaves the old JPEG untouched.
      withSqliteBusyRetry(
        () => inImmediateTransaction(db.database, () {
          final modRow = db.database.select(
            'SELECT modified_time FROM files WHERE id = ?',
            [fileId],
          ).firstOrNull;
          db.upsertThumbQuality(
            fileId,
            thumbStatus: 'ok',
            thumbModified: modRow?['modified_time'] as String?,
            thumbScore: scored.score,
            phash: scored.phash,
            isCustomThumb: true,
          );
          tmpFile.renameSync(destPath);
        }),
      );
      discardCandidates(fileId);
      onThumbnailUpdated?.call(fileId);
      await _syncCustomThumbnailBestEffort(
        onSyncCustomThumbnail,
        fileId,
        destPath,
      );

      return ThumbnailScoreInfo(
        fileId: fileId,
        thumbStatus: 'ok',
        score: scored.score,
        isBad: scored.score < badThumbnailScoreThreshold,
        phash: scored.phash,
        reason: scored.reason,
        thumbPath: destPath,
      );
    } finally {
      _deleteIfExists(tmpFile);
    }
  }

  Future<String?> _resolve(String fileId, String relPath) {
    final custom = resolveLocalPath;
    if (custom != null) return custom(fileId, relPath);
    final mount = mountDir();
    return Isolate.run(() => resolveLocalFilePathSync(mount, relPath));
  }

  /// Deletes [fileId]'s candidate frames, for a sheet closed without Apply.
  void discardCandidates(String fileId) {
    if (!isValidDriveId(fileId)) return;
    final dir = Directory(_candidatesDir);
    if (!dir.existsSync()) return;
    final pattern = RegExp('^${RegExp.escape(fileId)}_\\d+_\\d+_\\d+\\.jpg\$');
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is File && pattern.hasMatch(p.basename(entity.path))) {
          _deleteIfExists(entity);
        }
      }
    } on FileSystemException {
      // Ignore cleanup errors.
    }
  }
}

/// Whether [file] starts with the JPEG SOI marker (FF D8 FF).
bool _isJpeg(File file) {
  final raf = file.openSync();
  try {
    final head = raf.readSync(3);
    return head.length == 3 &&
        head[0] == 0xFF &&
        head[1] == 0xD8 &&
        head[2] == 0xFF;
  } finally {
    raf.closeSync();
  }
}

Future<void> _syncCustomThumbnailBestEffort(
  Future<void> Function(String fileId, Uint8List jpegBytes)? syncCallback,
  String fileId,
  String thumbPath,
) async {
  if (syncCallback == null) return;
  try {
    final file = File(thumbPath);
    if (!file.existsSync()) return;
    final len = file.lengthSync();
    if (len <= 0 || len > DriveWriteClient.maxContentHintsThumbnailBytes) {
      return;
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty ||
        bytes.length > DriveWriteClient.maxContentHintsThumbnailBytes) {
      return;
    }
    await syncCallback(fileId, bytes);
  } on Object catch (e) {
    AppLogger.instance.warn(
      'ThumbnailQuality',
      'Best-effort Drive thumbnail hint sync failed for $fileId: $e',
    );
  }
}

Future<void> _flushFile(File file) async {
  final raf = await file.open(mode: FileMode.append);
  try {
    await raf.flush();
  } finally {
    await raf.close();
  }
}

void _deleteIfExists(File file) {
  try {
    if (file.existsSync()) file.deleteSync();
  } on FileSystemException catch (e) {
    AppLogger.instance.warn('ThumbQuality', 'Could not delete ${file.path}', e);
  }
}
