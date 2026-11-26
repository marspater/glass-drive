import '../models/drive_models.dart';

abstract class DriveLibraryService {
  String get thumbsDirPath;
  String get mountDirPath;

  Future<void> initialize();
  Future<FolderTreeResult> getFolderTree();
  Future<VideoQueryResult> queryVideos(VideoQuery query);
  Future<LibraryStats> getLibraryStats();
  Future<void> markVideoOpened(String videoId);
  Future<String?> resolveLocalVideoPath(String relPath);

  void updateBackendSettings(RcloneBackendSettings settings);

  Stream<SyncStatus> get syncStatusStream;
  SyncStatus get currentSyncStatus;
  Future<bool> startSync({bool retryFailed = false});

  Stream<List<DownloadJob>> get downloadsStream;
  List<DownloadJob> get currentDownloads;
  Future<DownloadJob> startDownload(DriveVideo video);
  Future<DownloadJob> retryDownload(DriveVideo video);
  Future<void> cancelDownload(String videoId);
  void clearFinishedDownloads();

  Future<List<String>> getRecentSearches();
  Future<void> saveRecentSearch(String query);
  Future<void> clearRecentSearches();

  Future<void> dispose();
}
