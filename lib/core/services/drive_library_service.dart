import '../models/drive_models.dart';

abstract class DriveLibraryService {
  String get thumbsDirPath;
  String get mountDirPath;

  Future<void> initialize();
  Future<FolderTreeResult> getFolderTree();
  Future<FileQueryResult> queryFiles(FileQuery query);
  Future<LibraryStats> getLibraryStats();
  Future<void> markFileOpened(String videoId);
  Future<String?> resolveLocalFilePath(String relPath);

  void updateBackendSettings(RcloneBackendSettings settings);

  Stream<SyncStatus> get syncStatusStream;
  SyncStatus get currentSyncStatus;
  Future<bool> startSync({bool retryFailed = false});

  Stream<List<DownloadJob>> get downloadsStream;
  List<DownloadJob> get currentDownloads;
  Future<DownloadJob> startDownload(DriveFile video);
  Future<DownloadJob> retryDownload(DriveFile video);
  Future<void> cancelDownload(String videoId);
  void clearFinishedDownloads();

  Future<List<String>> getRecentSearches();
  Future<void> saveRecentSearch(String query);
  Future<void> clearRecentSearches();

  /// View options (density, card width, view mode) as a JSON object; empty
  /// when none were saved.
  Future<Map<String, Object?>> getViewPrefs();
  Future<void> saveViewPrefs(Map<String, Object?> prefs);

  Future<UiPreferences> getUiPreferences();
  Future<void> saveUiPreferences(UiPreferences prefs);

  Future<ExternalEditStatus?> checkExternalEdit(DriveFile file);
  Future<DriveFile?> relinkLocalFile(String localPath);
  Future<int> uploadLocalFiles(
    List<String> localPaths, {
    String targetFolderRelPath = '',
  });

  Future<void> dispose();
}
