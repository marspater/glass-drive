import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/services/drive_library_service.dart';
import '../core/tasks/task_models.dart';
import 'drive_rate_gate.dart';
import 'drive_sync_isolate.dart';
import 'library_database.dart';
import 'path_utils.dart';
import 'rclone_downloader.dart';
import 'task_centre.dart';
import 'thumbnail_fetcher.dart';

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

  /// Once set, syncs leave thumbnails to this centre as Maintenance work
  /// (register [createThumbnailRunner]'s runner with it) instead of
  /// fetching them in the sync isolate.
  TaskCentre? taskCentre;

  /// The runner for the `thumbnail` tasks this service enqueues.
  ThumbnailRunner createThumbnailRunner(DriveRateGate rateGate) =>
      _thumbnails ??= ThumbnailRunner(
        dbPath: _dbPath,
        thumbsDirPath: _thumbsDirPath,
        auth: () => (_rcloneConfPath, _remoteName),
        rateGate: rateGate,
      );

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

  @override
  Future<void> dispose() async {
    _disposed = true;
    _pollTimer?.cancel();
    _activeSyncIsolate?.kill();
    _activeSyncIsolate = null;
    _db.close();
    _thumbnails?.close();
    await _downloader.dispose();
    await _syncController.close();
  }
}
