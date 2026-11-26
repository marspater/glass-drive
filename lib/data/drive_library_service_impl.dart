import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/models/drive_models.dart';
import '../core/services/drive_library_service.dart';
import 'drive_sync_isolate.dart';
import 'library_database.dart';
import 'path_utils.dart';
import 'rclone_downloader.dart';

DriveLibraryService createDriveLibraryService() => DriveLibraryServiceImpl();

class DriveLibraryServiceImpl implements DriveLibraryService {
  DriveLibraryServiceImpl({
    String? dbPath,
    String? thumbsDirPath,
    String? mountDirPath,
    String? rcloneConfPath,
    String? downloadsDirPath,
    String rcloneBin = '/opt/homebrew/bin/rclone',
  })  : _dbPath = dbPath ?? _defaultDbPath(),
        _thumbsDirPath = thumbsDirPath ?? _defaultThumbsDirPath(),
        _mountDirPath = mountDirPath ?? _defaultMountDirPath(),
        _rcloneConfPath = rcloneConfPath ?? _defaultRcloneConfPath(),
        _downloader = RcloneDownloader(
          downloadsDir: downloadsDirPath ?? _defaultDownloadsDirPath(),
          rcloneBin: rcloneBin,
        ) {
    _db = LibraryDatabase(
      dbPath: _dbPath,
      thumbsDirPath: _thumbsDirPath,
    );
  }

  final String _dbPath;
  final String _thumbsDirPath;
  final String _mountDirPath;
  final String _rcloneConfPath;

  late final LibraryDatabase _db;
  final RcloneDownloader _downloader;

  final _syncController = StreamController<SyncStatus>.broadcast();
  SyncStatus _currentSyncStatus = const SyncStatus();
  bool _syncRunning = false;

  static String get _home => Platform.environment['HOME'] ?? '/Users/marspater';

  static String _defaultDbPath() => p.join(
        _home,
        'Library',
        'Application Support',
        'DriveGallery',
        'library.db',
      );

  static String _defaultThumbsDirPath() => p.join(
        _home,
        'Library',
        'Application Support',
        'DriveGallery',
        'thumbs',
      );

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
  Future<FolderTreeResult> getFolderTree() async {
    return _db.getFolderTree();
  }

  @override
  Future<VideoQueryResult> queryVideos(VideoQuery query) async {
    return _db.queryVideos(query);
  }

  @override
  Future<LibraryStats> getLibraryStats() async {
    return _db.getLibraryStats();
  }

  @override
  Future<void> markVideoOpened(String videoId) async {
    _db.markVideoOpened(videoId);
  }

  @override
  Future<String?> resolveLocalVideoPath(String relPath) async {
    return resolveLocalVideoPathSync(_mountDirPath, relPath);
  }

  @override
  Stream<SyncStatus> get syncStatusStream => _syncController.stream;

  @override
  SyncStatus get currentSyncStatus => _currentSyncStatus;

  @override
  Future<bool> startSync({bool retryFailed = false}) async {
    if (_syncRunning) return false;
    _syncRunning = true;

    const initial = SyncStatus(
      running: true,
      phase: SyncPhase.listing,
      message: 'Fetching folder & video list from Google Drive...',
    );
    _emitSyncStatus(initial);

    unawaited(_runSync(retryFailed: retryFailed));
    return true;
  }

  Future<void> _runSync({required bool retryFailed}) async {
    try {
      await runDriveSyncInIsolate(
        dbPath: _dbPath,
        thumbsDirPath: _thumbsDirPath,
        rcloneConfPath: _rcloneConfPath,
        retryFailed: retryFailed,
        onStatus: _emitSyncStatus,
      );
    } catch (e) {
      _emitSyncStatus(SyncStatus(
        running: false,
        phase: SyncPhase.error,
        error: e.toString(),
        message: 'Sync error: $e',
      ));
    } finally {
      _syncRunning = false;
    }
  }

  void _emitSyncStatus(SyncStatus status) {
    _currentSyncStatus = status;
    if (!_syncController.isClosed) {
      _syncController.add(status);
    }
  }

  @override
  Stream<List<DownloadJob>> get downloadsStream => _downloader.stream;

  @override
  List<DownloadJob> get currentDownloads => _downloader.currentDownloads;

  @override
  Future<DownloadJob> startDownload(DriveVideo video) {
    return _downloader.startDownload(video);
  }

  @override
  void updateBackendSettings(RcloneBackendSettings settings) {}

  @override
  Future<DownloadJob> retryDownload(DriveVideo video) => startDownload(video);

  @override
  Future<List<String>> getRecentSearches() async => const <String>[];

  @override
  Future<void> saveRecentSearch(String query) async {}

  @override
  Future<void> clearRecentSearches() async {}

  @override
  Future<void> cancelDownload(String videoId) {
    return _downloader.cancelDownload(videoId);
  }

  @override
  void clearFinishedDownloads() {
    _downloader.clearFinishedDownloads();
  }

  @override
  Future<void> dispose() async {
    _db.close();
    await _downloader.dispose();
    await _syncController.close();
  }
}
