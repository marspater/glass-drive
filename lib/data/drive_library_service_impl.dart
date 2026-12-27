import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/platform/host_platform_bridge.dart';
import '../core/platform/macos_host_bridge.dart';
import '../core/services/drive_library_service.dart';
import '../core/tasks/task_models.dart';
import 'bulk_rename_engine.dart';
import 'cleanup_assistant.dart';
import 'drive_api_client.dart';
import 'drive_rate_gate.dart';
import 'drive_sync_isolate.dart';
import 'drive_write_client.dart';
import 'duplicate_finder.dart';
import 'library_database.dart';
import '../core/platform/path_utils.dart';
import 'rclone_config.dart';
import 'rclone_downloader.dart';
import '../core/models/smart_folder_rules.dart';
import 'storage_analytics.dart';
import 'task_centre.dart';
import 'thumbnail_fetcher.dart';
import 'thumbnail_quality_runner.dart';

DriveLibraryService createDriveLibraryService() => DriveLibraryServiceImpl();

/// Minutes between quiet polls after [failures] consecutive quiet errors:
/// 1, then 2, 4, 8 and at most 15.
int quietPollIntervalMinutes(int failures) =>
    failures <= 0 ? 1 : math.min(1 << math.min(failures, 4), 15);

typedef _LocalFileSnapshot = ({
  int size,
  DateTime modifiedUtc,
  DateTime changedUtc,
  String? md5,
  bool digestComputed,
  bool stable,
});

class DriveLibraryServiceImpl implements DriveLibraryService {
  DriveLibraryServiceImpl({
    String? dbPath,
    String? thumbsDirPath,
    String? mountDirPath,
    String? rcloneConfPath,
    String? downloadsDirPath,
    String rcloneBin = '/opt/homebrew/bin/rclone',
    this.hostBridge,
    this.driveApiClient,
    this.onThumbnailUpdated,
    DriveWriteClient? writeClient,
    this._httpClient,
    DriveRateGate? rateGate,
    @visibleForTesting this._localDigest,
  }) : _dbPath = dbPath ?? _defaultDbPath(),
       _thumbsDirPath = thumbsDirPath ?? _defaultThumbsDirPath(),
       _mountDirPath = mountDirPath ?? _defaultMountDirPath(),
       _rcloneConfPath = rcloneConfPath ?? _defaultRcloneConfPath(),
       _injectedWriteClient = writeClient,
       rateGate = rateGate ?? DriveRateGate(),
       _downloader = RcloneDownloader(
         downloadsDir: downloadsDirPath ?? _defaultDownloadsDirPath(),
         rcloneBin: rcloneBin,
         rcloneConfigPath: rcloneConfPath ?? _defaultRcloneConfPath(),
       ) {
    _db = LibraryDatabase(dbPath: _dbPath, thumbsDirPath: _thumbsDirPath);
  }

  /// Replaces the `/sbin/md5` probe when relinking; it runs in an isolate, so
  /// it must be a top-level or static function.
  final String? Function(String path)? _localDigest;

  final String _dbPath;
  final String _thumbsDirPath;
  String _mountDirPath;
  String _rcloneConfPath;
  String _remoteName = 'gdrive';
  int _thumbSyncConcurrency = 16;
  bool _settingsApplied = false;

  late final LibraryDatabase _db;
  Future<LibraryDbWorker>? _dbWorkerFuture;
  final RcloneDownloader _downloader;
  final _externalEditDigests = <String, _LocalFileSnapshot>{};
  int _externalEditDigestComputations = 0;

  @visibleForTesting
  int get externalEditDigestComputations => _externalEditDigestComputations;

  @visibleForTesting
  int get externalEditDigestCacheSize => _externalEditDigests.length;
  final DriveWriteClient? _injectedWriteClient;
  final http.Client? _httpClient;
  DriveWriteClient? _ownedWriteClient;
  DriveApiClient? _ownedDriveApiClient;

  final _syncController = StreamController<SyncStatus>.broadcast();
  SyncStatus _currentSyncStatus = const SyncStatus();
  bool _syncRunning = false;
  bool _disposed = false;
  Isolate? _activeSyncIsolate;
  int _settingsEpoch = 0;
  Timer? _pollTimer;
  bool _pollChecking = false;
  bool _hasChangesToken = false;
  int _quietFailures = 0;
  int _pollsToSkip = 0;
  ThumbnailRunner? _thumbnails;
  ContentHashRunner? _contentHashes;
  ThumbnailQualityRunner? _thumbQualityRunner;
  SnapshotRunner? _snapshotRunner;

  /// Once set, syncs leave thumbnails to this centre as Maintenance work
  /// (register [createThumbnailRunner]'s runner with it) instead of
  /// fetching them in the sync isolate.
  TaskCentre? taskCentre;

  /// Host bridge used for thumbnail quality scoring & video frame extraction.
  HostPlatformBridge? hostBridge;

  /// Drive API client used to refresh `about?fields=storageQuota`.
  DriveApiClient? driveApiClient;

  /// Called when a custom or re-sampled thumbnail lands at `<fileId>.jpg`.
  void Function(String fileId)? onThumbnailUpdated;

  /// Shared rate limiter across Drive API, write mutations, and thumbnails.
  DriveRateGate rateGate;

  /// The runner for the `thumbnail` tasks this service enqueues.
  ThumbnailRunner createThumbnailRunner(DriveRateGate rateGate) {
    this.rateGate = rateGate;
    return _thumbnails ??= ThumbnailRunner(
      dbPath: _dbPath,
      thumbsDirPath: _thumbsDirPath,
      auth: () => (_rcloneConfPath, _remoteName),
      rateGate: rateGate,
    );
  }

  /// The runner for Stage 3 opt-in duplicate content hash verification.
  ContentHashRunner createContentHashRunner({
    Future<String?> Function(String fileId, String relPath)? resolveLocalPath,
  }) => _contentHashes ??= ContentHashRunner(
    dbPath: _dbPath,
    mountDir: () => _mountDirPath,
    resolveLocalPath: resolveLocalPath,
    driveClient: () => driveApiClient,
  );

  /// The runner for thumbnail quality scoring and bad-frame replacement.
  ThumbnailQualityRunner createThumbnailQualityRunner({
    HostPlatformBridge? bridge,
    void Function(String fileId)? onUpdated,
    Future<String?> Function(String fileId, String relPath)? resolveLocalPath,
  }) => _thumbQualityRunner ??= ThumbnailQualityRunner(
    dbPath: _dbPath,
    thumbsDirPath: _thumbsDirPath,
    mountDir: () => _mountDirPath,
    hostBridge: bridge ?? (hostBridge ??= MacosHostBridge()),
    onThumbnailUpdated: onUpdated ?? onThumbnailUpdated,
    onSyncCustomThumbnail: _scheduleCustomThumbnailDriveSync,
    resolveLocalPath: resolveLocalPath,
  );

  /// The runner for daily `snapshots` persistence.
  SnapshotRunner createSnapshotRunner({DateTime Function()? now}) =>
      _snapshotRunner ??= SnapshotRunner(dbPath: _dbPath, now: now);

  /// All Phase 7 [TaskRunner]s to register with [TaskCentre].
  List<TaskRunner> createPhase7Runners({
    HostPlatformBridge? bridge,
    void Function(String fileId)? onUpdated,
  }) => <TaskRunner>[
    createContentHashRunner(),
    createThumbnailQualityRunner(bridge: bridge, onUpdated: onUpdated),
    createSnapshotRunner(),
  ];

  static String get _home => requireHomeDir();

  static String _defaultDbPath() => p.join(
    _home,
    'Library',
    'Application Support',
    'DriveGallery',
    'library.db',
  );

  static String _defaultThumbsDirPath() =>
      p.join(_home, 'Library', 'Application Support', 'DriveGallery', 'thumbs');

  static String _defaultMountDirPath() => p.join(_home, 'RcloneDrive');

  static String _defaultRcloneConfPath() =>
      p.join(_home, '.config', 'rclone', 'rclone.conf');

  static String _defaultDownloadsDirPath() => p.join(_home, 'Downloads');

  @override
  String get thumbsDirPath => _thumbsDirPath;

  @override
  String get mountDirPath => _mountDirPath;

  /// Spawns a DB worker. Replaceable in tests to make an attempt fail.
  @visibleForTesting
  static Future<LibraryDbWorker> Function({
    required String dbPath,
    required String thumbsDirPath,
  })?
  debugSpawn;

  Future<LibraryDbWorker> _ensureDbWorker() async {
    if (_disposed) {
      throw StateError('DriveLibraryServiceImpl is disposed');
    }
    while (true) {
      final existing = _dbWorkerFuture;
      if (existing != null) {
        try {
          final worker = await existing;
          if (_disposed) {
            throw StateError('DriveLibraryServiceImpl is disposed');
          }
          if (!worker.isClosed) {
            return worker;
          }
          if (identical(_dbWorkerFuture, existing)) {
            _dbWorkerFuture = null;
          }
        } catch (_) {
          if (identical(_dbWorkerFuture, existing)) {
            _dbWorkerFuture = null;
          }
          rethrow;
        }
        // A peer that awaited the same dead worker may have already stored a
        // replacement; re-read the cache rather than spawning a second worker
        // that nothing closes.
        continue;
      }
      if (_disposed) {
        throw StateError('DriveLibraryServiceImpl is disposed');
      }
      final spawn = debugSpawn;
      final spawned = spawn == null
          ? LibraryDbWorker.spawn(
              dbPath: _dbPath,
              thumbsDirPath: _thumbsDirPath,
            )
          : spawn(dbPath: _dbPath, thumbsDirPath: _thumbsDirPath);
      _dbWorkerFuture = spawned;
      try {
        final worker = await spawned;
        if (_disposed) {
          await worker.close();
          throw StateError('DriveLibraryServiceImpl is disposed');
        }
        return worker;
      } catch (_) {
        if (identical(_dbWorkerFuture, spawned)) {
          _dbWorkerFuture = null;
        }
        rethrow;
      }
    }
  }

  /// Exposes the active DB worker so tests can simulate worker exit/respawn.
  @visibleForTesting
  Future<LibraryDbWorker> debugEnsureDbWorker() => _ensureDbWorker();

  @override
  Future<void> initialize() async {
    final worker = await _ensureDbWorker();
    await worker.initialize();
  }

  @override
  void updateBackendSettings(RcloneBackendSettings settings) {
    _mountDirPath = settings.mountDir;
    final nextConf = settings.rcloneConfigPath;
    final nextRemote = settings.remoteName.trim().isEmpty
        ? 'gdrive'
        : settings.remoteName.trim();
    if (nextConf != _rcloneConfPath || nextRemote != _remoteName) {
      _settingsEpoch++;
      _activeSyncIsolate?.kill(priority: Isolate.immediate);
      _activeSyncIsolate = null;
      _syncRunning = false;
      // The killed run's statuses are ignored from here, so end it for readers.
      if (_currentSyncStatus.running) _emitSyncStatus(const SyncStatus());
      // Picks queued under the old account must not go out under the new one.
      _hintLatest.clear();
      _ownedWriteClient?.close();
      _ownedWriteClient = null;
      _ownedDriveApiClient?.close();
      _ownedDriveApiClient = null;
      // The first apply is launch-time settings, not a switch.
      if (_settingsApplied) {
        driveApiClient = null;
        if (!_disposed) {
          // Readers must see no quota from the old remote at once: the
          // worker's delete is async, the invalidation is not.
          driveQuotaCacheClears++;
          _quotaClear = _clearCachedQuota();
        }
      }
    }
    _settingsApplied = true;
    _rcloneConfPath = nextConf;
    _remoteName = nextRemote;
    _thumbSyncConcurrency = settings.thumbSyncConcurrency.clamp(4, 24);
    _downloader.updateBackendSettings(settings);
  }

  DriveWriteClient _getOrCreateWriteClient() {
    if (_disposed) {
      throw StateError('DriveLibraryServiceImpl is disposed');
    }
    final injected = _injectedWriteClient;
    if (injected != null) return injected;
    return _ownedWriteClient ??= DriveWriteClient.fromRcloneConfig(
      rcloneConfPath: _rcloneConfPath,
      remoteName: _remoteName,
      httpClient: _httpClient,
      rateGate: rateGate,
    );
  }

  @override
  Future<FolderTreeResult> getFolderTree() async {
    final worker = await _ensureDbWorker();
    return worker.getFolderTree();
  }

  @override
  Future<FileQueryResult> queryFiles(FileQuery query) async {
    final worker = await _ensureDbWorker();
    return worker.queryFiles(query);
  }

  @override
  Future<LibraryStats> getLibraryStats() async {
    final worker = await _ensureDbWorker();
    return worker.getLibraryStats();
  }

  @override
  Future<DriveFile?> getFile(String fileId) async {
    final worker = await _ensureDbWorker();
    return worker.findFileById(fileId);
  }

  @override
  Future<void> markFileOpened(String videoId) async {
    final worker = await _ensureDbWorker();
    await worker.markFileOpened(videoId);
  }

  @override
  Future<String?> resolveLocalFilePath(String relPath) async {
    // The mount can be an NFS share that stalls, so never stat it on the UI isolate.
    final mount = _mountDirPath;
    // A file is being opened: keep mounted-video sampling off rclone for now.
    _thumbQualityRunner?.holdFor(const Duration(seconds: 10));
    // A stalled lookup falls through to the caller's missing-file path; the
    // isolate ends when the stuck stat returns.
    return Isolate.run(() => resolveLocalFilePathSync(mount, relPath))
        .timeout(const Duration(seconds: 15), onTimeout: () => null);
  }

  @override
  Stream<SyncStatus> get syncStatusStream => _syncController.stream;

  @override
  SyncStatus get currentSyncStatus => _currentSyncStatus;

  /// [quiet] marks a background poll, whose statuses the UI keeps silent.
  @override
  Future<bool> startSync({bool retryFailed = false, bool quiet = false}) async {
    if (_disposed || _syncRunning) return false;
    _syncRunning = true;
    // Polls start with the first sync, so a session that never syncs
    // (auto-sync off, benchmarks) never polls Drive.
    _pollTimer ??= Timer.periodic(
      const Duration(seconds: 60),
      (_) => unawaited(_poll()),
    );

    _emitSyncStatus(
      SyncStatus(
        running: true,
        phase: SyncPhase.listing,
        message: 'Syncing with Google Drive...',
        quiet: quiet,
      ),
    );

    unawaited(_runSync(retryFailed: retryFailed, quiet: quiet));
    return true;
  }

  /// Quiet changes-feed check, once a full sync has stored a changes token.
  Future<void> _poll() async {
    if (_disposed || _syncRunning || _pollChecking) return;
    if (_pollsToSkip > 0) {
      _pollsToSkip--;
      return;
    }
    _pollChecking = true;
    try {
      if (!_hasChangesToken) {
        final worker = await _ensureDbWorker();
        _hasChangesToken = await worker.hasChangesToken();
      }
      if (!_disposed && !_syncRunning && _hasChangesToken) {
        await startSync(quiet: true);
      }
    } on Object catch (e) {
      if (!_disposed) {
        AppLogger.instance.warn(
          'DriveLibraryService',
          'Background poll check failed',
          e,
        );
      }
    } finally {
      _pollChecking = false;
    }
  }

  Future<void> _runSync({
    required bool retryFailed,
    required bool quiet,
  }) async {
    final syncEpoch = _settingsEpoch;
    try {
      await runDriveSyncInIsolate(
        dbPath: _dbPath,
        thumbsDirPath: _thumbsDirPath,
        rcloneConfPath: _rcloneConfPath,
        remoteName: _remoteName,
        thumbSyncConcurrency: _thumbSyncConcurrency,
        retryFailed: retryFailed,
        quiet: quiet,
        fetchThumbnails: taskCentre == null,
        onStatus: (status) {
          if (syncEpoch == _settingsEpoch) {
            _emitSyncStatus(status);
          }
        },
        onIsolateSpawned: (isolate) {
          if (_disposed || syncEpoch != _settingsEpoch) {
            isolate.kill(priority: Isolate.immediate);
          } else {
            _activeSyncIsolate = isolate;
          }
        },
      );
    } catch (e, st) {
      if (syncEpoch == _settingsEpoch) {
        AppLogger.instance.error(
          'DriveLibraryService',
          'Background sync failed',
          e,
          st,
        );
        _emitSyncStatus(
          syncErrorStatus(e, remoteName: _remoteName, quiet: quiet),
        );
      }
    } finally {
      if (syncEpoch == _settingsEpoch) {
        _activeSyncIsolate = null;
        _syncRunning = false;
      }
    }
  }

  void _emitSyncStatus(SyncStatus status) {
    // The exit of an isolate killed by dispose() must not report an error.
    if (_disposed) return;
    _currentSyncStatus = status;
    final centre = taskCentre;
    if (centre != null && !_disposed) {
      centre.batch(() {
        for (final t in status.pendingThumbs) {
          if (t.link.isEmpty &&
              (_thumbnails?.isLinkCheckCoolingDown(t.id) ?? false)) {
            continue;
          }
          enqueueThumbnail(
            centre,
            t.id,
            TaskClass.maintenance,
            link: t.link,
            modTime: t.modTime,
          );
        }
      });
    }
    if (status.phase == SyncPhase.done) {
      _quietFailures = 0;
      _pollsToSkip = 0;
    } else if (status.quiet && status.phase == SyncPhase.error) {
      _pollsToSkip = quietPollIntervalMinutes(++_quietFailures) - 1;
    }
    if (!_syncController.isClosed) {
      _syncController.add(status);
    }
  }

  @override
  Stream<List<DownloadJob>> get downloadsStream => _downloader.stream;

  @override
  List<DownloadJob> get currentDownloads => _downloader.currentDownloads;

  @override
  Future<DownloadJob> startDownload(DriveFile video) {
    return _downloader.startDownload(video);
  }

  @override
  Future<DownloadJob> retryDownload(DriveFile video) {
    return _downloader.retryDownload(video);
  }

  @override
  Future<void> cancelDownload(String videoId) {
    return _downloader.cancelDownload(videoId);
  }

  @override
  void clearFinishedDownloads() {
    _downloader.clearFinishedDownloads();
  }

  @override
  Future<List<String>> getRecentSearches() async {
    final worker = await _ensureDbWorker();
    return worker.getRecentSearches();
  }

  @override
  Future<void> saveRecentSearch(String query) async {
    final worker = await _ensureDbWorker();
    await worker.saveRecentSearch(query);
  }

  @override
  Future<void> clearRecentSearches() async {
    final worker = await _ensureDbWorker();
    await worker.clearRecentSearches();
  }

  @override
  Future<Map<String, Object?>> getViewPrefs() async {
    final worker = await _ensureDbWorker();
    return worker.getViewPrefs();
  }

  @override
  Future<void> saveViewPrefs(Map<String, Object?> prefs) async {
    final worker = await _ensureDbWorker();
    await worker.saveViewPrefs(prefs);
  }

  TaskCentre _requireTaskCentre() {
    final centre = taskCentre;
    if (centre == null) {
      throw StateError('TaskCentre is required for background Phase 7 tasks.');
    }
    return centre;
  }

  Future<void> _scheduleCustomThumbnailDriveSync(
    String fileId,
    Uint8List jpegBytes,
  ) async {
    if (_disposed) return;
    if (_injectedWriteClient == null && !File(_rcloneConfPath).existsSync()) {
      return;
    }
    // One request per file at a time, newest pick only: a slow or retried
    // upload of an older pick must not land after a newer one.
    _hintLatest[fileId] = jpegBytes;
    if (_hintSending.add(fileId)) unawaited(_drainCustomThumbnailHints(fileId));
  }

  /// Test seam for the Drive hint queue a custom thumbnail pick feeds.
  @visibleForTesting
  Future<void> debugSyncCustomThumbnail(String fileId, Uint8List jpegBytes) =>
      _scheduleCustomThumbnailDriveSync(fileId, jpegBytes);

  final Map<String, Uint8List> _hintLatest = <String, Uint8List>{};
  final Set<String> _hintSending = <String>{};

  Future<void> _drainCustomThumbnailHints(String fileId) async {
    try {
      while (!_disposed) {
        final bytes = _hintLatest.remove(fileId);
        if (bytes == null) break;
        await _pushCustomThumbnailToDrive(fileId, bytes);
      }
    } finally {
      _hintSending.remove(fileId);
    }
  }

  Future<void> _pushCustomThumbnailToDrive(
    String fileId,
    Uint8List jpegBytes,
  ) async {
    if (_disposed) return;
    try {
      await _getOrCreateWriteClient().setContentHintsThumbnail(
        fileId,
        jpegBytes,
      );
    } on Object catch (e) {
      AppLogger.instance.warn(
        'DriveLibraryService',
        'Best-effort Drive contentHints.thumbnail sync failed for $fileId: $e',
      );
    }
  }

  ThumbnailQualityService _thumbQualityService() => ThumbnailQualityService(
    db: _db,
    thumbsDirPath: _thumbsDirPath,
    mountDir: () => _mountDirPath,
    hostBridge: hostBridge ??= MacosHostBridge(),
    onThumbnailUpdated: onThumbnailUpdated,
    onSyncCustomThumbnail: _scheduleCustomThumbnailDriveSync,
  );

  @override
  Future<DuplicateScanResult> scanDuplicates({
    bool includeVisuallySimilar = true,
    int maxHammingDistance = 10,
  }) async {
    final path = _dbPath;
    return Isolate.run(() {
      final db = openLibraryDatabase(path);
      try {
        return DuplicateFinder(db).scan(
          includeVisuallySimilar: includeVisuallySimilar,
          maxHammingDistance: maxHammingDistance,
        );
      } finally {
        db.close();
      }
    });
  }

  @override
  Future<TaskRecord> queueDuplicateHashVerification(
    List<String> fileIds, {
    TaskClass cls = TaskClass.maintenance,
    int priority = 0,
  }) async => enqueueContentHashVerification(
    _requireTaskCentre(),
    fileIds,
    cls: cls,
    priority: priority,
  );

  @override
  Future<List<TaskRecord>> queueThumbnailQualityScan({
    List<String>? fileIds,
    TaskClass cls = TaskClass.maintenance,
    int priority = 0,
    bool force = false,
  }) async {
    final centre = _requireTaskCentre();
    final worker = await _ensureDbWorker();
    if (fileIds == null &&
        await worker.getMeta('thumb_score_version') != thumbScoreVersion) {
      await worker.clearThumbnailScores();
      await worker.setMeta('thumb_score_version', thumbScoreVersion);
    }
    final ids = fileIds ?? await worker.getUnscoredThumbnailIds();
    if (ids.isEmpty) return const <TaskRecord>[];
    final tasks = <TaskRecord>[];
    centre.batch(() {
      for (final id in ids) {
        tasks.add(
          enqueueThumbnailQuality(
            centre,
            id,
            cls: cls,
            priority: priority,
            force: force,
          ),
        );
      }
    });
    return tasks;
  }

  @override
  Future<ThumbnailScoreInfo?> getThumbnailScore(String fileId) =>
      _thumbQualityService().getThumbnailScore(fileId);

  @override
  Future<List<ThumbnailCandidate>> extractThumbnailCandidates(
    String fileId, {
    List<double> positions = const <double>[0.1, 0.25, 0.5, 0.75, 0.9],
    bool Function()? isCancelled,
  }) => _thumbQualityService().extractThumbnailCandidates(
    fileId,
    positions: positions,
    isCancelled: isCancelled,
  );

  @override
  Future<ThumbnailCandidate?> extractThumbnailAt(
    String fileId,
    int timestampMs,
  ) => _thumbQualityService().extractThumbnailAt(fileId, timestampMs);

  @override
  Future<ThumbnailScoreInfo?> setCustomThumbnail(
    String fileId, {
    String? sourceImagePath,
    int? timestampMs,
  }) => _thumbQualityService().setCustomThumbnail(
    fileId,
    sourceImagePath: sourceImagePath,
    timestampMs: timestampMs,
  );

  @override
  Future<StorageAnalyticsReport> getStorageAnalytics({
    int topFoldersLimit = 10,
  }) => _withAnalytics((a) => a.loadReport(topFoldersLimit: topFoldersLimit));

  @override
  Future<List<StorageSnapshot>> getStorageSnapshots({int limit = 90}) =>
      _withAnalytics((a) => a.getSnapshots(limit: limit));

  /// Runs [read] in an isolate on its own connection, off the UI isolate.
  Future<T> _withAnalytics<T>(T Function(StorageAnalyticsService) read) {
    final path = _dbPath;
    final quotaInvalidated = driveQuotaCacheInvalidated;
    return Isolate.run(() {
      final db = openLibraryDatabase(path);
      try {
        return read(
          StorageAnalyticsService(db, quotaInvalidated: quotaInvalidated),
        );
      } finally {
        db.close();
      }
    });
  }

  @override
  Future<DriveStorageQuota?> getDriveQuota({bool forceRefresh = false}) async {
    final clearing = _quotaClear;
    if (clearing != null) await clearing;
    final epoch = _settingsEpoch;
    final worker = await _ensureDbWorker();
    final raw = await worker.getMeta(driveQuotaMetaKey);
    final cached = _parseCachedQuota(raw);
    if (!forceRefresh && cached != null) {
      return cached;
    }

    var client = driveApiClient;
    if (client == null) {
      final confPath = _rcloneConfPath;
      final confExists = await File(confPath).exists();
      if (_disposed || epoch != _settingsEpoch) return null;
      // Another call may have installed a client while this awaited, and the
      // account may have changed: reuse theirs, and only build for this config.
      client = driveApiClient;
      if (client == null && confExists && confPath == _rcloneConfPath) {
        client = _ownedDriveApiClient = driveApiClient = DriveApiClient(
          tokens: GoogleTokenManager(
            rcloneConfPath: confPath,
            remoteName: _remoteName,
            httpClient: _httpClient,
          ),
          gate: rateGate,
          client: _httpClient,
          ownsTokens: true,
        );
      }
    }
    if (client == null) return cached;

    try {
      final fresh = await client.getStorageQuota();
      if (_disposed || epoch != _settingsEpoch) return null;
      final activeWorker = await _ensureDbWorker();
      await activeWorker.setMeta(driveQuotaMetaKey, jsonEncode(fresh.toJson()));
      return fresh;
    } on Object catch (e) {
      AppLogger.instance.warn(
        'DriveLibraryService',
        'Failed to refresh Drive quota: $e',
      );
      return cached;
    }
  }

  /// Set when a remote switch drops the cached quota. Reads await it, so a
  /// stale quota is never served while the worker write is still in flight.
  Future<void>? _quotaClear;

  Future<void> _clearCachedQuota() async {
    try {
      final worker = await _ensureDbWorker();
      await worker.deleteMeta(driveQuotaMetaKey);
    } on Object catch (e) {
      AppLogger.instance.warn(
        'DriveLibraryService',
        'Could not clear the cached Drive quota',
        e,
      );
    } finally {
      // The last clear to land re-opens the cache; an earlier one must not.
      driveQuotaCacheClears--;
    }
  }

  static DriveStorageQuota? _parseCachedQuota(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return switch (jsonDecode(raw)) {
        final Map<String, dynamic> m => DriveStorageQuota.fromJson(m),
        final Map<Object?, Object?> m => DriveStorageQuota.fromJson(
          m.cast<String, dynamic>(),
        ),
        _ => null,
      };
    } on Object catch (e) {
      // The payload never reaches the log: only what went wrong.
      AppLogger.instance.warn(
        'DriveLibraryService',
        'Ignoring unreadable cached Drive quota (${e.runtimeType})',
      );
      return null;
    }
  }

  @override
  Future<TaskRecord> queueStorageSnapshot({
    TaskClass cls = TaskClass.maintenance,
    int priority = 0,
  }) async => enqueueStorageSnapshot(
    _requireTaskCentre(),
    cls: cls,
    priority: priority,
  );

  @override
  Future<CleanupReport> getCleanupReport({
    int? vfsCacheBytes,
    int topInformationalLimit = 20,
  }) async {
    final path = _dbPath;
    final thumbs = _thumbsDirPath;
    return Isolate.run(() {
      final db = openLibraryDatabase(path);
      try {
        // A thumbnails dir can exist before anything migrated this file.
        ensureLibrarySchema(db);
        return CleanupAssistant(db, thumbsDirPath: thumbs).buildReport(
          vfsCacheBytes: vfsCacheBytes ?? 0,
          topInformationalLimit: topInformationalLimit,
        );
      } finally {
        db.close();
      }
    });
  }

  @override
  Future<int> clearThumbnailCache({bool orphanedOnly = false}) {
    final path = _dbPath;
    final thumbs = _thumbsDirPath;
    return Isolate.run(() async {
      final db = openLibraryDatabase(path);
      try {
        ensureLibrarySchema(db);
        return await CleanupAssistant(
          db,
          thumbsDirPath: thumbs,
        ).clearThumbnailCache(orphanedOnly: orphanedOnly);
      } finally {
        db.close();
      }
    });
  }

  @override
  Future<UiPreferences> getUiPreferences() async {
    final worker = await _ensureDbWorker();
    return worker.getUiPreferences();
  }

  @override
  Future<void> saveUiPreferences(UiPreferences prefs) async {
    final worker = await _ensureDbWorker();
    await worker.saveUiPreferences(prefs);
  }

  @override
  Future<void> setFileStarred(String fileId, bool starred) async {
    final worker = await _ensureDbWorker();
    final prev = await worker.setFileStarred(fileId, starred);
    if (_disposed) {
      throw StateError('DriveLibraryServiceImpl is disposed');
    }
    try {
      await _getOrCreateWriteClient().setStarred(fileId, starred);
    } catch (_) {
      // Never reopen a worker after dispose: settle the rollback through the
      // worker this call already holds, and only while the service is live.
      if (prev != null && !_disposed) {
        await worker.setFileStarred(fileId, prev);
      }
      rethrow;
    }
  }

  @override
  Future<List<TagItem>> getAllTags() async {
    final worker = await _ensureDbWorker();
    return worker.getAllTags();
  }

  @override
  Future<TagItem> createTag(String name, {String? color}) async {
    final worker = await _ensureDbWorker();
    return worker.createTag(name, color: color);
  }

  @override
  Future<void> deleteTag(int id) async {
    final worker = await _ensureDbWorker();
    await worker.deleteTag(id);
  }

  @override
  Future<void> setFilesTags(
    List<String> fileIds, {
    List<String> addTags = const <String>[],
    List<String> removeTags = const <String>[],
  }) async {
    final worker = await _ensureDbWorker();
    await worker.setFilesTags(
      fileIds,
      addTags: addTags,
      removeTags: removeTags,
    );
  }

  @override
  Future<void> setFilesRating(List<String> fileIds, int rating) async {
    final worker = await _ensureDbWorker();
    await worker.setFilesRating(fileIds, rating);
  }

  @override
  Future<void> setFilesColorLabel(
    List<String> fileIds,
    String? colorLabel,
  ) async {
    final worker = await _ensureDbWorker();
    await worker.setFilesColorLabel(fileIds, colorLabel);
  }

  @override
  Future<List<SmartFolder>> getSmartFolders() async {
    final worker = await _ensureDbWorker();
    return worker.getSmartFolders();
  }

  @override
  Future<SmartFolder> saveSmartFolder(SmartFolder folder) async {
    final worker = await _ensureDbWorker();
    return worker.saveSmartFolder(folder);
  }

  @override
  Future<void> deleteSmartFolder(int id) async {
    final worker = await _ensureDbWorker();
    await worker.deleteSmartFolder(id);
  }

  @override
  Future<Map<String, Set<String>>> siblingNamesExcluding(
    Set<String> ids,
  ) async {
    final worker = await _ensureDbWorker();
    return worker.siblingNamesExcluding(ids);
  }

  @override
  Future<List<({String fileId, String newName})>> executeBulkRename(
    List<({String fileId, String newName})> renames,
  ) async {
    if (renames.isEmpty) {
      return const <({String fileId, String newName})>[];
    }
    final worker = await _ensureDbWorker();
    final filesById = <String, DriveFile>{};
    for (final entry in renames) {
      final f = await worker.findFileById(entry.fileId);
      if (f == null) {
        throw BulkRenameException('File not found: ${entry.fileId}');
      }
      filesById[entry.fileId] = f;
    }

    final validationError = BulkRenameEngine.validateBatchRenames(
      renames,
      filesById,
    );
    if (validationError != null) {
      throw BulkRenameException(validationError);
    }

    final writeClient = _getOrCreateWriteClient();
    final inverse = <({String fileId, String newName})>[];

    for (final entry in renames) {
      final current = filesById[entry.fileId]!;
      if (current.name == entry.newName) continue;
      try {
        await writeClient.renameFile(entry.fileId, entry.newName);
        // Drive already holds the new name, so the undo has to exist before the
        // local update can fail.
        inverse.add((fileId: entry.fileId, newName: current.name));
        final renameWorker = await _ensureDbWorker();
        await renameWorker.renameFileLocally(entry.fileId, entry.newName);
      } catch (e) {
        throw BulkRenameException(
          e.toString(),
          completedInverse: inverse.reversed.toList(),
        );
      }
    }

    return inverse.reversed.toList();
  }

  @override
  Future<String?> getTabsSessionJson() async {
    final worker = await _ensureDbWorker();
    return worker.getTabsSessionJson();
  }

  @override
  Future<void> saveTabsSessionJson(String json) async {
    final worker = await _ensureDbWorker();
    await worker.saveTabsSessionJson(json);
  }

  @override
  Future<ExternalEditStatus?> checkExternalEdit(DriveFile file) async {
    if (!file.inMyDrive || file.relPath.isEmpty) return null;
    final localPath = await resolveLocalFilePath(file.relPath);
    if (localPath == null || localPath.isEmpty) return null;

    final cached = _externalEditDigests.remove(localPath);
    final computeMd5 = file.md5 != null && file.md5!.isNotEmpty;
    final snap = await Isolate.run(
      () =>
          _probeLocalFile(localPath, computeMd5: computeMd5, previous: cached),
    );
    if (_disposed || snap == null) return null;
    if (snap.digestComputed) _externalEditDigestComputations++;
    if (snap.stable && snap.md5 != null) {
      _externalEditDigests[localPath] = snap;
      while (_externalEditDigests.length > 128) {
        _externalEditDigests.remove(_externalEditDigests.keys.first);
      }
    }

    final indexedTime = DateTime.tryParse(file.modifiedTime)?.toUtc();
    final localTime = snap.modifiedUtc;
    final timeChanged =
        indexedTime == null ||
        localTime.difference(indexedTime).inSeconds.abs() > 2;
    final sizeChanged = snap.size != file.size;
    final md5Changed =
        snap.md5 != null &&
        file.md5 != null &&
        file.md5!.isNotEmpty &&
        snap.md5!.toLowerCase() != file.md5!.toLowerCase();

    final modifiedExternally = sizeChanged || timeChanged || md5Changed;
    if (modifiedExternally) {
      final worker = await _ensureDbWorker();
      await worker.updateFileExternalMetadata(
        fileId: file.id,
        size: snap.size,
        modifiedTime: snap.modifiedUtc.toIso8601String(),
        md5: snap.md5,
      );
    }

    return ExternalEditStatus(
      fileId: file.id,
      localPath: localPath,
      modifiedExternally: modifiedExternally,
      localSize: snap.size,
      localModifiedTime: snap.modifiedUtc.toIso8601String(),
      localMd5: snap.md5,
      relinked: modifiedExternally,
    );
  }

  @override
  Future<DriveFile?> relinkLocalFile(String localPath) async {
    if (localPath.isEmpty) return null;
    final mountAbs = p.normalize(p.absolute(_mountDirPath));
    final targetAbs = p.normalize(p.absolute(localPath));
    final worker = await _ensureDbWorker();

    String? relPathInMount;
    if (p.isWithin(mountAbs, targetAbs)) {
      relPathInMount = p.posix.joinAll(
        p.split(p.relative(targetAbs, from: mountAbs)),
      );
      final byPath = await worker.findFileByRelPath(relPathInMount);
      if (byPath != null) {
        final snap = await Isolate.run(
          () => _probeLocalFile(targetAbs, computeMd5: false),
        );
        if (snap != null) {
          final indexedTime = DateTime.tryParse(byPath.modifiedTime)?.toUtc();
          final timeDiff =
              indexedTime == null ||
              snap.modifiedUtc.difference(indexedTime).inSeconds.abs() > 2;
          if (snap.size != byPath.size || timeDiff) {
            // checkExternalEdit compares against this md5, so replace the old
            // one rather than leave the row without a baseline.
            final digest = _localDigest;
            final hashed = (byPath.md5 ?? '').isEmpty
                ? null
                : await Isolate.run(
                    () => _probeLocalFile(
                      targetAbs,
                      computeMd5: true,
                      digest: digest,
                    ),
                  );
            final updateWorker = await _ensureDbWorker();
            await updateWorker.updateFileExternalMetadata(
              fileId: byPath.id,
              size: (hashed ?? snap).size,
              modifiedTime: (hashed ?? snap).modifiedUtc.toIso8601String(),
              md5: hashed?.md5,
            );
            return await updateWorker.findFileById(byPath.id) ?? byPath;
          }
        }
        return byPath;
      }
    }

    final digest = _localDigest;
    final snap = await Isolate.run(
      () => _probeLocalFile(targetAbs, computeMd5: true, digest: digest),
    );
    if (snap == null) return null;

    final lookupWorker = await _ensureDbWorker();
    DriveFile? match;
    if (snap.md5 != null && snap.md5!.isNotEmpty) {
      match = await lookupWorker.findFileByMd5(snap.md5!);
    }
    match ??= await lookupWorker.findFileByNameAndSizeOrModTime(
      p.basename(targetAbs),
      size: snap.size,
      modifiedTime: snap.modifiedUtc.toIso8601String(),
    );
    if (match == null) return null;

    // The fallback match is loose (md5 / name+size); only repair a row whose
    // old path is gone, never one that still lives there (a Finder duplicate
    // in the same folder included).
    if (relPathInMount != null &&
        match.relPath.isNotEmpty &&
        match.relPath != relPathInMount) {
      // Off the UI isolate: a stalled mount must not freeze the window.
      final oldPath = p.join(mountAbs, match.relPath);
      if (await Isolate.run(() => File(oldPath).existsSync())) return null;
    }

    final saveWorker = await _ensureDbWorker();
    await saveWorker.updateFileExternalMetadata(
      fileId: match.id,
      relPath: relPathInMount,
      size: snap.size,
      modifiedTime: snap.modifiedUtc.toIso8601String(),
      md5: snap.md5,
    );
    return await saveWorker.findFileById(match.id) ?? match;
  }

  @override
  Future<int> uploadLocalFiles(
    List<String> localPaths, {
    String targetFolderRelPath = '',
  }) async {
    if (localPaths.isEmpty) return 0;
    final mountAbs = p.normalize(p.absolute(_mountDirPath));
    return Isolate.run(() {
      final mountDir = Directory(mountAbs);
      if (!mountDir.existsSync()) return 0;

      final destDirPath = targetFolderRelPath.trim().isEmpty
          ? mountAbs
          : p.normalize(p.join(mountAbs, targetFolderRelPath.trim()));
      if (destDirPath != mountAbs && !p.isWithin(mountAbs, destDirPath)) {
        return 0;
      }
      final destDir = Directory(destDirPath);
      if (!destDir.existsSync()) {
        destDir.createSync(recursive: true);
      }

      var copied = 0;
      for (final rawPath in localPaths) {
        if (rawPath.isEmpty) continue;
        final srcFile = File(rawPath);
        if (!srcFile.existsSync()) continue;
        final destFile = _uniqueDestinationFile(
          destDirPath,
          p.basename(rawPath),
        );
        if (destFile == null) {
          AppLogger.instance.warn(
            'DriveLibraryService',
            'Could not find a unique destination name for ${p.basename(rawPath)}',
          );
          continue;
        }
        try {
          srcFile.copySync(destFile.path);
          copied++;
        } on FileSystemException catch (e) {
          AppLogger.instance.warn(
            'DriveLibraryService',
            'Failed to copy upload ${srcFile.path} to ${destFile.path}',
            e,
          );
        }
      }
      return copied;
    });
  }

  static File? _uniqueDestinationFile(String dirPath, String fileName) {
    var candidate = File(p.join(dirPath, fileName));
    if (!candidate.existsSync()) return candidate;
    final stem = p.basenameWithoutExtension(fileName);
    final ext = p.extension(fileName);
    for (var i = 1; i < 1000; i++) {
      candidate = File(p.join(dirPath, '$stem ($i)$ext'));
      if (!candidate.existsSync()) return candidate;
    }
    return null;
  }

  static _LocalFileSnapshot? _probeLocalFile(
    String path, {
    required bool computeMd5,
    _LocalFileSnapshot? previous,
    String? Function(String path)? digest,
  }) {
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      final stat = file.statSync();
      String? md5;
      var digestComputed = false;
      final unchanged =
          previous != null &&
          previous.size == stat.size &&
          previous.modifiedUtc == stat.modified.toUtc() &&
          previous.changedUtc == stat.changed.toUtc();
      if (computeMd5 && unchanged) {
        md5 = previous.md5;
      } else if (computeMd5 && digest != null) {
        md5 = digest(path);
        digestComputed = true;
      } else if (computeMd5 && stat.size <= 256 * 1024 * 1024) {
        final md5Bin = File('/sbin/md5');
        if (md5Bin.existsSync()) {
          digestComputed = true;
          final res = Process.runSync('/sbin/md5', <String>['-q', '--', path]);
          if (res.exitCode == 0) {
            final out = (res.stdout as String).trim();
            if (out.isNotEmpty) md5 = out;
          }
        }
      }
      final after = file.statSync();
      return (
        size: stat.size,
        modifiedUtc: stat.modified.toUtc(),
        changedUtc: stat.changed.toUtc(),
        md5: md5,
        digestComputed: digestComputed,
        stable:
            after.size == stat.size &&
            after.modified == stat.modified &&
            after.changed == stat.changed,
      );
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _externalEditDigests.clear();
    _hintLatest.clear();
    _pollTimer?.cancel();
    _activeSyncIsolate?.kill();
    _activeSyncIsolate = null;
    _ownedWriteClient?.close();
    _ownedWriteClient = null;
    _ownedDriveApiClient?.close();
    _ownedDriveApiClient = null;
    final workerFuture = _dbWorkerFuture;
    _dbWorkerFuture = null;
    if (workerFuture != null) {
      try {
        final worker = await workerFuture;
        await worker.close();
      } on Object catch (e) {
        AppLogger.instance.warn(
          'DriveLibraryServiceImpl',
          'Failed to close DB worker during dispose',
          e,
        );
      }
    }
    _db.close();
    _thumbnails?.close();
    _contentHashes?.close();
    _thumbQualityRunner?.close();
    _snapshotRunner?.close();
    await _downloader.dispose();
    await _syncController.close();
  }
}
