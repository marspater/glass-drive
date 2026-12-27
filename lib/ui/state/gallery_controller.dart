import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../core/services/drive_library_service.dart';
import '../../core/tasks/task_models.dart';
import '../../data/bulk_rename_engine.dart';
import '../../data/drive_api_client.dart' show DrivePermission;
import '../../data/file_operations_service.dart';
import '../../core/models/smart_folder_rules.dart';
import '../../data/task_centre.dart';
import '../../data/transfer_runner.dart';
import '../../data/upload_service.dart';
import '../../data/video_stream_prewarmer.dart';
import '../theme/glass_tokens.dart';
import '../widgets/main_pane_header.dart' show HeaderModifiedFilter;
import 'app_state.dart';
import 'browser_state.dart';
import 'diagnostics_state.dart';
import 'file_selection.dart';
import 'tab_state.dart';

export 'app_state.dart';
export 'browser_state.dart';
export 'tab_state.dart';

/// Central controller for Glass Drive: a stable facade over [app] (one
/// [AppState]) and [browser] (the active [BrowserState], i.e. the active tab).
///
/// Every member delegates; browser members follow the active tab. Its own
/// notifications are a coarse "something on screen changed" signal: app
/// chrome, toasts, HUD visibility and the active browser (results, selection,
/// view options). Download byte-progress ticks, card width
/// ([BrowserState.cardMinWidth]) and upload placeholders
/// ([BrowserState.placeholders]) never reach it. New widgets should listen to
/// the narrow notifiers on [app] and [browser] instead.
class GalleryController extends ChangeNotifier {
  GalleryController({
    required DriveLibraryService libraryService,
    required HostPlatformBridge hostBridge,
    required MountController mountController,
    required TaskCentre taskCentre,
    TransferRunner? transfers,
    TransferRunner? uploadTransfers,
    Future<bool> Function()? rcRemountCheck,
    Future<bool> Function(RcloneBackendSettings)? remountCheck,
    FileServices? Function()? createFileServices,
    Future<List<String>> Function()? chooseUploadItems,
    Future<String?> Function()? chooseCustomThumbnailImage,
    ThemeMode? initialThemeMode,
    VideoStreamPrewarmer? videoPrewarmer,
  }) : app = AppState(
         libraryService: libraryService,
         hostBridge: hostBridge,
         mountController: mountController,
         taskCentre: taskCentre,
         transfers: transfers,
         uploadTransfers: uploadTransfers,
         rcRemountCheck: rcRemountCheck,
         remountCheck: remountCheck,
         createFileServices: createFileServices,
         chooseUploadItems: chooseUploadItems,
         chooseCustomThumbnailImage: chooseCustomThumbnailImage,
         initialThemeMode: initialThemeMode,
         videoPrewarmer: videoPrewarmer,
       ) {
    app.addListener(_notify);
    app.toasts.addListener(_notify);
    app.hudVisible.addListener(_notify);
    app.activeBrowser.addListener(_onActiveBrowserChanged);
    _watch(_watched = browser);
  }

  /// App-wide state.
  final AppState app;

  /// The active browser (tab).
  BrowserState get browser => app.activeBrowser.value;

  late BrowserState _watched;
  bool _disposed = false;

  void _watch(BrowserState b) => b.addListener(_notify);

  void _unwatch(BrowserState b) => b.removeListener(_notify);

  void _onActiveBrowserChanged() {
    _unwatch(_watched);
    _watch(_watched = browser);
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  DriveLibraryService get libraryService => app.libraryService;
  HostPlatformBridge get hostBridge => app.hostBridge;
  MountController get mountController => app.mountController;

  /// Downloads (and later all background work) run here.
  TaskCentre get taskCentre => app.taskCentre;

  /// Source of byte-level progress for running downloads.
  TransferRunner? get transfers => app.transfers;

  /// Source of byte-level progress for running uploads.
  TransferRunner? get uploadTransfers => app.uploadTransfers;

  /// Called once after migrations, before any user action. Null (tests with
  /// an injected library) leaves file operations unavailable.
  FileServices? Function()? get createFileServices => app.createFileServices;

  /// Selected folders and files of the active browser, by id, in display
  /// order.
  FileSelection get selection => browser.selection;

  /// The shell fills this with its conflict dialog.
  ConflictPrompt? get conflictPrompt => app.conflictPrompt;
  set conflictPrompt(ConflictPrompt? value) => app.conflictPrompt = value;

  /// True when rc is unreachable and the deployed mount script lacks `--rc`.
  Future<bool> Function()? get rcRemountCheck => app.rcRemountCheck;

  DiagnosticsSource? get diagnostics => app.diagnostics;
  set diagnostics(DiagnosticsSource? value) => app.diagnostics = value;

  static const double minCardWidth = BrowserState.minCardWidth;
  static const double maxCardWidth = BrowserState.maxCardWidth;
  static const double defaultCardWidth = BrowserState.defaultCardWidth;
  static const double minSidebarWidth = AppState.minSidebarWidth;
  static const double maxSidebarWidth = AppState.maxSidebarWidth;
  static const double defaultSidebarWidth = AppState.defaultSidebarWidth;
  static const double minPreviewPanelWidth = AppState.minPreviewPanelWidth;
  static const double maxPreviewPanelWidth = AppState.maxPreviewPanelWidth;
  static const double defaultPreviewPanelWidth =
      AppState.defaultPreviewPanelWidth;
  static const int maxClosedTabsHistory = AppState.maxClosedTabsHistory;
  static const Duration searchDebounceDuration =
      BrowserState.searchDebounceDuration;
  static const Duration syncAutoDismissDuration =
      AppState.syncAutoDismissDuration;

  /// Dedicated Display P3 accent notifier — consumed ONLY at the `MaterialApp`
  /// root so selection, search, scroll, or sync updates never rebuild themes.
  ValueNotifier<Color> get accentColorNotifier => app.accentColorNotifier;

  /// Dedicated appearance mode notifier consumed at the `MaterialApp` root.
  ValueNotifier<ThemeMode> get themeModeNotifier => app.themeModeNotifier;

  Color get accentColor => app.accentColor;
  ThemeMode get themeMode => app.themeMode;
  double get sidebarWidth => app.sidebarWidth;
  bool get sidebarCollapsed => app.sidebarCollapsed;
  bool get previewPanelOpen => app.previewPanelOpen;
  double get previewPanelWidth => app.previewPanelWidth;
  UiPreferences get uiPreferences => app.uiPreferences;
  bool get isAppInBackground => app.isAppInBackground;
  FolderTreeResult? get folderTree => app.folderTree;
  Set<String> get expandedFolderIds => app.expandedFolderIds;
  List<BrowserTabState> get tabs => app.tabs;
  int get activeTabIndex => app.activeTabIndex;
  BrowserTabState get activeTab => app.activeTab;
  bool get canReopenClosedTab => app.canReopenClosedTab;
  FileQuery get query => browser.query;
  FileQueryResult? get queryResult => browser.queryResult;
  LibraryStats? get stats => app.stats;
  MountStatus? get mountStatus => app.mountStatus;
  SyncStatus get syncStatus => app.syncStatus;
  List<DownloadJob> get downloads => app.downloads;
  bool get rcRemountNeeded => app.rcRemountNeeded;
  RcloneBackendSettings get backendSettings => app.backendSettings;
  List<String> get availableRemotes => app.availableRemotes;
  String get recentMountLogs => app.recentMountLogs;
  MountApplyResult? get lastApplyResult => app.lastApplyResult;
  List<String> get recentSearches => app.recentSearches;
  List<TagItem> get allTags => app.allTags;
  List<SmartFolder> get smartFolders => app.smartFolders;
  int? get selectedSmartFolderId => browser.query.smartFolderId;
  bool get foldersFirst => browser.query.foldersFirst;
  bool get canUndoBulkRename => app.canUndoBulkRename;
  bool get searchPopoverOpen => browser.searchPopoverOpen;
  double get cardMinWidth => browser.cardMinWidth.value;

  /// Display density of grid cards and list rows.
  ValueNotifier<GlassDensity> get density => app.density;

  /// Shim over [selection]'s focus: its index in [videos], if it is a file.
  int? get selectedVideoIndex => browser.selectedVideoIndex;
  Set<int> get selectedIndices => browser.selectedIndices;
  bool isIndexSelected(int index) => browser.isIndexSelected(index);
  bool get canGoBack => browser.canGoBack;
  bool get canGoForward => browser.canGoForward;
  bool get canGoToEnclosingFolder => browser.canGoToEnclosingFolder;

  int get gridCrossAxisCount => browser.gridCrossAxisCount;
  bool get isInitializing => app.isInitializing;
  bool get isLoadingVideos => browser.isLoadingVideos;
  bool get isLoadingLogs => app.isLoadingLogs;
  bool get isMountBusy => app.isMountBusy;
  bool get isClearingCache => app.isClearingCache;
  bool get isClearingThumbCache => app.isClearingThumbCache;
  bool get isUpdatingHost => app.isUpdatingHost;
  bool get isApplyingSettings => app.isApplyingSettings;
  bool get isResettingSettings => app.isResettingSettings;
  bool get settingsOpen => app.settingsOpen;

  WorkspaceSection get activeSection => app.activeSection;
  DriveStorageQuota? get driveQuota => app.driveQuota;
  DuplicateScanResult? get duplicateScan => app.duplicateScan;
  bool get isLoadingDuplicates => app.isLoadingDuplicates;
  bool get duplicatesLoadFailed => app.duplicatesLoadFailed;
  Set<String> get hashCheckQueuedGroupIds => app.hashCheckQueuedGroupIds;
  StorageAnalyticsReport? get storageAnalytics => app.storageAnalytics;
  List<StorageSnapshot> get storageSnapshots => app.storageSnapshots;
  bool get isLoadingAnalytics => app.isLoadingAnalytics;
  bool get analyticsLoadFailed => app.analyticsLoadFailed;
  CleanupReport? get cleanupReport => app.cleanupReport;
  bool get isLoadingCleanup => app.isLoadingCleanup;
  bool get cleanupLoadFailed => app.cleanupLoadFailed;
  String? get loadError => app.initError ?? browser.loadError ?? app.loadError;
  List<GalleryToast> get toasts => app.toasts.value;

  FileOperationsService? get fileOps => app.fileOps;
  UploadService? get uploads => app.uploads;
  GalleryViewMode get viewMode => browser.viewMode;
  FileKindFilter get kindFilter => browser.kindFilter;
  HeaderModifiedFilter get addedFilter => browser.addedFilter;
  DurationFilter get durationFilter => browser.durationFilter;
  QualityFilter get qualityFilter => browser.qualityFilter;
  HeaderModifiedFilter get modifiedFilter => browser.modifiedFilter;

  /// The docked details panel shows while something is selected, unless the
  /// user closed it ([closeDetails]); [showDetails] opens it again.
  bool get detailsOpen => browser.detailsOpen;
  bool get detailsPinned => browser.detailsPinned;
  bool get fixThumbnails => app.fixThumbnails;
  void setFixThumbnails(bool on) => app.setFixThumbnails(on);
  bool get useGenericFolderArt => app.useGenericFolderArt;
  void setUseGenericFolderArt(bool on) => app.setUseGenericFolderArt(on);
  Set<String> get genericArtFolderIds => app.genericArtFolderIds.value;
  bool folderUsesGenericArt(String folderId) =>
      app.folderUsesGenericArt(folderId);
  void toggleFolderGenericArt(String folderId, {String? folderName}) =>
      app.toggleFolderGenericArt(folderId, folderName: folderName);

  bool get canUndo => app.canUndo;
  bool get canRedo => app.canRedo;
  String? get undoLabel => app.undoLabel;
  String? get redoLabel => app.redoLabel;

  /// Ids whose changes are not on Drive yet ("Saving…").
  Set<String> get pendingIds => app.pendingIds;

  /// Selected ids in display order (folders first).
  List<String> get selectedIds => browser.selectedIds;

  List<SubfolderCard> get selectedFolders => browser.selectedFolders;

  List<DriveFile> get selectedFiles => browser.selectedFiles;

  /// The folder being browsed (Home or All files, not searching), which is
  /// where uploads, new folders and pastes go. Null elsewhere.
  String? get currentFolderId => browser.currentFolderId;

  /// Why Upload is disabled here, or null when it is allowed.
  String? get uploadRefusal => app.uploadRefusal;

  /// Why New Folder is disabled here, or null when it is allowed.
  String? get newFolderRefusal => app.newFolderRefusal;

  /// True once file services are attached: remote and config path are fixed.
  bool get backendIdentityLocked => app.backendIdentityLocked;

  /// Whether [folderId] already holds [name] (any case), uploads included.
  bool nameTaken(String folderId, String name) => app.nameTaken(folderId, name);

  /// The parent folder of each item; null when it can't be told.
  Set<String?> parentFolderIdsOf(
    List<DriveFile> files,
    List<SubfolderCard> folders,
  ) => app.parentFolderIdsOf(files, folders);

  /// Byte progress of a running download or upload task.
  TransferProgress? progressOf(TaskRecord t) => app.progressOf(t);

  /// Progress of the whole transfer queue; see [AppState].
  double? get overallTransferProgress => app.overallTransferProgress;

  static bool isTransferTask(TaskRecord t) => AppState.isTransferTask(t);

  /// The id a transfer row goes by: the Drive id for downloads (file or
  /// folder); uploads have none yet, so `upload_<task id>`.
  static String transferKey(TaskRecord t) => AppState.transferKey(t);

  List<DriveFile> get videos => browser.videos;
  List<SubfolderCard> get subfolders => browser.subfolders;
  List<BreadcrumbItem> get breadcrumbs => browser.breadcrumbs;
  List<String> get matchedTerms => browser.matchedTerms;
  int get queryElapsedMs => browser.queryElapsedMs;

  /// Shim over [selection]'s focus, when it is a file.
  DriveFile? get selectedVideo => browser.selectedVideo;

  String get oauthReconnectCommand => app.oauthReconnectCommand;
  bool get hasOauthExpiredError => app.hasOauthExpiredError;
  bool get hasActionableRecoveryBanner => app.hasActionableRecoveryBanner;
  bool get showSyncInHud => app.showSyncInHud;
  bool get showHud => app.showHud;

  Future<void> initialize() => app.initialize();
  Future<void> refreshAllAfterSync() => app.refreshAllAfterSync();
  Future<void> refreshFolderTree() => app.refreshFolderTree();
  Future<void> refreshStats() => app.refreshStats();
  Future<void> refreshMountStatus() => app.refreshMountStatus();
  Future<void> loadBackendSettings() => app.loadBackendSettings();

  Future<void> refreshAvailableRemotes({
    String? rcloneBinaryPath,
    String? rcloneConfigPath,
  }) => app.refreshAvailableRemotes(
    rcloneBinaryPath: rcloneBinaryPath,
    rcloneConfigPath: rcloneConfigPath,
  );

  Future<void> refreshRecentMountLogs({int maxLines = 40}) =>
      app.refreshRecentMountLogs(maxLines: maxLines);

  Future<void> loadRecentSearches() => app.loadRecentSearches();
  Future<void> commitSearchToHistory(String raw) =>
      app.commitSearchToHistory(raw);
  Future<void> clearRecentSearches() => app.clearRecentSearches();

  void selectScope(LibraryScope scope) {
    app.selectWorkspaceSection(WorkspaceSection.browser);
    browser.selectScope(scope);
  }

  /// Opens [folderId]; All files keeps browsing every type, anything else
  /// browses Home.
  void navigateToFolder(String folderId) {
    app.selectWorkspaceSection(WorkspaceSection.browser);
    browser.navigateToFolder(folderId);
  }

  void selectWorkspaceSection(WorkspaceSection section) =>
      app.selectWorkspaceSection(section);

  Future<void> refreshDriveQuota({bool forceRefresh = false}) =>
      app.refreshDriveQuota(forceRefresh: forceRefresh);
  Future<void> loadDuplicates({bool notifyOnComplete = false}) =>
      app.loadDuplicates(notifyOnComplete: notifyOnComplete);
  Future<void> queueDuplicateHashCheck(DuplicateGroup group) =>
      app.queueDuplicateHashCheck(group);
  Future<void> loadStorageAnalytics({bool notifyOnComplete = false}) =>
      app.loadStorageAnalytics(notifyOnComplete: notifyOnComplete);
  Future<void> loadCleanupAssistant({bool notifyOnComplete = false}) =>
      app.loadCleanupAssistant(notifyOnComplete: notifyOnComplete);
  Future<void> clearThumbnailCache({bool orphanedOnly = false}) =>
      app.clearThumbnailCache(orphanedOnly: orphanedOnly);
  Future<void> fixThumbnailsFor(List<String> ids) => app.fixThumbnailsFor(ids);
  Future<ThumbnailScoreInfo?> getThumbnailScore(String fileId) =>
      app.getThumbnailScore(fileId);
  Future<List<ThumbnailCandidate>> extractThumbnailCandidates(
    String fileId, {
    bool Function()? isCancelled,
  }) => app.extractThumbnailCandidates(fileId, isCancelled: isCancelled);
  Future<ThumbnailCandidate?> extractThumbnailAt(
    String fileId,
    int timestampMs,
  ) => app.extractThumbnailAt(fileId, timestampMs);
  Future<String?> pickCustomThumbnailImage() => app.pickCustomThumbnailImage();
  Future<bool> setCustomThumbnail(
    String fileId, {
    String? sourceImagePath,
    int? timestampMs,
  }) => app.setCustomThumbnail(
    fileId,
    sourceImagePath: sourceImagePath,
    timestampMs: timestampMs,
  );

  /// Browser navigation leaves Duplicates, Analytics or Cleanup.
  void _showBrowser() => app.selectWorkspaceSection(WorkspaceSection.browser);

  void goBack() {
    _showBrowser();
    browser.goBack();
  }

  void goForward() {
    _showBrowser();
    browser.goForward();
  }

  void goToEnclosingFolder() {
    _showBrowser();
    browser.goToEnclosingFolder();
  }

  void toggleFolderExpanded(String folderId) =>
      app.toggleFolderExpanded(folderId);

  Future<void> setThemeMode(ThemeMode mode) => app.setThemeMode(mode);
  void setSidebarWidth(double width) => app.setSidebarWidth(width);
  void setSidebarCollapsed(bool collapsed) =>
      app.setSidebarCollapsed(collapsed);

  /// Collapses or restores the sidebar for the window, without overwriting the
  /// user's stored preference: the auto rule is transient by design.
  void setSidebarCollapsedTransient(bool collapsed) =>
      app.setSidebarCollapsed(collapsed, persist: false);
  void toggleSidebarCollapsed() => app.toggleSidebarCollapsed();
  bool get storageCollapsed => app.storageCollapsed;
  void toggleStorageCollapsed() => app.toggleStorageCollapsed();
  bool get storageSectionCollapsed => app.storageSectionCollapsed;
  void toggleStorageSectionCollapsed() => app.toggleStorageSectionCollapsed();
  bool get smartFoldersCollapsed => app.smartFoldersCollapsed;
  void toggleSmartFoldersCollapsed() => app.toggleSmartFoldersCollapsed();
  void setPreviewPanelOpen(bool open) => app.setPreviewPanelOpen(open);
  void togglePreviewPanel() => app.togglePreviewPanel();
  void setPreviewPanelWidth(double width) => app.setPreviewPanelWidth(width);

  void newTab({FileQuery? initialQuery}) {
    _showBrowser();
    app.newTab(initialQuery: initialQuery);
  }

  void closeTab(int index) => app.closeTab(index);
  Future<void> closeWindow() => app.closeWindow();
  void duplicateTab(int index) {
    _showBrowser();
    app.duplicateTab(index);
  }

  void selectTab(int index) {
    _showBrowser();
    app.selectTab(index);
  }

  void selectLastTab() {
    _showBrowser();
    app.selectLastTab();
  }

  void reorderTab(int oldIndex, int newIndex) =>
      app.reorderTab(oldIndex, newIndex);

  void moveActiveTab(int delta) => app.moveActiveTab(delta);

  void dismissIssueToasts() => app.dismissIssues();

  /// Writes the redacted diagnostics report straight from the Help menu, the
  /// same file the Diagnostics panel exports after its confirmation.
  Future<void> exportDiagnostics() async {
    final state = DiagnosticsState(this);
    try {
      await state.ready;
      await state.export();
    } finally {
      state.dispose();
    }
  }

  void reopenClosedTab() {
    _showBrowser();
    app.reopenClosedTab();
  }

  void saveActiveScrollOffset(double offset, {String? forViewKey}) =>
      browser.saveActiveScrollOffset(offset, forViewKey: forViewKey);

  void selectSmartFolder(SmartFolder folder) {
    _showBrowser();
    browser.selectSmartFolder(folder);
  }

  Future<void> refreshTags() => app.refreshTags();
  Future<void> refreshSmartFolders() => app.refreshSmartFolders();
  Future<SmartFolder?> saveSmartFolder(SmartFolder folder) =>
      app.saveSmartFolder(folder);
  Future<bool> deleteSmartFolder(int id) => app.deleteSmartFolder(id);
  Future<void> toggleStar(DriveFile file) => app.toggleStar(file);
  Future<void> setRating(List<DriveFile> files, int rating) =>
      app.setRating(files, rating);
  Future<void> setColorLabel(List<DriveFile> files, String? colorLabel) =>
      app.setColorLabel(files, colorLabel);
  Future<void> addTagToFiles(List<DriveFile> files, String tagName) =>
      app.addTagToFiles(files, tagName);
  Future<void> removeTagFromFiles(List<DriveFile> files, String tagName) =>
      app.removeTagFromFiles(files, tagName);
  Future<Map<String, Set<String>>> loadSiblingNames(List<DriveFile> files) =>
      app.loadSiblingNames(files);
  List<BulkRenamePreviewItem> previewBulkRename(
    List<DriveFile> files,
    BulkRenameRule rule,
    Map<String, Set<String>> siblingNames,
  ) => app.previewBulkRename(files, rule, siblingNames);
  Future<bool> executeBulkRename(
    List<({String fileId, String newName})> renames,
  ) => app.executeBulkRename(renames);
  Future<bool> undoLastBulkRename() => app.undoLastBulkRename();

  void setFoldersFirst(bool value) => browser.setFoldersFirst(value);
  void toggleFoldersFirst() => browser.toggleFoldersFirst();
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      app.didChangeAppLifecycleState(state);

  void openSearchPopover() => browser.openSearchPopover();
  void closeSearchPopover() => browser.closeSearchPopover();
  // Search results show in the browser, whatever section is up.
  void setSearchQueryDebounced(String value) {
    _showBrowser();
    browser.setSearchQueryDebounced(value);
  }

  void setSearchQueryImmediate(String value, {bool saveHistory = false}) {
    _showBrowser();
    browser.setSearchQueryImmediate(value, saveHistory: saveHistory);
  }

  void setSearchAllDrive(bool allDrive) => browser.setSearchAllDrive(allDrive);
  void clearSearchImmediately() => browser.clearSearchImmediately();
  void setRecursive(bool recursive) => browser.setRecursive(recursive);
  void toggleRecursive() => browser.toggleRecursive();
  void setSort(VideoSort sort) => browser.setSort(sort);
  void setCardMinWidth(double width) => browser.setCardMinWidth(width);
  void adjustCardMinWidth(double delta) => browser.adjustCardMinWidth(delta);
  void updateGridCrossAxisCount(int count) =>
      browser.updateGridCrossAxisCount(count);
  void updateFolderCrossAxisCount(int count) =>
      browser.updateFolderCrossAxisCount(count);

  /// Shim: selects the file at [index] in [videos], or clears on null.
  void selectVideoIndex(int? index) => browser.selectVideoIndex(index);
  void toggleVideoSelection(int index) => browser.toggleVideoSelection(index);
  void selectVideoRangeTo(int index) => browser.selectVideoRangeTo(index);

  /// Arrow keys. [extend] (Shift) grows the selection from the anchor.
  void moveSelection({
    required int deltaRow,
    required int deltaCol,
    bool extend = false,
  }) => browser.moveSelection(
    deltaRow: deltaRow,
    deltaCol: deltaCol,
    extend: extend,
  );

  /// A click on [id]: [extend] is Shift (range from the anchor), [toggle] is
  /// Cmd; both together add the range to the selection.
  void selectItem(String id, {bool extend = false, bool toggle = false}) =>
      browser.selectItem(id, extend: extend, toggle: toggle);

  void selectAll() => browser.selectAll();
  void clearSelection() => browser.clearSelection();
  void showDetails() => browser.showDetails();
  void closeDetails() => browser.closeDetails();
  void setViewMode(GalleryViewMode mode) => browser.setViewMode(mode);
  void toggleViewMode() => browser.toggleViewMode();
  void setDensity(GlassDensity value) => app.setDensity(value);

  /// The header's Type chip.
  void setKindFilter(FileKindFilter kind) => browser.setKindFilter(kind);

  /// The header's Modified chip; [now] is a clock override for tests.
  void setModifiedFilter(HeaderModifiedFilter filter, {DateTime? now}) =>
      browser.setModifiedFilter(filter, now: now);

  /// The header's Added chip; [now] is a clock override for tests.
  void setAddedFilter(HeaderModifiedFilter filter, {DateTime? now}) =>
      browser.setAddedFilter(filter, now: now);
  void setDurationFilter(DurationFilter filter) =>
      browser.setDurationFilter(filter);
  void setQualityFilter(QualityFilter filter) =>
      browser.setQualityFilter(filter);

  static DateTime? modifiedAfterFor(HeaderModifiedFilter f, DateTime now) =>
      BrowserState.modifiedAfterFor(f, now);

  Future<void> triggerSync({bool retryFailed = false}) =>
      app.triggerSync(retryFailed: retryFailed);
  void dismissSyncBanner() => app.dismissSyncBanner();
  void dismissSyncRecoveryBanner() => app.dismissSyncRecoveryBanner();
  Future<void> copyOauthCommand() => app.copyOauthCommand();
  Future<void> openOauthRecoveryTerminal() => app.openOauthRecoveryTerminal();
  Future<void> playVideo(DriveFile video) => app.playVideo(video);

  /// Opens any file: videos play, local files Quick Look, the rest go to Drive web.
  Future<void> openFile(DriveFile file) => app.openFile(file);

  Future<void> quickLookVideo(DriveFile video) => app.quickLookVideo(video);
  Future<void> quickLookSelection() => app.quickLookSelection();
  Future<List<OpenWithApp>> getOpenWithApps(
    DriveFile file, {
    bool wait = true,
  }) => app.getOpenWithApps(file, wait: wait);
  Future<bool> openWithApp(DriveFile file, String appPath) =>
      app.openWithApp(file, appPath);
  Future<bool> startFileDrag(List<DriveFile> files) => app.startFileDrag(files);
  Future<bool> copySelectedFilesToPasteboard() =>
      app.copySelectedFilesToPasteboard();
  Future<bool> pasteFilesFromPasteboard() => app.pasteFilesFromPasteboard();
  Future<void> handleDroppedFiles(List<String> paths, {bool move = false}) =>
      app.handleDroppedFiles(paths, move: move);
  Future<String?> pickDownloadDirectory() => app.pickDownloadDirectory();
  Future<ExternalEditStatus?> checkExternalEdit(DriveFile file) =>
      app.checkExternalEdit(file);
  Future<DriveFile?> relinkLocalFile(String localPath) =>
      app.relinkLocalFile(localPath);
  Future<void> checkPendingExternalEdits() => app.checkPendingExternalEdits();
  Future<void> revealVideoInFinder(DriveFile video) =>
      app.revealVideoInFinder(video);
  Future<void> copyVideoPath(DriveFile video) => app.copyVideoPath(video);
  Future<void> openInDriveWeb(DriveFile video) => app.openInDriveWeb(video);
  Future<void> startDownload(DriveFile video) => app.startDownload(video);
  Future<void> downloadFiles(List<DriveFile> files) => app.downloadFiles(files);
  Future<void> retryDownload(DownloadJob job) => app.retryDownload(job);
  Future<void> cancelDownload(String videoId) => app.cancelDownload(videoId);
  void clearFinishedTasks() => app.clearFinishedTasks();
  Future<({int resolved, int requeued, int retried})> autoFixTasks() =>
      app.autoFixTasks();
  void dismissHud() => app.dismissHud();
  bool isHudDismissed(TaskRecord t) => app.isHudDismissed(t);
  Future<void> refreshRcRemountNotice() => app.refreshRcRemountNotice();
  Future<void> revealDownloadInFinder(DownloadJob job) =>
      app.revealDownloadInFinder(job);
  void openSettings() => app.openSettings();
  void closeSettings() => app.closeSettings();
  void toggleSettings() => app.toggleSettings();

  /// Selects [file] and shows it in the docked details panel (the Quick Look
  /// fallback for web-only or offline files).
  void openInspector(DriveFile file) => app.openInspector(file);

  /// Shows [folder] in the docked details panel (hiding Preview & Organize if
  /// currently open).
  void openFolderInspector(SubfolderCard folder) =>
      app.openFolderInspector(folder);

  /// Opens [folderId] in a newly created browser tab.
  void openFolderInNewTab(String folderId) => app.openFolderInNewTab(folderId);

  /// Sidebar folder explicitly opened in Get Info when not part of the current
  /// directory's visible selection.
  SubfolderCard? get inspectedFolderOverride => browser.inspectedFolderOverride;

  Future<void> startOrRestartMount() => app.startOrRestartMount();
  Future<void> ejectMount() => app.ejectMount();
  Future<bool> clearVfsStreamingCache() => app.clearVfsStreamingCache();
  Future<MountApplyResult?> applyBackendSettingsAndRemount(
    RcloneBackendSettings settings,
  ) => app.applyBackendSettingsAndRemount(settings);
  bool settingsNeedRemount(RcloneBackendSettings next) =>
      app.settingsNeedRemount(next);
  Future<RcloneBackendSettings?> resetBackendSettingsToDefaults() =>
      app.resetBackendSettingsToDefaults();
  Future<bool> updateMountHost(String newHost) => app.updateMountHost(newHost);

  // ---- file operations (Phase 5 binds menus, shortcuts and drag to these) ----

  Future<OpResult?> renameItem(String id, String name) =>
      app.renameItem(id, name);

  Future<OpResult?> moveItems(List<String> ids, String destFolderId) =>
      app.moveItems(ids, destFolderId);

  /// Files only: Drive cannot copy folders.
  Future<OpResult?> copyItems(List<String> fileIds, {String? destFolderId}) =>
      app.copyItems(fileIds, destFolderId: destFolderId);

  /// Moves to the Drive Trash. Nothing is ever deleted permanently.
  Future<OpResult?> trashItems(List<String> ids) => app.trashItems(ids);

  Future<OpResult?> trashTransientArtifacts(List<String> ids) =>
      app.trashTransientArtifacts(ids);
  Future<bool> trashConfirmedDuplicates(List<String> ids) =>
      app.trashConfirmedDuplicates(ids);
  Future<void> trashEmptyFolders(List<String> ids) =>
      app.trashEmptyFolders(ids);

  Future<OpResult?> restoreItems(List<String> ids) => app.restoreItems(ids);

  /// Creates a folder in [parentId] (default: the folder shown) and selects
  /// it once the view refreshes.
  Future<OpResult?> newFolder({
    String? parentId,
    String name = 'untitled folder',
  }) => app.newFolder(parentId: parentId, name: name);

  /// Selects [id] and opens the details panel.
  void showItemDetails(String id) => browser.showItemDetails(id);

  Future<void> undo() => app.undo();
  Future<void> redo() => app.redo();

  /// Download for a selected file or folder.
  Future<void> downloadItem(String id) => app.downloadItem(id);

  Future<void> downloadFolder(SubfolderCard folder) =>
      app.downloadFolder(folder);

  /// Uploads [paths] (default: asks with the open panel) into [destFolderId]
  /// (default: the folder shown). Refused per [UploadService.refusal].
  Future<void> uploadItems({List<String>? paths, String? destFolderId}) =>
      app.uploadItems(paths: paths, destFolderId: destFolderId);

  /// The file-ops resolver: asks [conflictPrompt], keeps both without one.
  Future<ConflictResolution?> resolveConflict(NameConflict c) =>
      app.resolveConflict(c);

  /// The upload resolver, through the same prompt.
  Future<UploadConflictResolution?> resolveUploadConflict(
    UploadConflict c,
    String destFolderId,
  ) => app.resolveUploadConflict(c, destFolderId);

  // ---- sharing ----

  bool get canShare => app.canShare;

  Future<List<DrivePermission>> sharePermissions(String id) =>
      app.sharePermissions(id);

  Future<String?> shareLink(String id) => app.shareLink(id);

  /// [role] is Drive's: reader, commenter or writer.
  Future<bool> addSharePermission(
    String id, {
    required String email,
    required String role,
    bool notify = true,
  }) => app.addSharePermission(id, email: email, role: role, notify: notify);

  Future<bool> removeSharePermission(String id, String permissionId) =>
      app.removeSharePermission(id, permissionId);

  Future<void> copyShareLink(String url) => app.copyShareLink(url);

  /// Returns the toast's id. With [actionLabel] the toast stays longer.
  int showToast(
    String message, {
    bool isError = false,
    ToastSeverity? severity,
    String? actionLabel,
    VoidCallback? onAction,
  }) => app.showToast(
    message,
    isError: isError,
    severity: severity,
    actionLabel: actionLabel,
    onAction: onAction,
  );

  void dismissToast(int id) => app.dismissToast(id);

  /// The toast's action button: runs it and dismisses the toast.
  void runToastAction(int id) => app.runToastAction(id);

  @override
  void dispose() {
    _disposed = true;
    _unwatch(_watched);
    app.removeListener(_notify);
    app.toasts.removeListener(_notify);
    app.hudVisible.removeListener(_notify);
    app.activeBrowser.removeListener(_onActiveBrowserChanged);
    app.dispose();
    super.dispose();
  }
}
