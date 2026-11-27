import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/models/drive_models.dart';
import '../../core/perf/perf_marks.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../core/services/drive_library_service.dart';
import '../../core/tasks/task_models.dart';
import '../../data/task_centre.dart';
import '../../data/thumbnail_fetcher.dart';
import '../../data/transfer_runner.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import '../widgets/thumbnail_image.dart';

/// Transient user notification toast.
class GalleryToast {
  const GalleryToast({
    required this.id,
    required this.message,
    this.isError = false,
  });

  final int id;
  final String message;
  final bool isError;
}

/// Central controller for Glass Drive.
///
/// Uses monotonic sequence tokens across all async operations, strict
/// re-entrancy guards, a dedicated [accentColorNotifier] so [MaterialApp] never
/// rebuilds on selection/query/sync updates, thumbnail cache eviction on sync
/// updates, smart search history/popovers, customizable rclone backend settings,
/// and actionable OAuth/player/download recovery flows.
class GalleryController extends ChangeNotifier {
  GalleryController({
    required this.libraryService,
    required this.hostBridge,
    required this.mountController,
    required this.taskCentre,
    this.transfers,
    this.rcRemountCheck,
  }) : _syncStatus = libraryService.currentSyncStatus;

  final DriveLibraryService libraryService;
  final HostPlatformBridge hostBridge;
  final MountController mountController;

  /// Downloads (and later all background work) run here.
  final TaskCentre taskCentre;

  /// Source of byte-level progress for running downloads.
  final TransferRunner? transfers;

  /// True when rc is unreachable and the deployed mount script lacks `--rc`.
  final Future<bool> Function()? rcRemountCheck;

  static const double minCardWidth = 160.0;
  static const double maxCardWidth = 360.0;
  static const double defaultCardWidth = 240.0;
  static const Duration searchDebounceDuration = Duration(milliseconds: 160);
  static const Duration syncAutoDismissDuration = Duration(seconds: 4);

  /// Dedicated Display P3 accent notifier — consumed ONLY at the `MaterialApp`
  /// root so selection, search, scroll, or sync updates never rebuild themes.
  final ValueNotifier<Color> accentColorNotifier = ValueNotifier<Color>(
    DriveGlassPalette.defaultAccentP3,
  );

  StreamSubscription<P3ColorData>? _accentP3Sub;
  StreamSubscription<int>? _accentArgbSub;
  StreamSubscription<SyncStatus>? _syncSub;

  Timer? _searchDebounce;
  Timer? _syncAutoDismissTimer;
  final Map<int, Timer> _toastTimers = <int, Timer>{};
  int _nextToastId = 1;

  // Monotonic sequence tokens preventing stale async overwrites.
  int _queryToken = 0;
  int _treeToken = 0;
  int _statsToken = 0;
  int _mountToken = 0;
  int _settingsToken = 0;
  int _recentSearchesToken = 0;
  int _logsToken = 0;

  // Re-entrancy guards.
  bool _isSyncTriggerBusy = false;
  bool _isMountBusy = false;
  bool _isClearingCache = false;
  bool _isUpdatingHost = false;
  bool _isApplyingSettings = false;
  bool _isResettingSettings = false;

  bool _disposed = false;
  bool _wasSyncRunning = false;

  FolderTreeResult? _folderTree;
  final Set<String> _expandedFolderIds = <String>{};
  FileQuery _query = const FileQuery();
  FileQueryResult? _queryResult;
  LibraryStats? _stats;
  MountStatus? _mountStatus;
  SyncStatus _syncStatus;

  /// Download tasks shown in the HUD, in first-seen order: live ones plus
  /// done and cancelled ones until Clear.
  final Map<int, TaskRecord> _transfers = <int, TaskRecord>{};
  int _transfersSig = 0;
  bool _thumbsBusy = false;
  Timer? _thumbsSettledTimer;
  bool _rcRemountNeeded = false;
  RcloneBackendSettings _backendSettings = RcloneBackendSettings.defaults();
  List<String> _availableRemotes = const <String>['gdrive'];
  String _recentMountLogs = '';
  MountApplyResult? _lastApplyResult;
  List<String> _recentSearches = const <String>[];

  SyncErrorKind _quietErrorKind = SyncErrorKind.none;
  bool _syncBannerDismissed = false;
  bool _syncRecoveryBannerDismissed = false;
  bool _searchPopoverOpen = false;

  double _cardMinWidth = defaultCardWidth;
  int? _selectedVideoIndex;
  int _gridCrossAxisCount = 4;

  bool _isInitializing = true;
  bool _isLoadingVideos = false;
  bool _isLoadingLogs = false;
  bool _settingsOpen = false;
  DriveFile? _inspectorVideo;
  String? _loadError;
  final List<GalleryToast> _toasts = <GalleryToast>[];

  Color get accentColor => accentColorNotifier.value;
  FolderTreeResult? get folderTree => _folderTree;
  Set<String> get expandedFolderIds =>
      Set<String>.unmodifiable(_expandedFolderIds);
  FileQuery get query => _query;
  FileQueryResult? get queryResult => _queryResult;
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
  bool get searchPopoverOpen => _searchPopoverOpen;
  double get cardMinWidth => _cardMinWidth;
  int? get selectedVideoIndex => _selectedVideoIndex;
  int get gridCrossAxisCount => _gridCrossAxisCount;
  bool get isInitializing => _isInitializing;
  bool get isLoadingVideos => _isLoadingVideos;
  bool get isLoadingLogs => _isLoadingLogs;
  bool get isMountBusy => _isMountBusy;
  bool get isClearingCache => _isClearingCache;
  bool get isUpdatingHost => _isUpdatingHost;
  bool get isApplyingSettings => _isApplyingSettings;
  bool get isResettingSettings => _isResettingSettings;
  bool get settingsOpen => _settingsOpen;
  DriveFile? get inspectorVideo => _inspectorVideo;
  String? get loadError => _loadError;
  List<GalleryToast> get toasts => List<GalleryToast>.unmodifiable(_toasts);

  List<DriveFile> get videos => _queryResult?.files ?? const <DriveFile>[];
  List<SubfolderCard> get subfolders =>
      _queryResult?.subfolders ?? const <SubfolderCard>[];
  List<BreadcrumbItem> get breadcrumbs =>
      _queryResult?.breadcrumbs ?? const <BreadcrumbItem>[];
  List<String> get matchedTerms =>
      _queryResult?.matchedTerms ?? const <String>[];
  int get queryElapsedMs => _queryResult?.queryElapsedMs ?? 0;

  DriveFile? get selectedVideo {
    final idx = _selectedVideoIndex;
    final list = videos;
    if (idx == null || idx < 0 || idx >= list.length) return null;
    return list[idx];
  }

  String get oauthReconnectCommand =>
      _syncStatus.recoveryCommand ??
      'rclone config reconnect ${shellQuote('${_backendSettings.remoteName}:')}';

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
    return _syncStatus.phase == SyncPhase.done ||
        _syncStatus.phase == SyncPhase.error;
  }

  bool get showHud => showSyncInHud || _transfers.isNotEmpty;

  void _applyAccentColor(Color next) {
    if (_disposed) return;
    if (accentColorNotifier.value != next) {
      accentColorNotifier.value = next;
    }
  }

  Future<void> initialize() async {
    _accentP3Sub = hostBridge.accentColorP3Changes.listen((p3) {
      _applyAccentColor(colorFromP3Data(p3));
    });
    _accentArgbSub = hostBridge.accentColorChanges.listen((argb) {
      _applyAccentColor(
        colorFromP3Data(P3ColorData.fromArgb(argb, isDisplayP3: true)),
      );
    });

    _syncSub = libraryService.syncStatusStream.listen(_handleSyncStatus);
    taskCentre.addListener(_onTasksChanged);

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
      await loadBackendSettings();
      await libraryService.initialize();
      await Future.wait<void>(<Future<void>>[
        refreshFolderTree(),
        refreshStats(),
        refreshMountStatus(),
        loadRecentSearches(),
        _runVideoQuery(),
        taskCentre.restore(),
      ]);

      if (!_disposed && _backendSettings.autoSyncOnLaunch) {
        unawaited(triggerSync());
      }
    } catch (e, st) {
      AppLogger.instance.error(
        'GalleryController',
        'Initialization error',
        e,
        st,
      );
      _loadError = e.toString();
    } finally {
      _isInitializing = false;
      _notify();
      PerfMarks.markAfterNextFrame('first_grid');
    }
  }

  void _handleSyncStatus(SyncStatus status) {
    if (_disposed) return;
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
    final finishedNow = _wasSyncRunning && !status.running;
    _wasSyncRunning = status.running;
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
  }

  Future<void> refreshAllAfterSync() async {
    await Future.wait<void>(<Future<void>>[
      refreshFolderTree(),
      refreshStats(),
      _runVideoQuery(),
    ]);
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
      _loadError = e.toString();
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

  Future<void> loadBackendSettings() async {
    final token = ++_settingsToken;
    try {
      final loaded = await mountController.loadSettings();
      if (_disposed || token != _settingsToken) return;
      _backendSettings = loaded;
      libraryService.updateBackendSettings(loaded);
      _notify();
    } catch (e) {
      AppLogger.instance.warn('GalleryController', 'Load settings failed', e);
    }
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

  Future<void> _runVideoQuery() async {
    final token = ++_queryToken;
    _isLoadingVideos = true;
    _loadError = null;
    _notify();

    try {
      final perf = PerfMarks.stopwatch();
      final result = await libraryService.queryFiles(_query);
      if (perf != null) {
        PerfMarks.mark(
          'query',
          'ms=${perf.elapsedMilliseconds} n=${result.total} '
              'search=${_query.searchQuery.isNotEmpty}',
        );
      }
      if (_disposed || token != _queryToken) return;
      _queryResult = result;
      if (_selectedVideoIndex != null &&
          _selectedVideoIndex! >= result.files.length) {
        _selectedVideoIndex = result.files.isEmpty
            ? null
            : result.files.length - 1;
      }
      _updateWindowTitle(result);
    } catch (e, st) {
      if (_disposed || token != _queryToken) return;
      AppLogger.instance.error('GalleryController', 'Video query error', e, st);
      _loadError = e.toString();
    } finally {
      if (!_disposed && token == _queryToken) {
        _isLoadingVideos = false;
        _notify();
      }
    }
  }

  void _updateWindowTitle(FileQueryResult result) {
    final title = result.breadcrumbs.isNotEmpty
        ? result.breadcrumbs.last.name
        : scopeDisplayName(_query.scope);
    unawaited(hostBridge.setWindowTitle('Glass Drive — $title'));
  }

  void selectScope(LibraryScope scope) {
    _searchPopoverOpen = false;
    _query = _query.copyWith(scope: scope, folderId: '', offset: 0);
    _selectedVideoIndex = null;
    unawaited(_runVideoQuery());
  }

  void navigateToFolder(String folderId) {
    _searchPopoverOpen = false;
    final normalizedId =
        (_folderTree != null && folderId == _folderTree!.rootId)
        ? ''
        : folderId;
    if (normalizedId.isNotEmpty) {
      _expandAncestorsOf(normalizedId);
    }
    _query = _query.copyWith(
      scope: LibraryScope.myDrive,
      folderId: normalizedId,
      offset: 0,
    );
    _selectedVideoIndex = null;
    unawaited(_runVideoQuery());
  }

  void toggleFolderExpanded(String folderId) {
    if (_expandedFolderIds.contains(folderId)) {
      _expandedFolderIds.remove(folderId);
    } else {
      _expandedFolderIds.add(folderId);
    }
    _notify();
  }

  void _expandAncestorsOf(String targetId) {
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

  void openSearchPopover() {
    if (_searchPopoverOpen) return;
    _searchPopoverOpen = true;
    _notify();
    unawaited(loadRecentSearches());
  }

  void closeSearchPopover() {
    if (!_searchPopoverOpen) return;
    _searchPopoverOpen = false;
    _notify();
  }

  void setSearchQueryDebounced(String value) {
    final trimmed = value.trim();
    _searchDebounce?.cancel();
    if (trimmed == _query.searchQuery) return;
    _searchDebounce = Timer(searchDebounceDuration, () {
      if (_disposed) return;
      _query = _query.copyWith(searchQuery: trimmed, offset: 0);
      _selectedVideoIndex = null;
      unawaited(_runVideoQuery());
    });
  }

  void setSearchQueryImmediate(String value, {bool saveHistory = false}) {
    final trimmed = value.trim();
    _searchDebounce?.cancel();
    final changed = trimmed != _query.searchQuery;
    if (changed) {
      _query = _query.copyWith(searchQuery: trimmed, offset: 0);
      _selectedVideoIndex = null;
      unawaited(_runVideoQuery());
    }
    if (saveHistory && trimmed.isNotEmpty) {
      unawaited(commitSearchToHistory(trimmed));
    }
  }

  void setSearchAllDrive(bool allDrive) {
    if (_query.searchAllDrive == allDrive) return;
    _query = _query.copyWith(searchAllDrive: allDrive, offset: 0);
    _selectedVideoIndex = null;
    unawaited(_runVideoQuery());
  }

  void clearSearchImmediately() {
    _searchDebounce?.cancel();
    if (_query.searchQuery.isEmpty) return;
    _query = _query.copyWith(searchQuery: '', offset: 0);
    _selectedVideoIndex = null;
    unawaited(_runVideoQuery());
  }

  void setRecursive(bool recursive) {
    if (_query.recursive == recursive) return;
    _query = _query.copyWith(recursive: recursive, offset: 0);
    _selectedVideoIndex = null;
    unawaited(_runVideoQuery());
  }

  void toggleRecursive() {
    setRecursive(!_query.recursive);
  }

  void setSort(VideoSort sort) {
    if (_query.sort == sort) return;
    _query = _query.copyWith(sort: sort, offset: 0);
    _selectedVideoIndex = null;
    unawaited(_runVideoQuery());
  }

  void setCardMinWidth(double width) {
    final clamped = width.clamp(minCardWidth, maxCardWidth);
    if ((clamped - _cardMinWidth).abs() < 0.5) return;
    _cardMinWidth = clamped;
    _notify();
  }

  void adjustCardMinWidth(double delta) {
    setCardMinWidth(_cardMinWidth + delta);
  }

  void updateGridCrossAxisCount(int count) {
    final normalized = count.clamp(1, 16);
    if (_gridCrossAxisCount == normalized) return;
    _gridCrossAxisCount = normalized;
  }

  void selectVideoIndex(int? index) {
    final list = videos;
    final next = (index != null && index >= 0 && index < list.length)
        ? index
        : null;
    if (_selectedVideoIndex == next) return;
    _selectedVideoIndex = next;
    _notify();
  }

  void moveSelection({required int deltaRow, required int deltaCol}) {
    final list = videos;
    if (list.isEmpty) return;
    final current = _selectedVideoIndex;
    if (current == null) {
      _selectedVideoIndex = 0;
      _notify();
      return;
    }
    final next = current + deltaCol + (deltaRow * _gridCrossAxisCount);
    final clamped = next.clamp(0, list.length - 1);
    if (clamped != _selectedVideoIndex) {
      _selectedVideoIndex = clamped;
      _notify();
    }
  }

  Future<void> triggerSync({bool retryFailed = false}) async {
    if (_isSyncTriggerBusy || _syncStatus.running) return;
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

  Future<void> playVideo(DriveFile video) async {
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
    await refreshMountStatus();
    if (_disposed) return;
    if (!mounted) {
      showToast(
        'RcloneDrive is offline. Open Settings (⌘,) to start the mount.',
        isError: true,
      );
      return;
    }

    final localPath = await libraryService.resolveLocalFilePath(video.relPath);
    if (_disposed) return;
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
    );
    var usedFallback = false;

    if (!launched && preferred.isNotEmpty) {
      launched = await hostBridge.openInPlayer(localPath);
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
    if (_query.scope == LibraryScope.recentlyWatched ||
        _query.sort == VideoSort.openedDesc) {
      await _runVideoQuery();
    }
  }

  /// Opens any file: videos play, local files Quick Look, the rest go to Drive web.
  Future<void> openFile(DriveFile file) async {
    if (file.isVideo) return playVideo(file);
    final native = file.mimeType.startsWith('application/vnd.google-apps');
    if (!native && file.inMyDrive && await mountController.ensureMounted()) {
      final path = await libraryService.resolveLocalFilePath(file.relPath);
      if (_disposed) return;
      if (path != null && path.isNotEmpty) {
        await hostBridge.showQuickLook(path);
        return;
      }
    }
    await openInDriveWeb(file);
  }

  Future<void> quickLookVideo(DriveFile video) async {
    if (!video.inMyDrive) {
      openInspector(video);
      return;
    }

    final mounted = await mountController.ensureMounted();
    await refreshMountStatus();
    if (_disposed) return;
    if (!mounted) {
      openInspector(video);
      return;
    }

    final localPath = await libraryService.resolveLocalFilePath(video.relPath);
    if (_disposed) return;
    if (localPath == null || localPath.isEmpty) {
      openInspector(video);
      return;
    }

    await hostBridge.showQuickLook(localPath);
  }

  Future<void> revealVideoInFinder(DriveFile video) async {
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
    String text;
    if (video.inMyDrive) {
      final resolved = await libraryService.resolveLocalFilePath(video.relPath);
      if (resolved != null && resolved.isNotEmpty) {
        text = resolved;
      } else {
        final mountRoot = libraryService.mountDirPath.endsWith('/')
            ? libraryService.mountDirPath.substring(
                0,
                libraryService.mountDirPath.length - 1,
              )
            : libraryService.mountDirPath;
        text = '$mountRoot/${video.relPath}';
      }
    } else {
      text = video.driveWebUrl;
    }
    await hostBridge.copyToClipboard(text);
    showToast('Copied path to clipboard');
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

  Future<void> retryDownload(DownloadJob job) async {
    final video =
        videos.where((v) => v.id == job.id).firstOrNull ??
        DriveFile(
          id: job.id,
          name: job.name,
          parentId: null,
          relPath: job.relPath,
          inMyDrive: true,
          mimeType: 'video/mp4',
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
    showToast('Download cancelled');
  }

  /// Drops finished rows; paused (interrupted) downloads are cancelled.
  void clearFinishedDownloads() {
    for (final t in _transfers.values.toList()) {
      if (t.state == TaskState.paused) taskCentre.cancel(t.id);
    }
    taskCentre.clearFinished();
    _transfers.removeWhere((_, t) => t.state.isTerminal);
    _notify();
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

  TaskRecord? _liveTransfer(String fileId) => taskCentre.live
      .where(
        (t) => t.kind == TransferRunner.kindName && t.args['fileId'] == fileId,
      )
      .firstOrNull;

  void _onTasksChanged() {
    if (_disposed) return;
    final live = <int, TaskRecord>{};
    var thumbsBusy = false;
    for (final t in taskCentre.live) {
      if (t.kind == TransferRunner.kindName) live[t.id] = t;
      thumbsBusy |= t.kind == thumbnailKind && !t.state.isTerminal;
    }
    // Folder previews and stats read thumb states: refresh once a burst of
    // thumbnail work settles (cards pick up each JPEG as it lands).
    if (thumbsBusy) {
      _thumbsSettledTimer?.cancel();
    } else if (_thumbsBusy) {
      _thumbsSettledTimer = Timer(const Duration(seconds: 3), () {
        if (!_disposed) unawaited(refreshAllAfterSync());
      });
    }
    _thumbsBusy = thumbsBusy;
    _transfers.removeWhere(
      (id, t) =>
          !live.containsKey(id) &&
          t.state != TaskState.done &&
          t.state != TaskState.cancelled,
    );
    for (final t in live.values) {
      if (_transfers.containsKey(t.id)) continue;
      // A new run of the same file replaces its finished row.
      _transfers.removeWhere((_, o) => o.args['fileId'] == t.args['fileId']);
      _transfers[t.id] = t;
    }
    // Thumbnail tasks churn by the thousand: rebuild only for downloads.
    final sig = Object.hashAll([
      taskCentre.queuePaused,
      for (final t in _transfers.values) Object.hash(t.id, t.state, t.progress),
    ]);
    if (sig == _transfersSig) return;
    _transfersSig = sig;
    _notify();
  }

  DownloadJob _jobFor(TaskRecord t) {
    final a = t.args;
    final size = (a['size'] as int?) ?? 0;
    final name = a['name']! as String;
    final pr = transfers?.progressOf(t.id);
    final state = switch (t.state) {
      TaskState.done => DownloadState.done,
      TaskState.cancelled => DownloadState.cancelled,
      TaskState.failed || TaskState.paused => DownloadState.error,
      _ => DownloadState.downloading,
    };
    return DownloadJob(
      id: a['fileId']! as String,
      name: name,
      relPath: a['relPath']! as String,
      destPath: p.join(a['dir']! as String, t.resume['dst'] as String? ?? name),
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

  /// Running rc jobs die with a remount: pause them first, resume after.
  List<int> _pauseRunningTransfers() {
    final ids = <int>[
      for (final t in taskCentre.live)
        if (t.kind == TransferRunner.kindName && t.state == TaskState.running)
          t.id,
    ];
    ids.forEach(taskCentre.pause);
    return ids;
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
    _searchPopoverOpen = false;
    _inspectorVideo = null;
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

  void openInspector(DriveFile video) {
    _inspectorVideo = video;
    _settingsOpen = false;
    _searchPopoverOpen = false;
    _notify();
  }

  void closeInspector() {
    if (_inspectorVideo == null) return;
    _inspectorVideo = null;
    _notify();
  }

  Future<void> startOrRestartMount() async {
    if (_isMountBusy) return;
    _isMountBusy = true;
    _notify();
    final paused = _pauseRunningTransfers();
    try {
      final status = await mountController.startOrRestartMount();
      if (_disposed) return;
      _mountStatus = status;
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
  }

  Future<void> clearVfsStreamingCache() async {
    if (_isClearingCache) return;
    _isClearingCache = true;
    _notify();
    try {
      final freedBytes = await mountController.clearVfsStreamingCache();
      if (_disposed) return;
      await refreshMountStatus();
      showToast(
        'Cleared ${formatBytes(freedBytes)} from temporary streaming cache',
      );
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', 'Clear cache error', e, st);
      showToast('Failed to clear streaming cache: $e', isError: true);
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
    if (_isApplyingSettings) return null;
    _isApplyingSettings = true;
    _lastApplyResult = null;
    _notify();

    final paused = _pauseRunningTransfers();
    try {
      final result = await mountController.applySettingsAndRemount(settings);
      if (_disposed) return null;
      _lastApplyResult = result;
      _mountStatus = result.status;
      if (result.success) {
        _backendSettings = settings;
        libraryService.updateBackendSettings(settings);
        showToast('Settings applied and RcloneDrive remounted');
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
      }
    }
  }

  Future<RcloneBackendSettings?> resetBackendSettingsToDefaults() async {
    if (_isResettingSettings) return null;
    _isResettingSettings = true;
    _notify();
    try {
      final defaults = await mountController.resetSettingsToDefaults();
      if (_disposed) return null;
      _backendSettings = defaults;
      libraryService.updateBackendSettings(defaults);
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
    if (_isUpdatingHost) return false;
    _isUpdatingHost = true;
    _notify();
    try {
      final ok = await mountController.updateMountHost(trimmed);
      if (_disposed) return false;
      if (ok) {
        _backendSettings = _backendSettings.copyWith(mountHost: trimmed);
        libraryService.updateBackendSettings(_backendSettings);
        showToast('Updated MOUNT_HOST to $trimmed');
      } else {
        showToast('Failed to update MOUNT_HOST', isError: true);
      }
      await refreshMountStatus();
      return ok;
    } catch (e, st) {
      AppLogger.instance.error('GalleryController', 'Update host error', e, st);
      showToast('Error updating MOUNT_HOST: $e', isError: true);
      return false;
    } finally {
      if (!_disposed) {
        _isUpdatingHost = false;
        _notify();
      }
    }
  }

  static bool _validMountHost(String host) {
    return RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(host);
  }

  void showToast(String message, {bool isError = false}) {
    if (_disposed) return;
    final id = _nextToastId++;
    _toasts.add(GalleryToast(id: id, message: message, isError: isError));
    while (_toasts.length > 3) {
      final removed = _toasts.removeAt(0);
      _toastTimers.remove(removed.id)?.cancel();
    }
    _toastTimers[id] = Timer(const Duration(milliseconds: 3400), () {
      if (_disposed) return;
      _toastTimers.remove(id);
      _toasts.removeWhere((t) => t.id == id);
      _notify();
    });
    _notify();
  }

  void dismissToast(int id) {
    _toastTimers.remove(id)?.cancel();
    _toasts.removeWhere((t) => t.id == id);
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _searchDebounce?.cancel();
    _syncAutoDismissTimer?.cancel();
    _thumbsSettledTimer?.cancel();
    for (final timer in _toastTimers.values) {
      timer.cancel();
    }
    _toastTimers.clear();
    unawaited(_accentP3Sub?.cancel());
    unawaited(_accentArgbSub?.cancel());
    unawaited(_syncSub?.cancel());
    taskCentre.removeListener(_onTasksChanged);
    accentColorNotifier.dispose();
    super.dispose();
  }
}
