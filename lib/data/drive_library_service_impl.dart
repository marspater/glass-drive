import 'dart:async';

import '../core/models/drive_models.dart';
import '../core/services/drive_library_service.dart';

DriveLibraryService createDriveLibraryService() => _StubDriveLibraryService();

class _StubDriveLibraryService implements DriveLibraryService {
  final _syncController = StreamController<SyncStatus>.broadcast();
  final _downloadsController = StreamController<List<DownloadJob>>.broadcast();

  @override
  String get thumbsDirPath => '';

  @override
  String get mountDirPath => '/Users/marspater/RcloneDrive';

  @override
  Future<void> initialize() async {}

  @override
  Future<FolderTreeResult> getFolderTree() async {
    return const FolderTreeResult(
      rootId: 'root',
      rootDirectCount: 0,
      totalMyDrive: 0,
      totalShared: 0,
      totalRecent: 0,
      folders: [],
    );
  }

  @override
  Future<VideoQueryResult> queryVideos(VideoQuery query) async {
    return VideoQueryResult(
      breadcrumbs: const [],
      subfolders: const [],
      videos: const [],
      total: 0,
      limit: query.limit,
      offset: query.offset,
    );
  }

  @override
  Future<LibraryStats> getLibraryStats() async {
    return const LibraryStats(
      totalVideos: 0,
      myDriveVideos: 0,
      sharedOnlyVideos: 0,
      thumbsOk: 0,
      thumbsFailed: 0,
      thumbsNone: 0,
      thumbFiles: 0,
      thumbDiskBytes: 0,
      lastSync: null,
    );
  }

  @override
  Future<void> markVideoOpened(String videoId) async {}

  @override
  Future<String?> resolveLocalVideoPath(String relPath) async => null;

  @override
  Stream<SyncStatus> get syncStatusStream => _syncController.stream;

  @override
  SyncStatus get currentSyncStatus => const SyncStatus();

  @override
  Future<bool> startSync({bool retryFailed = false}) async => false;

  @override
  Stream<List<DownloadJob>> get downloadsStream => _downloadsController.stream;

  @override
  List<DownloadJob> get currentDownloads => const [];

  @override
  Future<DownloadJob> startDownload(DriveVideo video) async {
    return DownloadJob(
      id: video.id,
      name: video.name,
      relPath: video.relPath,
      destPath: '',
      state: DownloadState.error,
      startedAt: DateTime.now(),
      error: 'Stub',
    );
  }

  @override
  Future<void> cancelDownload(String videoId) async {}

  @override
  void clearFinishedDownloads() {}

  @override
  Future<void> dispose() async {
    await _syncController.close();
    await _downloadsController.close();
  }
}
