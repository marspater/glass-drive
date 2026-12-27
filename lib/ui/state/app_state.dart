import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';

import '../../core/perf/span_probe.dart';

import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/models/drive_models.dart';
import '../../core/perf/perf_marks.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../core/platform/macos_mount_controller.dart'
    show MacosMountController;
import '../../core/platform/open_panel.dart' as open_panel;
import '../../core/services/drive_library_service.dart';
import '../../core/tasks/task_models.dart';
import '../../data/bulk_rename_engine.dart';
import '../../data/drive_api_client.dart';
import '../../data/file_operations_service.dart';
import '../../data/operation_journal.dart' show OpExecutionError;
import '../../data/network_watch.dart' show NetworkWatch;
import '../../core/platform/rclone_rc_client.dart'
    show RcException, RcloneRcClient;
import '../../core/models/smart_folder_rules.dart';
import '../../data/task_centre.dart';
import '../../data/thumbnail_fetcher.dart';
import '../../data/thumbnail_quality_runner.dart'
    show
        thumbFixKept,
        thumbFixOffline,
        thumbFixReplaced,
        thumbFixUnreadable,
        thumbQualityKind;
import '../../data/transfer_runner.dart';
import '../../data/upload_service.dart';
import '../../data/video_stream_prewarmer.dart';
import '../theme/drive_glass_theme.dart';
import '../widgets/conflict_dialog.dart' show ConflictDialogAction;
import '../widgets/thumbnail_image.dart';
import 'browser_state.dart';
import 'tab_state.dart';

const _mountOfflineMessage =
    'RcloneDrive is offline. Open Settings (⌘,) to start the mount.';

/// Top-level workspace section displayed in the main pane.
enum WorkspaceSection { browser, duplicates, analytics, cleanup }

/// Live objects the Diagnostics panel reads; each is null when the app runs
/// without it (tests, no rc socket).
class DiagnosticsSource {
  const DiagnosticsSource({this.rc, this.watch, this.refreshToken});

  final RcloneRcClient? rc;
  final NetworkWatch? watch;

  /// Throws when the app token cannot be refreshed.
  final Future<void> Function()? refreshToken;
}

/// Visual severity for a [GalleryToast] notification.
enum ToastSeverity { success, info, warning, error }

/// Transient user notification toast, optionally with one action (Undo).
class GalleryToast {
  const GalleryToast({
    required this.id,
    required this.message,
    this.isError = false,
    this.severity,
    this.actionLabel,
    this.onAction,
  });

  final int id;
  final String message;
  final bool isError;
  final ToastSeverity? severity;
  final String? actionLabel;
  final VoidCallback? onAction;

  ToastSeverity get resolvedSeverity =>
      severity ?? (isError ? ToastSeverity.error : ToastSeverity.success);
}

/// The file-operation services, built once the library's migrations ran.
/// [uploads] and [drive] are null where uploads or sharing are unavailable.
typedef FileServices = ({
  FileOperationsService ops,
  UploadService? uploads,
  DriveApiClient? drive,
});

typedef ConflictPromptAnswer = ({
  ConflictDialogAction action,
  bool applyToAll,
  String? customName,
});

/// Asks the user about one name conflict; null cancels the whole operation.
typedef ConflictPrompt = Future<ConflictPromptAnswer?> Function(
  NameConflict conflict,
);

/// Asks about several conflicts at once. Returns an action per conflict id;
/// null cancels the whole operation.
typedef ConflictReviewPrompt = Future<Map<String, ConflictAction>?> Function(
  List<NameConflict> conflicts,
);

/// App-wide state for Glass Drive: sync, mount and backend settings, the
/// folder tree, stats, recent searches, toasts, file services and transfers.
/// Per-tab browsing state lives in [BrowserState]s ([browsers]).
///
/// Listeners of this notifier hear "chrome" changes (sidebar, toolbar,
/// settings, banners). Narrower signals: [toasts], [hudVisible],
/// [transferTicks] (every transfer change, byte progress included) and
/// [activeBrowser].
class AppState extends ChangeNotifier with WidgetsBindingObserver {
  AppState({
    required this.libraryService,
    required this.hostBridge,
    required this.mountController,
    required this.taskCentre,
    this.transfers,
    this.uploadTransfers,
    this.rcRemountCheck,
    this.remountCheck,
    this.createFileServices,
    Future<List<String>> Function()? chooseUploadItems,
    this.chooseCustomThumbnailImage,
    ThemeMode? initialThemeMode,
    VideoStreamPrewarmer? videoPrewarmer,
  }) : _initialThemeMode = initialThemeMode,
       _videoPrewarmer = videoPrewarmer ?? VideoStreamPrewarmer(),
       themeModeNotifier = ValueNotifier<ThemeMode>(
         initialThemeMode ?? ThemeMode.system,
       ),
       _syncStatus = libraryService.currentSyncStatus,
       _chooseUploadItems = chooseUploadItems ?? open_panel.chooseUploadItems,
       // An injected picker (tests) also answers the image picker.
       _chooseImage = chooseUploadItems == null
           ? open_panel.chooseImage
           : (() async => (await chooseUploadItems()).firstOrNull) {
    _browsers.add(BrowserState(this));
    activeBrowser = ValueNotifier<BrowserState>(_browsers.first);
    uploadTransfers
      ?..trashSource = _trashMovedSource
      ..sourceKept = _keptMovedSource;
    transfers?.placeOf = (id) async => _files?.ops.placeOf(id);
  }

  /// A move whose Drive copy could not be proven identical keeps its source.
  void _keptMovedSource(String path) {
    if (_disposed) return;
    showToast(
      'Uploaded “${p.basename(path)}”; the original was kept because Drive’s '
      'copy could not be verified',
    );
  }

  /// Sends a moved upload's source to the Trash (recoverable there); says so
  /// when it has to stay.
  Future<void> _trashMovedSource(String path) async {
    if (await hostBridge.moveToTrash(path)) return;
    AppLogger.instance.warn('GalleryController', 'Could not trash "$path"');
    if (!_disposed) {
      showToast(
        'Uploaded “${p.basename(path)}”, but the original could not be moved '
        'to the Trash',
        isError: true,
      );
    }
  }

  final ThemeMode? _initialThemeMode;

  final DriveLibraryService libraryService;
  final HostPlatformBridge hostBridge;
  final MountController mountController;

  /// Downloads (and later all background work) run here.
  final TaskCentre taskCentre;

  /// Source of byte-level progress for running downloads.
  final TransferRunner? transfers;

  /// Source of byte-level progress for running uploads.
  final TransferRunner? uploadTransfers;

  /// Called once after migrations, before any user action. Null (tests with
  /// an injected library) leaves file operations unavailable.
  final FileServices? Function()? createFileServices;

  final Future<List<String>> Function() _chooseUploadItems;
  final Future<String?> Function() _chooseImage;
  final Future<String?> Function()? chooseCustomThumbnailImage;

  /// The shell fills this with its conflict dialog.
  ConflictPrompt? conflictPrompt;
  ConflictReviewPrompt? conflictReviewPrompt;

  /// True when rc is unreachable and the deployed mount script lacks `--rc`.
  final Future<bool> Function()? rcRemountCheck;

  /// The mount controller's own answer to "would applying these settings
  /// restart the LaunchAgent?", read from the deployed script.
  final Future<bool> Function(RcloneBackendSettings)? remountCheck;

  /// [remountCheck] for the current settings: true when the deployed script
  /// is not what they render (an older script) or the mount needs a restart
  /// anyway, so any apply remounts.
  var _deployedNeedsRemount = false;

  /// The shell sets this once rc and the network watch exist.
  DiagnosticsSource? diagnostics;

  static const Duration syncAutoDismissDuration = Duration(seconds: 4);
  static const double minSidebarWidth = UiPreferences.minSidebarWidth;
  static const double maxSidebarWidth = UiPreferences.maxSidebarWidth;
  static const double defaultSidebarWidth = UiPreferences.defaultSidebarWidth;
  static const double minPreviewPanelWidth = UiPreferences.minPreviewPanelWidth;
  static const double maxPreviewPanelWidth = UiPreferences.maxPreviewPanelWidth;
  static const double defaultPreviewPanelWidth =
      UiPreferences.defaultPreviewPanelWidth;
  static const int maxClosedTabsHistory = 20;

  /// Dedicated Display P3 accent notifier — consumed ONLY at the `MaterialApp`
  /// root so selection, search, scroll, or sync updates never rebuild themes.
  final ValueNotifier<Color> accentColorNotifier = ValueNotifier<Color>(
    DriveGlassPalette.defaultAccentP3,
  );

  /// Dedicated appearance mode notifier consumed at the `MaterialApp` root.
  final ValueNotifier<ThemeMode> themeModeNotifier;

  StreamSubscription<P3ColorData>? _accentP3Sub;
  StreamSubscription<int>? _accentArgbSub;
  StreamSubscription<SyncStatus>? _syncSub;
  StreamSubscription<DroppedFilesEvent>? _droppedFilesSub;
  Completer<void>? _startupReady;

  Timer? _syncAutoDismissTimer;
  final Map<int, Timer> _toastTimers = <int, Timer>{};
  int _nextToastId = 1;

  // Monotonic sequence tokens preventing stale async overwrites.
  int _treeToken = 0;
  int _statsToken = 0;
  int _mountToken = 0;
  int _settingsToken = 0;
  int _recentSearchesToken = 0;
  int _logsToken = 0;
  int _quotaToken = 0;
  int _duplicatesToken = 0;
  int _analyticsToken = 0;
  int _cleanupToken = 0;
  int _tagsToken = 0;
  int _smartFoldersToken = 0;

  // Re-entrancy guards.
  bool _isSyncTriggerBusy = false;

  /// A sync asked for during a quiet check, holding its `retryFailed`.
  bool? _queuedSyncRetry;
  Timer? _queuedSyncTimer;
  bool _isMountBusy = false;
  bool _isClearingCache = false;
  bool _isClearingThumbCache = false;
  bool _isUpdatingHost = false;
  bool _isApplyingSettings = false;
  bool _isResettingSettings = false;
  bool _mountSettingsLocked = false;
  final Queue<Completer<void>> _mountSettingsWaiters = Queue<Completer<void>>();

  Future<T> _runMountSettingsOp<T>(
    T disposedValue,
    Future<T> Function() action,
  ) async {
    if (_mountSettingsLocked) {
      // FIFO: the releasing op hands the lock straight to this waiter.
      final waiter = Completer<void>();
      _mountSettingsWaiters.addLast(waiter);
      await waiter.future;
    } else {
      _mountSettingsLocked = true;
    }
    _syncTransferHold();
    try {
      if (_disposed) return disposedValue;
      return await action();
    } finally {
      if (_mountSettingsWaiters.isNotEmpty) {
        _mountSettingsWaiters.removeFirst().complete();
      } else {
        _mountSettingsLocked = false;
      }
      _syncTransferHold();
    }
  }

  /// No transfer starts into an rclone a mount op may take down, nor while
  /// ejected: both need the rclone that is gone.
  void _syncTransferHold() =>
      taskCentre.holdTransfers(_mountSettingsLocked || _ejectHoldsTransfers);

  bool _disposed = false;
  bool _wasSyncRunning = false;
  bool _observerRegistered = false;
  AppLifecycleState _appLifecycleState = AppLifecycleState.resumed;

  /// Active main-pane workspace section (browser grid vs Phase 7 tools).
  final ValueNotifier<WorkspaceSection> activeSectionNotifier =
      ValueNotifier<WorkspaceSection>(WorkspaceSection.browser);

  /// Bumped whenever Phase 7 tool datasets change, keeping browser grid
  /// rebuilds isolated from unrelated app chrome ticks.
  final ValueNotifier<int> phase7DataVersion = ValueNotifier<int>(0);

  DriveStorageQuota? _driveQuota;
  DuplicateScanResult? _duplicateScan;
  bool _isLoadingDuplicates = false;
  bool _duplicatesLoadFailed = false;
  final Set<String> _hashCheckQueuedGroupIds = <String>{};
  StorageAnalyticsReport? _storageAnalytics;
  List<StorageSnapshot> _storageSnapshots = const <StorageSnapshot>[];
  bool _isLoadingAnalytics = false;
  bool _analyticsLoadFailed = false;
  CleanupReport? _cleanupReport;
  bool _isLoadingCleanup = false;
  bool _cleanupLoadFailed = false;

  FolderTreeResult? _folderTree;
  final Set<String> _expandedFolderIds = <String>{};
  LibraryStats? _stats;
  MountStatus? _mountStatus;
  SyncStatus _syncStatus;

  /// Live download tasks plus cancelled ones, in first-seen order.
  final Map<int, TaskRecord> _transfers = <int, TaskRecord>{};
  final Map<int, TaskState> _previousTransferStates = <int, TaskState>{};
  int _transfersSig = 0;

  /// Bytes over bytes of every transfer since none was last running or
  /// waiting, finished ones included, or null while no size is known. It never
  /// falls: work queued later or a failed row holds it instead.
  double? get overallTransferProgress => _overallProgress;
  double? _overallProgress;
  double _finishedBytes = 0;

  /// Last known size of each transfer in the current run, by task id.
  final Map<int, double> _transferTotals = <int, double>{};
  int _transfersShape = 0;
  bool _thumbsBusy = false;
  Timer? _thumbsSettledTimer;
  bool _rcRemountNeeded = false;
  final Map<String, DriveFile> _openedExternalFiles = <String, DriveFile>{};
  Future<void>? _externalEditCheckInFlight;

  /// Injected at construction; this state disposes it.
  final VideoStreamPrewarmer _videoPrewarmer;
  RcloneBackendSettings _backendSettings = RcloneBackendSettings.defaults();
  UiPreferences _uiPreferences = const UiPreferences();
  double _sidebarWidth = defaultSidebarWidth;
  bool _sidebarCollapsed = false;
  bool _previewPanelOpen = false;
  double _previewPanelWidth = defaultPreviewPanelWidth;
  List<String> _availableRemotes = const <String>['gdrive'];
  String _recentMountLogs = '';
  MountApplyResult? _lastApplyResult;
  List<String> _recentSearches = const <String>[];
  List<TagItem> _allTags = const <TagItem>[];
  List<SmartFolder> _smartFolders = const <SmartFolder>[];
  List<({String fileId, String newName})>? _lastBulkRenameInverse;
  String? _lastBulkRenameBatchId;
  int _nextTabSequence = 2;
  final List<BrowserTabState> _closedTabs = <BrowserTabState>[];
  bool _hasRestoredTabsSession = false;

  SyncErrorKind _quietErrorKind = SyncErrorKind.none;
  bool _syncBannerDismissed = false;
  bool _syncRecoveryBannerDismissed = false;

  bool _isInitializing = true;
  bool _isLoadingLogs = false;
  bool _settingsOpen = false;
  final List<GalleryToast> _toasts = <GalleryToast>[];

  FileServices? _files;
  int? _undoToastId;

  /// The current toasts, newest last.
  final ValueNotifier<List<GalleryToast>> toasts =
      ValueNotifier<List<GalleryToast>>(const <GalleryToast>[]);

  /// Whether the floating HUD shows (sync status or transfers).
  final ValueNotifier<bool> hudVisible = ValueNotifier<bool>(false);

  /// Changes on every transfer change, byte-progress ticks included. Only
  /// transfer rows should listen to it.
  final ValueNotifier<int> transferTicks = ValueNotifier<int>(0);

  /// Display density of grid cards and list rows (saved in `view_prefs`).
  final ValueNotifier<GlassDensity> density = ValueNotifier<GlassDensity>(
    GlassDensity.comfortable,
  );

  /// One debounce for view prefs and UI preferences (panel widths, card
  /// size); [flushViewPrefs] writes whatever is pending.
  Timer? _viewPrefsTimer;
  bool _viewPrefsDirty = false;
  bool _uiPrefsDirty = false;
  AppLifecycleListener? _lifecycle;

  final List<BrowserState> _browsers = <BrowserState>[];

  /// Open browsers (tabs), in order.
  List<BrowserState> get browsers => List<BrowserState>.unmodifiable(_browsers);

  /// The browser the window shows.
  late final ValueNotifier<BrowserState> activeBrowser;

  BrowserState get browser => activeBrowser.value;

  /// The last folder tree or query error; the next query clears it.
  String? loadError;

  /// Why startup failed; stays until relaunch, unlike [loadError].
  String? initError;

  Color get accentColor => accentColorNotifier.value;
  ThemeMode get themeMode => themeModeNotifier.value;
  double get sidebarWidth => _sidebarWidth;
  bool get sidebarCollapsed => _sidebarCollapsed;
  bool get previewPanelOpen => _previewPanelOpen;
  double get previewPanelWidth => _previewPanelWidth;
  UiPreferences get uiPreferences => _uiPreferences;
  List<TagItem> get allTags => List<TagItem>.unmodifiable(_allTags);
  List<SmartFolder> get smartFolders =>
      List<SmartFolder>.unmodifiable(_smartFolders);
  bool get canUndoBulkRename =>
      _lastBulkRenameInverse != null &&
      _lastBulkRenameInverse!.isNotEmpty &&
      (_lastBulkRenameBatchId == null ||
          fileOps?.latestUndoBatchId == _lastBulkRenameBatchId);
  List<BrowserTabState> get tabs =>
      List<BrowserTabState>.unmodifiable(<BrowserTabState>[
        for (final b in _browsers) b.toTabState(includeTransient: false),
      ]);
  int get activeTabIndex =>
      _browsers.indexOf(activeBrowser.value).clamp(0, _browsers.length - 1);
  BrowserTabState get activeTab => browser.toTabState(includeTransient: false);
  bool get canReopenClosedTab => _closedTabs.isNotEmpty;
  bool get isAppInBackground =>
      _appLifecycleState == AppLifecycleState.inactive ||
      _appLifecycleState == AppLifecycleState.hidden ||
      _appLifecycleState == AppLifecycleState.paused ||
      _appLifecycleState == AppLifecycleState.detached;
  FolderTreeResult? get folderTree => _folderTree;
  Set<String> get expandedFolderIds =>
      Set<String>.unmodifiable(_expandedFolderIds);
  LibraryStats? get stats => _stats;
  MountStatus? get mountStatus => _mountStatus;
  SyncStatus get syncStatus => _syncStatus;
  List<DownloadJob> get downloads =>
      List<DownloadJob>.unmodifiable(_transfers.values.map(_jobFor));
  bool get rcRemountNeeded => _rcRemountNeeded;
  RcloneBackendSettings get backendSettings => _backendSettings;
  List<String> get availableRemotes =>
      List<String>.unmodifiable(_availableRemotes);
  String get recentMountLogs => _recentMountLogs;
  MountApplyResult? get lastApplyResult => _lastApplyResult;
  List<String> get recentSearches => List<String>.unmodifiable(_recentSearches);
  bool get isInitializing => _isInitializing;
  bool get isLoadingLogs => _isLoadingLogs;
  bool get isMountBusy => _isMountBusy;
  bool get isClearingCache => _isClearingCache;
  bool get isClearingThumbCache => _isClearingThumbCache;
  bool get isUpdatingHost => _isUpdatingHost;
  bool get isApplyingSettings => _isApplyingSettings;
  bool get isResettingSettings => _isResettingSettings;
  bool get settingsOpen => _settingsOpen;

  WorkspaceSection get activeSection => activeSectionNotifier.value;
  DriveStorageQuota? get driveQuota => _driveQuota;
  DuplicateScanResult? get duplicateScan => _duplicateScan;
  bool get isLoadingDuplicates => _isLoadingDuplicates;

  /// The last load failed, so what is on screen is old or missing.
  bool get duplicatesLoadFailed => _duplicatesLoadFailed;
  Set<String> get hashCheckQueuedGroupIds =>
      Set<String>.unmodifiable(_hashCheckQueuedGroupIds);
  StorageAnalyticsReport? get storageAnalytics => _storageAnalytics;
  List<StorageSnapshot> get storageSnapshots =>
      List<StorageSnapshot>.unmodifiable(_storageSnapshots);
  bool get isLoadingAnalytics => _isLoadingAnalytics;

  /// The last load failed, so what is on screen is old or missing.
  bool get analyticsLoadFailed => _analyticsLoadFailed;
  CleanupReport? get cleanupReport => _cleanupReport;
  bool get isLoadingCleanup => _isLoadingCleanup;

  /// The last load failed, so what is on screen is old or missing.
  bool get cleanupLoadFailed => _cleanupLoadFailed;

  FileOperationsService? get fileOps => _files?.ops;
  UploadService? get uploads => _files?.uploads;

  bool get canUndo => fileOps?.canUndo ?? false;
  bool get canRedo => fileOps?.canRedo ?? false;
  String? get undoLabel => fileOps?.undoLabel;
  String? get redoLabel => fileOps?.redoLabel;

  /// Ids whose changes are not on Drive yet ("Saving…").
  Set<String> get pendingIds => fileOps?.pendingIds ?? const <String>{};

  /// Why Upload is disabled in the active browser, or null when allowed.
  String? get uploadRefusal {
    final up = uploads;
    if (up == null) return 'Uploads are not available';
    final dest = browser.currentFolderId;
    if (dest == null) return 'Open a folder in Home or All files to upload';
    return up.refusal(dest);
  }

  /// Why New Folder is disabled in the active browser, or null when allowed.
  String? get newFolderRefusal {
    if (fileOps == null) return 'File operations are not available';
    final folderId = browser.currentFolderId;
    if (folderId == null) {
      return 'Open a folder in Home or All files to add a folder';
    }
    if (uploads?.inTrash(folderId) ?? false) {
      return 'The folder is in the Trash';
    }
    return null;
  }

  /// [folderId] and its ancestors in the cached folder tree.
  Iterable<String> _folderChain(String folderId) sync* {
    final seen = <String>{};
    for (
      String? id = folderId;
      id != null && id.isNotEmpty && seen.add(id);
      id = findFolderById(id)?.parentId
    ) {
      yield id;
    }
  }

  /// Whether [folderId] already holds [name] (any case), counting uploads
  /// still in flight to it.
  bool nameTaken(String folderId, String name) {
    final lower = name.toLowerCase();
    return (fileOps?.nameTaken(folderId, name) ?? false) ||
        (uploads?.placeholders(folderId) ?? const []).any(
          (u) => u.name.toLowerCase() == lower,
        );
  }

  /// The parent folder of each item; null when it can't be told.
  Set<String?> parentFolderIdsOf(
    List<DriveFile> files,
    List<SubfolderCard> folders,
  ) {
    final parents = <String, String?>{};
    void walk(Iterable<DriveFolder> fs, String? top) {
      for (final f in fs) {
        parents[f.id] = f.parentId ?? top;
        walk(f.children, f.id);
      }
    }

    final tree = folderTree;
    walk(tree?.folders ?? const <DriveFolder>[], tree?.rootId);
    return <String?>{
      for (final f in files) f.parentId,
      for (final f in folders) parents[f.id],
    };
  }

  /// Byte progress of a running download or upload task.
  TransferProgress? progressOf(TaskRecord t) =>
      (t.kind == TransferRunner.uploadKind ? uploadTransfers : transfers)
          ?.progressOf(t.id);

  static bool isTransferTask(TaskRecord t) =>
      t.kind == TransferRunner.kindName || t.kind == TransferRunner.uploadKind;

  /// The id a transfer row goes by: the Drive id for downloads (file or
  /// folder); uploads have none yet, so `upload_<task id>`.
  static String transferKey(TaskRecord t) => t.kind == TransferRunner.uploadKind
      ? 'upload_${t.id}'
      : t.args['fileId']! as String;

  // Built from the configured binary/config, not the isolate's bare command,
  // so it works when rclone is not on PATH or the config is custom.
  String get oauthReconnectCommand {
    final s = _backendSettings;
    final config = s.rcloneConfigPath.isEmpty
        ? ''
        : ' --config ${shellQuote(s.rcloneConfigPath)}';
    final bin = s.rcloneBinaryPath.isEmpty ? 'rclone' : s.rcloneBinaryPath;
    return '${shellQuote(bin)} config reconnect '
        '${shellQuote('${s.remoteName}:')}$config';
  }

  bool get hasOauthExpiredError =>
      _syncStatus.phase == SyncPhase.error &&
      _syncStatus.errorKind == SyncErrorKind.oauthExpired;

  bool get hasActionableRecoveryBanner {
    if (_syncRecoveryBannerDismissed) return false;
    if (_syncStatus.phase == SyncPhase.error &&
        _syncStatus.errorKind != SyncErrorKind.none) {
      return true;
    }
    final mount = _mountStatus;
    if (mount != null &&
        (!mount.rcloneBinaryExists || !mount.rcloneConfigExists)) {
      return true;
    }
    return false;
  }

  bool get showSyncInHud {
    if (_syncStatus.quiet && _syncStatus.phase != SyncPhase.error) return false;
    if (_syncStatus.running) return true;
    if (_syncBannerDismissed) return false;
    if (_syncStatus.phase == SyncPhase.done) return true;
    if (_syncStatus.phase != SyncPhase.error) return false;
    // The recovery banner shows every failure that has a kind, but only the
    // file browser holds it: elsewhere this is the one place to see it.
    return _syncStatus.errorKind == SyncErrorKind.none ||
        (activeSection != WorkspaceSection.browser &&
            !_syncRecoveryBannerDismissed);
  }

  /// Transfers listed when the user closed the HUD, by id, with whether each
  /// needed attention then. They stay unshown until that changes.
  final Map<int, bool> _hudDismissed = <int, bool>{};

  static bool _needsAttention(TaskRecord t) =>
      t.state == TaskState.failed ||
      t.state == TaskState.cancelled ||
      (t.state == TaskState.paused && t.error != null);

  /// Hidden by the HUD's close button. A new failure or interruption, or a
  /// retry of one, shows it again.
  bool isHudDismissed(TaskRecord t) =>
      _hudDismissed[t.id] == _needsAttention(t);

  bool get showHud =>
      showSyncInHud || _transfers.values.any((t) => !isHudDismissed(t));

  /// The HUD's close button: only hides. [clearFinishedTasks] clears.
  void dismissHud() {
    for (final t in _transfers.values) {
      _hudDismissed[t.id] = _needsAttention(t);
    }
    if (showSyncInHud && !_syncStatus.running) {
      dismissSyncBanner();
    } else {
      _notify();
    }
  }

  // ---- browsers (tabs) ----

  String _allocateTabId() => 'tab_${_nextTabSequence++}';

  void _markOtherTabsStale() {
    final active = browser;
    for (final b in _browsers) {
      if (b != active) b.stale = true;
    }
  }

  /// Adds a browser on Home; [activate] (default) shows it at once.
  BrowserState openBrowser({bool activate = true}) {
    final b = BrowserState(this, id: _allocateTabId());
    _browsers.add(b);
    if (activate) this.activate(b);
    notifyListeners();
    unawaited(_persistTabsSession());
    return b;
  }

  /// Closes [b] unless it is the last one; closing the active browser
  /// activates its neighbour.
  void closeBrowser(BrowserState b) {
    final i = _browsers.indexOf(b);
    if (i < 0 || _browsers.length == 1) return;
    closeTab(i);
  }

  /// Shows [b]: requeries it if the index changed since its last query,
  /// and puts its folder in the window title.
  void activate(BrowserState b) {
    if (!_browsers.contains(b) || activeBrowser.value == b) return;
    activeBrowser.value = b;
    if (b.stale || b.queryResult == null) {
      unawaited(b.requery());
    } else {
      b.refreshPlaceholders();
      b.updateWindowTitle();
    }
    notifyListeners();
  }

  // A new tab would otherwise save default card width/view mode over the user's.
  void _inheritViewPrefs(BrowserState tab) => tab.applyViewPrefs({
    'cardMinWidth': activeBrowser.value.cardMinWidth.value,
    'viewMode': activeBrowser.value.viewMode.name,
  });

  void newTab({FileQuery? initialQuery}) {
    // The saved session replaces every tab once it loads.
    if (_isInitializing) return;
    final queryToUse =
        initialQuery ??
        FileQuery(
          sort: _uiPreferences.defaultSort,
          recursive: _uiPreferences.recursiveDefault,
          foldersFirst: _uiPreferences.foldersFirst,
        );
    final created = BrowserState(
      this,
      id: _allocateTabId(),
      initialQuery: queryToUse,
    );
    _inheritViewPrefs(created);
    _browsers.add(created);
    activeBrowser.value = created;
    notifyListeners();
    unawaited(_persistTabsSession());
    unawaited(created.requery());
  }

  /// Opens [folderId] in a newly created browser tab and focuses the browser
  /// workspace if another section (Analytics/Duplicates/Cleanup) is active.
  void openFolderInNewTab(String folderId) {
    if (folderId.isEmpty) return;
    if (activeSection != WorkspaceSection.browser) {
      selectWorkspaceSection(WorkspaceSection.browser);
    }
    newTab(
      initialQuery: FileQuery(
        folderId: folderId,
        // Same rule as navigateToFolder: All files stays All files.
        scope: browser.query.scope == LibraryScope.allFiles
            ? LibraryScope.allFiles
            : LibraryScope.myDrive,
        sort: _uiPreferences.defaultSort,
        recursive: _uiPreferences.recursiveDefault,
        foldersFirst: _uiPreferences.foldersFirst,
      ),
    );
  }

  /// Looks up a [DriveFolder] anywhere in the cached sidebar folder tree.
  DriveFolder? findFolderById(String folderId) {
    DriveFolder? visit(List<DriveFolder> nodes) {
      for (final node in nodes) {
        if (node.id == folderId) return node;
        final nested = visit(node.children);
        if (nested != null) return nested;
      }
      return null;
    }

    return visit(_folderTree?.folders ?? const <DriveFolder>[]);
  }

  void closeTab(int index) {
    if (_browsers.length <= 1 || index < 0 || index >= _browsers.length) return;
    final closingActive = index == activeTabIndex;
    final removed = _browsers.removeAt(index);
    _closedTabs.add(removed.toTabState(includeTransient: false));
    while (_closedTabs.length > maxClosedTabsHistory) {
      _closedTabs.removeAt(0);
    }
    if (closingActive) {
      final next = _browsers[index.clamp(0, _browsers.length - 1)];
      activeBrowser.value = next;
      if (next.stale || next.queryResult == null) {
        unawaited(next.requery());
      } else {
        next.refreshPlaceholders();
        next.updateWindowTitle();
      }
    }
    notifyListeners();
    unawaited(_persistTabsSession());
    removed.dispose();
  }

  /// Closes the active window while keeping the macOS app alive.
  Future<void> closeWindow() => hostBridge.closeWindow();

  void duplicateTab(int index) {
    // The saved session replaces every tab once it loads.
    if (_isInitializing) return;
    if (index < 0 || index >= _browsers.length) return;
    final source = _browsers[index];
    final copy = source.cloneWithId(_allocateTabId());
    _browsers.insert(index + 1, copy);
    activeBrowser.value = copy;
    notifyListeners();
    unawaited(_persistTabsSession());
    if (copy.queryResult == null || copy.stale) {
      unawaited(copy.requery());
    } else {
      copy.refreshPlaceholders();
      copy.updateWindowTitle();
    }
  }

  void selectTab(int index) {
    // The saved session replaces every tab once it loads.
    if (_isInitializing) return;
    if (index < 0 || index >= _browsers.length || index == activeTabIndex) {
      return;
    }
    activate(_browsers[index]);
    unawaited(_persistTabsSession());
  }

  void selectLastTab() {
    if (_browsers.isEmpty) return;
    selectTab(_browsers.length - 1);
  }

  /// Reorders the tab at [oldIndex] to final list position [newIndex].
  void reorderTab(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _browsers.length) return;
    final targetIndex = newIndex.clamp(0, _browsers.length - 1);
    if (oldIndex == targetIndex) return;
    final moved = _browsers.removeAt(oldIndex);
    _browsers.insert(targetIndex, moved);
    notifyListeners();
    unawaited(_persistTabsSession());
  }

  /// Moves the active tab [delta] places along the strip (-1 left, +1 right).
  void moveActiveTab(int delta) {
    final from = activeTabIndex;
    if (from < 0 || delta == 0) return;
    final to = from + delta;
    if (to < 0 || to >= _browsers.length) return;
    reorderTab(from, to);
  }

  void reopenClosedTab() {
    // The saved session replaces every tab once it loads.
    if (_isInitializing) return;
    if (_closedTabs.isEmpty) return;
    final restored = _closedTabs.removeLast();
    final created = BrowserState(
      this,
      id: restored.id,
      // The Modified and Added chips are not restored, so neither are their
      // date filters.
      initialQuery: restored.query.copyWith(
        clearModifiedAfter: true,
        clearAddedAfter: true,
      ),
      backStack: restored.backStack,
      forwardStack: restored.forwardStack,
      scrollOffset: restored.scrollOffset,
    );
    _inheritViewPrefs(created);
    _browsers.add(created);
    activeBrowser.value = created;
    notifyListeners();
    unawaited(_persistTabsSession());
    unawaited(created.requery());
  }

  Timer? _tabsSessionTimer;

  /// The session as last written: scheduling a write for a session that has
  /// not changed since says nothing to the disk.
  String? _writtenTabsSession;

  /// Debounced write for a session change: tab opened, closed, reordered,
  /// navigated. [dispose] flushes a pending write.
  void persistTabsSessionSoon() =>
      _scheduleTabsSessionWrite(GlassAmbientMotion.tabsSessionDebounce);

  /// Debounced write after a scroll. A scroll moves only the per-tab offsets,
  /// and the pauses between one fling's throws are not places to persist, so
  /// this waits [GlassAmbientMotion.tabsSessionSettle] instead of writing at
  /// every pause.
  void persistTabsSessionAfterScroll() =>
      _scheduleTabsSessionWrite(GlassAmbientMotion.tabsSessionSettle);

  void _scheduleTabsSessionWrite(Duration delay) {
    if (_disposed || _isInitializing) return;
    _tabsSessionTimer?.cancel();
    _tabsSessionTimer = Timer(delay, () {
      _tabsSessionTimer = null;
      unawaited(_persistTabsSession());
    });
  }

  Future<void> _loadTabsSession() async {
    try {
      final raw = await libraryService.getTabsSessionJson();
      if (_disposed) return;
      final decoded = TabsSessionData.tryDecode(raw);
      if (decoded == null || decoded.tabs.isEmpty) return;
      final oldBrowsers = List<BrowserState>.of(_browsers);
      _browsers.clear();
      for (final tab in decoded.tabs) {
        _browsers.add(
          BrowserState(
            this,
            id: tab.id,
            initialQuery: tab.query.copyWith(
              clearModifiedAfter: true,
              clearAddedAfter: true,
            ),
            backStack: tab.backStack,
            forwardStack: tab.forwardStack,
            scrollOffset: tab.scrollOffset,
          ),
        );
        final match = RegExp(r'^tab_(\d+)').firstMatch(tab.id);
        if (match != null) {
          final parsed = int.tryParse(match.group(1)!) ?? 0;
          if (parsed >= _nextTabSequence) {
            _nextTabSequence = parsed + 1;
          }
        }
      }
      final safeIdx = decoded.activeTabIndex.clamp(0, _browsers.length - 1);
      activeBrowser.value = _browsers[safeIdx];
      _hasRestoredTabsSession = true;
      // What is already stored is the baseline: restoring it must not write it
      // back.
      _writtenTabsSession = TabsSessionData.encode(tabs, activeTabIndex);
      for (final old in oldBrowsers) {
        old.dispose();
      }
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Load tabs session failed',
        e,
      );
    }
  }

  // Until the saved session and preferences are loaded, a write would
  // replace them with defaults.
  Future<void> _persistTabsSession() async {
    if (_disposed || _isInitializing) return;
    final span = SpanProbe.begin('persist.tabs');
    try {
      final json = TabsSessionData.encode(tabs, activeTabIndex);
      if (json == _writtenTabsSession) return;
      await libraryService.saveTabsSessionJson(json);
      _writtenTabsSession = json;
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Save tabs session failed',
        e,
      );
    } finally {
      span?.end();
    }
  }

  void _applyAccentColor(Color next) {
    if (_disposed) return;
    if (accentColorNotifier.value != next) {
      accentColorNotifier.value = next;
    }
  }

  Future<void> initialize() async {
    final startupReady = _startupReady = Completer<void>();
    try {
      // Quitting inside the save debounce would drop the last view change.
      _lifecycle = AppLifecycleListener(
        onInactive: flushViewPrefs,
        onDetach: flushViewPrefs,
      );
      WidgetsBinding.instance.addObserver(this);
      _observerRegistered = true;
      _appLifecycleState =
          WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    } on FlutterError {
      // Plain unit tests run without a widgets binding.
    } catch (e) {
      // Safe fallback when invoked without a WidgetsBinding in pure unit tests.
      AppLogger.instance.info(
        'GalleryController',
        'Skipping WidgetsBinding observer setup: $e',
      );
    }
    _accentP3Sub = hostBridge.accentColorP3Changes.listen((p3) {
      _applyAccentColor(colorFromP3Data(p3));
    });
    _accentArgbSub = hostBridge.accentColorChanges.listen((argb) {
      _applyAccentColor(
        // Swift sends sRGB bytes on this stream.
        colorFromP3Data(P3ColorData.fromArgb(argb)),
      );
    });

    _syncSub = libraryService.syncStatusStream.listen(_handleSyncStatus);
    taskCentre.addListener(_onTasksChanged);
    _droppedFilesSub = hostBridge.droppedFilesEvents.listen((drop) {
      if (_disposed) return;
      unawaited(
        // A drop copies. Only a Command-drag moves: each source then goes to
        // the Trash once Drive has it.
        handleDroppedFiles(drop.filePaths, move: drop.isMove).catchError((
          Object e,
        ) {
          if (!_disposed) {
            showToast('Could not add the dropped files: $e', isError: true);
          }
        }),
      );
    });

    try {
      final p3 = await hostBridge.getAccentColorP3();
      _applyAccentColor(colorFromP3Data(p3));
    } catch (e, st) {
      AppLogger.instance.warn(
        'GalleryController',
        'P3 accent lookup failed',
        e,
      );
      try {
        final argb = await hostBridge.getAccentColorArgb();
        _applyAccentColor(Color(argb));
      } catch (fallbackErr) {
        AppLogger.instance.warn(
          'GalleryController',
          'ARGB accent fallback failed',
          fallbackErr,
        );
      }
      AppLogger.instance.info('GalleryController', 'Stack: $st');
    }

    try {
      try {
        await loadBackendSettings(refreshRemount: false);
        await libraryService.initialize();
        await _loadTabsSession();
        await _loadUiPreferences();
        await loadViewPrefs();
      } catch (e, st) {
        AppLogger.instance.error(
          'GalleryController',
          'Initialization error',
          e,
          st,
        );
        initError = e.toString();
      }
      // File ops and task restore do not depend on the steps above.
      _attachFileServices();
      await Future.wait<void>(<Future<void>>[
        refreshFolderTree(),
        refreshStats(),
        loadRecentSearches(),
        refreshTags(),
        refreshSmartFolders(),
        browser.requery(),
        taskCentre.restore(),
      ]);
      // The grid is ready; fire mount/quota/remount checks asynchronously so
      // slow filesystem or network probes never hold back startup readiness.
      _isInitializing = false;
      if (!startupReady.isCompleted) startupReady.complete();
      _notify();
      if (!_disposed) {
        unawaited(refreshMountStatus());
        unawaited(refreshDriveQuota());
        unawaited(_refreshDeployedNeedsRemount());
      }
      await _recoverOps();

      if (!_disposed &&
          initError == null &&
          _backendSettings.autoSyncOnLaunch) {
        unawaited(triggerSync(announce: false));
      }
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Initialization error',
        e,
        st,
      );
      initError ??= e.toString();
    } finally {
      _isInitializing = false;
      if (!startupReady.isCompleted) startupReady.complete();
      _notify();
      PerfMarks.markAfterNextFrame('first_grid');
      if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        unawaited(_prewarmCommonOpenWithExtensions());
      }
    }
  }

  void _attachFileServices() {
    if (_disposed || _files != null) return;
    try {
      _files = createFileServices?.call();
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'File operations unavailable',
        e,
        st,
      );
    }
    _files?.ops.addListener(_notify);
  }

  void _disposeFileServices() {
    final files = _files;
    if (files == null) return;
    _files = null;
    files.ops.removeListener(_notify);
    files.uploads?.dispose();
    files.ops.dispose();
    files.drive?.close();
  }

  Future<void> _recoverOps() async {
    try {
      await fileOps?.recoverAtLaunch();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Op recovery failed', e);
    }
    try {
      await _files?.uploads?.reconcilePendingReplacements();
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Upload replacement reconciliation failed',
        e,
      );
    }
    try {
      await _files?.uploads?.reconcileFailedUploads();
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Failed upload reconciliation failed',
        e,
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appLifecycleState = state;
    if (state == AppLifecycleState.resumed && _openedExternalFiles.isNotEmpty) {
      unawaited(checkPendingExternalEdits());
    }
  }

  static ThemeMode _themeModeFromAppTheme(AppThemeMode mode) => switch (mode) {
    AppThemeMode.system => ThemeMode.system,
    AppThemeMode.light => ThemeMode.light,
    AppThemeMode.dark => ThemeMode.dark,
  };

  static AppThemeMode _appThemeFromThemeMode(ThemeMode mode) => switch (mode) {
    ThemeMode.system => AppThemeMode.system,
    ThemeMode.light => AppThemeMode.light,
    ThemeMode.dark => AppThemeMode.dark,
  };

  Future<void> _loadUiPreferences() async {
    try {
      final prefs = await libraryService.getUiPreferences();
      if (_disposed) return;
      _uiPreferences = prefs;
      genericFolderArt.value = prefs.useGenericFolderArt;
      genericArtFolderIds.value = prefs.genericArtFolderIds;
      _sidebarWidth = prefs.sidebarWidth.clamp(
        minSidebarWidth,
        maxSidebarWidth,
      );
      _sidebarCollapsed = prefs.sidebarCollapsed;
      _previewPanelOpen = prefs.previewPanelOpen;
      _previewPanelWidth = prefs.previewPanelWidth.clamp(
        minPreviewPanelWidth,
        maxPreviewPanelWidth,
      );
      if (!_hasRestoredTabsSession) {
        browser.applyUiPreferences(prefs);
      }
      if (_initialThemeMode == null) {
        final loadedTheme = _themeModeFromAppTheme(prefs.themeMode);
        if (themeModeNotifier.value != loadedTheme) {
          themeModeNotifier.value = loadedTheme;
        }
      }
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Load UI preferences failed',
        e,
      );
    }
  }

  Future<void> _persistUiPreferences() async {
    if (_disposed || _isInitializing) return;
    final span = SpanProbe.begin('persist.uiprefs');
    try {
      await libraryService.saveUiPreferences(_uiPreferences);
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Save UI preferences failed',
        e,
      );
    } finally {
      span?.end();
    }
  }

  void updateUiPreferences({
    VideoSort? defaultSort,
    bool? recursiveDefault,
    double? cardMinWidth,
    bool? sidebarCollapsed,
    bool? previewPanelOpen,
    double? previewPanelWidth,
    bool? foldersFirst,
    bool? fixThumbnails,
    bool? useGenericFolderArt,
    Set<String>? genericArtFolderIds,
  }) {
    _uiPreferences = _uiPreferences.copyWith(
      fixThumbnails: fixThumbnails,
      useGenericFolderArt: useGenericFolderArt,
      genericArtFolderIds: genericArtFolderIds,
      defaultSort: defaultSort,
      recursiveDefault: recursiveDefault,
      cardMinWidth: cardMinWidth,
      sidebarCollapsed: sidebarCollapsed,
      previewPanelOpen: previewPanelOpen,
      previewPanelWidth: previewPanelWidth,
      foldersFirst: foldersFirst,
    );
    if (genericFolderArt.value != _uiPreferences.useGenericFolderArt) {
      genericFolderArt.value = _uiPreferences.useGenericFolderArt;
    }
    if (genericArtFolderIds != null) {
      this.genericArtFolderIds.value = _uiPreferences.genericArtFolderIds;
    }
    // The card slider moves continuously; the rest are single clicks.
    if (cardMinWidth != null) {
      _persistUiPreferencesSoon();
    } else {
      unawaited(_persistUiPreferences());
    }
  }

  /// Live notifier so folder cards update immediately when toggled in Settings.
  final ValueNotifier<bool> genericFolderArt = ValueNotifier<bool>(false);

  /// Live notifier for individual folders configured to use generic artwork.
  final ValueNotifier<Set<String>> genericArtFolderIds =
      ValueNotifier<Set<String>>(const <String>{});

  /// Live progress while verifying keepers & queueing duplicate files for Trash.
  final ValueNotifier<({int done, int total, String label})?>
  duplicateTrashProgress =
      ValueNotifier<({int done, int total, String label})?>(null);

  bool get useGenericFolderArt => _uiPreferences.useGenericFolderArt;

  bool folderUsesGenericArt(String folderId) =>
      _uiPreferences.useGenericFolderArt ||
      _uiPreferences.genericArtFolderIds.contains(folderId);

  void setUseGenericFolderArt(bool on) {
    if (on == useGenericFolderArt) return;
    updateUiPreferences(useGenericFolderArt: on);
    _notify();
  }

  void toggleFolderGenericArt(String folderId, {String? folderName}) {
    final next = Set<String>.from(_uiPreferences.genericArtFolderIds);
    final bool enabled;
    if (_uiPreferences.useGenericFolderArt) {
      // Switching one folder back to mosaic disables the global override so
      // per-folder selection takes effect immediately.
      next.remove(folderId);
      updateUiPreferences(
        useGenericFolderArt: false,
        genericArtFolderIds: next,
      );
      enabled = false;
    } else if (next.contains(folderId)) {
      next.remove(folderId);
      updateUiPreferences(genericArtFolderIds: next);
      enabled = false;
    } else {
      next.add(folderId);
      updateUiPreferences(genericArtFolderIds: next);
      enabled = true;
    }
    _notify();
    final label = (folderName != null && folderName.isNotEmpty)
        ? '"$folderName"'
        : 'folder';
    showToast(
      enabled
          ? 'Using generic artwork for $label'
          : 'Using thumbnail mosaic for $label',
      severity: ToastSeverity.info,
    );
  }

  /// Retries any retained upload-replace restorations (e.g. on network reconnect).
  Future<void> retryPendingUploadRestorations() async {
    try {
      await _files?.uploads?.retryPendingRestorations();
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Pending upload restoration retry failed',
        e,
      );
    }
  }

  bool get fixThumbnails => _uiPreferences.fixThumbnails;

  /// Settings > Fix thumbnails. On: score cached thumbnails in the background
  /// (a local check; only a poor one samples frames from its video) and keep
  /// doing so as new ones arrive. Off: drop what is still queued.
  void setFixThumbnails(bool on) {
    if (on == fixThumbnails) return;
    updateUiPreferences(fixThumbnails: on);
    _notify();
    if (on) {
      _queueThumbnailFix();
    } else {
      for (final t in taskCentre.live.toList()) {
        if (t.kind == thumbQualityKind) taskCentre.cancel(t.id);
      }
    }
  }

  /// The next batch of unscored thumbnails, when the setting is on.
  void _queueThumbnailFix() {
    if (!fixThumbnails || _disposed) return;
    unawaited(
      libraryService.queueThumbnailQualityScan().then(
        (_) {},
        onError: (Object e, StackTrace st) => AppLogger.instance.error(
          'GalleryController',
          'Thumbnail fix scan could not be queued',
          e,
          st,
        ),
      ),
    );
  }

  void _persistUiPreferencesSoon() {
    _uiPrefsDirty = true;
    _restartPrefsTimer();
  }

  void setSidebarCollapsed(bool collapsed, {bool persist = true}) {
    if (_sidebarCollapsed == collapsed) return;
    _sidebarCollapsed = collapsed;
    if (persist) {
      _uiPreferences = _uiPreferences.copyWith(sidebarCollapsed: collapsed);
      unawaited(_persistUiPreferences());
    }
    _notify();
  }

  void toggleSidebarCollapsed() => setSidebarCollapsed(!_sidebarCollapsed);

  bool get storageCollapsed => _uiPreferences.storageCollapsed;

  /// Folds the sidebar's storage meter away, or back.
  void toggleStorageCollapsed() {
    _uiPreferences = _uiPreferences.copyWith(
      storageCollapsed: !storageCollapsed,
    );
    _notify();
    unawaited(_persistUiPreferences());
  }

  bool get storageSectionCollapsed => _uiPreferences.storageSectionCollapsed;

  /// Rolls up or expands the sidebar's STORAGE category (Duplicates,
  /// Analytics, Cleanup).
  void toggleStorageSectionCollapsed() {
    _uiPreferences = _uiPreferences.copyWith(
      storageSectionCollapsed: !storageSectionCollapsed,
    );
    _notify();
    unawaited(_persistUiPreferences());
  }

  bool get smartFoldersCollapsed => _uiPreferences.smartFoldersCollapsed;

  /// Rolls up or expands the sidebar's SMART FOLDERS category.
  void toggleSmartFoldersCollapsed() {
    _uiPreferences = _uiPreferences.copyWith(
      smartFoldersCollapsed: !smartFoldersCollapsed,
    );
    _notify();
    unawaited(_persistUiPreferences());
  }

  /// Warms rclone's VFS cache (cold directory stat + head/moov tail) in the
  /// background after a single mounted video stays selected briefly.
  void scheduleVideoPrewarm(DriveFile? video) {
    if (_disposed || video == null) {
      _videoPrewarmer.cancelPending();
      return;
    }
    if (!(_mountStatus?.mounted ?? false)) {
      _videoPrewarmer.cancelPending();
      return;
    }
    _videoPrewarmer.schedule(
      video: video,
      mountDir: libraryService.mountDirPath,
    );
  }

  /// Non-blocking rclone `vfs/refresh` when navigating into a folder so its
  /// directory entries are hot before a video inside it is double-clicked.
  void warmFolderListing(String folderId) {
    if (_disposed || !(_mountStatus?.mounted ?? false)) return;
    final relPath = folderId.isEmpty
        ? ''
        : (findFolderById(folderId)?.relPath ?? '');
    if (folderId.isNotEmpty && relPath.isEmpty) return;
    unawaited(mountController.warmVfsDirectory(relPath));
  }

  void setPreviewPanelOpen(bool open) {
    if (_previewPanelOpen == open) return;
    _previewPanelOpen = open;
    _uiPreferences = _uiPreferences.copyWith(previewPanelOpen: open);
    _notify();
    unawaited(_persistUiPreferences());
  }

  void togglePreviewPanel() => setPreviewPanelOpen(!_previewPanelOpen);

  void setPreviewPanelWidth(double width) {
    final clamped = width.clamp(minPreviewPanelWidth, maxPreviewPanelWidth);
    if ((clamped - _previewPanelWidth).abs() < 0.5) return;
    _previewPanelWidth = clamped;
    _uiPreferences = _uiPreferences.copyWith(previewPanelWidth: clamped);
    _notify();
    _persistUiPreferencesSoon();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    final appMode = _appThemeFromThemeMode(mode);
    final changed =
        themeModeNotifier.value != mode || _uiPreferences.themeMode != appMode;
    if (!changed) return;
    themeModeNotifier.value = mode;
    _uiPreferences = _uiPreferences.copyWith(themeMode: appMode);
    _notify();
    await _persistUiPreferences();
  }

  void setSidebarWidth(double width) {
    final clamped = width.clamp(minSidebarWidth, maxSidebarWidth);
    if ((clamped - _sidebarWidth).abs() < 0.5) return;
    _sidebarWidth = clamped;
    _uiPreferences = _uiPreferences.copyWith(sidebarWidth: clamped);
    _notify();
    _persistUiPreferencesSoon();
  }

  void _notifyDownloadIfBackground(TaskRecord t) {
    final prev = _previousTransferStates[t.id];
    final transitionedToDone =
        t.state == TaskState.done &&
        (prev == null || prev == TaskState.running || prev == TaskState.queued);
    final transitionedToError =
        t.state == TaskState.failed &&
        (prev == null || prev == TaskState.running || prev == TaskState.queued);
    if (isAppInBackground) {
      final fileId = t.args['fileId'] as String? ?? '${t.id}';
      final name = t.args['name'] as String? ?? fileId;
      final up = t.kind == TransferRunner.uploadKind;
      final noun = up ? 'Upload' : 'Download';
      final verb = up ? 'upload' : 'download';
      if (transitionedToDone) {
        unawaited(
          hostBridge.sendTaskNotification(
            title: '$noun Complete',
            body: '$name finished ${verb}ing.',
            identifier: '${verb}_$fileId',
          ),
        );
      } else if (transitionedToError) {
        unawaited(
          hostBridge.sendTaskNotification(
            title: '$noun Failed',
            body: t.error ?? 'Failed to $verb $name.',
            identifier: '${verb}_err_$fileId',
          ),
        );
      }
    }
    _previousTransferStates[t.id] = t.state;
  }

  void _handleSyncStatus(SyncStatus status) {
    if (_disposed) return;
    final queued = _queuedSyncRetry;
    if (queued != null && !status.running) {
      _queuedSyncRetry = null;
      // A timer, not a microtask: the service is still busy until the run that
      // sent this status has unwound.
      _queuedSyncTimer = Timer(Duration.zero, () {
        if (_disposed) return;
        unawaited(triggerSync(retryFailed: queued, announce: false));
      });
    }
    // Recovery that stopped offline retries once a sync gets through.
    if (status.phase == SyncPhase.done) unawaited(_recoverOps());
    final finishedNow = _wasSyncRunning && !status.running;
    _wasSyncRunning = status.running;
    // A background poll surfaces its error once; repeats of the same kind (and
    // the polls' own "running" blips) leave the banner and HUD untouched.
    if (status.quiet &&
        _quietErrorKind != SyncErrorKind.none &&
        (status.running ||
            (status.phase == SyncPhase.error &&
                status.errorKind == _quietErrorKind))) {
      return;
    }
    _quietErrorKind = status.quiet && status.phase == SyncPhase.error
        ? status.errorKind
        : SyncErrorKind.none;
    _syncStatus = status;
    _syncAutoDismissTimer?.cancel();

    // Evict any thumbnails updated on disk during incremental sync so Impeller
    // displays fresh artwork immediately.
    if (status.updatedThumbVideoIds.isNotEmpty) {
      for (final videoId in status.updatedThumbVideoIds) {
        ThumbnailImage.evictFromCache(
          thumbsDirPath: libraryService.thumbsDirPath,
          videoId: videoId,
        );
      }
    }

    if (status.running) {
      _syncBannerDismissed = false;
      _syncRecoveryBannerDismissed = false;
    } else if (status.phase == SyncPhase.error) {
      _syncBannerDismissed = false;
      _syncRecoveryBannerDismissed = false;
    } else if (status.phase == SyncPhase.done) {
      _syncBannerDismissed = false;
      _syncRecoveryBannerDismissed = true;
      _syncAutoDismissTimer = Timer(syncAutoDismissDuration, () {
        if (_disposed) return;
        if (!_syncStatus.running && _syncStatus.phase == SyncPhase.done) {
          _syncBannerDismissed = true;
          _notify();
        }
      });
    }
    _notify();

    final nothingChanged =
        status.quiet &&
        status.rowsWritten == 0 &&
        status.updatedThumbVideoIds.isEmpty;
    if (finishedNow && !nothingChanged) {
      unawaited(refreshAllAfterSync());
    }
    if (finishedNow && isAppInBackground) {
      if (status.phase == SyncPhase.done && status.quiet) {
        // Unchanged polls count too: they are what flushes a pending digest.
        _noteBackgroundSync(nothingChanged ? 0 : status.rowsWritten);
      } else if (status.phase == SyncPhase.done) {
        unawaited(
          hostBridge.sendTaskNotification(
            title: 'Glass Drive Sync Complete',
            body: status.message.isNotEmpty
                ? status.message
                : 'Library sync finished.',
            identifier: 'sync_done',
          ),
        );
      } else if (status.phase == SyncPhase.error) {
        unawaited(
          hostBridge.sendTaskNotification(
            title: 'Glass Drive Sync Failed',
            body:
                status.error ??
                'Check your connection or Google Drive sign-in.',
            identifier: 'sync_error',
          ),
        );
      }
    }
  }

  /// Automatic syncs are routine: their changes are counted and reported in
  /// one notification per [syncDigestInterval], not one per sync. Failures
  /// and syncs or transfers the user started still notify at once.
  static const Duration syncDigestInterval = Duration(hours: 2);

  @visibleForTesting
  DateTime Function() clock = DateTime.now;
  late DateTime _lastSyncDigestAt = clock();
  int _digestSyncs = 0;
  int _digestChanges = 0;

  void _noteBackgroundSync(int changes) {
    if (changes > 0) _digestSyncs++;
    _digestChanges += changes;
    final now = clock();
    if (_digestSyncs == 0 ||
        now.difference(_lastSyncDigestAt) < syncDigestInterval) {
      return;
    }
    final syncs = _digestSyncs, total = _digestChanges;
    _lastSyncDigestAt = now;
    _digestSyncs = 0;
    _digestChanges = 0;
    unawaited(
      hostBridge.sendTaskNotification(
        title: 'Glass Drive Synced',
        body:
            '${total == 1 ? '1 change' : '$total changes'} across '
            '${syncs == 1 ? '1 automatic sync' : '$syncs automatic syncs'}.',
        identifier: 'sync_digest',
      ),
    );
  }

  /// Refreshes the tree and stats and requeries the active browser; the
  /// others requery when they are next activated.
  Future<void> refreshAllAfterSync({bool forceQuota = true}) async {
    _refreshAgainForceQuota |= forceQuota;
    if (_refreshingAll) {
      _refreshAgain = true;
      return _refreshAllDone?.future;
    }
    _refreshingAll = true;
    final done = _refreshAllDone = Completer<void>();
    try {
      do {
        _refreshAgain = false;
        final force = _refreshAgainForceQuota;
        _refreshAgainForceQuota = false;
        await _refreshAllOnce(forceQuota: force);
      } while (_refreshAgain && !_disposed);
    } finally {
      _refreshingAll = false;
      done.complete();
    }
    // shortcut: a thumbnail that cannot be scored stays unscored and is
    // queued again on each refresh; give it a "failed" mark if that shows up.
    _queueThumbnailFix();
  }

  bool _refreshingAll = false;
  bool _refreshAgain = false;
  bool _refreshAgainForceQuota = false;
  Completer<void>? _refreshAllDone;

  Future<void> _refreshAllOnce({required bool forceQuota}) async {
    final active = browser;
    _markOtherTabsStale();
    await Future.wait<void>(<Future<void>>[
      refreshFolderTree(),
      refreshStats(),
      refreshDriveQuota(forceRefresh: forceQuota),
      refreshTags(),
      refreshSmartFolders(),
      active.requery(),
      if (activeSection == WorkspaceSection.duplicates) loadDuplicates(),
      if (activeSection == WorkspaceSection.analytics) loadStorageAnalytics(),
      if (activeSection == WorkspaceSection.cleanup) loadCleanupAssistant(),
    ]);
  }

  // ---- Phase 6: organize (tags, ratings, color labels, smart folders, star, bulk rename) ----

  Future<void> refreshTags() async {
    final token = ++_tagsToken;
    try {
      final loaded = await libraryService.getAllTags();
      if (_disposed || token != _tagsToken) return;
      _allTags = List<TagItem>.unmodifiable(loaded);
      _notify();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Refresh tags failed', e);
    }
  }

  Future<void> refreshSmartFolders() async {
    final token = ++_smartFoldersToken;
    try {
      final loaded = await libraryService.getSmartFolders();
      if (_disposed || token != _smartFoldersToken) return;
      _smartFolders = List<SmartFolder>.unmodifiable(loaded);
      if (browser.query.smartFolderId != null) {
        browser.updateWindowTitle();
      }
      _notify();
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Refresh smart folders failed',
        e,
      );
    }
  }

  Future<SmartFolder?> saveSmartFolder(SmartFolder folder) async {
    try {
      final saved = await libraryService.saveSmartFolder(folder);
      if (_disposed) return saved;
      if (_uiPreferences.smartFoldersCollapsed) {
        _uiPreferences = _uiPreferences.copyWith(smartFoldersCollapsed: false);
        unawaited(_persistUiPreferences());
      }
      await refreshSmartFolders();
      if (_disposed) return saved;
      _markOtherTabsStale();
      if (browser.query.smartFolderId == saved.id) {
        await browser.requery();
      } else {
        _notify();
      }
      persistTabsSessionSoon();
      return saved;
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Save smart folder failed',
        e,
        st,
      );
      showToast('Failed to save smart folder: $e', isError: true);
      return null;
    }
  }

  /// False when the delete failed (a toast has been shown).
  Future<bool> deleteSmartFolder(int id) async {
    final deleted = _smartFolders.where((sf) => sf.id == id).firstOrNull;
    try {
      await libraryService.deleteSmartFolder(id);
      if (_disposed) return true;
      if (deleted != null) {
        showToast(
          'Deleted “${deleted.name}”',
          actionLabel: 'Undo',
          onAction: () =>
              unawaited(saveSmartFolder(deleted.copyWith(clearId: true))),
        );
      }
      _smartFolders = List<SmartFolder>.unmodifiable(
        _smartFolders.where((sf) => sf.id != id),
      );
      for (final b in _browsers) {
        if (b != browser) {
          b.resetDeletedSmartFolder(id);
        }
      }
      if (browser.query.smartFolderId == id) {
        browser.selectScope(LibraryScope.myDrive);
      } else {
        _notify();
        persistTabsSessionSoon();
      }
      return true;
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Delete smart folder failed',
        e,
        st,
      );
      showToast('Failed to delete smart folder: $e', isError: true);
      return false;
    }
  }

  Future<void> toggleStar(DriveFile file) async {
    final nextStarred = !file.starred;
    final origin = browser;
    final previousById = origin.applyOptimisticFileUpdates(<String>{
      file.id,
    }, (f) => f.copyWith(starred: nextStarred));
    _markOtherTabsStale();
    _notify();

    try {
      final ops = fileOps;
      if (ops != null) {
        final result = await ops.star(<String>[file.id], nextStarred);
        // The star is now the newest undo entry: an older toast's Undo
        // would undo it instead of the change that toast names.
        final oldUndo = _undoToastId;
        if (oldUndo != null) dismissToast(oldUndo);
        final settled = await result.settled;
        if (_disposed) return;
        if (!settled) {
          if (_browsers.contains(origin)) {
            origin.restoreFileSnapshots(
              previousById,
              fileIdFallback: file.id,
              rollback: (f) => f.copyWith(starred: file.starred),
            );
          }
          showToast(
            'Failed to update favorite for "${file.name}".',
            isError: true,
          );
          return;
        }
      } else {
        await libraryService.setFileStarred(file.id, nextStarred);
      }
      if (_disposed) return;
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Toggle star failed for ${file.id}',
        e,
        st,
      );
      if (_disposed) return;
      if (_browsers.contains(origin)) {
        origin.restoreFileSnapshots(
          previousById,
          fileIdFallback: file.id,
          rollback: (f) => f.copyWith(starred: file.starred),
        );
      }
      showToast('Failed to update favorite: $e', isError: true);
    } finally {
      if (!_disposed) {
        _markOtherTabsStale();
        await browser.requery();
      }
    }
  }

  Future<void> setRating(List<DriveFile> files, int rating) async {
    if (files.isEmpty) return;
    final clamped = rating.clamp(0, 5);
    final targetIds = <String>{for (final f in files) f.id};
    final origin = browser;
    final previousById = origin.applyOptimisticFileUpdates(
      targetIds,
      (f) => f.copyWith(rating: clamped),
    );
    _markOtherTabsStale();
    _notify();

    try {
      await libraryService.setFilesRating(
        targetIds.toList(growable: false),
        clamped,
      );
      if (_disposed) return;
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', 'Set rating failed', e, st);
      if (_disposed) return;
      if (_browsers.contains(origin)) origin.restoreFileSnapshots(previousById);
      showToast('Failed to update rating: $e', isError: true);
    } finally {
      if (!_disposed) {
        _markOtherTabsStale();
        await browser.requery();
      }
    }
  }

  Future<void> setColorLabel(List<DriveFile> files, String? colorLabel) async {
    if (files.isEmpty) return;
    final normalized = colorLabel != null && colorLabel.trim().isNotEmpty
        ? colorLabel.trim()
        : null;
    final targetIds = <String>{for (final f in files) f.id};
    final origin = browser;
    final previousById = origin.applyOptimisticFileUpdates(
      targetIds,
      (f) => normalized == null
          ? f.copyWith(clearColorLabel: true)
          : f.copyWith(colorLabel: normalized),
    );
    _markOtherTabsStale();
    _notify();

    try {
      await libraryService.setFilesColorLabel(
        targetIds.toList(growable: false),
        normalized,
      );
      if (_disposed) return;
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Set color label failed',
        e,
        st,
      );
      if (_disposed) return;
      if (_browsers.contains(origin)) origin.restoreFileSnapshots(previousById);
      showToast('Failed to update color label: $e', isError: true);
    } finally {
      if (!_disposed) {
        _markOtherTabsStale();
        await browser.requery();
      }
    }
  }

  Future<void> addTagToFiles(List<DriveFile> files, String tagName) async {
    final trimmed = tagName.trim();
    if (files.isEmpty || trimmed.isEmpty) return;
    final targetIds = <String>{for (final f in files) f.id};
    final origin = browser;
    final previousById = origin.applyOptimisticFileUpdates(targetIds, (f) {
      if (f.tags.any((t) => t.toLowerCase() == trimmed.toLowerCase())) {
        return f;
      }
      final next = <String>[...f.tags, trimmed]
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      return f.copyWith(tags: next);
    });
    _markOtherTabsStale();
    _notify();

    try {
      await libraryService.setFilesTags(
        targetIds.toList(growable: false),
        addTags: <String>[trimmed],
      );
      if (_disposed) return;
      await refreshTags();
      if (_disposed) return;
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', 'Add tag failed', e, st);
      if (_disposed) return;
      if (_browsers.contains(origin)) origin.restoreFileSnapshots(previousById);
      showToast('Failed to add tag "$trimmed": $e', isError: true);
    } finally {
      if (!_disposed) {
        _markOtherTabsStale();
        await browser.requery();
      }
    }
  }

  Future<void> removeTagFromFiles(List<DriveFile> files, String tagName) async {
    final trimmed = tagName.trim();
    if (files.isEmpty || trimmed.isEmpty) return;
    final targetIds = <String>{for (final f in files) f.id};
    final lower = trimmed.toLowerCase();
    final origin = browser;
    final previousById = origin.applyOptimisticFileUpdates(targetIds, (f) {
      final next = f.tags
          .where((t) => t.toLowerCase() != lower)
          .toList(growable: false);
      return f.copyWith(tags: next);
    });
    _markOtherTabsStale();
    _notify();

    try {
      await libraryService.setFilesTags(
        targetIds.toList(growable: false),
        removeTags: <String>[trimmed],
      );
      if (_disposed) return;
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', 'Remove tag failed', e, st);
      if (_disposed) return;
      if (_browsers.contains(origin)) origin.restoreFileSnapshots(previousById);
      showToast('Failed to remove tag "$trimmed": $e', isError: true);
    } finally {
      if (!_disposed) {
        _markOtherTabsStale();
        await browser.requery();
      }
    }
  }

  /// Names beside [files] that a rename must not collide with.
  Future<Map<String, Set<String>>> loadSiblingNames(List<DriveFile> files) =>
      libraryService.siblingNamesExcluding({for (final f in files) f.id});

  List<BulkRenamePreviewItem> previewBulkRename(
    List<DriveFile> files,
    BulkRenameRule rule,
    Map<String, Set<String>> siblingNames,
  ) {
    return BulkRenameEngine.preview(
      files,
      rule,
      existingNamesByParent: siblingNames,
      existingNamesExcludeBatch: true,
    );
  }

  Future<bool> executeBulkRename(
    List<({String fileId, String newName})> renames,
  ) async {
    if (renames.isEmpty) return true;
    try {
      final ops = fileOps;
      late final List<({String fileId, String newName})> inverse;
      String? batchId;
      if (ops != null) {
        final byId = <String, DriveFile>{
          for (final f in browser.videos) f.id: f,
        };
        final nameMap = <String, String>{};
        final builtInverse = <({String fileId, String newName})>[];
        for (final entry in renames) {
          nameMap[entry.fileId] = entry.newName;
          final cur = byId[entry.fileId];
          if (cur != null && cur.name != entry.newName) {
            builtInverse.add((fileId: entry.fileId, newName: cur.name));
          }
        }
        final result = await ops.renameAll(nameMap);
        final settled = await result.settled;
        if (!settled || _disposed) return false;
        inverse = builtInverse.reversed.toList(growable: false);
        batchId = result.batchId;
      } else {
        inverse = await libraryService.executeBulkRename(renames);
      }
      if (_disposed) return false;
      _lastBulkRenameInverse = inverse.isEmpty ? null : inverse;
      _lastBulkRenameBatchId = inverse.isNotEmpty ? batchId : null;
      _markOtherTabsStale();
      await Future.wait<void>(<Future<void>>[
        refreshFolderTree(),
        browser.requery(),
      ]);
      if (!_disposed && inverse.isNotEmpty) {
        final count = inverse.length;
        final label = count == 1 ? '1 file' : '$count files';
        final old = _undoToastId;
        if (old != null) dismissToast(old);
        _undoToastId = showToast(
          'Renamed $label',
          actionLabel: 'Undo',
          onAction: () => unawaited(undoLastBulkRename()),
        );
      }
      return true;
    } on FileOpException catch (e) {
      if (!_disposed) {
        showToast(e.message, isError: true);
      }
      return false;
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Bulk rename failed',
        e,
        st,
      );
      if (!_disposed) {
        showToast('Bulk rename failed: $e', isError: true);
      }
      return false;
    }
  }

  Future<bool> undoLastBulkRename() async {
    final inverse = _lastBulkRenameInverse;
    if (inverse == null || inverse.isEmpty || !canUndoBulkRename) return false;
    final batchId = _lastBulkRenameBatchId;
    _lastBulkRenameInverse = null;
    _lastBulkRenameBatchId = null;
    _notify();
    try {
      final ops = fileOps;
      if (batchId != null) {
        if (ops == null || !await ops.undoBatchIfLatest(batchId)) {
          if (!_disposed) {
            showToast('Bulk rename could not be undone.', isError: true);
          }
          return false;
        }
      } else {
        await libraryService.executeBulkRename(inverse);
      }
      if (_disposed) return false;
      _markOtherTabsStale();
      await Future.wait<void>(<Future<void>>[
        refreshFolderTree(),
        browser.requery(),
      ]);
      if (!_disposed) {
        showToast('Undid bulk rename');
      }
      return true;
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Undo bulk rename failed',
        e,
        st,
      );
      if (!_disposed) {
        showToast('Failed to undo bulk rename: $e', isError: true);
      }
      return false;
    }
  }

  Future<void> refreshFolderTree() async {
    final token = ++_treeToken;
    try {
      final tree = await libraryService.getFolderTree();
      if (_disposed || token != _treeToken) return;
      _folderTree = tree;
      _notify();
    } catch (e, st) {
      if (_disposed || token != _treeToken) return;
      AppLogger.instance.error('GalleryController', 'Folder tree error', e, st);
      loadError = e.toString();
      _notify();
    }
  }

  Future<void> refreshStats() async {
    final token = ++_statsToken;
    try {
      final s = await libraryService.getLibraryStats();
      if (_disposed || token != _statsToken) return;
      _stats = s;
      _notify();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Stats refresh failed', e);
    }
  }

  Future<void> refreshMountStatus() async {
    final token = ++_mountToken;
    try {
      final status = await mountController.getStatus();
      if (_disposed || token != _mountToken) return;
      _mountStatus = status;
      // Not while an eject/remount is running: its status would be stale.
      if (!_isMountBusy && !_mountSettingsLocked) {
        _resumeEjectedTransfers(status);
      }
      if (status.availableRemotes.isNotEmpty) {
        _availableRemotes = status.availableRemotes;
      }
      if (status.recentLogTail != null && status.recentLogTail!.isNotEmpty) {
        _recentMountLogs = status.recentLogTail!;
      }
      _notify();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Mount status failed', e);
    }
  }

  // File services and their recovery journal are bound to the identity
  // selected at startup. Remounting a different remote while they are live
  // can send a queued mutation to the wrong account.
  /// True once file services are attached: remote and config path are fixed.
  bool get backendIdentityLocked => _files != null;

  bool _allowsBackendIdentity(RcloneBackendSettings next) {
    if (_files == null) return true;
    if (next.remoteName.trim() != _backendSettings.remoteName.trim()) {
      return false;
    }
    final nextRaw = next.rcloneConfigPath.trim();
    final curRaw = _backendSettings.rcloneConfigPath.trim();
    if (nextRaw == curRaw) return true;
    if (nextRaw.isEmpty || curRaw.isEmpty) return false;
    final home = requireHomeDir();
    return RcloneBackendSettings.expandHome(nextRaw, home) ==
        RcloneBackendSettings.expandHome(curRaw, home);
  }

  void _reportBackendIdentityChange() {
    showToast(
      'Changing Drive accounts requires an isolated library and task journal. '
      'Live account changes are not supported.',
      isError: true,
    );
  }

  Future<void> loadBackendSettings({bool refreshRemount = true}) async {
    final token = ++_settingsToken;
    try {
      final loaded = await mountController.loadSettings();
      if (_disposed || token != _settingsToken) return;
      if (!_allowsBackendIdentity(loaded)) {
        _reportBackendIdentityChange();
        return;
      }
      _backendSettings = loaded;
      libraryService.updateBackendSettings(loaded);
      taskCentre.setTransferCap(loaded.maxConcurrentDownloads);
      _notify();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Load settings failed', e);
    }
    if (refreshRemount) {
      await _refreshDeployedNeedsRemount();
    }
  }

  /// [remountCheck] for [next]; true (say Remount) when it fails.
  Future<bool> _askRemount(RcloneBackendSettings next) async {
    final check = remountCheck;
    if (check == null) return false;
    try {
      return await check(next);
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Remount check failed', e);
      return true;
    }
  }

  Future<void> _refreshDeployedNeedsRemount() async {
    final needed = await _askRemount(_backendSettings);
    if (_disposed || needed == _deployedNeedsRemount) return;
    _deployedNeedsRemount = needed;
    _notify();
  }

  Future<void> refreshAvailableRemotes({
    String? rcloneBinaryPath,
    String? rcloneConfigPath,
  }) async {
    try {
      final remotes = await mountController.listRemotes(
        rcloneBinaryPath: rcloneBinaryPath ?? _backendSettings.rcloneBinaryPath,
        rcloneConfigPath: rcloneConfigPath ?? _backendSettings.rcloneConfigPath,
      );
      if (_disposed || remotes.isEmpty) return;
      _availableRemotes = remotes;
      _notify();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'List remotes failed', e);
    }
  }

  Future<void> refreshRecentMountLogs({int maxLines = 40}) async {
    final token = ++_logsToken;
    _isLoadingLogs = true;
    _notify();
    try {
      final logs = await mountController.readRecentMountLogs(
        maxLines: maxLines,
      );
      if (_disposed || token != _logsToken) return;
      _recentMountLogs = logs;
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Read mount logs failed', e);
    } finally {
      if (!_disposed && token == _logsToken) {
        _isLoadingLogs = false;
        _notify();
      }
    }
  }

  Future<void> loadRecentSearches() async {
    final token = ++_recentSearchesToken;
    try {
      final list = await libraryService.getRecentSearches();
      if (_disposed || token != _recentSearchesToken) return;
      _recentSearches = list;
      _notify();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Recent searches failed', e);
    }
  }

  /// Applies the saved density, card width and view mode (active browser).
  Future<void> loadViewPrefs() async {
    try {
      final prefs = await libraryService.getViewPrefs();
      if (_disposed) return;
      density.value =
          GlassDensity.values.asNameMap()[prefs['density']] ?? density.value;
      for (final b in _browsers) {
        b.applyViewPrefs(prefs);
      }
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'View prefs failed', e);
    }
  }

  void setDensity(GlassDensity value) {
    if (density.value == value) return;
    density.value = value;
    saveViewPrefsSoon();
  }

  /// Saves the view options shortly after the last change: the card-width
  /// slider changes on every tick and the write is synchronous.
  void saveViewPrefsSoon() {
    _viewPrefsDirty = true;
    _restartPrefsTimer();
  }

  void _restartPrefsTimer() {
    _viewPrefsTimer?.cancel();
    _viewPrefsTimer = Timer(
      const Duration(milliseconds: 400),
      _writePendingPrefs,
    );
  }

  void _writePendingPrefs() {
    if (_viewPrefsDirty) {
      _viewPrefsDirty = false;
      unawaited(_saveViewPrefs());
    }
    if (_uiPrefsDirty) {
      _uiPrefsDirty = false;
      unawaited(_persistUiPreferences());
    }
  }

  /// Writes a pending debounced view-prefs or UI-preferences save now.
  void flushViewPrefs() {
    final timer = _viewPrefsTimer;
    if (timer == null || !timer.isActive) return;
    timer.cancel();
    _writePendingPrefs();
  }

  Future<void> _saveViewPrefs() async {
    if (_disposed) return;
    try {
      await libraryService.saveViewPrefs(<String, Object?>{
        'density': density.value.name,
        'cardMinWidth': browser.cardMinWidth.value,
        'viewMode': browser.viewMode.name,
      });
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Save view prefs failed', e);
    }
  }

  Future<void> commitSearchToHistory(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    try {
      await libraryService.saveRecentSearch(trimmed);
      await loadRecentSearches();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Save search failed', e);
    }
  }

  Future<void> clearRecentSearches() async {
    try {
      await libraryService.clearRecentSearches();
      if (_disposed) return;
      _recentSearches = const <String>[];
      _notify();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Clear searches failed', e);
    }
  }

  void toggleFolderExpanded(String folderId) {
    if (_expandedFolderIds.contains(folderId)) {
      _expandedFolderIds.remove(folderId);
    } else {
      _expandedFolderIds.add(folderId);
    }
    _notify();
  }

  void expandAncestorsOf(String targetId) {
    final roots = _folderTree?.folders;
    if (roots == null) return;
    final path = <String>[];
    bool find(List<DriveFolder> nodes) {
      for (final node in nodes) {
        if (node.id == targetId) {
          return true;
        }
        if (node.children.isNotEmpty) {
          path.add(node.id);
          if (find(node.children)) return true;
          path.removeLast();
        }
      }
      return false;
    }

    if (find(roots)) {
      _expandedFolderIds.addAll(path);
    }
  }

  DriveFolder? findFolderNode(List<DriveFolder> nodes, String targetId) {
    for (final node in nodes) {
      if (node.id == targetId) return node;
      final hit = findFolderNode(node.children, targetId);
      if (hit != null) return hit;
    }
    return null;
  }

  /// [announce] is false for syncs the user did not ask for.
  Future<void> triggerSync({
    bool retryFailed = false,
    bool announce = true,
  }) async {
    if (_isSyncTriggerBusy) {
      if (retryFailed) _queuedSyncRetry = true;
      return;
    }
    // The service's status, not ours: repeats of a quiet error are not mirrored.
    final live = libraryService.currentSyncStatus;
    if (live.running && live.quiet) {
      _queuedSyncRetry = retryFailed || (_queuedSyncRetry ?? false);
      // The Sync button does not show a quiet check, so say why it waits.
      if (announce) showToast('Already checking Drive for changes');
      return;
    }
    if (_syncStatus.running) {
      // The running sync will not retry failed items, so ask again after it.
      if (retryFailed) _queuedSyncRetry = true;
      return;
    }
    _isSyncTriggerBusy = true;
    _syncBannerDismissed = false;
    _syncRecoveryBannerDismissed = false;
    _notify();
    try {
      final started = await libraryService.startSync(retryFailed: retryFailed);
      if (_disposed) return;
      if (!started && !_syncStatus.running) {
        showToast('Sync is already running or unavailable.');
      }
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Trigger sync failed',
        e,
        st,
      );
      showToast('Sync failed: $e', isError: true);
    } finally {
      _isSyncTriggerBusy = false;
    }
  }

  void dismissSyncBanner() {
    _syncAutoDismissTimer?.cancel();
    _syncBannerDismissed = true;
    _notify();
  }

  void dismissSyncRecoveryBanner() {
    _syncRecoveryBannerDismissed = true;
    _notify();
  }

  Future<void> copyOauthCommand() async {
    final cmd = oauthReconnectCommand;
    await hostBridge.copyToClipboard(cmd);
    showToast('Copied "$cmd" to clipboard');
  }

  Future<void> openOauthRecoveryTerminal() async {
    final cmd = oauthReconnectCommand;
    final opened = await hostBridge.openTerminalWithCommand(cmd);
    if (_disposed) return;
    if (opened) {
      showToast('Opened Terminal for Google Drive re-authentication');
    } else {
      await hostBridge.copyToClipboard(cmd);
      showToast(
        'Could not launch Terminal — copied "$cmd" to clipboard',
        isError: true,
      );
    }
  }

  /// A user-started action whose caller does not await it: a failure becomes
  /// a toast, not only a log line.
  Future<T> _userAction<T>(
    String failure,
    T fallback,
    Future<T> Function() body,
  ) async {
    try {
      return await body();
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', failure, e, st);
      if (!_disposed) showToast('$failure: $e', isError: true);
      return fallback;
    }
  }

  Future<void> playVideo(DriveFile video) => _userAction(
    'Could not play “${video.name}”',
    null,
    () => _playVideo(video),
  );

  Future<void> _playVideo(DriveFile video) async {
    final b = browser;
    if (!video.inMyDrive) {
      final opened = await hostBridge.openUrl(video.driveWebUrl);
      if (_disposed) return;
      if (opened) {
        showToast('Opened in Google Drive Web: ${video.name}');
      } else {
        showToast(
          'Unable to open browser link for ${video.name}',
          isError: true,
        );
      }
      return;
    }

    final mounted = await mountController.ensureMounted();
    if (_disposed) return;
    if (mounted) {
      // Never block the player launch on the status collection (subprocesses
      // and cache scans): refresh metrics in the background.
      unawaited(refreshMountStatus());
    } else {
      await refreshMountStatus();
      if (_disposed) return;
    }
    if (!mounted) {
      showToast(_mountOfflineMessage, isError: true);
      return;
    }

    var localPath = await libraryService.resolveLocalFilePath(video.relPath);
    if (_disposed) return;
    if (localPath == null || localPath.isEmpty) {
      // Cached mount status may have gone stale: force-check & remount once.
      final rechecked = await mountController.ensureMounted(forceCheck: true);
      if (_disposed) return;
      if (rechecked) {
        localPath = await libraryService.resolveLocalFilePath(video.relPath);
        if (_disposed) return;
      }
    }
    if (localPath == null || localPath.isEmpty) {
      showToast(
        'File not found on RcloneDrive: ${video.relPath}',
        isError: true,
      );
      return;
    }

    final preferred = _backendSettings.preferredPlayerApp.trim();
    var launched = await hostBridge.openInPlayer(
      localPath,
      playerAppPath: preferred.isEmpty ? null : preferred,
      alreadyVerified: true,
    );
    var usedFallback = false;

    if (!launched && preferred.isNotEmpty) {
      launched = await hostBridge.openInPlayer(
        localPath,
        alreadyVerified: true,
      );
      usedFallback = launched;
    }

    await libraryService.markFileOpened(video.id);
    if (_disposed) return;

    if (usedFallback) {
      final preferredName = preferred.split('/').last.replaceAll('.app', '');
      showToast(
        '$preferredName not found — opened "${video.name}" with system default player',
      );
    } else if (launched) {
      final playerName = preferred.isEmpty
          ? 'default player'
          : preferred.split('/').last.replaceAll('.app', '');
      showToast('Playing in $playerName: ${video.name}');
    } else {
      showToast(
        'Could not launch video player for ${video.name}. Check Settings (⌘,).',
        isError: true,
      );
    }

    await refreshFolderTree();
    if (_disposed) return;
    if (b.query.scope == LibraryScope.recentlyWatched ||
        b.query.sort == VideoSort.openedDesc) {
      await b.requery();
    }
  }

  /// Opens any file: videos play, local files Quick Look, the rest go to Drive web.
  Future<void> openFile(DriveFile file) =>
      _userAction('Could not open “${file.name}”', null, () => _openFile(file));

  Future<void> _openFile(DriveFile file) async {
    if (file.isVideo) return playVideo(file);
    final native = file.mimeType.startsWith('application/vnd.google-apps');
    if (!native && file.inMyDrive && await mountController.ensureMounted()) {
      if (_disposed) return;
      var path = await libraryService.resolveLocalFilePath(file.relPath);
      if (_disposed) return;
      if (path == null || path.isEmpty) {
        if (await mountController.ensureMounted(forceCheck: true)) {
          if (_disposed) return;
          path = await libraryService.resolveLocalFilePath(file.relPath);
          if (_disposed) return;
        }
      }
      if (path != null && path.isNotEmpty) {
        await hostBridge.showQuickLook(path);
        return;
      }
    }
    await openInDriveWeb(file);
  }

  Future<void> quickLookVideo(DriveFile video) =>
      _userAction('Quick Look failed', null, () => _quickLookVideo(video));

  Future<void> _quickLookVideo(DriveFile video) async {
    if (!video.inMyDrive) {
      openInspector(video);
      return;
    }

    final mounted = await mountController.ensureMounted();
    if (_disposed) return;
    if (mounted == (_mountStatus?.mounted ?? false)) {
      unawaited(refreshMountStatus());
    } else {
      await refreshMountStatus();
      if (_disposed) return;
    }
    if (!mounted) {
      openInspector(video);
      return;
    }

    var localPath = await libraryService.resolveLocalFilePath(video.relPath);
    if (_disposed) return;
    if (localPath == null || localPath.isEmpty) {
      final rechecked = await mountController.ensureMounted(forceCheck: true);
      if (_disposed) return;
      if (rechecked) {
        localPath = await libraryService.resolveLocalFilePath(video.relPath);
        if (_disposed) return;
      }
    }
    if (localPath == null || localPath.isEmpty) {
      openInspector(video);
      return;
    }

    await hostBridge.showQuickLookFiles(<String>[localPath]);
  }

  Future<void> quickLookSelection() =>
      _userAction('Quick Look failed', null, _quickLookSelection);

  Future<void> _quickLookSelection() async {
    final files = browser.selectedFiles;
    if (files.isEmpty) return;
    if (files.length == 1) {
      await _quickLookVideo(files.first);
      return;
    }

    final mounted = await mountController.ensureMounted();
    if (_disposed) return;
    if (mounted == (_mountStatus?.mounted ?? false)) {
      // Mount state is unchanged: refresh VFS/disk metrics in the background
      // instead of blocking Quick Look on subprocesses and cache scans.
      unawaited(refreshMountStatus());
    } else {
      await refreshMountStatus();
      if (_disposed) return;
    }
    if (!mounted) {
      showToast(_mountOfflineMessage, isError: true);
      return;
    }

    final paths = <String>[];
    final primaryId = browser.selectedVideo?.id;
    var initialIndex = 0;
    Future<void> resolvePaths() async {
      for (final file in files) {
        if (!file.inMyDrive || file.relPath.isEmpty) continue;
        final localPath = await libraryService.resolveLocalFilePath(
          file.relPath,
        );
        if (_disposed) return;
        if (localPath != null && localPath.isNotEmpty) {
          if (file.id == primaryId) {
            initialIndex = paths.length;
          }
          paths.add(localPath);
        }
      }
    }

    await resolvePaths();
    if (_disposed) return;
    if (paths.isEmpty) {
      // Cached mount status may have gone stale: force-check & remount once.
      if (await mountController.ensureMounted(forceCheck: true)) {
        if (_disposed) return;
        await resolvePaths();
      }
      if (_disposed) return;
    }

    if (paths.isEmpty) {
      openInspector(files.first);
      return;
    }
    await hostBridge.showQuickLookFiles(paths, initialIndex: initialIndex);
  }

  // Apps depend on the file type, not the file: one lookup per extension.
  final _openWithByExt = <String, List<OpenWithApp>>{};
  final _openWithInFlight = <String, Future<List<OpenWithApp>>>{};

  static const List<String> _commonOpenWithExtensions = <String>[
    '.mp4',
    '.mov',
    '.mkv',
    '.webm',
    '.avi',
    '.m4v',
    '.pdf',
    '.jpg',
    '.png',
    '.heic',
    '.docx',
    '.xlsx',
    '.pptx',
    '.mp3',
    '.zip',
  ];

  /// Warms LaunchServices "Open With" apps in memory for common file types so
  /// right-clicking any file shows its "Open With" submenu immediately without
  /// touching the NFS mount.
  Future<void> _prewarmCommonOpenWithExtensions() async {
    for (final ext in _commonOpenWithExtensions) {
      if (_disposed) return;
      if (_openWithByExt.containsKey(ext)) continue;
      try {
        final apps = await hostBridge.getOpenWithAppsForExtension(ext);
        if (_disposed) return;
        if (apps.isNotEmpty) {
          _openWithByExt[ext] = apps;
        }
      } catch (e) {
        // Best-effort warmup.
        AppLogger.instance.warn(
          'GalleryController',
          'Failed to prewarm Open With apps for $ext',
          e,
        );
      }
    }
  }

  /// The apps that can open [file].
  ///
  /// Uses LaunchServices UTType lookup by extension first (in-memory, zero NFS
  /// disk I/O), falling back to the local mounted path when needed. With [wait]
  /// false (context menus) the lookup is bounded to 25ms so "Open With" is
  /// populated on the very first right-click while a stalled mount can never
  /// delay the menu.
  Future<List<OpenWithApp>> getOpenWithApps(
    DriveFile file, {
    bool wait = true,
  }) async {
    if (file.isGoogleWorkspaceFile || !file.inMyDrive || file.relPath.isEmpty) {
      return const <OpenWithApp>[];
    }
    final ext = p.extension(file.name).toLowerCase();
    final cacheKey = ext.isNotEmpty ? ext : 'id:${file.id}';
    final cached = _openWithByExt[cacheKey];
    if (cached != null) return cached;

    Future<List<OpenWithApp>> lookUp() async {
      try {
        if (ext.isNotEmpty) {
          final byExt = await hostBridge.getOpenWithAppsForExtension(ext);
          if (_disposed) return const <OpenWithApp>[];
          if (byExt.isNotEmpty) {
            _openWithByExt[cacheKey] = byExt;
            return byExt;
          }
        }
        // Fallback for exotic extensions or mocks that only resolve by path.
        // No ensureMounted: a right-click must never restart the mount.
        final localPath = await libraryService.resolveLocalFilePath(
          file.relPath,
        );
        if (_disposed || localPath == null || localPath.isEmpty) {
          return const <OpenWithApp>[];
        }
        final apps = await hostBridge.getOpenWithApps(localPath);
        if (_disposed) return const <OpenWithApp>[];
        if (apps.isNotEmpty) _openWithByExt[cacheKey] = apps;
        return apps;
      } catch (e) {
        AppLogger.instance.warn(
          'GalleryController',
          'Failed to resolve Open With apps for ${file.name}',
          e,
        );
        return const <OpenWithApp>[];
      } finally {
        final _ = _openWithInFlight.remove(cacheKey);
      }
    }

    final pending = _openWithInFlight.putIfAbsent(cacheKey, lookUp);
    if (wait) return pending;

    // Give the fast in-memory LaunchServices lookup a tiny window so the very
    // first right-click shows "Open With", while a hung mount still opens the
    // menu promptly and populates the cache if it completes later.
    final completer = Completer<List<OpenWithApp>>();
    final timer = Timer(const Duration(milliseconds: 25), () {
      if (!completer.isCompleted) {
        completer.complete(const <OpenWithApp>[]);
      }
    });
    unawaited(
      pending.then(
        (apps) {
          timer.cancel();
          if (!completer.isCompleted) completer.complete(apps);
        },
        onError: (Object _) {
          timer.cancel();
          if (!completer.isCompleted) {
            completer.complete(const <OpenWithApp>[]);
          }
        },
      ),
    );
    return completer.future;
  }

  Future<bool> openWithApp(DriveFile file, String appPath) async {
    final b = browser;
    if (file.isGoogleWorkspaceFile || !file.inMyDrive) {
      final opened = await hostBridge.openUrl(file.driveWebUrl);
      if (_disposed) return false;
      if (opened) {
        showToast('Opened in Google Drive Web: ${file.name}');
      } else {
        showToast(
          'Unable to open Google Drive Web for ${file.name}',
          isError: true,
        );
      }
      return opened;
    }

    final mounted = await mountController.ensureMounted();
    if (_disposed) return false;
    if (mounted == (_mountStatus?.mounted ?? false)) {
      unawaited(refreshMountStatus());
    } else {
      await refreshMountStatus();
      if (_disposed) return false;
    }
    if (!mounted) {
      showToast(_mountOfflineMessage, isError: true);
      return false;
    }

    var localPath = await libraryService.resolveLocalFilePath(file.relPath);
    if (_disposed) return false;
    if (localPath == null || localPath.isEmpty) {
      final rechecked = await mountController.ensureMounted(forceCheck: true);
      if (_disposed) return false;
      if (rechecked) {
        localPath = await libraryService.resolveLocalFilePath(file.relPath);
        if (_disposed) return false;
      }
    }
    if (localPath == null || localPath.isEmpty) {
      showToast(
        'File not found on RcloneDrive: ${file.relPath}',
        isError: true,
      );
      return false;
    }

    final appName = appPath.split('/').last.replaceAll('.app', '');
    final opened = await hostBridge.openWithApp(
      localPath,
      appPath,
      alreadyVerified: true,
    );
    if (_disposed) return false;
    if (!opened) {
      showToast(
        '${appName.isEmpty ? 'App' : appName} not found or could not open "${file.name}".',
        isError: true,
      );
      return false;
    }

    _openedExternalFiles.remove(file.id);
    _openedExternalFiles[file.id] = file;
    while (_openedExternalFiles.length > 64) {
      _openedExternalFiles.remove(_openedExternalFiles.keys.first);
    }
    await libraryService.markFileOpened(file.id);
    if (_disposed) return true;
    showToast(
      'Opened "${file.name}" with ${appName.isEmpty ? 'app' : appName}',
    );

    await refreshFolderTree();
    if (_disposed) return true;
    if (b.query.scope == LibraryScope.recentlyWatched ||
        b.query.sort == VideoSort.openedDesc) {
      await b.requery();
    }
    return true;
  }

  Future<bool> startFileDrag(List<DriveFile> files) async {
    if (files.isEmpty) return false;
    final mounted = _mountStatus?.mounted == true
        ? true
        : await mountController.ensureMounted();
    if (_disposed || !mounted) return false;

    final eligible = <DriveFile>[
      for (final file in files)
        if (file.inMyDrive && file.relPath.isNotEmpty) file,
    ];
    if (eligible.isEmpty) return false;

    final resolved = await Future.wait<String?>(
      eligible.map((file) => libraryService.resolveLocalFilePath(file.relPath)),
    );
    if (_disposed) return false;
    final paths = <String>[
      for (final path in resolved)
        if (path != null && path.isNotEmpty) path,
    ];
    if (paths.isEmpty) return false;
    return hostBridge.startFileDrag(paths);
  }

  Future<bool> copySelectedFilesToPasteboard() => _userAction(
    'Could not copy the files',
    false,
    _copySelectedFilesToPasteboard,
  );

  Future<bool> _copySelectedFilesToPasteboard() async {
    final files = browser.selectedFiles;
    if (files.isEmpty) return false;

    final localPaths = <String>[];
    final localFiles = <DriveFile>[];
    if (await mountController.ensureMounted()) {
      for (final file in files) {
        if (!file.inMyDrive || file.relPath.isEmpty) continue;
        final resolved = await libraryService.resolveLocalFilePath(
          file.relPath,
        );
        if (_disposed) return false;
        if (resolved != null && resolved.isNotEmpty) {
          localPaths.add(resolved);
          localFiles.add(file);
        }
      }
    }

    if (localPaths.isNotEmpty) {
      final ok = await hostBridge.copyFilesToPasteboard(localPaths);
      if (_disposed) return ok;
      if (ok) {
        showToast(
          localPaths.length == 1
              ? 'Copied "${localFiles.single.name}" to clipboard'
              : 'Copied ${localPaths.length} files to clipboard',
        );
      } else {
        showToast('Could not copy files to clipboard', isError: true);
      }
      return ok;
    }

    final urls = files.map((f) => f.driveWebUrl).join('\n');
    await hostBridge.copyToClipboard(urls);
    if (_disposed) return true;
    showToast(
      files.length == 1
          ? 'Copied link for "${files.first.name}"'
          : 'Copied ${files.length} Drive links to clipboard',
    );
    return true;
  }

  Future<bool> pasteFilesFromPasteboard() => _userAction(
    'Could not paste the files',
    false,
    _pasteFilesFromPasteboard,
  );

  Future<bool> _pasteFilesFromPasteboard() async {
    final paths = await hostBridge.readFilesFromPasteboard();
    if (_disposed) return false;
    if (paths.isEmpty) {
      showToast('No files on clipboard to paste');
      return false;
    }
    // Files copied in the app sit inside the mount: paste copies them on
    // Drive. Drops (and pastes with no target folder) keep re-linking.
    final dest = browser.currentFolderId;
    final mountAbs = p.normalize(p.absolute(libraryService.mountDirPath));
    final ids = <String>[];
    final rest = <String>[];
    for (final path in paths) {
      final absPath = p.normalize(p.absolute(path));
      if (dest == null || !p.isWithin(mountAbs, absPath)) {
        rest.add(path);
        continue;
      }
      final file = await libraryService.relinkLocalFile(absPath);
      if (_disposed) return false;
      if (file != null) ids.add(file.id);
    }
    if (ids.isNotEmpty) await copyItems(ids, destFolderId: dest);
    await handleDroppedFiles(rest, destFolderId: dest);
    return true;
  }

  /// Uploads [paths] from outside the mount (re-links ones inside it) into
  /// [destFolderId], or the current folder. With [move], each source is moved
  /// to the Trash after its upload is verified.
  Future<void> handleDroppedFiles(
    List<String> paths, {
    bool move = false,
    String? destFolderId,
  }) async {
    // Exact paths: macOS names may end in whitespace.
    final clean = paths
        .where((path) => path.trim().isNotEmpty)
        .toList(growable: false);
    if (clean.isEmpty) return;

    final mountAbs = p.normalize(p.absolute(libraryService.mountDirPath));
    final internalPaths = <String>[];
    final externalPaths = <String>[];
    var holdsMount = false;
    for (final rawPath in clean) {
      final absPath = p.normalize(p.absolute(rawPath));
      if (p.isWithin(mountAbs, absPath)) {
        internalPaths.add(absPath);
      } else if (p.equals(absPath, mountAbs) || p.isWithin(absPath, mountAbs)) {
        // Uploading it would copy the whole Drive into itself.
        holdsMount = true;
      } else {
        externalPaths.add(absPath);
      }
    }
    if (holdsMount) {
      showToast(
        'RcloneDrive itself, or a folder holding it, cannot be added',
        isError: true,
      );
    }

    var relinkedCount = 0;
    for (final internal in internalPaths) {
      final relinked = await relinkLocalFile(internal);
      if (_disposed) return;
      if (relinked != null) relinkedCount++;
    }
    if (relinkedCount > 0) {
      showToast(
        relinkedCount == 1
            ? 'Re-linked 1 local file'
            : 'Re-linked $relinkedCount local files',
      );
    }

    if (externalPaths.isEmpty) return;
    if (_startupReady case final ready? when !ready.isCompleted) {
      await ready.future;
      if (_disposed) return;
    }
    // Same path as the toolbar Upload: refusal, conflicts, task progress.
    if (uploads != null) {
      return uploadItems(
        paths: externalPaths,
        destFolderId: destFolderId,
        move: move,
      );
    }

    final mounted = await mountController.ensureMounted();
    await refreshMountStatus();
    if (_disposed) return;
    if (!mounted) {
      showToast(
        'RcloneDrive is offline. Connect mount in Settings to upload files.',
        isError: true,
      );
      return;
    }

    final targetFolderRelPath = _currentFolderRelPath();
    final uploaded = await libraryService.uploadLocalFiles(
      externalPaths,
      targetFolderRelPath: targetFolderRelPath,
    );
    if (_disposed) return;

    if (uploaded > 0) {
      final destLabel = targetFolderRelPath.isEmpty
          ? 'My Drive'
          : targetFolderRelPath.split('/').last;
      final added = uploaded == 1
          ? 'Added 1 file to $destLabel'
          : 'Added $uploaded files to $destLabel';
      showToast(
        move
            ? '$added (originals kept: move to Trash requires the upload service)'
            : added,
      );
      unawaited(triggerSync(announce: false));
    } else {
      showToast(
        'No dropped files could be copied to RcloneDrive',
        isError: true,
      );
    }
  }

  String _currentFolderRelPath() {
    final q = browser.query;
    if ((q.scope != LibraryScope.myDrive && q.scope != LibraryScope.allFiles) ||
        q.folderId.isEmpty) {
      return '';
    }
    final node = _folderTree != null
        ? findFolderNode(_folderTree!.folders, q.folderId)
        : null;
    return node?.relPath ?? '';
  }

  Future<String?> pickDownloadDirectory() async {
    final picked = await hostBridge.pickDownloadDirectory();
    if (_disposed || picked == null || picked.isEmpty) return null;
    final nextSettings = _backendSettings.copyWith(downloadsDir: picked);
    _backendSettings = nextSettings;
    libraryService.updateBackendSettings(nextSettings);
    _notify();
    showToast('Downloads folder set to $picked');
    return picked;
  }

  Future<ExternalEditStatus?> checkExternalEdit(DriveFile file) async {
    final status = await libraryService.checkExternalEdit(file);
    if (_disposed || status == null) return status;
    if (status.modifiedExternally) {
      showToast('Updated "${file.name}" after external edit');
      await Future.wait<void>(<Future<void>>[
        refreshStats(),
        browser.requery(),
      ]);
    }
    return status;
  }

  Future<DriveFile?> relinkLocalFile(String localPath) async {
    final matched = await libraryService.relinkLocalFile(localPath);
    if (_disposed || matched == null) return matched;
    await Future.wait<void>(<Future<void>>[
      refreshFolderTree(),
      refreshStats(),
      browser.requery(),
    ]);
    return matched;
  }

  Future<void> checkPendingExternalEdits() => _userAction(
    'Could not check for external edits',
    null,
    _checkPendingExternalEdits,
  );

  Future<void> _checkPendingExternalEdits() {
    final existing = _externalEditCheckInFlight;
    if (existing != null) return existing;
    final future = _performPendingExternalEditChecks();
    _externalEditCheckInFlight = future;
    void done([Object? _]) {
      if (identical(_externalEditCheckInFlight, future)) {
        _externalEditCheckInFlight = null;
      }
    }

    unawaited(future.then(done, onError: done));
    return future;
  }

  Future<void> _performPendingExternalEditChecks() async {
    if (_disposed || _openedExternalFiles.isEmpty) return;
    var anyModified = false;
    // Loops until no file opened during the check is left unchecked.
    final checked = <String>{};
    while (true) {
      final pending = _openedExternalFiles.values
          .where((f) => checked.add(f.id))
          .toList(growable: false);
      if (pending.isEmpty) break;
      for (final file in pending) {
        final status = await libraryService.checkExternalEdit(file);
        if (_disposed) return;
        if (status != null && status.modifiedExternally) {
          if (!identical(_openedExternalFiles[file.id], file)) continue;
          _openedExternalFiles[file.id] = file.copyWith(
            size: status.localSize,
            modifiedTime: status.localModifiedTime,
            md5: status.localMd5,
          );
          anyModified = true;
          showToast('Updated "${file.name}" after external edit');
        }
      }
    }
    if (anyModified) {
      await Future.wait<void>(<Future<void>>[
        refreshStats(),
        browser.requery(),
      ]);
    }
  }

  Future<void> revealVideoInFinder(DriveFile video) => _userAction(
    'Could not reveal “${video.name}”',
    null,
    () => _revealVideoInFinder(video),
  );

  Future<void> _revealVideoInFinder(DriveFile video) async {
    if (!video.inMyDrive) {
      showToast(
        'Shared web-only videos are not mounted locally.',
        isError: true,
      );
      return;
    }

    final mounted = await mountController.ensureMounted();
    await refreshMountStatus();
    if (_disposed) return;
    if (!mounted) {
      showToast(
        'RcloneDrive is offline. Start mount in Settings.',
        isError: true,
      );
      return;
    }

    final localPath = await libraryService.resolveLocalFilePath(video.relPath);
    if (_disposed) return;
    if (localPath == null || localPath.isEmpty) {
      showToast('File not found on RcloneDrive.', isError: true);
      return;
    }

    final ok = await hostBridge.revealInFinder(localPath);
    if (!_disposed && !ok) {
      showToast('Could not reveal in Finder.', isError: true);
    }
  }

  Future<void> copyVideoPath(DriveFile video) async {
    try {
      final String text;
      if (video.inMyDrive) {
        final resolved = await libraryService.resolveLocalFilePath(
          video.relPath,
        );
        text = (resolved != null && resolved.isNotEmpty)
            ? resolved
            : p.join(libraryService.mountDirPath, video.relPath);
      } else {
        text = video.driveWebUrl;
      }
      await hostBridge.copyToClipboard(text);
      showToast('Copied path to clipboard');
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Could not copy path', e);
      if (!_disposed) showToast('Could not copy path.', isError: true);
    }
  }

  Future<void> openInDriveWeb(DriveFile video) async {
    final ok = await hostBridge.openUrl(video.driveWebUrl);
    if (_disposed) return;
    if (ok) {
      showToast('Opened in Google Drive Web');
    } else {
      showToast('Unable to open Google Drive Web', isError: true);
    }
  }

  Future<void> startDownload(DriveFile video) async {
    if (!video.inMyDrive) {
      showToast(
        'Direct download is only supported for My Drive videos.',
        isError: true,
      );
      return;
    }
    if (_enqueueDownload(video)) {
      showToast(
        'Downloading "${video.name}" to ${_backendSettings.downloadsDir}',
      );
    }
  }

  /// Downloads every file of [files] that can be, with one toast for all.
  Future<void> downloadFiles(List<DriveFile> files) async {
    if (files.length == 1) return startDownload(files.single);
    final wanted = files.where((f) => f.inMyDrive).toList();
    final started = <DriveFile>[];
    taskCentre.batch(() {
      for (final f in wanted) {
        if (_enqueueDownload(f)) started.add(f);
      }
    });
    final skipped = files.length - wanted.length;
    if (started.isNotEmpty) {
      showToast(
        'Downloading ${started.length == 1 ? '"${started.single.name}"' : '${started.length} files'} '
        'to ${_backendSettings.downloadsDir}'
        '${skipped > 0 ? ' · $skipped not in My Drive skipped' : ''}',
      );
    } else if (files.isNotEmpty && wanted.isEmpty) {
      showToast(
        'Direct download is only supported for files in My Drive.',
        isError: true,
      );
    }
  }

  Future<void> retryDownload(DownloadJob job) async {
    // Uploads and folder downloads re-run their own task args.
    final rec = _transfers.values
        .where((t) => transferKey(t) == job.id)
        .lastOrNull;
    if (rec != null &&
        (rec.kind == TransferRunner.uploadKind ||
            rec.args['op'] == 'downloadFolder')) {
      final live = _liveTransfer(job.id);
      if (live != null &&
          (live.state == TaskState.failed || live.state == TaskState.paused)) {
        if (live.args.containsKey('replaced') ||
            live.args.containsKey('replacementTxId')) {
          live.args
            ..remove('replaced')
            ..remove('replacementTxId');
        }
        taskCentre.retry(live.id);
      } else if (live == null) {
        _transfers.remove(rec.id);
        final retryArgs = Map<String, Object?>.of(rec.args)
          ..remove('replaced')
          ..remove('replacementTxId');
        taskCentre.enqueue(
          rec.kind,
          key: rec.key,
          cls: TaskClass.transfer,
          args: retryArgs,
        );
      }
      showToast('Retrying: ${job.name}');
      return;
    }
    final video =
        browser.videos.where((v) => v.id == job.id).firstOrNull ??
        DriveFile(
          id: job.id,
          name: job.name,
          parentId: null,
          relPath: job.relPath,
          inMyDrive: true,
          mimeType: 'video/mp4',
          trashed: rec?.args['trashed'] == true,
          size: job.totalBytes,
          modifiedTime: '',
          durationMs: 0,
          width: 0,
          height: 0,
          thumbStatus: 'ok',
          lastOpened: 0,
        );
    if (_enqueueDownload(video)) showToast('Retrying download: ${job.name}');
  }

  Future<void> cancelDownload(String videoId) async {
    final t = _liveTransfer(videoId);
    if (t == null) return;
    taskCentre.cancel(t.id);
    showToast(
      t.kind == TransferRunner.uploadKind
          ? 'Upload cancelled'
          : 'Download cancelled',
    );
  }

  /// Clears every task that is over or waiting on the user, not just the rows
  /// on screen: failed and interrupted ones (cancelled, so a Replace upload
  /// still restores the original it trashed), cancelled rows and history.
  /// Running and queued work is left alone.
  void clearFinishedTasks() {
    taskCentre.batch(() {
      for (final t in [...taskCentre.live]) {
        if (t.state == TaskState.paused && t.error != null) {
          taskCentre.cancel(t.id);
        }
      }
    });
    _transfers.removeWhere((_, t) => t.state.isTerminal);
    taskCentre.clearFinished();
  }

  /// Reconciles failed uploads and retries retryable non-thumbnail failures.
  Future<({int resolved, int requeued, int retried})> autoFixTasks() async {
    var resolved = 0;
    var requeued = 0;
    try {
      final result = await _files?.uploads?.reconcileFailedUploads();
      if (result != null) {
        resolved = result.resolved;
        requeued = result.requeued;
      }
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Task auto-fix reconciliation failed',
        e,
      );
    }
    final retried = taskCentre.retryAllRetryable(
      where: (t) => !t.key.startsWith('thumb:'),
    );
    final parts = <String>[
      if (resolved > 0) '$resolved already on Drive',
      if (requeued + retried > 0) '${requeued + retried} retrying',
    ];
    showToast(
      parts.isEmpty
          ? 'No automatically fixable tasks found'
          : 'Auto-fix: ${parts.join(', ')}',
    );
    return (resolved: resolved, requeued: requeued, retried: retried);
  }

  /// Resumes a failed or paused download, or queues a new one. A running or
  /// queued download of the same file is left as it is.
  bool _enqueueDownload(DriveFile video) {
    try {
      final t = _liveTransfer(video.id);
      if (t != null &&
          (t.state == TaskState.failed || t.state == TaskState.paused)) {
        taskCentre.retry(t.id);
      } else {
        taskCentre.enqueue(
          TransferRunner.kindName,
          key: 'download:${video.id}',
          cls: TaskClass.transfer,
          args: downloadArgs(video, _backendSettings),
        );
      }
      return true;
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', 'Download error', e, st);
      showToast('Download failed: $e', isError: true);
      return false;
    }
  }

  /// The live download or upload task for a [transferKey].
  TaskRecord? _liveTransfer(String key) => taskCentre.live
      .where((t) => isTransferTask(t) && transferKey(t) == key)
      .firstOrNull;

  void _onTasksChanged() {
    if (_disposed) return;
    final live = <int, TaskRecord>{};
    var thumbsBusy = false;
    for (final t in taskCentre.live) {
      if (isTransferTask(t)) live[t.id] = t;
      thumbsBusy |= t.kind == thumbnailKind && !t.state.isTerminal;
    }
    // Folder previews and stats read thumb states: refresh once a burst of
    // thumbnail work settles (cards pick up each JPEG as it lands).
    if (thumbsBusy) {
      _thumbsSettledTimer?.cancel();
    } else if (_thumbsBusy) {
      _thumbsSettledTimer = Timer(const Duration(seconds: 3), () {
        if (!_disposed) unawaited(refreshAllAfterSync(forceQuota: false));
      });
    }
    _thumbsBusy = thumbsBusy;
    for (final t in _transfers.values) {
      _notifyDownloadIfBackground(t);
    }
    for (final t in live.values) {
      if (!_transfers.containsKey(t.id)) {
        _notifyDownloadIfBackground(t);
      }
    }
    _trackOverallProgress(live.values);
    // Done rows leave at once; cancelled ones stay (until the same file runs
    // again) so the HUD can offer them under Clear.
    _transfers.removeWhere(
      (id, t) => !live.containsKey(id) && t.state != TaskState.cancelled,
    );
    for (final t in live.values) {
      if (_transfers.containsKey(t.id)) continue;
      // A new run of the same file replaces its finished row.
      _transfers.removeWhere((_, o) => transferKey(o) == transferKey(t));
      _transfers[t.id] = t;
    }
    _previousTransferStates.removeWhere((id, _) => !_transfers.containsKey(id));
    _hudDismissed.removeWhere((id, attention) {
      final t = _transfers[id];
      return t == null || _needsAttention(t) != attention;
    });
    // Thumbnail tasks churn by the thousand: react only to transfers. Byte
    // progress reaches [transferTicks] only; rows and states reach chrome.
    final shape = Object.hashAll([
      taskCentre.queuePaused,
      for (final t in _transfers.values) Object.hash(t.id, t.state),
    ]);
    final sig = Object.hash(
      shape,
      Object.hashAll([for (final t in _transfers.values) t.progress]),
    );
    if (sig == _transfersSig) return;
    _transfersSig = sig;
    transferTicks.value = sig;
    for (final b in _browsers) {
      b.refreshPlaceholders();
    }
    if (shape == _transfersShape) return;
    _transfersShape = shape;
    _notify();
  }

  /// Runs while [_transfers] still holds the rows that just finished.
  void _trackOverallProgress(Iterable<TaskRecord> live) {
    double sizeOf(TaskRecord t) => ((t.args['size'] as int?) ?? 0).toDouble();
    for (final t in _transfers.values) {
      if (t.state == TaskState.done) {
        _finishedBytes += _transferTotals.remove(t.id) ?? sizeOf(t);
      }
    }
    var active = false;
    var done = _finishedBytes;
    var total = _finishedBytes;
    for (final t in live) {
      if (t.state != TaskState.running &&
          t.state != TaskState.queued &&
          t.state != TaskState.retrying) {
        continue;
      }
      active = true;
      final pr = progressOf(t);
      final size = pr?.total.toDouble() ?? sizeOf(t);
      _transferTotals[t.id] = size;
      total += size;
      done += pr?.bytes.toDouble() ?? (t.progress ?? 0) * size;
    }
    if (!active) {
      _overallProgress = null;
      _finishedBytes = 0;
      _transferTotals.clear();
    } else if (total > 0) {
      _overallProgress = math.max(_overallProgress ?? 0, done / total);
    }
  }

  DownloadJob _jobFor(TaskRecord t) {
    final a = t.args;
    final size = (a['size'] as int?) ?? 0;
    final name = a['name']! as String;
    final pr = progressOf(t);
    final state = switch (t.state) {
      TaskState.done => DownloadState.done,
      TaskState.cancelled => DownloadState.cancelled,
      TaskState.failed || TaskState.paused => DownloadState.error,
      _ => DownloadState.downloading,
    };
    final dir = a['dir'] as String?;
    return DownloadJob(
      id: transferKey(t),
      name: name,
      // Uploads carry no relPath or local destination.
      relPath: (a['relPath'] ?? a['destRelPath'] ?? '') as String,
      destPath: dir == null
          ? ''
          : p.join(dir, t.resume['dst'] as String? ?? name),
      state: state,
      startedAt: t.createdAt,
      bytesTransferred:
          pr?.bytes ??
          (state == DownloadState.done
              ? size
              : ((t.progress ?? 0) * size).round()),
      totalBytes: pr?.total ?? size,
      speedBytesPerSec: pr?.speed ?? 0,
      etaSeconds: pr?.etaSeconds,
      error: t.state == TaskState.paused ? (t.error ?? 'Paused') : t.error,
    );
  }

  /// Mirrors MacosMountController's apply decision: false only when the mount
  /// is up, the deployed script is what the current settings render, and
  /// nothing but live fields (bwlimit, log level, app-only settings) differs
  /// from them.
  bool settingsNeedRemount(RcloneBackendSettings next) {
    final cur = _backendSettings;
    return _deployedNeedsRemount ||
        !(_mountStatus?.mounted ?? false) ||
        next.mountDir != cur.mountDir ||
        next.mountHost != cur.mountHost ||
        next.rcloneConfigPath != cur.rcloneConfigPath ||
        next.enableRc != cur.enableRc ||
        MacosMountController.requiresRemount(
          cur.buildServeNfsCommandPreview(),
          next.buildServeNfsCommandPreview(),
        );
  }

  /// After an apply that kept the mount: pushes the rc-live fields. The script
  /// already holds them, so a failure only delays them to the next remount.
  Future<void> _applyLiveSettings(
    RcloneBackendSettings previous,
    RcloneBackendSettings s,
  ) async {
    final bw = s.bwLimit.trim() != previous.bwLimit.trim();
    final log = s.logLevel != previous.logLevel;
    final rc = s.enableRc ? transfers?.rc : null;
    var live = rc != null || !(bw || log);
    if (rc != null) {
      try {
        if (bw) await rc.setBwLimit(s.bwLimit);
        if (log) await rc.setLogLevel(s.logLevel);
      } on RcException catch (e) {
        live = false;
        AppLogger.instance.warn('GalleryController', 'Live rc apply failed', e);
      }
    }
    if (_disposed) return;
    showToast(
      live ? 'Settings applied without remounting' : 'Settings saved. Bandwidth limit and log level apply at the next remount.',
      isError: !live,
    );
  }

  /// Running rc jobs die with a remount: pause them first, resume after.
  /// Waiting ones too, or they start as the running ones stop.
  /// Only ids this call paused: one already stopping for the user's own
  /// pause stays paused after the mount op.
  List<int> _pauseRunningTransfers() => <int>[
    for (final t in taskCentre.live)
      if (isTransferTask(t) &&
          (t.state == TaskState.running ||
              t.state == TaskState.queued ||
              t.state == TaskState.retrying) &&
          taskCentre.pause(t.id))
        t.id,
  ];

  /// Pauses into [into], then waits until rclone has let go of every transfer
  /// job, including ones the user paused or cancelled just before: the kill
  /// that follows must not race a stop.
  Future<void> _pauseAndAwaitStop(List<int> into) async {
    into.addAll(_pauseRunningTransfers());
    await taskCentre.whenStopped(<int>[
      for (final t in taskCentre.live)
        if (isTransferTask(t)) t.id,
    ]);
  }

  Future<void> refreshRcRemountNotice() async {
    final check = rcRemountCheck;
    if (check == null) return;
    final needed = _backendSettings.enableRc && await check();
    if (_disposed || needed == _rcRemountNeeded) return;
    _rcRemountNeeded = needed;
    _notify();
  }

  Future<void> revealDownloadInFinder(DownloadJob job) async {
    if (job.destPath.isEmpty) return;
    await hostBridge.revealInFinder(job.destPath);
  }

  void openSettings() {
    if (_settingsOpen) return;
    _settingsOpen = true;
    browser.closeSearchPopover();
    _lastApplyResult = null;
    _notify();
    unawaited(
      Future.wait<void>(<Future<void>>[
        refreshMountStatus(),
        refreshStats(),
        loadBackendSettings(),
        refreshAvailableRemotes(),
        refreshRecentMountLogs(),
        refreshRcRemountNotice(),
      ]),
    );
  }

  void closeSettings() {
    if (!_settingsOpen) return;
    _settingsOpen = false;
    _notify();
  }

  void toggleSettings() {
    if (_settingsOpen) {
      closeSettings();
    } else {
      openSettings();
    }
  }

  /// Selects [file] and shows it in the docked details panel (the Quick Look
  /// fallback for web-only or offline files), hiding Preview & Organize if open.
  void openInspector(DriveFile file) {
    if (_settingsOpen) {
      _settingsOpen = false;
      _notify();
    }
    if (_previewPanelOpen) {
      setPreviewPanelOpen(false);
    }
    browser
      ..closeSearchPopover()
      ..showItemDetails(file.id);
  }

  /// Opens [folder] in the docked details panel, hiding Preview & Organize if
  /// open. Works for both grid/list folders and sidebar folders.
  void openFolderInspector(SubfolderCard folder) {
    if (_settingsOpen) {
      _settingsOpen = false;
      _notify();
    }
    if (activeSection != WorkspaceSection.browser) {
      selectWorkspaceSection(WorkspaceSection.browser);
    }
    if (_previewPanelOpen) {
      setPreviewPanelOpen(false);
    }
    browser
      ..closeSearchPopover()
      ..showFolderDetails(folder);
  }

  /// Transfers paused by an eject, resumed by the next mount.
  final List<int> _pausedByEject = <int>[];

  /// Set by an eject: new transfers wait for the next mount.
  bool _ejectHoldsTransfers = false;

  /// Any path that brings the mount back resumes what Eject paused.
  void _resumeEjectedTransfers(MountStatus status) {
    if (!status.mounted) return;
    _ejectHoldsTransfers = false;
    _syncTransferHold();
    _pausedByEject.forEach(taskCentre.resume);
    _pausedByEject.clear();
  }

  /// Toasts and returns true when running transfers forbid an eject.
  bool _refuseEjectForRunningTransfers() {
    // A running transfer is an rc job: unmounting would kill it mid-file.
    final running = taskCentre.live
        .where((t) => isTransferTask(t) && t.state == TaskState.running)
        .length;
    if (running == 0) return false;
    showToast(
      running == 1
          ? '1 transfer is still running. Pause it or wait, then eject.'
          : '$running transfers are still running. Pause them or wait, then eject.',
      isError: true,
    );
    return true;
  }

  void _applyEjectResult(MountStatus status, List<int> paused) {
    _mountToken++; // a refresh already in flight must not overwrite this
    _mountStatus = status;
    // An error is a refusal (uploads pending, mount state unknown) even
    // when the mount check could not tell it was still mounted.
    if (status.mounted || status.error != null) {
      paused.forEach(taskCentre.resume);
      showToast(status.error ?? 'Could not eject RcloneDrive', isError: true);
      return;
    }
    _videoPrewarmer
      ..cancelPending()
      ..clearCache();
    _pausedByEject.addAll(paused);
    _ejectHoldsTransfers = true;
    showToast('RcloneDrive ejected');
  }

  /// Unmounts and stays unmounted until the user mounts again.
  Future<void> ejectMount() => _runMountSettingsOp<void>(null, () async {
    if (_isMountBusy || _refuseEjectForRunningTransfers()) return;
    _isMountBusy = true;
    _notify();
    final paused = <int>[];
    // A debounced warmup must not open a file on the mount mid-unmount.
    _videoPrewarmer.cancelPending();
    try {
      await _pauseAndAwaitStop(paused);
      if (_disposed) return;
      final status = await mountController.unmount();
      if (_disposed) return;
      _applyEjectResult(status, paused);
    } catch (e, st) {
      paused.forEach(taskCentre.resume);
      AppLogger.instance.error('GalleryController', 'Eject error', e, st);
      if (!_disposed) showToast('Eject error: $e', isError: true);
    } finally {
      if (!_disposed) {
        _isMountBusy = false;
        _notify();
      }
    }
  });

  Future<void> startOrRestartMount() async {
    // A click from the previous frame must not queue another restart.
    if (_mountSettingsLocked) return;
    await _runMountSettingsOp<void>(null, () async {
      _isMountBusy = true;
      _notify();
      final paused = <int>[];
      try {
        await _pauseAndAwaitStop(paused);
        if (_disposed) return;
        final status = await mountController.startOrRestartMount();
        if (_disposed) return;
        _mountToken++; // a refresh already in flight must not overwrite this
        _mountStatus = status;
        _videoPrewarmer.clearCache();
        _resumeEjectedTransfers(status);
        // The fast status above skips stale disk metrics (reads 0 B).
        unawaited(refreshMountStatus());
        showToast(
          status.mounted
              ? 'RcloneDrive mount is active'
              : (status.error ?? 'Mount restart did not connect'),
          isError: !status.mounted,
        );
      } catch (e, st) {
        AppLogger.instance.error(
          'GalleryController',
          'Mount restart error',
          e,
          st,
        );
        showToast('Mount error: $e', isError: true);
      } finally {
        paused.forEach(taskCentre.resume);
        if (!_disposed) {
          _isMountBusy = false;
          _notify();
          unawaited(refreshRcRemountNotice());
        }
      }
    });
  }

  /// Whether the clear succeeded; failures are already toasted.
  Future<bool> clearVfsStreamingCache() async {
    if (_isClearingCache) return false;
    _isClearingCache = true;
    _notify();
    try {
      final freedBytes = await mountController.clearVfsStreamingCache();
      if (_disposed) return false;
      _videoPrewarmer.clearCache();
      await refreshMountStatus();
      if (activeSection == WorkspaceSection.cleanup) {
        unawaited(loadCleanupAssistant());
      }
      showToast(
        'Cleared ${formatBytes(freedBytes)} from temporary streaming cache',
      );
      return true;
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', 'Clear cache error', e, st);
      showToast('Failed to clear streaming cache: $e', isError: true);
      return false;
    } finally {
      if (!_disposed) {
        _isClearingCache = false;
        _notify();
      }
    }
  }

  Future<MountApplyResult?> applyBackendSettingsAndRemount(
    RcloneBackendSettings settings,
  ) async {
    final validationError = settings.validate();
    if (validationError != null) {
      showToast(validationError, isError: true);
      return null;
    }
    if (!_allowsBackendIdentity(settings)) {
      _reportBackendIdentityChange();
      return null;
    }
    return _runMountSettingsOp<MountApplyResult?>(null, () async {
      if (_isApplyingSettings) return null;
      _isApplyingSettings = true;
      _lastApplyResult = null;
      _notify();

      // A live-only apply keeps the mount, so running rc jobs keep going. Pause
      // only when the controller is about to restart it, at its own decision.
      final paused = <int>[];
      try {
        if (mountController is MacosMountController) {
          final mountDirError = await RcloneBackendSettings.mountDirErrorAsync(
            settings.mountDir,
            requireHomeDir(),
            activeMountDir: _mountStatus?.mounted == true
                ? _mountStatus?.mountDir
                : null,
          );
          if (_disposed) return null;
          if (mountDirError != null) {
            showToast(mountDirError, isError: true);
            return null;
          }
        }
        final result = await mountController.applySettingsAndRemount(
          settings,
          beforeRemount: () => _pauseAndAwaitStop(paused),
        );
        if (_disposed) return null;
        _lastApplyResult = result;
        // Any apply may have restarted rclone; re-warming is cheap.
        _videoPrewarmer.clearCache();
        _mountToken++; // a refresh already in flight must not overwrite this
        _mountStatus = result.status;
        _resumeEjectedTransfers(result.status);
        // The fast status above skips stale disk metrics (reads 0 B).
        unawaited(refreshMountStatus());
        if (result.success) {
          final previous = _backendSettings;
          _settingsToken++; // a slower load started earlier must not win
          _backendSettings = settings;
          libraryService.updateBackendSettings(settings);
          taskCentre.setTransferCap(settings.maxConcurrentDownloads);
          if (result.remounted) {
            showToast('Settings applied and RcloneDrive remounted');
          } else {
            await _applyLiveSettings(previous, settings);
          }
        } else if (result.rolledBack) {
          showToast(
            result.error ??
                'Remount failed — automatically rolled back to previous script',
            isError: true,
          );
        } else {
          showToast(
            result.error ?? 'Failed to apply backend settings',
            isError: true,
          );
        }
        unawaited(refreshRecentMountLogs());
        return result;
      } catch (e, st) {
        AppLogger.instance.error(
          'GalleryController',
          'Apply backend settings error',
          e,
          st,
        );
        showToast('Failed to apply settings: $e', isError: true);
        return null;
      } finally {
        paused.forEach(taskCentre.resume);
        if (!_disposed) {
          _isApplyingSettings = false;
          _notify();
          unawaited(refreshRcRemountNotice());
          unawaited(_refreshDeployedNeedsRemount());
        }
      }
    });
  }

  Future<RcloneBackendSettings?> resetBackendSettingsToDefaults() async {
    return _runMountSettingsOp<RcloneBackendSettings?>(null, () async {
      if (_isResettingSettings) return null;
      _isResettingSettings = true;
      _notify();
      try {
        // The controller keeps the remote and rclone.conf on disk; while
        // file services are live, memory keeps them too.
        var defaults = await mountController.resetSettingsToDefaults();
        if (_disposed) return null;
        if (_files != null) {
          defaults = defaults.copyWith(
            remoteName: _backendSettings.remoteName,
            rcloneConfigPath: _backendSettings.rcloneConfigPath,
          );
        }
        _settingsToken++;
        _backendSettings = defaults;
        libraryService.updateBackendSettings(defaults);
        taskCentre.setTransferCap(defaults.maxConcurrentDownloads);
        _lastApplyResult = null;
        showToast('Reset backend settings to defaults');
        return defaults;
      } catch (e, st) {
        AppLogger.instance.error(
          'GalleryController',
          'Reset settings error',
          e,
          st,
        );
        showToast('Failed to reset settings: $e', isError: true);
        return null;
      } finally {
        if (!_disposed) {
          _isResettingSettings = false;
          _notify();
        }
      }
    });
  }

  Future<bool> updateMountHost(String newHost) async {
    final trimmed = newHost.trim();
    if (!_validMountHost(trimmed)) {
      showToast(
        'Invalid hostname. Use letters, digits, dots, or hyphens.',
        isError: true,
      );
      return false;
    }
    return _runMountSettingsOp<bool>(false, () async {
      if (_isUpdatingHost) return false;
      _isUpdatingHost = true;
      _notify();
      final paused = <int>[];
      try {
        // Same path as Apply: pause running transfers if rclone restarts.
        final current = await mountController.loadSettings();
        if (_disposed) return false;
        if (!_allowsBackendIdentity(current)) {
          _reportBackendIdentityChange();
          return false;
        }
        final nextSettings = current.copyWith(mountHost: trimmed);
        final result = await mountController.applySettingsAndRemount(
          nextSettings,
          beforeRemount: () => _pauseAndAwaitStop(paused),
        );
        if (_disposed) return false;
        _mountToken++;
        _mountStatus = result.status;
        final ok = result.success && result.status.mountHost == trimmed;
        _resumeEjectedTransfers(result.status);
        if (ok) {
          _settingsToken++;
          _backendSettings = nextSettings;
          libraryService.updateBackendSettings(_backendSettings);
          taskCentre.setTransferCap(_backendSettings.maxConcurrentDownloads);
          showToast('Updated MOUNT_HOST to $trimmed');
        } else {
          showToast('Failed to update MOUNT_HOST', isError: true);
        }
        await refreshMountStatus();
        return ok;
      } catch (e, st) {
        AppLogger.instance.error(
          'GalleryController',
          'Update host error',
          e,
          st,
        );
        showToast('Error updating MOUNT_HOST: $e', isError: true);
        return false;
      } finally {
        paused.forEach(taskCentre.resume);
        if (!_disposed) {
          _isUpdatingHost = false;
          _notify();
        }
      }
    });
  }

  static bool _validMountHost(String host) {
    return RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(host);
  }

  // ---- file operations (Phase 5 binds menus, shortcuts and drag to these) ----

  /// Runs one op, toasting [done] with Undo on success and the reason on
  /// failure. Returns null when it failed or nothing can run.
  Future<OpResult?> _op(
    Future<OpResult> Function(FileOperationsService ops) run,
    String Function(OpResult r) done,
  ) async {
    final ops = fileOps;
    if (ops == null) {
      showToast('File operations are not available', isError: true);
      return null;
    }
    try {
      final r = await run(ops);
      if (!_disposed && r.batchId != null) _showUndoToast(done(r));
      return r;
    } on FileOpException catch (e) {
      showToast(e.message, isError: true);
    } on OpExecutionError catch (e) {
      showToast(e.message, isError: true);
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', 'File operation', e, st);
      showToast('Could not change the file: $e', isError: true);
    }
    return null;
  }

  /// Only the newest change's toast offers Undo, so Undo always undoes it.
  void _showUndoToast(String message) {
    final old = _undoToastId;
    if (old != null) dismissToast(old);
    _undoToastId = showToast(message, actionLabel: 'Undo', onAction: undo);
  }

  static String _count(int n, String one) => n == 1 ? one : '$n items';

  /// How a toast names [ids] once [applied] of them changed. Names are read
  /// now: after the op the item may have left the results, and with several
  /// ids a single applied one may not be the first.
  static String Function(int applied) _named(BrowserState b, List<String> ids) {
    final name = ids.length == 1 ? '“${b.nameOf(ids.first)}”' : null;
    return (n) => n == 1 ? (name ?? '1 item') : '$n items';
  }

  Future<OpResult?> renameItem(String id, String name) =>
      _op((ops) => ops.rename(id, name), (_) => 'Renamed to “${name.trim()}”');

  // Names come from the browser active when the op started.
  Future<OpResult?> moveItems(List<String> ids, String destFolderId) {
    final named = _named(browser, ids);
    return _op(
      // Blocking, so Cancel leaves the whole selection where it was.
      (ops) => ops.moveBatch(
        ids,
        destFolderId,
        onBatchConflict: resolveConflicts,
        nonBlocking: false,
      ),
      (r) => 'Moved ${named(r.applied)}',
    );
  }

  /// Files only: Drive cannot copy folders.
  Future<OpResult?> copyItems(List<String> fileIds, {String? destFolderId}) {
    final named = _named(browser, fileIds);
    return _op(
      (ops) => ops.copyBatch(
        fileIds,
        destFolderId: destFolderId,
        onBatchConflict: resolveConflicts,
        nonBlocking: false,
      ),
      (r) => 'Copied ${named(r.applied)}',
    );
  }

  /// True when something was moved to Trash; false when nothing was (the
  /// selection went stale, a check failed or the op failed).
  Future<bool> trashConfirmedDuplicates(List<String> ids) async {
    duplicateTrashProgress.value = (
      done: 0,
      total: ids.length,
      label: 'Checking duplicate selection…',
    );
    try {
      final scan = await libraryService.scanDuplicates(
        includeVisuallySimilar: false,
      );
      if (_disposed) return false;
      final eligible = {
        for (final g in scan.groups)
          if (g.confidence == DuplicateConfidence.confirmedIdentical &&
              g.checksumVerified &&
              g.files.any((f) => f.id == g.recommendedKeeperId))
            for (final f in g.removableFiles) f.id,
      };
      if (ids.isEmpty || !ids.every(eligible.contains)) {
        showToast(
          'Duplicate selection changed; review the new scan.',
          isError: true,
        );
        await loadDuplicates();
        return false;
      }
      // The index can be stale: never trash copies whose keeper is gone.
      var toTrash = ids;
      final drive = _files?.drive;
      if (drive != null) {
        final picked = ids.toSet();
        final groupsToCheck = <(DuplicateGroup group, List<String> mine)>[
          for (final g in scan.groups)
            if (g.removableFiles.any((f) => picked.contains(f.id)))
              (
                g,
                [
                  for (final f in g.removableFiles)
                    if (picked.contains(f.id)) f.id,
                ],
              ),
        ];
        final totalGroups = groupsToCheck.length;
        var checked = 0;
        var skipped = 0;
        toTrash = <String>[];
        duplicateTrashProgress.value = (
          done: 0,
          total: totalGroups,
          label: 'Verifying originals (0 / $totalGroups)…',
        );

        // Verify keepers with bounded concurrency (DriveRateGate throttles API).
        const concurrency = 6;
        var nextIndex = 0;
        ({Object error, StackTrace stack})? firstFailure;
        Future<void> worker() async {
          while (!_disposed && firstFailure == null) {
            final idx = nextIndex++;
            if (idx >= groupsToCheck.length) return;
            final (g, mine) = groupsToCheck[idx];
            try {
              final keeper = await drive.get(g.recommendedKeeperId);
              if (_disposed) return;
              if (keeper == null || keeper.trashed) {
                skipped++;
              } else {
                toTrash.addAll(mine);
              }
              checked++;
              if (firstFailure == null) {
                duplicateTrashProgress.value = (
                  done: checked,
                  total: totalGroups,
                  label: 'Verifying originals ($checked / $totalGroups)…',
                );
              }
            } catch (e, st) {
              firstFailure ??= (error: e, stack: st);
            }
          }
        }

        final workerCount = concurrency < totalGroups
            ? concurrency
            : totalGroups;
        await Future.wait<void>([
          for (var i = 0; i < workerCount; i++) worker(),
        ]);
        if (_disposed) return false;
        if (firstFailure case final failure?) {
          Error.throwWithStackTrace(failure.error, failure.stack);
        }
        if (skipped > 0) {
          showToast(
            'Kept $skipped duplicate ${skipped == 1 ? 'group' : 'groups'}: the original is no longer on Drive. Sync and review again.',
            severity: ToastSeverity.warning,
          );
        }
      }
      if (toTrash.isNotEmpty) {
        duplicateTrashProgress.value = (
          done: 1,
          total: 1,
          label: 'Moving ${toTrash.length} files to Trash…',
        );
        final result = await trashItems(toTrash);
        return result != null && result.applied > 0;
      }
    } catch (e) {
      if (!_disposed) {
        showToast('Could not verify duplicate selection: $e', isError: true);
      }
    } finally {
      if (!_disposed) duplicateTrashProgress.value = null;
    }
    return false;
  }

  Future<void> trashEmptyFolders(List<String> ids) async {
    final drive = _files?.drive;
    if (drive == null) {
      showToast(
        'Cannot verify empty folders while Drive is unavailable.',
        isError: true,
      );
      return;
    }
    final names = <String, String>{
      for (final f in _cleanupReport?.emptyFolders ?? const <DriveFolder>[])
        f.id: f.name,
    };
    try {
      const maxConcurrentChecks = 4;
      final results = List<bool?>.filled(ids.length, null);
      var nextIndex = 0;
      Object? firstError;
      StackTrace? firstStack;

      Future<void> worker() async {
        while (!_disposed && firstError == null) {
          final index = nextIndex++;
          if (index >= ids.length) return;
          try {
            results[index] = await drive.isFolderEmpty(ids[index]);
          } on Object catch (e, st) {
            if (firstError == null) {
              firstError = e;
              firstStack = st;
            }
            return;
          }
        }
      }

      final workerCount = ids.length < maxConcurrentChecks
          ? ids.length
          : maxConcurrentChecks;
      await Future.wait<void>(<Future<void>>[
        for (var i = 0; i < workerCount; i++) worker(),
      ]);
      if (_disposed) return;
      if (firstError != null) {
        Error.throwWithStackTrace(firstError!, firstStack!);
      }

      final empty = <String>[];
      final skipped = <String>[];
      for (var i = 0; i < ids.length; i++) {
        if (results[i] == true) {
          empty.add(ids[i]);
        } else {
          skipped.add(names[ids[i]] ?? ids[i]);
        }
      }
      if (skipped.isNotEmpty) {
        showToast(
          'Kept ${skipped.map((n) => '“$n”').join(', ')}: no longer empty.',
          isError: true,
        );
      }
      if (empty.isNotEmpty) {
        final result = await _op(
          (ops) => ops.trashEmptyFolders(empty),
          (r) => 'Moved ${r.applied} empty folder(s) to Trash',
        );
        if (result != null) await result.settled;
      }
    } catch (e) {
      if (!_disposed) showToast('Could not verify folders: $e', isError: true);
    } finally {
      if (!_disposed && activeSection == WorkspaceSection.cleanup) {
        await loadCleanupAssistant();
      }
    }
  }

  /// Moves stale upload temporaries to the Drive Trash. They are not library
  /// items, so no browser names them; Undo still restores them.
  Future<OpResult?> trashTransientArtifacts(List<String> ids) async {
    final names = <String, String>{
      for (final a
          in _cleanupReport?.transientArtifacts ?? const <CleanupItemRef>[])
        a.id: a.name,
    };
    final one = ids.length == 1 ? names[ids.first] : null;
    final result = await _op(
      (ops) => ops.trash(ids),
      (r) => r.applied == 1 && one != null
          ? 'Moved \u201c$one\u201d to Trash'
          : 'Moved ${r.applied} upload '
                '${r.applied == 1 ? 'temporary' : 'temporaries'} to Trash',
    );
    if (result != null &&
        !_disposed &&
        activeSection == WorkspaceSection.cleanup) {
      unawaited(loadCleanupAssistant());
    }
    return result;
  }

  /// Moves to the Drive Trash. Nothing is ever deleted permanently.
  Future<OpResult?> trashItems(List<String> ids) async {
    final named = _named(browser, ids);
    final idSet = ids.toSet();
    // Read before the op: the refreshed tree no longer holds trashed folders.
    final insideTrashed = <BrowserState, String>{
      for (final tab in _browsers)
        if (_folderChain(tab.query.folderId).any(idSet.contains))
          tab: tab.query.folderId,
    };
    final result = await _op(
      (ops) => ops.trash(ids),
      (r) => 'Moved ${named(r.applied)} to Trash',
    );
    if (result != null && result.applied > 0) {
      for (final id in ids) {
        _openedExternalFiles.remove(id);
      }
      for (final tab in _browsers) {
        tab.clearInspectedFolderIfIn(idSet);
        // Only a tab still on the folder it was read on; it may have moved.
        if (insideTrashed[tab] == tab.query.folderId) {
          tab.selectScope(tab.query.scope);
        }
      }
    }
    if (result != null &&
        !_disposed &&
        activeSection != WorkspaceSection.browser) {
      unawaited(refreshStats());
      if (activeSection == WorkspaceSection.duplicates) {
        unawaited(loadDuplicates());
      } else if (activeSection == WorkspaceSection.cleanup) {
        unawaited(loadCleanupAssistant());
      } else if (activeSection == WorkspaceSection.analytics) {
        unawaited(loadStorageAnalytics());
      }
    }
    return result;
  }

  Future<OpResult?> restoreItems(List<String> ids) {
    final named = _named(browser, ids);
    return _op(
      (ops) => ops.restore(ids),
      (r) => 'Restored ${named(r.applied)}',
    );
  }

  /// Creates a folder in [parentId] (default: the folder shown) and selects
  /// it once the view refreshes.
  Future<OpResult?> newFolder({
    String? parentId,
    String name = 'untitled folder',
  }) async {
    final b = browser;
    final dest = parentId ?? b.currentFolderId;
    if (dest == null) {
      showToast(newFolderRefusal ?? 'No folder to add to', isError: true);
      return null;
    }
    final r = await _op(
      (ops) => ops.newFolder(dest, name: name),
      (_) => 'Created a new folder',
    );
    final id = r?.newIds.firstOrNull;
    if (id != null && !_disposed) {
      await b.requery();
      if (b.selection.order.contains(id)) b.showItemDetails(id);
    }
    return r;
  }

  Future<void> undo() => _unwind(redo: false);

  Future<void> redo() => _unwind(redo: true);

  Future<void> _unwind({required bool redo}) async {
    final ops = fileOps;
    if (ops == null || !(redo ? ops.canRedo : ops.canUndo)) return;
    final old = _undoToastId;
    if (old != null) dismissToast(old);
    try {
      await (redo ? ops.redo() : ops.undo());
    } catch (e) {
      showToast(
        'Could not ${redo ? 'redo' : 'undo'}: ${e is FileOpException ? e.message : e}',
        isError: true,
      );
    }
  }

  /// Download for a selected file or folder.
  Future<void> downloadItem(String id) async {
    final b = browser;
    final folder = b.subfolders.where((f) => f.id == id).firstOrNull;
    if (folder != null) return downloadFolder(folder);
    final file = b.videos.where((f) => f.id == id).firstOrNull;
    if (file != null) await startDownload(file);
  }

  Future<void> downloadFolder(SubfolderCard folder) async {
    final up = uploads;
    if (up == null) {
      showToast('Folder downloads are not available', isError: true);
      return;
    }
    try {
      up.downloadFolder(folder);
      showToast(
        'Downloading "${folder.name}" to ${_backendSettings.downloadsDir}',
      );
    } catch (e) {
      showToast('Download failed: $e', isError: true);
    }
  }

  /// Uploads [paths] (default: asks with the open panel) into [destFolderId]
  /// (default: the folder shown). Refused per [UploadService.refusal].
  Future<void> uploadItems({
    List<String>? paths,
    String? destFolderId,
    bool move = false,
  }) async {
    final up = uploads;
    final b = browser;
    final dest = destFolderId ?? b.currentFolderId;
    final refused = up == null || dest == null
        ? uploadRefusal
        : up.refusal(dest);
    if (refused != null || up == null || dest == null) {
      showToast(refused ?? 'Uploads are not available', isError: true);
      return;
    }
    final chosen = paths ?? await _chooseUploadItems();
    if (chosen.isEmpty || _disposed) return;
    // Reading a big folder can take a moment before the review opens.
    final slow = Timer(
      const Duration(milliseconds: 400),
      () => showToast('Checking for name conflicts…'),
    );
    try {
      final tasks = await up.planBatch(
        chosen,
        dest,
        resolver: (c) => resolveUploadConflict(c, dest),
        batchResolver: (conflicts) {
          slow.cancel();
          return resolveUploadConflicts(conflicts, dest);
        },
        moveSources: move,
        nonBlocking: false,
      );
      if (tasks.isNotEmpty) {
        showToast(
          '${move ? 'Moving' : 'Uploading'} '
          '${_count(tasks.length, '“${tasks.first.args['name']}”')}'
          '${move ? ' to Drive' : ''}',
        );
      }
    } catch (e) {
      showToast(
        e is StateError ? e.message : 'Upload failed: $e',
        isError: true,
      );
    } finally {
      slow.cancel();
    }
    b.refreshPlaceholders();
    _notify();
  }

  /// The file-ops resolver: asks [conflictPrompt], keeps both without one.
  Future<ConflictResolution?> resolveConflict(NameConflict c) async {
    final prompt = conflictPrompt;
    if (prompt == null) {
      return const ConflictResolution(
        action: ConflictAction.keepBoth,
        applyToAll: true,
      );
    }
    final answer = await prompt(c);
    if (answer == null || answer.action == ConflictDialogAction.stop) {
      return null;
    }
    return ConflictResolution(
      action: switch (answer.action) {
        ConflictDialogAction.keepBoth => ConflictAction.keepBoth,
        ConflictDialogAction.replace => ConflictAction.replace,
        ConflictDialogAction.skip => ConflictAction.skip,
        ConflictDialogAction.rename => ConflictAction.rename,
        ConflictDialogAction.merge => ConflictAction.merge,
        ConflictDialogAction.resume => ConflictAction.resume,
        ConflictDialogAction.stop => ConflictAction.stop,
      },
      applyToAll: answer.applyToAll,
      customName: answer.customName,
    );
  }

  /// Asks about all [conflicts] at once. A lone one gets the dialog with the
  /// full comparison and Rename.
  Future<ConflictBatchResolution?> resolveConflicts(
    List<NameConflict> conflicts,
  ) async {
    if (conflicts case [final only] when only.children.isEmpty) {
      final answer = await resolveConflict(only);
      return answer == null
          ? null
          : ConflictBatchResolution(perConflict: {only.id: answer});
    }
    final prompt = conflictReviewPrompt;
    if (prompt == null) {
      const keepBoth = ConflictResolution(action: ConflictAction.keepBoth);
      return const ConflictBatchResolution(
        fileDefault: keepBoth,
        folderDefault: keepBoth,
      );
    }
    final answers = await prompt(conflicts);
    if (answers == null) return null;
    return ConflictBatchResolution(
      perConflict: {
        for (final MapEntry(:key, :value) in answers.entries)
          key: ConflictResolution(action: value),
      },
    );
  }

  Future<UploadConflictBatchResolution?> resolveUploadConflicts(
    List<UploadConflict> conflicts,
    String destFolderId,
  ) async {
    final batch = await resolveConflicts([
      for (final c in conflicts) _asNameConflict(c, destFolderId),
    ]);
    if (batch == null) return null;
    return UploadConflictBatchResolution(
      perConflict: {
        for (final MapEntry(:key, :value) in batch.perConflict.entries)
          key: _asUploadResolution(value),
      },
      fileDefault: switch (batch.fileDefault) {
        final r? => _asUploadResolution(r),
        null => null,
      },
      folderDefault: switch (batch.folderDefault) {
        final r? => _asUploadResolution(r),
        null => null,
      },
    );
  }

  static const _videoExtensions = {
    '.mp4',
    '.m4v',
    '.mov',
    '.mkv',
    '.webm',
    '.avi',
    '.wmv',
    '.flv',
    '.mpg',
    '.mpeg',
    '.3gp',
  };

  /// Opens one side of a conflict: the incoming item, or the [existing] one.
  Future<void> openConflictFile(NameConflict c, {required bool existing}) =>
      _userAction('Could not open “${c.name}”', null, () async {
        final local = existing ? null : c.incomingPath;
        if (local != null) {
          // Drive often labels a video application/octet-stream.
          if (!_videoExtensions.contains(p.extension(local).toLowerCase()) &&
              !(c.existingMimeType ?? '').startsWith('video/')) {
            await hostBridge.showQuickLook(local);
            return;
          }
          final player = _backendSettings.preferredPlayerApp.trim();
          final opened =
              (player.isNotEmpty &&
                  await hostBridge.openInPlayer(
                    local,
                    playerAppPath: player,
                  )) ||
              await hostBridge.openInPlayer(local);
          if (!opened) showToast('Could not open “${c.name}”', isError: true);
          return;
        }
        final id = existing ? c.existingId : c.incomingId;
        final file = id == null ? null : await libraryService.getFile(id);
        if (_disposed) return;
        // Another file may have taken a trashed one's path.
        if (file == null || file.trashed) {
          showToast('“${c.name}” is no longer there', isError: true);
          return;
        }
        await openFile(file);
      });

  /// The upload resolver, through the same prompt.
  Future<UploadConflictResolution?> resolveUploadConflict(
    UploadConflict c,
    String destFolderId,
  ) async {
    final choice = await resolveConflict(_asNameConflict(c, destFolderId));
    return choice == null ? null : _asUploadResolution(choice);
  }

  static NameConflict _asNameConflict(UploadConflict c, String destFolderId) =>
      NameConflict(
        id: c.id,
        children: [
          for (final n in c.children) _asNameConflict(n, n.destFolderId),
        ],
        name: c.name,
        existingName: c.existingName,
        destFolderId: destFolderId,
        destPathBreadcrumb: c.destPathBreadcrumb,
        existingId: c.existingId,
        existingIsFolder: c.existingIsFolder,
        incomingIsFolder: c.incomingIsFolder,
        existingIsNonEmptyFolder: c.existingIsNonEmptyFolder,
        isCaseOnlyCollision: c.isCaseOnlyCollision,
        isReadOnlyDestination: c.isReadOnlyDestination,
        canResumePartial: c.canResumePartial,
        isIdentical: c.isIdentical,
        remainingQuotaBytes: c.remainingQuotaBytes,
        incomingSize: c.incomingSize,
        existingSize: c.existingSize,
        incomingModifiedTime: c.incomingModifiedTime,
        existingModifiedTime: c.existingModifiedTime,
        incomingWidth: c.incomingWidth,
        incomingHeight: c.incomingHeight,
        incomingDurationMs: c.incomingDurationMs,
        existingWidth: c.existingWidth,
        existingHeight: c.existingHeight,
        existingDurationMs: c.existingDurationMs,
        incomingIsLocal: c.incomingIsLocal,
        existingIsLocal: c.existingIsLocal,
        incomingPath: c.incomingPath,
        existingPath: c.existingPath,
        incomingMimeType: c.incomingMimeType,
        existingMimeType: c.existingMimeType,
        remaining: c.remaining,
        remainingFiles: c.remainingFiles,
        remainingFolders: c.remainingFolders,
      );

  static UploadConflictResolution _asUploadResolution(
    ConflictResolution choice,
  ) => UploadConflictResolution(
    action: switch (choice.action) {
      ConflictAction.keepBoth => UploadConflictAction.keepBoth,
      ConflictAction.replace => UploadConflictAction.replace,
      ConflictAction.skip => UploadConflictAction.skip,
      ConflictAction.stop => UploadConflictAction.stop,
      ConflictAction.rename => UploadConflictAction.rename,
      ConflictAction.merge => UploadConflictAction.merge,
      ConflictAction.resume => UploadConflictAction.resume,
    },
    applyToAll: choice.applyToAll,
    customName: choice.customName,
  );

  // ---- Phase 7: Duplicates, Storage Analytics, Cleanup & Custom Thumbnails ----

  void _bumpPhase7() {
    if (!_disposed) phase7DataVersion.value++;
  }

  void selectWorkspaceSection(WorkspaceSection section) {
    if (activeSectionNotifier.value == section) {
      if (section == WorkspaceSection.duplicates && _duplicateScan == null) {
        unawaited(loadDuplicates());
      } else if (section == WorkspaceSection.analytics &&
          _storageAnalytics == null) {
        unawaited(loadStorageAnalytics());
      } else if (section == WorkspaceSection.cleanup &&
          _cleanupReport == null) {
        unawaited(loadCleanupAssistant());
      }
      return;
    }
    browser.closeSearchPopover();
    activeSectionNotifier.value = section;
    _notify();
    switch (section) {
      case WorkspaceSection.browser:
        browser.updateWindowTitle();
      case WorkspaceSection.duplicates:
        unawaited(hostBridge.setWindowTitle('Glass Drive — Duplicates'));
        unawaited(loadDuplicates());
      case WorkspaceSection.analytics:
        unawaited(hostBridge.setWindowTitle('Glass Drive — Storage Analytics'));
        unawaited(loadStorageAnalytics());
      case WorkspaceSection.cleanup:
        unawaited(hostBridge.setWindowTitle('Glass Drive — Smart Cleanup'));
        unawaited(loadCleanupAssistant());
    }
  }

  Future<void> refreshDriveQuota({bool forceRefresh = false}) async {
    final token = ++_quotaToken;
    try {
      final quota = await libraryService.getDriveQuota(
        forceRefresh: forceRefresh,
      );
      if (_disposed || token != _quotaToken) return;
      _driveQuota = quota;
      _notify();
      _bumpPhase7();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Drive quota failed', e);
    }
  }

  Future<void> loadDuplicates({bool notifyOnComplete = false}) async {
    final token = ++_duplicatesToken;
    _isLoadingDuplicates = true;
    _bumpPhase7();
    try {
      final result = await libraryService.scanDuplicates();
      if (_disposed || token != _duplicatesToken) return;
      _duplicateScan = result;
      _duplicatesLoadFailed = false;
      final groupIds = <String>{for (final g in result.groups) g.id};
      _hashCheckQueuedGroupIds.retainAll(groupIds);
      if (notifyOnComplete) {
        final count = result.groups.length;
        showToast(
          count == 0
              ? 'Scan complete · No duplicates found'
              : 'Scan complete · $count duplicate ${count == 1 ? 'group' : 'groups'} (${formatBytes(result.totalReclaimableBytes)})',
          severity: ToastSeverity.success,
        );
      }
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Duplicate scan failed',
        e,
        st,
      );
      if (token == _duplicatesToken) _duplicatesLoadFailed = true;
      if (!_disposed) showToast('Could not scan duplicates: $e', isError: true);
    } finally {
      if (!_disposed && token == _duplicatesToken) {
        _isLoadingDuplicates = false;
        _notify();
        _bumpPhase7();
      }
    }
  }

  Future<void> queueDuplicateHashCheck(DuplicateGroup group) async {
    final ids = <String>[for (final f in group.files) f.id];
    if (ids.isEmpty) return;
    try {
      await libraryService.queueDuplicateHashVerification(ids);
      if (_disposed) return;
      _hashCheckQueuedGroupIds.add(group.id);
      _bumpPhase7();
      showToast('Queued content hash verification in Tasks');
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Hash check queue failed',
        e,
        st,
      );
      if (!_disposed) {
        showToast('Could not queue hash check: $e', isError: true);
      }
    }
  }

  Future<void> loadStorageAnalytics({bool notifyOnComplete = false}) async {
    final token = ++_analyticsToken;
    _isLoadingAnalytics = true;
    _bumpPhase7();
    try {
      final results = await Future.wait<Object?>(<Future<Object?>>[
        libraryService.getStorageAnalytics(),
        libraryService.getStorageSnapshots(),
      ]);
      if (_disposed || token != _analyticsToken) return;
      final report = results[0]! as StorageAnalyticsReport;
      final snaps = results[1]! as List<StorageSnapshot>;
      _storageAnalytics = report;
      _analyticsLoadFailed = false;
      _storageSnapshots = snaps;
      if (report.quota != null) {
        _driveQuota = report.quota;
      }
      if (notifyOnComplete) {
        showToast(
          'Storage analytics refreshed (${formatBytes(report.totalBytes)} indexed)',
          severity: ToastSeverity.success,
        );
      }
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Analytics load failed',
        e,
        st,
      );
      if (token == _analyticsToken) _analyticsLoadFailed = true;
      if (!_disposed) {
        showToast('Could not load storage analytics: $e', isError: true);
      }
    } finally {
      if (!_disposed && token == _analyticsToken) {
        _isLoadingAnalytics = false;
        _notify();
        _bumpPhase7();
      }
    }
  }

  Future<void> loadCleanupAssistant({bool notifyOnComplete = false}) async {
    final token = ++_cleanupToken;
    _isLoadingCleanup = true;
    _bumpPhase7();
    try {
      final report = await libraryService.getCleanupReport(
        vfsCacheBytes: _mountStatus?.vfsCacheBytes,
      );
      if (_disposed || token != _cleanupToken) return;
      _cleanupReport = report;
      _cleanupLoadFailed = false;
      if (notifyOnComplete) {
        showToast(
          'Cleanup suggestions refreshed',
          severity: ToastSeverity.success,
        );
      }
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Cleanup load failed',
        e,
        st,
      );
      if (token == _cleanupToken) _cleanupLoadFailed = true;
      if (!_disposed) {
        showToast('Could not load cleanup suggestions: $e', isError: true);
      }
    } finally {
      if (!_disposed && token == _cleanupToken) {
        _isLoadingCleanup = false;
        _notify();
        _bumpPhase7();
      }
    }
  }

  Future<void> clearThumbnailCache({bool orphanedOnly = false}) async {
    if (_isClearingThumbCache) return;
    _isClearingThumbCache = true;
    _notify();
    _bumpPhase7();
    try {
      final freed = await libraryService.clearThumbnailCache(
        orphanedOnly: orphanedOnly,
      );
      if (_disposed) return;
      if (!orphanedOnly) {
        ThumbnailImage.clearLandedCache();
        try {
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
        } catch (e) {
          // Headless tests without an initialized PaintingBinding.
          AppLogger.instance.info(
            'GalleryController',
            'Skipping imageCache clear: $e',
          );
        }
      }
      await Future.wait<void>(<Future<void>>[
        refreshStats(),
        if (!orphanedOnly) refreshFolderTree(),
      ]);
      if (activeSection == WorkspaceSection.cleanup) {
        await loadCleanupAssistant();
      }
      showToast('Cleared ${formatBytes(freed)} from local thumbnail cache');
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Clear thumbnail cache failed',
        e,
        st,
      );
      if (!_disposed) {
        showToast('Could not clear thumbnail cache: $e', isError: true);
      }
    } finally {
      if (!_disposed) {
        _isClearingThumbCache = false;
        _notify();
        _bumpPhase7();
      }
    }
  }

  /// Runs the auto-fix job now on [ids] (videos), replacing each thumbnail
  /// with a sampled frame whether or not its score is poor.
  Future<void> fixThumbnailsFor(List<String> ids) async {
    if (ids.isEmpty) {
      showToast('Select at least one video to fix its thumbnail');
      return;
    }
    try {
      final tasks = await libraryService.queueThumbnailQualityScan(
        fileIds: ids,
        cls: TaskClass.interactive,
        force: true,
      );
      if (_disposed) return;
      showToast(
        ids.length == 1
            ? 'Fixing thumbnail…'
            : 'Fixing ${ids.length} thumbnails…',
      );
      _reportThumbnailFix(tasks);
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Fix thumbnails failed',
        e,
        st,
      );
      if (!_disposed) showToast('Could not fix thumbnails: $e', isError: true);
    }
  }

  /// Toasts what a user-requested fix did once every task has ended.
  void _reportThumbnailFix(List<TaskRecord> tasks) {
    if (tasks.isEmpty) return;
    void check() {
      if (_disposed) {
        taskCentre.removeListener(check);
        return;
      }
      if (!tasks.every((t) => t.state.isTerminal)) return;
      taskCentre.removeListener(check);
      var replaced = 0, kept = 0, unreadable = 0, offline = 0, failed = 0;
      var skipped = 0;
      for (final t in tasks) {
        switch (t.state == TaskState.done ? t.resume['outcome'] : null) {
          case thumbFixReplaced:
            replaced++;
          case thumbFixUnreadable:
            unreadable++;
          case thumbFixOffline:
            offline++;
          case thumbFixKept:
            kept++;
          case _ when t.state == TaskState.done:
            skipped++; // ended before sampling: no thumbnail, or not a video
          default:
            failed++;
        }
      }
      if (tasks.length == 1) {
        showToast(
          replaced == 1
              ? 'Thumbnail updated'
              : kept == 1
              ? 'No better frame found, thumbnail kept'
              : unreadable == 1
              ? 'Could not read frames from this video'
              : offline == 1
              ? 'Video is not available on RcloneDrive'
              : skipped == 1
              ? 'Nothing to fix: no thumbnail to compare against'
              : (tasks.single.error ?? 'Thumbnail fix did not finish'),
          isError: replaced + kept == 0,
        );
        return;
      }
      final parts = <String>[
        'Updated $replaced of ${tasks.length} thumbnails',
        if (kept > 0) '$kept kept',
        if (unreadable > 0) '$unreadable unreadable',
        if (offline > 0) '$offline not on RcloneDrive',
        if (skipped > 0) '$skipped skipped',
        if (failed > 0) '$failed failed',
      ];
      showToast(parts.join(' · '), isError: replaced == 0 && kept == 0);
    }

    taskCentre.addListener(check);
    check();
  }

  Future<ThumbnailScoreInfo?> getThumbnailScore(String fileId) async {
    try {
      return await libraryService.getThumbnailScore(fileId);
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Get thumb score failed', e);
      return null;
    }
  }

  Future<List<ThumbnailCandidate>> extractThumbnailCandidates(
    String fileId, {
    bool Function()? isCancelled,
  }) async {
    try {
      return await libraryService.extractThumbnailCandidates(
        fileId,
        isCancelled: isCancelled,
      );
    } catch (e) {
      AppLogger.instance.warn(
        'GalleryController',
        'Extract thumb candidates failed',
        e,
      );
      return const <ThumbnailCandidate>[];
    }
  }

  Future<ThumbnailCandidate?> extractThumbnailAt(
    String fileId,
    int timestampMs,
  ) async {
    try {
      return await libraryService.extractThumbnailAt(fileId, timestampMs);
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Extract thumb failed', e);
      return null;
    }
  }

  Future<String?> pickCustomThumbnailImage() async {
    final override = chooseCustomThumbnailImage;
    if (override != null) return override();
    final String? path;
    try {
      path = await _chooseImage();
    } on PlatformException catch (e) {
      // The picker could not read or convert the image; cancel stays null.
      if (!_disposed) {
        showToast(e.message ?? 'Could not read the image', isError: true);
      }
      return null;
    }
    if (path == null || _disposed) return null;
    final stat = await File(path).stat();
    if (_disposed) return null;
    // The native picker hands back the original JPEG (any of its extensions)
    // or a transcoded `.jpg`; setCustomThumbnail refuses non-JPEG bytes.
    const types = <String>{'.jpg', '.jpeg', '.jpe', '.png'};
    if (stat.type != FileSystemEntityType.file ||
        !types.contains(p.extension(path).toLowerCase()) ||
        stat.size > 20 * 1024 * 1024) {
      showToast('Choose a JPEG, PNG or HEIC image under 20 MB', isError: true);
      return null;
    }
    return path;
  }

  Future<bool> setCustomThumbnail(
    String fileId, {
    String? sourceImagePath,
    int? timestampMs,
  }) async {
    try {
      final info = await libraryService.setCustomThumbnail(
        fileId,
        sourceImagePath: sourceImagePath,
        timestampMs: timestampMs,
      );
      if (_disposed) return false;
      if (info != null) {
        ThumbnailImage.thumbnailLanded(
          thumbsDirPath: libraryService.thumbsDirPath,
          videoId: fileId,
        );
        showToast('Updated custom thumbnail');
        return true;
      }
      showToast('Could not update thumbnail', isError: true);
      return false;
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Set custom thumbnail failed',
        e,
        st,
      );
      if (!_disposed) {
        showToast('Could not update thumbnail: $e', isError: true);
      }
      return false;
    }
  }

  // ---- sharing ----

  DriveApiClient? get _drive => _files?.drive;

  bool get canShare => _drive != null;

  /// Last list each item's sharing loaded, with the changes made since, so a
  /// failed reload never reads as "nobody has access".
  final _permissions = <String, List<DrivePermission>>{};

  /// Sharing changes made per item: a list asked for before one is outdated.
  final _permissionChanges = <String, int>{};

  Future<List<DrivePermission>> sharePermissions(String id) async {
    final drive = _drive;
    if (drive == null) return const <DrivePermission>[];
    final changes = _permissionChanges[id];
    try {
      final loaded = await drive.permissions(id);
      if (_permissionChanges[id] != changes) return _permissions[id] ?? loaded;
      return _permissions[id] = loaded;
    } catch (e) {
      showToast('Could not load sharing: ${_why(e)}', isError: true);
      return _permissions[id] ?? const <DrivePermission>[];
    }
  }

  Future<String?> shareLink(String id) async {
    try {
      return await _drive?.webViewLink(id);
    } catch (e) {
      return null;
    }
  }

  /// [role] is Drive's: reader, commenter or writer.
  Future<bool> addSharePermission(
    String id, {
    required String email,
    required String role,
    bool notify = true,
  }) async {
    final drive = _drive;
    if (drive == null) return false;
    try {
      final added = await drive.addPermission(
        id,
        emailAddress: email,
        role: role,
        notify: notify,
      );
      _permissionChanges.update(id, (n) => n + 1, ifAbsent: () => 1);
      // Drive answers with the same id for someone who already had access.
      if (_permissions[id] case final known?) {
        _permissions[id] = [
          for (final p in known)
            if (p.id != added.id) p,
          added,
        ];
      }
      showToast('Shared with $email');
      return true;
    } catch (e) {
      showToast('Could not share: ${_why(e)}', isError: true);
      return false;
    }
  }

  Future<bool> removeSharePermission(String id, String permissionId) async {
    final drive = _drive;
    if (drive == null) return false;
    try {
      await drive.removePermission(id, permissionId);
      _permissionChanges.update(id, (n) => n + 1, ifAbsent: () => 1);
      if (_permissions[id] case final known?) {
        _permissions[id] = [
          for (final p in known)
            if (p.id != permissionId) p,
        ];
      }
      return true;
    } catch (e) {
      showToast('Could not remove access: ${_why(e)}', isError: true);
      return false;
    }
  }

  Future<void> copyShareLink(String url) async {
    await hostBridge.copyToClipboard(url);
    showToast('Copied link');
  }

  static String _why(Object e) => e is OpExecutionError ? e.message : '$e';

  /// Returns the toast's id. With [actionLabel] the toast stays longer.
  int showToast(
    String message, {
    bool isError = false,
    ToastSeverity? severity,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final id = _nextToastId++;
    if (_disposed) return id;
    final resolved =
        severity ?? (isError ? ToastSeverity.error : ToastSeverity.success);
    _toasts.add(
      GalleryToast(
        id: id,
        message: message,
        isError: resolved == ToastSeverity.error,
        severity: resolved,
        actionLabel: actionLabel,
        onAction: onAction,
      ),
    );
    final isErr = resolved == ToastSeverity.error;
    // Cap simultaneous error toasts so bursts never cover the window, and
    // auto-fade every error toast after [GlassAmbientMotion.toastDwellError].
    if (isErr) {
      var errors = _toasts.where((t) => t.isError).length;
      while (errors > 4) {
        final removed = _toasts.indexWhere((t) => t.isError);
        if (removed < 0) break;
        final evicted = _toasts.removeAt(removed);
        _toastTimers.remove(evicted.id)?.cancel();
        if (_undoToastId == evicted.id) _undoToastId = null;
        errors--;
      }
    } else {
      var evictable = _toasts.where((t) => !t.isError).length;
      while (evictable > 3) {
        final removed = _toasts.indexWhere((t) => !t.isError);
        if (removed < 0) break;
        final evicted = _toasts.removeAt(removed);
        _toastTimers.remove(evicted.id)?.cancel();
        if (_undoToastId == evicted.id) _undoToastId = null;
        evictable--;
      }
    }
    final dwell = isErr
        ? GlassAmbientMotion.toastDwellError
        : (onAction == null
              ? GlassAmbientMotion.toastDwell
              : GlassAmbientMotion.toastDwellWithAction);
    _toastTimers[id] = Timer(dwell, () {
      if (_disposed) return;
      _toastTimers.remove(id);
      _toasts.removeWhere((t) => t.id == id);
      if (_undoToastId == id) _undoToastId = null;
      _publishToasts();
    });
    _publishToasts();
    return id;
  }

  /// Clears active failure toasts — the Task panel's Issues list
  /// asks for this when the user has read them.
  void dismissIssues() {
    for (final toast in _toasts.where((t) => t.isError).toList()) {
      dismissToast(toast.id);
    }
  }

  void dismissToast(int id) {
    _toastTimers.remove(id)?.cancel();
    _toasts.removeWhere((t) => t.id == id);
    if (_undoToastId == id) _undoToastId = null;
    _publishToasts();
  }

  /// The toast's action button: runs it and dismisses the toast.
  void runToastAction(int id) {
    final toast = _toasts.where((t) => t.id == id).firstOrNull;
    if (toast == null) return;
    dismissToast(id);
    toast.onAction?.call();
  }

  void _publishToasts() {
    if (!_disposed) toasts.value = List<GalleryToast>.unmodifiable(_toasts);
  }

  void _notify() {
    if (_disposed) return;
    hudVisible.value = showHud;
    notifyListeners();
  }

  @override
  void dispose() {
    flushViewPrefs();
    if (_tabsSessionTimer?.isActive ?? false) {
      _tabsSessionTimer!.cancel();
      unawaited(_persistTabsSession());
    }
    _lifecycle?.dispose();
    _disposed = true;
    if (_observerRegistered) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (e) {
        // Ignore if binding is unavailable.
        AppLogger.instance.info(
          'AppState',
          'Skipping WidgetsBinding observer removal: $e',
        );
      }
      _observerRegistered = false;
    }
    _queuedSyncTimer?.cancel();
    _syncAutoDismissTimer?.cancel();
    _thumbsSettledTimer?.cancel();
    _viewPrefsTimer?.cancel();
    _videoPrewarmer.dispose();
    for (final timer in _toastTimers.values) {
      timer.cancel();
    }
    _toastTimers.clear();
    unawaited(_accentP3Sub?.cancel());
    unawaited(_accentArgbSub?.cancel());
    unawaited(_syncSub?.cancel());
    unawaited(_droppedFilesSub?.cancel());
    taskCentre.removeListener(_onTasksChanged);
    conflictPrompt = null;
    conflictReviewPrompt = null;
    while (_mountSettingsWaiters.isNotEmpty) {
      _mountSettingsWaiters.removeFirst().complete();
    }
    if (_startupReady case final ready? when !ready.isCompleted) {
      ready.complete();
    }
    _disposeFileServices();
    for (final b in _browsers) {
      b.dispose();
    }
    _browsers.clear();
    activeBrowser.dispose();
    activeSectionNotifier.dispose();
    phase7DataVersion.dispose();
    toasts.dispose();
    hudVisible.dispose();
    genericFolderArt.dispose();
    genericArtFolderIds.dispose();
    duplicateTrashProgress.dispose();
    transferTicks.dispose();
    density.dispose();
    accentColorNotifier.dispose();
    themeModeNotifier.dispose();
    super.dispose();
  }
}
