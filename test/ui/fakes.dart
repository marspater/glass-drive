import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/services/drive_library_service.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/bulk_rename_engine.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/path_utils.dart';
import 'package:drive_glass/data/rclone_rc_client.dart';
import 'package:drive_glass/data/smart_folder_rules.dart';
import 'package:drive_glass/data/upload_service.dart';

/// Lightweight fake [HostPlatformBridge] recording every platform call, Display
/// P3 accent update, player launch, Terminal recovery command, and mounted
/// [GlassVariant] surface.
class FakeHostPlatformBridge implements HostPlatformBridge {
  FakeHostPlatformBridge({
    this.initialAccentArgb = 0xFF007AFF,
    P3ColorData? initialAccentP3,
    this.liquidGlassSupported = true,
    this.failPreferredPlayer = false,
    this.failOpenWithApp = false,
    this.startFileDragResult = true,
    this.copyFilesToPasteboardResult = true,
    List<OpenWithApp>? defaultOpenWithApps,
    Map<String, List<OpenWithApp>>? openWithAppsByPath,
    List<String>? initialPasteboardFiles,
    List<String>? initialUploadPickerFiles,
    this.pickedDownloadDirectory,
    this.nextContextMenuResult,
    this.onShowContextMenu,
  }) : initialAccentP3 =
           initialAccentP3 ??
           P3ColorData.fromArgb(initialAccentArgb, isDisplayP3: true),
       defaultOpenWithApps =
           defaultOpenWithApps ??
           const <OpenWithApp>[
             OpenWithApp(
               name: 'IINA',
               path: '/Applications/IINA.app',
               bundleId: 'com.colliderli.iina',
               isDefault: true,
             ),
             OpenWithApp(
               name: 'QuickTime Player',
               path: '/System/Applications/QuickTime Player.app',
               bundleId: 'com.apple.QuickTimePlayerX',
             ),
           ],
       openWithAppsByPath =
           openWithAppsByPath ?? <String, List<OpenWithApp>>{},
       pasteboardFiles = List<String>.of(
         initialPasteboardFiles ?? const <String>[],
       ),
       uploadPickerFiles = List<String>.of(
         initialUploadPickerFiles ?? const <String>[],
       );

  final int initialAccentArgb;
  final P3ColorData initialAccentP3;
  final bool liquidGlassSupported;
  bool failPreferredPlayer;
  bool failOpenWithApp;
  bool startFileDragResult;
  bool copyFilesToPasteboardResult;
  List<OpenWithApp> defaultOpenWithApps;
  final Map<String, List<OpenWithApp>> openWithAppsByPath;
  List<String> pasteboardFiles;
  List<String> uploadPickerFiles;
  String? pickedDownloadDirectory;
  String? nextContextMenuResult;
  String? Function(
    Offset position,
    List<NativeMenuEntry> items,
    List<OpenWithApp> openWithApps,
  )?
  onShowContextMenu;

  final StreamController<int> accentController =
      StreamController<int>.broadcast();
  final StreamController<P3ColorData> accentP3Controller =
      StreamController<P3ColorData>.broadcast();
  final StreamController<List<String>> droppedFilesController =
      StreamController<List<String>>.broadcast();

  final List<String> quickLookPaths = <String>[];
  final List<({List<String> filePaths, int initialIndex})> quickLookFilesCalls =
      <({List<String> filePaths, int initialIndex})>[];
  final List<String> openedInIinaPaths = <String>[];
  final List<(String filePath, String? playerAppPath)> openedInPlayerCalls =
      <(String, String?)>[];
  final List<({String filePath, String appPath})> openWithAppCalls =
      <({String filePath, String appPath})>[];
  final List<
    ({
      Offset position,
      List<NativeMenuEntry> items,
      List<OpenWithApp> openWithApps,
    })
  >
  contextMenuCalls =
      <
        ({
          Offset position,
          List<NativeMenuEntry> items,
          List<OpenWithApp> openWithApps,
        })
      >[];
  final List<List<String>> fileDragCalls = <List<String>>[];
  final List<List<String>> copiedPasteboardFiles = <List<String>>[];
  final List<({bool allowDirectories, bool allowMultiple})> uploadPickerCalls =
      <({bool allowDirectories, bool allowMultiple})>[];
  int pickDownloadDirectoryCalls = 0;
  final List<({String title, String body, String? identifier})>
  sentNotifications = <({String title, String body, String? identifier})>[];
  final List<String> revealedPaths = <String>[];
  final List<String> openedUrls = <String>[];
  final List<String> openedTerminalCommands = <String>[];
  final List<String> copiedTexts = <String>[];
  final List<String> windowTitles = <String>[];
  final List<GlassVariant> builtGlassVariants = <GlassVariant>[];
  int windowDragCalls = 0;

  void emitAccentColor(int argb) {
    accentController.add(argb);
  }

  void emitAccentColorP3(P3ColorData p3) {
    accentP3Controller.add(p3);
  }

  void emitDroppedFiles(List<String> paths) {
    droppedFilesController.add(paths);
  }

  void clearRecordedGlassBuilds() {
    builtGlassVariants.clear();
  }

  @override
  Future<int> getAccentColorArgb() async => initialAccentArgb;

  @override
  Stream<int> get accentColorChanges => accentController.stream;

  @override
  Future<P3ColorData> getAccentColorP3() async => initialAccentP3;

  @override
  Stream<P3ColorData> get accentColorP3Changes => accentP3Controller.stream;

  @override
  Future<bool> supportsLiquidGlass() async => liquidGlassSupported;

  @override
  Future<void> showQuickLook(String filePath) async {
    quickLookPaths.add(filePath);
    quickLookFilesCalls.add((filePaths: <String>[filePath], initialIndex: 0));
  }

  @override
  Future<void> showQuickLookFiles(
    List<String> filePaths, {
    int initialIndex = 0,
  }) async {
    quickLookPaths.addAll(filePaths);
    quickLookFilesCalls.add((
      filePaths: List<String>.of(filePaths),
      initialIndex: initialIndex,
    ));
  }

  @override
  Future<bool> openInIina(String filePath) async {
    openedInIinaPaths.add(filePath);
    return true;
  }

  @override
  Future<bool> openInPlayer(String filePath, {String? playerAppPath}) async {
    openedInPlayerCalls.add((filePath, playerAppPath));
    if (failPreferredPlayer &&
        playerAppPath != null &&
        playerAppPath.isNotEmpty) {
      return false;
    }
    if (playerAppPath == null || playerAppPath.contains('IINA')) {
      openedInIinaPaths.add(filePath);
    }
    return true;
  }

  @override
  Future<List<OpenWithApp>> getOpenWithApps(String filePath) async {
    return openWithAppsByPath[filePath] ?? defaultOpenWithApps;
  }

  @override
  Future<bool> openWithApp(String filePath, String appPath) async {
    openWithAppCalls.add((filePath: filePath, appPath: appPath));
    if (failOpenWithApp) return false;
    return true;
  }

  @override
  Future<String?> showNativeContextMenu({
    required Offset position,
    required List<NativeMenuEntry> items,
    List<OpenWithApp> openWithApps = const <OpenWithApp>[],
  }) async {
    contextMenuCalls.add((
      position: position,
      items: List<NativeMenuEntry>.of(items),
      openWithApps: List<OpenWithApp>.of(openWithApps),
    ));
    if (onShowContextMenu != null) {
      return onShowContextMenu!(position, items, openWithApps);
    }
    return nextContextMenuResult;
  }

  @override
  Future<bool> startFileDrag(List<String> filePaths) async {
    fileDragCalls.add(List<String>.of(filePaths));
    return startFileDragResult;
  }

  @override
  Stream<List<String>> get droppedFilesStream => droppedFilesController.stream;

  @override
  Future<bool> copyFilesToPasteboard(List<String> filePaths) async {
    copiedPasteboardFiles.add(List<String>.of(filePaths));
    pasteboardFiles = List<String>.of(filePaths);
    return copyFilesToPasteboardResult;
  }

  @override
  Future<List<String>> readFilesFromPasteboard() async {
    return List<String>.of(pasteboardFiles);
  }

  @override
  Future<List<String>> pickFilesForUpload({
    bool allowDirectories = false,
    bool allowMultiple = true,
  }) async {
    uploadPickerCalls.add((
      allowDirectories: allowDirectories,
      allowMultiple: allowMultiple,
    ));
    return List<String>.of(uploadPickerFiles);
  }

  @override
  Future<String?> pickDownloadDirectory() async {
    pickDownloadDirectoryCalls++;
    return pickedDownloadDirectory;
  }

  @override
  Future<void> sendTaskNotification({
    required String title,
    required String body,
    String? identifier,
  }) async {
    sentNotifications.add((title: title, body: body, identifier: identifier));
  }

  @override
  Future<bool> revealInFinder(String filePath) async {
    revealedPaths.add(filePath);
    return true;
  }

  @override
  Future<bool> openUrl(String url) async {
    openedUrls.add(url);
    return true;
  }

  @override
  Future<bool> openTerminalWithCommand(String command) async {
    openedTerminalCommands.add(command);
    return true;
  }

  @override
  Future<void> copyToClipboard(String text) async {
    copiedTexts.add(text);
  }

  @override
  Future<void> setWindowTitle(String title) async {
    windowTitles.add(title);
  }

  @override
  Future<void> performWindowDrag() async {
    windowDragCalls++;
  }

  @override
  Widget buildGlassSurface({
    required GlassVariant variant,
    required BorderRadius borderRadius,
    Widget? child,
  }) {
    builtGlassVariants.add(variant);
    return ClipRRect(
      key: Key('glass_surface_${variant.name}'),
      borderRadius: borderRadius,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFF1A1D24).withValues(alpha: 0.78),
          borderRadius: borderRadius,
        ),
        child: child,
      ),
    );
  }

  Future<void> dispose() async {
    await accentController.close();
    await accentP3Controller.close();
    await droppedFilesController.close();
  }
}

/// Lightweight fake [MountController] for testing mount recovery, VFS cache
/// clearing, customizable [RcloneBackendSettings], rollback handling, and logs.
class FakeMountController implements MountController {
  FakeMountController({
    MountStatus? initialStatus,
    RcloneBackendSettings? initialSettings,
    this.ensureMountedResult = true,
    this.clearCacheFreedBytes = 512 * 1024 * 1024,
    this.simulateRollbackOnApply = false,
  }) : status =
           initialStatus ??
           const MountStatus(
             mounted: true,
             mountDir: '/Users/marspater/RcloneDrive',
             mountHost: 'totally-homework.localhost',
             vfsCacheBytes: 512 * 1024 * 1024,
             vfsCachePolicy: '24h sliding',
             launchAgentLoaded: true,
             freeDiskBytes: 128 * 1024 * 1024 * 1024,
             availableRemotes: <String>['gdrive', 'workdrive'],
             recentLogTail: '2026/11/26 20:40:00 NOTICE: NFS server ready',
           ),
       settings = initialSettings ?? RcloneBackendSettings.defaults();

  MountStatus status;
  RcloneBackendSettings settings;
  bool ensureMountedResult;
  int clearCacheFreedBytes;
  bool simulateRollbackOnApply;

  /// False makes a successful apply report a live-only (no restart) apply.
  bool remountOnApply = true;

  int ensureMountedCalls = 0;
  int startOrRestartCalls = 0;
  int clearVfsCalls = 0;
  int resetDefaultsCalls = 0;
  final List<String> updatedHosts = <String>[];
  final List<RcloneBackendSettings> appliedSettings = <RcloneBackendSettings>[];

  @override
  Future<MountStatus> getStatus() async => status;

  @override
  Future<bool> ensureMounted() async {
    ensureMountedCalls++;
    return ensureMountedResult;
  }

  @override
  Future<MountStatus> startOrRestartMount() async {
    startOrRestartCalls++;
    status = MountStatus(
      mounted: true,
      mountDir: status.mountDir,
      mountHost: status.mountHost,
      vfsCacheBytes: status.vfsCacheBytes,
      vfsCachePolicy: status.vfsCachePolicy,
      launchAgentLoaded: true,
      freeDiskBytes: status.freeDiskBytes,
      availableRemotes: status.availableRemotes,
      recentLogTail: status.recentLogTail,
    );
    ensureMountedResult = true;
    return status;
  }

  @override
  Future<int> clearVfsStreamingCache() async {
    clearVfsCalls++;
    final freed = clearCacheFreedBytes;
    status = MountStatus(
      mounted: status.mounted,
      mountDir: status.mountDir,
      mountHost: status.mountHost,
      vfsCacheBytes: 0,
      vfsCachePolicy: status.vfsCachePolicy,
      launchAgentLoaded: status.launchAgentLoaded,
      freeDiskBytes: status.freeDiskBytes,
      availableRemotes: status.availableRemotes,
      recentLogTail: status.recentLogTail,
    );
    return freed;
  }

  @override
  Future<bool> updateMountHost(String newHost) async {
    updatedHosts.add(newHost);
    settings = settings.copyWith(mountHost: newHost);
    status = MountStatus(
      mounted: true,
      mountDir: status.mountDir,
      mountHost: newHost,
      vfsCacheBytes: status.vfsCacheBytes,
      vfsCachePolicy: status.vfsCachePolicy,
      launchAgentLoaded: true,
      freeDiskBytes: status.freeDiskBytes,
      availableRemotes: status.availableRemotes,
      recentLogTail: status.recentLogTail,
    );
    return true;
  }

  @override
  Future<RcloneBackendSettings> loadSettings() async => settings;

  @override
  Future<MountApplyResult> applySettingsAndRemount(
    RcloneBackendSettings nextSettings, {
    void Function()? beforeRemount,
  }) async {
    appliedSettings.add(nextSettings);
    if (remountOnApply || simulateRollbackOnApply) beforeRemount?.call();
    if (simulateRollbackOnApply) {
      return MountApplyResult(
        success: false,
        status: status,
        rolledBack: true,
        error: 'Mount timed out — rolled back to previous script.',
      );
    }
    settings = nextSettings;
    status = MountStatus(
      mounted: true,
      mountDir: nextSettings.mountDir,
      mountHost: nextSettings.mountHost,
      vfsCacheBytes: status.vfsCacheBytes,
      vfsCachePolicy: '${nextSettings.vfsCacheMaxAge} sliding',
      launchAgentLoaded: true,
      freeDiskBytes: status.freeDiskBytes,
      availableRemotes: status.availableRemotes,
      recentLogTail: status.recentLogTail,
    );
    return MountApplyResult(
      success: true,
      status: status,
      remounted: remountOnApply,
    );
  }

  @override
  Future<RcloneBackendSettings> resetSettingsToDefaults() async {
    resetDefaultsCalls++;
    settings = RcloneBackendSettings.defaults();
    return settings;
  }

  @override
  Future<List<String>> listRemotes({
    String? rcloneBinaryPath,
    String? rcloneConfigPath,
  }) async {
    return status.availableRemotes;
  }

  @override
  Future<String> readRecentMountLogs({int maxLines = 40}) async {
    return status.recentLogTail ?? '';
  }
}

/// Lightweight in-memory [DriveLibraryService] supporting folders, scopes,
/// smart search operators + match highlighting, recent search history, sorting,
/// playback marking, incremental sync stream, and download start/retry/cancel.
class FakeDriveLibraryService implements DriveLibraryService {
  FakeDriveLibraryService({
    List<DriveFile>? videos,
    List<DriveFolder>? folders,
    List<String>? initialRecentSearches,
    UiPreferences initialUiPreferences = const UiPreferences(),
    List<TagItem>? initialTags,
    List<SmartFolder>? initialSmartFolders,
    String? initialTabsSessionJson,
    Map<String, ExternalEditStatus>? externalEditResults,
    this.thumbsDirPath = '',
    this.mountDirPath = '/Users/marspater/RcloneDrive',
    this.resolvePaths = true,
    this.failSetFileStarred = false,
    this.failBulkRename = false,
  }) : _videos = List<DriveFile>.of(videos ?? sampleVideos),
       _folders = List<DriveFolder>.of(folders ?? sampleFolders),
       _recentSearches = List<String>.of(
         initialRecentSearches ?? <String>['Kyoto', '4k'],
       ),
       _uiPreferences = initialUiPreferences,
       _tags = List<TagItem>.of(initialTags ?? const <TagItem>[]),
       _smartFolders = List<SmartFolder>.of(
         initialSmartFolders ?? const <SmartFolder>[],
       ),
       _tabsSessionJson = initialTabsSessionJson,
       _externalEditResults =
           externalEditResults ?? <String, ExternalEditStatus>{} {
    for (final t in _tags) {
      if (t.id >= _nextTagId) _nextTagId = t.id + 1;
    }
    for (final sf in _smartFolders) {
      if ((sf.id ?? 0) >= _nextSmartFolderId) {
        _nextSmartFolderId = (sf.id ?? 0) + 1;
      }
    }
  }

  final List<DriveFile> _videos;
  final List<DriveFolder> _folders;
  final List<String> _recentSearches;
  final List<TagItem> _tags;
  final List<SmartFolder> _smartFolders;
  final Map<String, ExternalEditStatus> _externalEditResults;
  final bool resolvePaths;
  bool failSetFileStarred;
  bool failBulkRename;
  UiPreferences _uiPreferences;
  String? _tabsSessionJson;
  int _nextTagId = 1;
  int _nextSmartFolderId = 1;

  final StreamController<SyncStatus> _syncController =
      StreamController<SyncStatus>.broadcast();
  final StreamController<List<DownloadJob>> _downloadsController =
      StreamController<List<DownloadJob>>.broadcast();

  SyncStatus _currentSync = const SyncStatus();
  final List<DownloadJob> _downloads = <DownloadJob>[];
  RcloneBackendSettings? lastUpdatedSettings;

  final List<FileQuery> recordedQueries = <FileQuery>[];
  final List<String> markedOpenedIds = <String>[];
  final List<String> startedDownloadVideoIds = <String>[];
  final List<String> retriedDownloadVideoIds = <String>[];
  final List<String> cancelledDownloadIds = <String>[];
  final List<UiPreferences> savedUiPreferencesCalls = <UiPreferences>[];
  final List<({String fileId, bool starred})> setFileStarredCalls =
      <({String fileId, bool starred})>[];
  final List<({List<String> fileIds, List<String> addTags, List<String> removeTags})>
  setFilesTagsCalls =
      <({List<String> fileIds, List<String> addTags, List<String> removeTags})>[];
  final List<({List<String> fileIds, int rating})> setFilesRatingCalls =
      <({List<String> fileIds, int rating})>[];
  final List<({List<String> fileIds, String? colorLabel})>
  setFilesColorLabelCalls =
      <({List<String> fileIds, String? colorLabel})>[];
  final List<String> savedTabsSessionCalls = <String>[];
  final List<String> checkedExternalEditIds = <String>[];
  final List<String> relinkedLocalPaths = <String>[];
  final List<({List<String> localPaths, String targetFolderRelPath})>
  uploadedFileBatches =
      <({List<String> localPaths, String targetFolderRelPath})>[];
  int startSyncCalls = 0;
  int clearFinishedDownloadsCalls = 0;

  @override
  final String thumbsDirPath;

  @override
  final String mountDirPath;

  void emitSyncStatus(SyncStatus status) {
    _currentSync = status;
    _syncController.add(status);
  }

  void emitDownloads(List<DownloadJob> jobs) {
    _downloads
      ..clear()
      ..addAll(jobs);
    _downloadsController.add(List<DownloadJob>.of(_downloads));
  }

  @override
  Future<void> initialize() async {}

  @override
  void updateBackendSettings(RcloneBackendSettings settings) {
    lastUpdatedSettings = settings;
  }

  @override
  Future<FolderTreeResult> getFolderTree() async {
    final myDriveCount = _videos.where((v) => v.inMyDrive).length;
    final sharedCount = _videos.where((v) => !v.inMyDrive).length;
    final recentCount = _videos.where((v) => v.lastOpened > 0).length;
    return FolderTreeResult(
      rootId: 'root',
      rootDirectCount: _videos.where((v) => v.parentId == 'root').length,
      totalMyDrive: myDriveCount,
      totalShared: sharedCount,
      totalRecent: recentCount,
      folders: _folders,
    );
  }

  /// While set and not completed, queries wait on it (to hold results back).
  Completer<void>? queryGate;

  /// The saved view options (`view_prefs`).
  Map<String, Object?> viewPrefs = <String, Object?>{};

  @override
  Future<Map<String, Object?>> getViewPrefs() async =>
      Map<String, Object?>.of(viewPrefs);

  @override
  Future<void> saveViewPrefs(Map<String, Object?> prefs) async {
    viewPrefs = Map<String, Object?>.of(prefs);
  }

  @override
  Future<FileQueryResult> queryFiles(FileQuery query) async {
    recordedQueries.add(query);
    await queryGate?.future;

    if (query.smartFolderId != null) {
      SmartFolder? sf;
      for (final item in _smartFolders) {
        if (item.id == query.smartFolderId) {
          sf = item;
          break;
        }
      }
      if (sf == null) {
        return FileQueryResult(
          breadcrumbs: const <BreadcrumbItem>[],
          subfolders: const <SubfolderCard>[],
          files: const <DriveFile>[],
          total: 0,
          limit: query.limit,
          offset: query.offset,
        );
      }
      final list = _videos
          .where((v) => !v.trashed && matchesSmartFolderGroup(v, sf!.rules))
          .toList();
      _sortVideos(list, query.sort, foldersFirst: query.foldersFirst);
      return FileQueryResult(
        breadcrumbs: <BreadcrumbItem>[
          BreadcrumbItem(id: 'smart:${sf.id}', name: sf.name),
        ],
        subfolders: const <SubfolderCard>[],
        files: list,
        total: list.length,
        limit: query.limit,
        offset: query.offset,
        queryElapsedMs: 2,
      );
    }

    final breadcrumbs = _buildBreadcrumbs(query);
    final subfolders = _buildSubfolders(query);

    Iterable<DriveFile> filtered = _videos;
    final ignoreFolderScope =
        query.searchQuery.isNotEmpty && query.searchAllDrive;

    if (!ignoreFolderScope) {
      switch (query.scope) {
        case LibraryScope.myDrive:
          filtered = filtered.where((v) => v.inMyDrive);
          if (query.folderId.isEmpty) {
            if (!query.recursive && query.searchQuery.isEmpty) {
              filtered = filtered.where((v) => v.parentId == 'root');
            }
          } else {
            final folder = _findFolder(_folders, query.folderId);
            if (query.recursive && folder != null) {
              filtered = filtered.where(
                (v) =>
                    v.parentId == folder.id ||
                    v.relPath.startsWith('${folder.relPath}/'),
              );
            } else {
              filtered = filtered.where((v) => v.parentId == query.folderId);
            }
          }
        case LibraryScope.allVideos:
          break;
        case LibraryScope.recentlyWatched:
          filtered = filtered.where((v) => v.lastOpened > 0);
        case LibraryScope.sharedWebOnly:
          filtered = filtered.where((v) => !v.inMyDrive);
        case LibraryScope.allFiles:
          filtered = filtered.where((v) => v.inMyDrive);
          // Folder browsing over every type, like the real index.
          if (query.searchQuery.isEmpty) {
            final parent = query.folderId.isEmpty ? 'root' : query.folderId;
            filtered = filtered.where((v) => v.parentId == parent);
          }
        case LibraryScope.favorites:
          filtered = filtered.where((v) => v.starred);
        case LibraryScope.trash:
          break;
      }
      filtered = filtered.where(
        (v) => v.trashed == (query.scope == LibraryScope.trash),
      );
    }

    filtered = filtered.where((v) => _kindMatches(query.kind, v.mimeType));
    final after = query.modifiedAfter;
    if (after != null) {
      filtered = filtered.where(
        (v) => !(DateTime.tryParse(v.modifiedTime)?.isBefore(after) ?? true),
      );
    }

    final matchedTerms = <String>[];
    if (query.searchQuery.isNotEmpty) {
      final tokens = query.searchQuery
          .trim()
          .split(RegExp(r'\s+'))
          .where((t) => t.isNotEmpty);
      for (final rawToken in tokens) {
        final lower = rawToken.toLowerCase();
        if (lower == '4k') {
          filtered = filtered.where((v) => v.resolutionLabel == '4K');
        } else if (lower == '1080p') {
          filtered = filtered.where((v) => v.resolutionLabel == '1080p');
        } else if (lower == 'portrait' || lower == 'vertical') {
          filtered = filtered.where((v) => v.isPortrait);
        } else if (lower == 'watched') {
          filtered = filtered.where((v) => v.lastOpened > 0);
        } else if (lower == '>10m') {
          filtered = filtered.where((v) => v.durationMs > 10 * 60 * 1000);
        } else if (lower == 'size:>500mb') {
          filtered = filtered.where((v) => v.size > 500 * 1024 * 1024);
        } else {
          matchedTerms.add(rawToken);
          filtered = filtered.where((v) {
            final haystack = '${v.name} ${v.relPath}'.toLowerCase();
            return haystack.contains(lower);
          });
        }
      }
    }

    final list = filtered.toList();
    _sortVideos(list, query.sort, foldersFirst: query.foldersFirst);

    return FileQueryResult(
      breadcrumbs: breadcrumbs,
      subfolders: subfolders,
      files: list,
      total: list.length,
      limit: query.limit,
      offset: query.offset,
      matchedTerms: matchedTerms,
      queryElapsedMs: 4,
    );
  }

  static bool _kindMatches(FileKindFilter kind, String m) => switch (kind) {
    FileKindFilter.all => true,
    FileKindFilter.videos => m.startsWith('video/'),
    FileKindFilter.images => m.startsWith('image/'),
    FileKindFilter.audio => m.startsWith('audio/'),
    FileKindFilter.pdfs => m == 'application/pdf',
    FileKindFilter.documents =>
      m.startsWith('text/') ||
          m.startsWith('application/vnd.google-apps.') &&
              m != 'application/vnd.google-apps.folder' ||
          m.contains('officedocument') ||
          m.contains('opendocument') ||
          m == 'application/msword' ||
          m == 'application/rtf',
  };

  bool _browses(FileQuery query) =>
      query.scope == LibraryScope.myDrive ||
      (query.scope == LibraryScope.allFiles && query.searchQuery.isEmpty);

  static void _sortVideos(
    List<DriveFile> list,
    VideoSort sort, {
    required bool foldersFirst,
  }) {
    list.sort((a, b) {
      if (foldersFirst) {
        final af = a.isFolder ? 0 : 1;
        final bf = b.isFolder ? 0 : 1;
        if (af != bf) return af.compareTo(bf);
      }
      return switch (sort) {
        VideoSort.modifiedDesc => b.modifiedTime.compareTo(a.modifiedTime),
        VideoSort.modifiedAsc => a.modifiedTime.compareTo(b.modifiedTime),
        VideoSort.nameAsc => compareNatural(a.name, b.name),
        VideoSort.nameDesc => compareNatural(b.name, a.name),
        VideoSort.durationDesc => b.durationMs.compareTo(a.durationMs),
        VideoSort.durationAsc => a.durationMs.compareTo(b.durationMs),
        VideoSort.sizeDesc => b.size.compareTo(a.size),
        VideoSort.sizeAsc => a.size.compareTo(b.size),
        VideoSort.resolutionDesc => (b.width * b.height).compareTo(
          a.width * a.height,
        ),
        VideoSort.openedDesc => b.lastOpened.compareTo(a.lastOpened),
        VideoSort.ratingDesc => b.rating.compareTo(a.rating),
        VideoSort.createdDesc => (b.createdTime ?? b.modifiedTime).compareTo(
          a.createdTime ?? a.modifiedTime,
        ),
        VideoSort.kindAsc => a.mimeType.toLowerCase().compareTo(
          b.mimeType.toLowerCase(),
        ),
        VideoSort.kindDesc => b.mimeType.toLowerCase().compareTo(
          a.mimeType.toLowerCase(),
        ),
      };
    });
  }

  List<BreadcrumbItem> _buildBreadcrumbs(FileQuery query) {
    if (!_browses(query)) {
      return <BreadcrumbItem>[
        BreadcrumbItem(
          id: '',
          name: switch (query.scope) {
            LibraryScope.allVideos => 'All Videos',
            LibraryScope.recentlyWatched => 'Recently Watched',
            LibraryScope.sharedWebOnly => 'Shared (Web Only)',
            LibraryScope.allFiles => 'All Files',
            LibraryScope.favorites => 'Favorites',
            LibraryScope.trash => 'Trash',
            LibraryScope.myDrive => 'My Drive',
          },
        ),
      ];
    }
    final crumbs = <BreadcrumbItem>[
      BreadcrumbItem(
        id: 'root',
        name: query.scope == LibraryScope.allFiles ? 'All Files' : 'My Drive',
      ),
    ];
    if (query.folderId.isEmpty) return crumbs;
    final path = _findFolderPath(_folders, query.folderId);
    for (final folder in path) {
      crumbs.add(BreadcrumbItem(id: folder.id, name: folder.name));
    }
    return crumbs;
  }

  List<SubfolderCard> _buildSubfolders(FileQuery query) {
    if (!_browses(query) || query.searchQuery.isNotEmpty) {
      return const <SubfolderCard>[];
    }
    final List<DriveFolder> targetChildren;
    if (query.folderId.isEmpty) {
      targetChildren = _folders;
    } else {
      targetChildren =
          _findFolder(_folders, query.folderId)?.children ?? const [];
    }
    return targetChildren
        .map(
          (f) => SubfolderCard(
            id: f.id,
            name: f.name,
            relPath: f.relPath,
            videoCount: f.totalCount,
            previewVideoIds: _videos
                .where(
                  (v) =>
                      v.inMyDrive &&
                      v.hasThumb &&
                      (v.parentId == f.id ||
                          v.relPath.startsWith('${f.relPath}/')),
                )
                .take(4)
                .map((v) => v.id)
                .toList(),
          ),
        )
        .toList();
  }

  DriveFolder? _findFolder(List<DriveFolder> nodes, String id) {
    for (final node in nodes) {
      if (node.id == id) return node;
      final hit = _findFolder(node.children, id);
      if (hit != null) return hit;
    }
    return null;
  }

  List<DriveFolder> _findFolderPath(List<DriveFolder> nodes, String id) {
    for (final node in nodes) {
      if (node.id == id) return <DriveFolder>[node];
      final childPath = _findFolderPath(node.children, id);
      if (childPath.isNotEmpty) {
        return <DriveFolder>[node, ...childPath];
      }
    }
    return const <DriveFolder>[];
  }

  @override
  Future<LibraryStats> getLibraryStats() async {
    final myDrive = _videos.where((v) => v.inMyDrive).length;
    final thumbsOk = _videos.where((v) => v.hasThumb).length;
    return LibraryStats(
      totalVideos: _videos.length,
      myDriveVideos: myDrive,
      sharedOnlyVideos: _videos.length - myDrive,
      thumbsOk: thumbsOk,
      thumbsFailed: 0,
      thumbsNone: _videos.length - thumbsOk,
      thumbFiles: thumbsOk,
      thumbDiskBytes: 148 * 1024 * 1024,
      lastSync: '2026-11-26T18:30:00Z',
    );
  }

  @override
  Future<void> markFileOpened(String videoId) async {
    markedOpenedIds.add(videoId);
    final idx = _videos.indexWhere((v) => v.id == videoId);
    if (idx != -1) {
      _videos[idx] = _videos[idx].copyWith(
        lastOpened: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
    }
  }

  @override
  Future<String?> resolveLocalFilePath(String relPath) async {
    if (!resolvePaths || relPath.isEmpty) return null;
    return '$mountDirPath/$relPath';
  }

  @override
  Stream<SyncStatus> get syncStatusStream => _syncController.stream;

  @override
  SyncStatus get currentSyncStatus => _currentSync;

  @override
  Future<bool> startSync({bool retryFailed = false}) async {
    startSyncCalls++;
    emitSyncStatus(
      const SyncStatus(
        running: true,
        phase: SyncPhase.downloading,
        message: 'Fetching 2 new thumbnails…',
        totalToFetch: 2,
        fetched: 1,
      ),
    );
    return true;
  }

  @override
  Stream<List<DownloadJob>> get downloadsStream => _downloadsController.stream;

  @override
  List<DownloadJob> get currentDownloads => List<DownloadJob>.of(_downloads);

  @override
  Future<DownloadJob> startDownload(DriveFile video) async {
    startedDownloadVideoIds.add(video.id);
    final job = DownloadJob(
      id: video.id,
      name: video.name,
      relPath: video.relPath,
      destPath: '/Users/marspater/Downloads/${video.name}',
      state: DownloadState.downloading,
      startedAt: DateTime(2026, 11, 26, 19),
      bytesTransferred: video.size ~/ 2,
      totalBytes: video.size,
      speedBytesPerSec: 42 * 1024 * 1024,
      etaSeconds: 18,
    );
    _downloads.removeWhere((d) => d.id == video.id);
    _downloads.add(job);
    _downloadsController.add(List<DownloadJob>.of(_downloads));
    return job;
  }

  /// One byte-progress tick for the running download [id].
  void emitDownloadProgress(String id, int bytes) {
    final i = _downloads.indexWhere((d) => d.id == id);
    final j = _downloads[i];
    _downloads[i] = DownloadJob(
      id: j.id,
      name: j.name,
      relPath: j.relPath,
      destPath: j.destPath,
      state: j.state,
      startedAt: j.startedAt,
      bytesTransferred: bytes,
      totalBytes: j.totalBytes,
      speedBytesPerSec: j.speedBytesPerSec,
      etaSeconds: j.etaSeconds,
    );
    _downloadsController.add(List<DownloadJob>.of(_downloads));
  }

  @override
  Future<DownloadJob> retryDownload(DriveFile video) async {
    retriedDownloadVideoIds.add(video.id);
    return startDownload(video);
  }

  @override
  Future<void> cancelDownload(String videoId) async {
    cancelledDownloadIds.add(videoId);
    final idx = _downloads.indexWhere((d) => d.id == videoId);
    if (idx != -1) {
      final job = _downloads[idx];
      _downloads[idx] = DownloadJob(
        id: job.id,
        name: job.name,
        relPath: job.relPath,
        destPath: job.destPath,
        state: DownloadState.cancelled,
        startedAt: job.startedAt,
        bytesTransferred: job.bytesTransferred,
        totalBytes: job.totalBytes,
      );
      _downloadsController.add(List<DownloadJob>.of(_downloads));
    }
  }

  @override
  void clearFinishedDownloads() {
    clearFinishedDownloadsCalls++;
    _downloads.removeWhere((d) => d.state != DownloadState.downloading);
    _downloadsController.add(List<DownloadJob>.of(_downloads));
  }

  @override
  Future<List<String>> getRecentSearches() async =>
      List<String>.of(_recentSearches);

  @override
  Future<void> saveRecentSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    _recentSearches.remove(trimmed);
    _recentSearches.insert(0, trimmed);
  }

  @override
  Future<void> clearRecentSearches() async {
    _recentSearches.clear();
  }

  @override
  Future<UiPreferences> getUiPreferences() async => _uiPreferences;

  @override
  Future<void> saveUiPreferences(UiPreferences prefs) async {
    _uiPreferences = prefs;
    savedUiPreferencesCalls.add(prefs);
  }

  @override
  Future<void> setFileStarred(String fileId, bool starred) async {
    setFileStarredCalls.add((fileId: fileId, starred: starred));
    final idx = _videos.indexWhere((v) => v.id == fileId);
    final prev = idx != -1 ? _videos[idx].starred : null;
    if (idx != -1) {
      _videos[idx] = _videos[idx].copyWith(starred: starred);
    }
    if (failSetFileStarred) {
      if (idx != -1 && prev != null) {
        _videos[idx] = _videos[idx].copyWith(starred: prev);
      }
      throw Exception('Simulated Drive star update failure');
    }
  }

  @override
  Future<List<TagItem>> getAllTags() async {
    final copy = List<TagItem>.of(_tags)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List<TagItem>.unmodifiable(copy);
  }

  @override
  Future<TagItem> createTag(String name, {String? color}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Tag name must not be empty.');
    }
    final normalizedColor =
        color != null && color.trim().isNotEmpty ? color.trim() : null;
    final idx = _tags.indexWhere(
      (t) => t.name.toLowerCase() == trimmed.toLowerCase(),
    );
    if (idx != -1) {
      final updated = _tags[idx].copyWith(
        color: normalizedColor ?? _tags[idx].color,
      );
      _tags[idx] = updated;
      return updated;
    }
    final created = TagItem(
      id: _nextTagId++,
      name: trimmed,
      color: normalizedColor,
    );
    _tags.add(created);
    return created;
  }

  @override
  Future<void> deleteTag(int id) async {
    final idx = _tags.indexWhere((t) => t.id == id);
    if (idx == -1) return;
    final tagName = _tags.removeAt(idx).name.toLowerCase();
    for (var i = 0; i < _videos.length; i++) {
      final v = _videos[i];
      if (v.tags.any((t) => t.toLowerCase() == tagName)) {
        _videos[i] = v.copyWith(
          tags: v.tags.where((t) => t.toLowerCase() != tagName).toList(),
        );
      }
    }
  }

  @override
  Future<void> setFilesTags(
    List<String> fileIds, {
    List<String> addTags = const <String>[],
    List<String> removeTags = const <String>[],
  }) async {
    setFilesTagsCalls.add((
      fileIds: List<String>.of(fileIds),
      addTags: List<String>.of(addTags),
      removeTags: List<String>.of(removeTags),
    ));
    final toAdd = <String>[];
    for (final raw in addTags) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      final tag = await createTag(trimmed);
      toAdd.add(tag.name);
    }
    final toRemoveLower = {
      for (final raw in removeTags)
        if (raw.trim().isNotEmpty) raw.trim().toLowerCase(),
    };
    final targetIds = fileIds.toSet();
    for (var i = 0; i < _videos.length; i++) {
      final v = _videos[i];
      if (!targetIds.contains(v.id)) continue;
      final next = <String>[
        for (final existing in v.tags)
          if (!toRemoveLower.contains(existing.toLowerCase())) existing,
      ];
      for (final added in toAdd) {
        if (!next.any((e) => e.toLowerCase() == added.toLowerCase())) {
          next.add(added);
        }
      }
      next.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      _videos[i] = v.copyWith(tags: next);
    }
  }

  @override
  Future<void> setFilesRating(List<String> fileIds, int rating) async {
    setFilesRatingCalls.add((
      fileIds: List<String>.of(fileIds),
      rating: rating,
    ));
    final clamped = rating.clamp(0, 5);
    final targetIds = fileIds.toSet();
    for (var i = 0; i < _videos.length; i++) {
      if (targetIds.contains(_videos[i].id)) {
        _videos[i] = _videos[i].copyWith(rating: clamped);
      }
    }
  }

  @override
  Future<void> setFilesColorLabel(
    List<String> fileIds,
    String? colorLabel,
  ) async {
    setFilesColorLabelCalls.add((
      fileIds: List<String>.of(fileIds),
      colorLabel: colorLabel,
    ));
    final normalized =
        colorLabel != null && colorLabel.trim().isNotEmpty
            ? colorLabel.trim()
            : null;
    final targetIds = fileIds.toSet();
    for (var i = 0; i < _videos.length; i++) {
      if (targetIds.contains(_videos[i].id)) {
        _videos[i] = normalized == null
            ? _videos[i].copyWith(clearColorLabel: true)
            : _videos[i].copyWith(colorLabel: normalized);
      }
    }
  }

  @override
  Future<List<SmartFolder>> getSmartFolders() async {
    final copy = List<SmartFolder>.of(_smartFolders)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List<SmartFolder>.unmodifiable(copy);
  }

  @override
  Future<SmartFolder> saveSmartFolder(SmartFolder folder) async {
    final trimmed = folder.name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        folder.name,
        'name',
        'Smart folder name must not be empty.',
      );
    }
    if (!folder.rules.isValidDepth) {
      throw ArgumentError('SmartFolderGroup supports at most 1 nesting level.');
    }
    if (folder.id == null) {
      final saved = folder.copyWith(
        id: _nextSmartFolderId++,
        name: trimmed,
        createdAt: folder.createdAt > 0
            ? folder.createdAt
            : DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      _smartFolders.add(saved);
      return saved;
    }
    final idx = _smartFolders.indexWhere((sf) => sf.id == folder.id);
    final saved = folder.copyWith(name: trimmed);
    if (idx != -1) {
      _smartFolders[idx] = saved;
    } else {
      _smartFolders.add(saved);
    }
    return saved;
  }

  @override
  Future<void> deleteSmartFolder(int id) async {
    _smartFolders.removeWhere((sf) => sf.id == id);
  }

  @override
  Map<String, Set<String>> siblingNamesExcluding(Set<String> ids) {
    final parents = {for (final f in _videos) if (ids.contains(f.id)) f.parentId};
    return {for (final parent in parents) parent ?? '': {
      for (final f in _videos) if (f.parentId == parent && !f.trashed && !ids.contains(f.id)) f.name,
      for (final f in _folders) if (f.parentId == parent && !ids.contains(f.id)) f.name,
    }};
  }

  @override
  Future<List<({String fileId, String newName})>> executeBulkRename(
    List<({String fileId, String newName})> renames,
  ) async {
    if (renames.isEmpty) {
      return const <({String fileId, String newName})>[];
    }
    if (failBulkRename) {
      throw const BulkRenameException('Simulated Drive bulk rename failure');
    }
    final filesById = <String, DriveFile>{
      for (final v in _videos) v.id: v,
    };
    final err = BulkRenameEngine.validateBatchRenames(renames, filesById);
    if (err != null) {
      throw BulkRenameException(err);
    }
    final inverse = <({String fileId, String newName})>[];
    for (final entry in renames) {
      final idx = _videos.indexWhere((v) => v.id == entry.fileId);
      if (idx == -1) {
        throw BulkRenameException('File not found: ${entry.fileId}');
      }
      final current = _videos[idx];
      if (current.name == entry.newName) continue;
      final sanitized = rcloneSanitizeName(entry.newName);
      final slash = current.relPath.lastIndexOf('/');
      final nextRel = !current.inMyDrive && current.relPath.isEmpty
          ? ''
          : (slash >= 0
                ? '${current.relPath.substring(0, slash)}/$sanitized'
                : sanitized);
      _videos[idx] = current.copyWith(
        name: entry.newName,
        relPath: nextRel,
      );
      inverse.add((fileId: entry.fileId, newName: current.name));
    }
    return inverse.reversed.toList();
  }

  @override
  Future<String?> getTabsSessionJson() async => _tabsSessionJson;

  @override
  Future<void> saveTabsSessionJson(String json) async {
    _tabsSessionJson = json;
    savedTabsSessionCalls.add(json);
  }

  @override
  Future<ExternalEditStatus?> checkExternalEdit(DriveFile file) async {
    checkedExternalEditIds.add(file.id);
    return _externalEditResults[file.id];
  }

  @override
  Future<DriveFile?> relinkLocalFile(String localPath) async {
    relinkedLocalPaths.add(localPath);
    final prefix = mountDirPath.endsWith('/') ? mountDirPath : '$mountDirPath/';
    if (localPath.startsWith(prefix)) {
      final rel = localPath.substring(prefix.length);
      for (final v in _videos) {
        if (v.relPath == rel) return v;
      }
    }
    return null;
  }

  @override
  Future<int> uploadLocalFiles(
    List<String> localPaths, {
    String targetFolderRelPath = '',
  }) async {
    uploadedFileBatches.add((
      localPaths: List<String>.of(localPaths),
      targetFolderRelPath: targetFolderRelPath,
    ));
    return localPaths.length;
  }

  @override
  Future<void> dispose() async {
    await _syncController.close();
    await _downloadsController.close();
  }

  static const List<DriveFolder> sampleFolders = <DriveFolder>[
    DriveFolder(
      id: 'folder_trips',
      name: 'Trips',
      parentId: 'root',
      relPath: 'Trips',
      directCount: 1,
      totalCount: 2,
      children: <DriveFolder>[
        DriveFolder(
          id: 'folder_kyoto',
          name: 'Kyoto 2026',
          parentId: 'folder_trips',
          relPath: 'Trips/Kyoto 2026',
          directCount: 1,
          totalCount: 1,
        ),
      ],
    ),
    DriveFolder(
      id: 'folder_studio',
      name: 'Studio Reels',
      parentId: 'root',
      relPath: 'Studio Reels',
      directCount: 1,
      totalCount: 1,
    ),
  ];

  static const List<DriveFile> sampleVideos = <DriveFile>[
    DriveFile(
      id: 'vid_root_4k',
      name: 'Alpine Sunrise 4K.mov',
      parentId: 'root',
      relPath: 'Alpine Sunrise 4K.mov',
      inMyDrive: true,
      mimeType: 'video/quicktime',
      size: 1610612736, // 1.5 GB
      modifiedTime: '2026-11-24T10:15:00Z',
      durationMs: 185000, // 3:05
      width: 3840,
      height: 2160,
      thumbStatus: 'ok',
      lastOpened: 1764100000,
    ),
    DriveFile(
      id: 'vid_root_portrait',
      name: 'Vertical Espresso Pour.mp4',
      parentId: 'root',
      relPath: 'Vertical Espresso Pour.mp4',
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: 94371840, // 90 MB
      modifiedTime: '2026-11-20T08:00:00Z',
      durationMs: 42000, // 0:42
      width: 1080,
      height: 1920,
      thumbStatus: 'ok',
      lastOpened: 0,
    ),
    DriveFile(
      id: 'vid_trips_main',
      name: 'Shinkansen Arrival.mp4',
      parentId: 'folder_trips',
      relPath: 'Trips/Shinkansen Arrival.mp4',
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: 450000000,
      modifiedTime: '2026-11-18T14:20:00Z',
      durationMs: 95000,
      width: 1920,
      height: 1080,
      thumbStatus: 'ok',
      lastOpened: 0,
    ),
    DriveFile(
      id: 'vid_kyoto_bamboo',
      name: 'Arashiyama Bamboo Grove.mov',
      parentId: 'folder_kyoto',
      relPath: 'Trips/Kyoto 2026/Arashiyama Bamboo Grove.mov',
      inMyDrive: true,
      mimeType: 'video/quicktime',
      size: 920000000,
      modifiedTime: '2026-11-19T06:45:00Z',
      durationMs: 240000,
      width: 3840,
      height: 2160,
      thumbStatus: 'ok',
      lastOpened: 0,
    ),
    DriveFile(
      id: 'vid_studio_reel',
      name: 'Product Launch Teaser.mp4',
      parentId: 'folder_studio',
      relPath: 'Studio Reels/Product Launch Teaser.mp4',
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: 210000000,
      modifiedTime: '2026-11-15T12:00:00Z',
      durationMs: 68000,
      width: 2560,
      height: 1440,
      thumbStatus: 'ok',
      lastOpened: 0,
    ),
    DriveFile(
      id: 'vid_shared_web',
      name: 'Shared Keynote Recording.mp4',
      parentId: null,
      relPath: '',
      inMyDrive: false,
      mimeType: 'video/mp4',
      size: 640000000,
      modifiedTime: '2026-11-22T17:30:00Z',
      durationMs: 3665000, // 1:01:05
      width: 1920,
      height: 1080,
      thumbStatus: 'ok',
      lastOpened: 0,
    ),
  ];
}

/// In-memory [FileOperationsService]: records each call as one line and
/// answers with a settled [OpResult]. Never touches a database or Drive.
class FakeFileOps extends ChangeNotifier implements FileOperationsService {
  final List<String> calls = <String>[];
  FileOpException? failNext;
  bool _canUndo = false;
  bool _canRedo = false;
  String? _latestBatch;
  @override
  String? get latestUndoBatchId => _canUndo ? _latestBatch : null;
  @override
  Map<String, Set<String>> siblingNamesExcluding(Set<String> ids) => {};
  @override
  Future<bool> undoBatchIfLatest(String batchId) async {
    if (latestUndoBatchId != batchId) return false;
    await undo();
    return true;
  }
  Set<String> pending = <String>{};
  int recoverCalls = 0;

  @override
  bool get canUndo => _canUndo;
  set canUndo(bool v) {
    _canUndo = v;
    notifyListeners();
  }

  @override
  bool get canRedo => _canRedo;
  set canRedo(bool v) {
    _canRedo = v;
    notifyListeners();
  }

  @override
  String? get undoLabel => _canUndo ? 'Rename' : null;
  @override
  String? get redoLabel => _canRedo ? 'Rename' : null;
  @override
  Set<String> get pendingIds => pending;

  Future<OpResult> _result(
    String call,
    int n, {
    List<String> newIds = const [],
  }) async {
    calls.add(call);
    final fail = failNext;
    if (fail != null) {
      failNext = null;
      throw fail;
    }
    _canUndo = true;
    _canRedo = false;
    _latestBatch = 'b${calls.length}';
    notifyListeners();
    return OpResult(
      batchId: 'b${calls.length}',
      applied: n,
      newIds: newIds,
      settled: Future<bool>.value(true),
    );
  }

  @override
  Future<OpResult> rename(String id, String name) =>
      _result('rename $id $name', 1);
  @override
  Future<OpResult> renameAll(Map<String, String> names) =>
      _result('renameAll $names', names.length);
  @override
  Future<OpResult> move(
    List<String> ids,
    String destFolderId, {
    ConflictResolver? onConflict,
  }) => _result('move ${ids.join(',')} $destFolderId', ids.length);
  @override
  Future<OpResult> copy(
    List<String> fileIds, {
    String? destFolderId,
    ConflictResolver? onConflict,
  }) => _result('copy ${fileIds.join(',')} $destFolderId', fileIds.length);
  @override
  Future<OpResult> trash(List<String> ids) =>
      _result('trash ${ids.join(',')}', ids.length);
  @override
  Future<OpResult> restore(List<String> ids) =>
      _result('restore ${ids.join(',')}', ids.length);
  @override
  Future<OpResult> star(List<String> ids, bool starred) =>
      _result('star ${ids.join(',')} $starred', ids.length);
  @override
  Future<OpResult> newFolder(
    String parentId, {
    String name = 'untitled folder',
  }) => _result('newFolder $parentId', 1, newIds: <String>['new_folder']);

  @override
  Future<void> undo() async {
    calls.add('undo');
    _canUndo = false;
    _canRedo = true;
    notifyListeners();
  }

  @override
  Future<void> redo() async {
    calls.add('redo');
    _canRedo = false;
    _canUndo = true;
    notifyListeners();
  }

  /// When set, recovery waits for it (an offline probe).
  Completer<void>? recoverGate;

  @override
  Future<void> recoverAtLaunch() async {
    recoverCalls++;
    await recoverGate?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// [UploadService] that records plans; [refusalText] answers [refusal].
class FakeUploads implements UploadService {
  String? refusalText;
  final List<(List<String>, String)> plans = <(List<String>, String)>[];
  final List<String> folderDownloads = <String>[];
  List<UploadPlaceholder> placeholderList = const <UploadPlaceholder>[];

  @override
  String? refusal(String destFolderId) => refusalText;

  @override
  Future<List<TaskRecord>> plan(
    List<String> localPaths,
    String destFolderId,
    UploadConflictResolver resolver,
  ) async {
    plans.add((localPaths, destFolderId));
    return <TaskRecord>[
      for (final path in localPaths)
        TaskRecord(
          kind: 'upload',
          key: 'upload:$destFolderId/$path',
          cls: TaskClass.transfer,
          createdAt: DateTime(2026),
          args: <String, Object?>{'name': path.split('/').last},
        ),
    ];
  }

  @override
  TaskRecord downloadFolder(SubfolderCard folder) {
    folderDownloads.add(folder.id);
    return TaskRecord(
      kind: 'download',
      key: 'download:${folder.id}',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
    );
  }

  @override
  List<UploadPlaceholder> placeholders(String destFolderId) => placeholderList;

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Sharing calls of [DriveApiClient], in memory.
class FakeShareDrive implements DriveApiClient {
  final Map<String, List<DrivePermission>> people =
      <String, List<DrivePermission>>{};
  final List<String> calls = <String>[];

  @override
  Future<List<DrivePermission>> permissions(String fileId) async =>
      List<DrivePermission>.of(people[fileId] ?? const <DrivePermission>[]);

  @override
  Future<String?> webViewLink(String fileId) async =>
      'https://drive.google.com/file/d/$fileId/view';

  @override
  Future<DrivePermission> addPermission(
    String fileId, {
    required String emailAddress,
    required String role,
    bool notify = true,
  }) async {
    calls.add('add $fileId $emailAddress $role $notify');
    final p = (
      id: 'p${calls.length}',
      type: 'user',
      role: role,
      emailAddress: emailAddress,
      displayName: null,
      domain: null,
      deleted: false,
    );
    people.putIfAbsent(fileId, () => <DrivePermission>[]).add(p);
    return p;
  }

  @override
  Future<void> removePermission(String fileId, String permissionId) async {
    calls.add('remove $fileId $permissionId');
    people[fileId]?.removeWhere((p) => p.id == permissionId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Records rc calls instead of using a socket (the allowlist is tested in
/// test/data/rc_client_test.dart).
class FakeRcClient extends RcloneRcClient {
  FakeRcClient() : super('/nonexistent/rc.sock');

  final List<(String, Map<String, Object?>)> calls =
      <(String, Map<String, Object?>)>[];
  RcException? failWith;

  /// Per-method replies; `isAvailable` answers [available].
  final Map<String, Map<String, dynamic>> replies =
      <String, Map<String, dynamic>>{};
  bool available = true;

  @override
  Future<bool> isAvailable({
    Duration within = const Duration(seconds: 1),
  }) async => available;

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
    Duration? timeout,
  ]) async {
    calls.add((method, params));
    if (failWith case final e?) throw e;
    return replies[method] ?? <String, dynamic>{};
  }
}
