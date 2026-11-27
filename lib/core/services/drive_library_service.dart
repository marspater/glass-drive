import '../../data/smart_folder_rules.dart';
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
  Map<String, Set<String>> siblingNamesExcluding(Set<String> ids);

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
