import '../models/smart_folder_rules.dart';
import '../models/drive_models.dart';
import '../tasks/task_models.dart';

abstract class DriveLibraryService {
  String get thumbsDirPath;
  String get mountDirPath;

  Future<void> initialize();
  Future<FolderTreeResult> getFolderTree();
  Future<FileQueryResult> queryFiles(FileQuery query);
  Future<LibraryStats> getLibraryStats();
  Future<DriveFile?> getFile(String fileId);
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

  // ---- Phase 7: Duplicates, Thumbnail Quality, Storage Analytics & Cleanup ----

  Future<DuplicateScanResult> scanDuplicates({
    bool includeVisuallySimilar = true,
    int maxHammingDistance = 10,
  });

  Future<TaskRecord> queueDuplicateHashVerification(
    List<String> fileIds, {
    TaskClass cls = TaskClass.maintenance,
    int priority = 0,
  });

  /// [force] samples each video for a better frame even when its current
  /// thumbnail scores as acceptable.
  Future<List<TaskRecord>> queueThumbnailQualityScan({
    List<String>? fileIds,
    TaskClass cls = TaskClass.maintenance,
    int priority = 0,
    bool force = false,
  });

  Future<ThumbnailScoreInfo?> getThumbnailScore(String fileId);

  Future<List<ThumbnailCandidate>> extractThumbnailCandidates(
    String fileId, {
    List<double> positions = const <double>[0.1, 0.25, 0.5, 0.75, 0.9],
    bool Function()? isCancelled,
  });

  Future<ThumbnailCandidate?> extractThumbnailAt(
    String fileId,
    int timestampMs,
  );

  Future<ThumbnailScoreInfo?> setCustomThumbnail(
    String fileId, {
    String? sourceImagePath,
    int? timestampMs,
  });

  Future<StorageAnalyticsReport> getStorageAnalytics({
    int topFoldersLimit = 10,
  });

  Future<List<StorageSnapshot>> getStorageSnapshots({int limit = 90});

  Future<DriveStorageQuota?> getDriveQuota({bool forceRefresh = false});

  Future<TaskRecord> queueStorageSnapshot({
    TaskClass cls = TaskClass.maintenance,
    int priority = 0,
  });

  Future<CleanupReport> getCleanupReport({
    int? vfsCacheBytes,
    int topInformationalLimit = 20,
  });

  Future<int> clearThumbnailCache({bool orphanedOnly = false});

  Future<UiPreferences> getUiPreferences();
  Future<void> saveUiPreferences(UiPreferences prefs);

  Future<void> setFileStarred(String fileId, bool starred);

  Future<List<TagItem>> getAllTags();
  Future<TagItem> createTag(String name, {String? color});
  Future<void> deleteTag(int id);
  Future<void> setFilesTags(
    List<String> fileIds, {
    List<String> addTags = const <String>[],
    List<String> removeTags = const <String>[],
  });
  Future<void> setFilesRating(List<String> fileIds, int rating);
  Future<void> setFilesColorLabel(List<String> fileIds, String? colorLabel);

  Future<List<SmartFolder>> getSmartFolders();
  Future<SmartFolder> saveSmartFolder(SmartFolder folder);
  Future<void> deleteSmartFolder(int id);

  /// Local index lookup for a complete rename preview, independent of filters.
  Future<Map<String, Set<String>>> siblingNamesExcluding(Set<String> ids);

  Future<List<({String fileId, String newName})>> executeBulkRename(
    List<({String fileId, String newName})> renames,
  );

  Future<String?> getTabsSessionJson();
  Future<void> saveTabsSessionJson(String json);

  Future<ExternalEditStatus?> checkExternalEdit(DriveFile file);
  Future<DriveFile?> relinkLocalFile(String localPath);
  Future<int> uploadLocalFiles(
    List<String> localPaths, {
    String targetFolderRelPath = '',
  });

  Future<void> dispose();
}
