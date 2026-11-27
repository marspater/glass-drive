import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/platform/host_platform_bridge.dart';
import '../core/platform/macos_host_bridge.dart';
import '../core/services/drive_library_service.dart';
import '../core/tasks/task_models.dart';
import 'cleanup_assistant.dart';
import 'drive_api_client.dart';
import 'drive_rate_gate.dart';
import 'drive_sync_isolate.dart';
import 'duplicate_finder.dart';
import 'library_database.dart';
import 'path_utils.dart';
import 'rclone_config.dart';
import 'rclone_downloader.dart';
import 'storage_analytics.dart';
import 'task_centre.dart';
import 'thumbnail_fetcher.dart';
import 'thumbnail_quality_runner.dart';

DriveLibraryService createDriveLibraryService() => DriveLibraryServiceImpl();

/// Minutes between quiet polls after [failures] consecutive quiet errors:
/// 1, then 2, 4, 8 and at most 15.
int quietPollIntervalMinutes(int failures) =>
    failures <= 0 ? 1 : math.min(1 << math.min(failures, 4), 15);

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
  }) : _dbPath = dbPath ?? _defaultDbPath(),
       _thumbsDirPath = thumbsDirPath ?? _defaultThumbsDirPath(),
       _mountDirPath = mountDirPath ?? _defaultMountDirPath(),
       _rcloneConfPath = rcloneConfPath ?? _defaultRcloneConfPath(),
       _downloader = RcloneDownloader(
         downloadsDir: downloadsDirPath ?? _defaultDownloadsDirPath(),
         rcloneBin: rcloneBin,
         rcloneConfigPath: rcloneConfPath ?? _defaultRcloneConfPath(),
       ) {
    _db = LibraryDatabase(dbPath: _dbPath, thumbsDirPath: _thumbsDirPath);
  }

  final String _dbPath;
  final String _thumbsDirPath;
  String _mountDirPath;
  String _rcloneConfPath;
  String _remoteName = 'gdrive';
  int _thumbSyncConcurrency = 16;

  late final LibraryDatabase _db;
  final RcloneDownloader _downloader;

  final _syncController = StreamController<SyncStatus>.broadcast();
  SyncStatus _currentSyncStatus = const SyncStatus();
  bool _syncRunning = false;
  bool _disposed = false;
  Isolate? _activeSyncIsolate;
  Timer? _pollTimer;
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

  /// The runner for the `thumbnail` tasks this service enqueues.
  ThumbnailRunner createThumbnailRunner(DriveRateGate rateGate) =>
      _thumbnails ??= ThumbnailRunner(
        dbPath: _dbPath,
        thumbsDirPath: _thumbsDirPath,
        auth: () => (_rcloneConfPath, _remoteName),
        rateGate: rateGate,
      );

  /// The runner for Stage 3 opt-in duplicate content hash verification.
  ContentHashRunner createContentHashRunner({
    Future<String?> Function(String fileId, String relPath)? resolveLocalPath,
  }) =>
      _contentHashes ??= ContentHashRunner(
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
  }) =>
      _thumbQualityRunner ??= ThumbnailQualityRunner(
        dbPath: _dbPath,
        thumbsDirPath: _thumbsDirPath,
        mountDir: () => _mountDirPath,
        hostBridge: bridge ?? (hostBridge ??= MacosHostBridge()),
        onThumbnailUpdated: onUpdated ?? onThumbnailUpdated,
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

  @override
  Future<void> initialize() async {
    _db.initialize();
  }

  @override
  void updateBackendSettings(RcloneBackendSettings settings) {
    _mountDirPath = settings.mountDir;
    _rcloneConfPath = settings.rcloneConfigPath;
    _remoteName = settings.remoteName.trim().isEmpty
        ? 'gdrive'
        : settings.remoteName.trim();
    _thumbSyncConcurrency = settings.thumbSyncConcurrency.clamp(4, 24);
    _downloader.updateBackendSettings(settings);
  }

  @override
  Future<FolderTreeResult> getFolderTree() async {
    return _db.getFolderTree();
  }

  @override
  Future<FileQueryResult> queryFiles(FileQuery query) async {
    if (!needsFuzzy(query)) return _db.queryFiles(query);
    // FTS hits are cheap here; only an empty result needs the full-table fuzzy
    // scan, which runs in an isolate with its own connection.
    final fast = _db.queryFiles(query, fuzzy: false);
    if (fast.total > 0) return fast;
    final dbPath = _dbPath, thumbsDir = _thumbsDirPath;
    return Isolate.run(() {
      final db = LibraryDatabase(dbPath: dbPath, thumbsDirPath: thumbsDir);
      try {
        return db.queryFiles(query);
      } finally {
        db.close();
      }
    });
  }

  @override
  Future<LibraryStats> getLibraryStats() async {
    final dir = _thumbsDirPath;
    final scan = await Isolate.run(() => scanThumbsDir(dir));
    return _db.getLibraryStats(thumbScan: scan);
  }

  @override
  Future<void> markFileOpened(String videoId) async {
    _db.markFileOpened(videoId);
  }

  @override
  Future<String?> resolveLocalFilePath(String relPath) async {
    // The mount can be an NFS share that stalls, so never stat it on the UI isolate.
    final mount = _mountDirPath;
    return Isolate.run(() => resolveLocalFilePathSync(mount, relPath));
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
    _pollTimer ??= Timer.periodic(const Duration(seconds: 60), (_) => _poll());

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
  void _poll() {
    if (_disposed || _syncRunning) return;
    if (_pollsToSkip > 0) {
      _pollsToSkip--;
      return;
    }
    _hasChangesToken = _hasChangesToken || hasChangesToken(_dbPath);
    if (_hasChangesToken) unawaited(startSync(quiet: true));
  }

  Future<void> _runSync({
    required bool retryFailed,
    required bool quiet,
  }) async {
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
        onStatus: _emitSyncStatus,
        onIsolateSpawned: (isolate) {
          _activeSyncIsolate = isolate;
        },
      );
    } catch (e, st) {
      AppLogger.instance.error(
        'DriveLibraryService',
        'Background sync failed',
        e,
        st,
      );
      _emitSyncStatus(
        syncErrorStatus(e, remoteName: _remoteName, quiet: quiet),
      );
    } finally {
      _activeSyncIsolate = null;
      _syncRunning = false;
    }
  }

  void _emitSyncStatus(SyncStatus status) {
    _currentSyncStatus = status;
    final centre = taskCentre;
    if (centre != null && !_disposed) {
      centre.batch(() {
        for (final t in status.pendingThumbs) {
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
    return _db.getRecentSearches();
  }

  @override
  Future<void> saveRecentSearch(String query) async {
    _db.saveRecentSearch(query);
  }

  @override
  Future<void> clearRecentSearches() async {
    _db.clearRecentSearches();
  }

  @override
  Future<Map<String, Object?>> getViewPrefs() async => _db.getViewPrefs();

  @override
  Future<void> saveViewPrefs(Map<String, Object?> prefs) async {
    _db.saveViewPrefs(prefs);
  }

  TaskCentre _requireTaskCentre() {
    final centre = taskCentre;
    if (centre == null) {
      throw StateError('TaskCentre is required for background Phase 7 tasks.');
    }
    return centre;
  }

  ThumbnailQualityService _thumbQualityService() => ThumbnailQualityService(
    db: _db,
    thumbsDirPath: _thumbsDirPath,
    mountDir: () => _mountDirPath,
    hostBridge: hostBridge ??= MacosHostBridge(),
    onThumbnailUpdated: onThumbnailUpdated,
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
      } finally { db.close(); }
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
  }) async {
    final centre = _requireTaskCentre();
    final ids = fileIds ?? _db.getUnscoredThumbnailIds();
    if (ids.isEmpty) return const <TaskRecord>[];
    final tasks = <TaskRecord>[];
    centre.batch(() {
      for (final id in ids) {
        tasks.add(
          enqueueThumbnailQuality(centre, id, cls: cls, priority: priority),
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
  }) => _thumbQualityService().extractThumbnailCandidates(
    fileId,
    positions: positions,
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
  }) async => StorageAnalyticsService(
    _db.database,
  ).loadReport(topFoldersLimit: topFoldersLimit);

  @override
  Future<List<StorageSnapshot>> getStorageSnapshots({int limit = 90}) async =>
      StorageAnalyticsService(_db.database).getSnapshots(limit: limit);

  @override
  Future<DriveStorageQuota?> getDriveQuota({bool forceRefresh = false}) async {
    final analytics = StorageAnalyticsService(_db.database);
    final cached = analytics.getCachedQuota();
    if (!forceRefresh && cached != null) {
      return cached;
    }

    var client = driveApiClient;
    if (client == null && File(_rcloneConfPath).existsSync()) {
      client = driveApiClient = DriveApiClient(
        tokens: GoogleTokenManager(
          rcloneConfPath: _rcloneConfPath,
          remoteName: _remoteName,
        ),
        gate: DriveRateGate(),
      );
    }
    if (client == null) return cached;

    try {
      final fresh = await client.getStorageQuota();
      analytics.saveCachedQuota(fresh);
      return fresh;
    } on Object catch (e) {
      AppLogger.instance.warn(
        'DriveLibraryService',
        'Failed to refresh Drive quota: $e',
      );
      return cached;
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
        return CleanupAssistant(db, thumbsDirPath: thumbs).buildReport(
          vfsCacheBytes: vfsCacheBytes ?? 0,
          topInformationalLimit: topInformationalLimit,
        );
      } finally { db.close(); }
    });
  }

  @override
  Future<int> clearThumbnailCache({bool orphanedOnly = false}) async =>
      CleanupAssistant(
        _db.database,
        thumbsDirPath: _thumbsDirPath,
      ).clearThumbnailCache(orphanedOnly: orphanedOnly);

  @override
  Future<void> dispose() async {
    _disposed = true;
    _pollTimer?.cancel();
    _activeSyncIsolate?.kill();
    _activeSyncIsolate = null;
    _db.close();
    _thumbnails?.close();
    _contentHashes?.close();
    _thumbQualityRunner?.close();
    _snapshotRunner?.close();
    await _downloader.dispose();
    await _syncController.close();
  }
}
