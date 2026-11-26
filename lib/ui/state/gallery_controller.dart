import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../core/services/drive_library_service.dart';
import '../utils/formatters.dart';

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

/// Central controller for the Drive Glass UI.
///
/// Coordinates library queries, folder tree expansion, playback in IINA,
/// native macOS Quick Look / fallback inspector, downloads, incremental sync,
/// mount diagnostics, dynamic accent color, and keyboard navigation.
class GalleryController extends ChangeNotifier {
  GalleryController({
    required this.libraryService,
    required this.hostBridge,
    required this.mountController,
  })  : _syncStatus = libraryService.currentSyncStatus,
        _downloads = List<DownloadJob>.of(libraryService.currentDownloads);

  final DriveLibraryService libraryService;
  final HostPlatformBridge hostBridge;
  final MountController mountController;

  static const double minCardWidth = 160.0;
  static const double maxCardWidth = 360.0;
  static const double defaultCardWidth = 240.0;
  static const Duration searchDebounceDuration = Duration(milliseconds: 180);
  static const Duration syncAutoDismissDuration = Duration(seconds: 4);

  StreamSubscription<int>? _accentSub;
  StreamSubscription<SyncStatus>? _syncSub;
  StreamSubscription<List<DownloadJob>>? _downloadsSub;
  Timer? _searchDebounce;
  Timer? _syncAutoDismissTimer;
  final Map<int, Timer> _toastTimers = <int, Timer>{};
  int _nextToastId = 1;
  int _queryToken = 0;
  bool _disposed = false;
  bool _wasSyncRunning = false;

  Color _accentColor = const Color(0xFF007AFF);
  FolderTreeResult? _folderTree;
  final Set<String> _expandedFolderIds = <String>{};
  VideoQuery _query = const VideoQuery();
  VideoQueryResult? _queryResult;
  LibraryStats? _stats;
  MountStatus? _mountStatus;
  SyncStatus _syncStatus;
  List<DownloadJob> _downloads;
  bool _syncBannerDismissed = false;

  double _cardMinWidth = defaultCardWidth;
  int? _selectedVideoIndex;
  int _gridCrossAxisCount = 4;

  bool _isInitializing = true;
  bool _isLoadingVideos = false;
  bool _isMountBusy = false;
  bool _isClearingCache = false;
  bool _isUpdatingHost = false;
  bool _settingsOpen = false;
  DriveVideo? _inspectorVideo;
  String? _loadError;
  final List<GalleryToast> _toasts = <GalleryToast>[];

  Color get accentColor => _accentColor;
  FolderTreeResult? get folderTree => _folderTree;
  Set<String> get expandedFolderIds => Set<String>.unmodifiable(_expandedFolderIds);
  VideoQuery get query => _query;
  VideoQueryResult? get queryResult => _queryResult;
  LibraryStats? get stats => _stats;
  MountStatus? get mountStatus => _mountStatus;
  SyncStatus get syncStatus => _syncStatus;
  List<DownloadJob> get downloads => List<DownloadJob>.unmodifiable(_downloads);
  double get cardMinWidth => _cardMinWidth;
  int? get selectedVideoIndex => _selectedVideoIndex;
  int get gridCrossAxisCount => _gridCrossAxisCount;
  bool get isInitializing => _isInitializing;
  bool get isLoadingVideos => _isLoadingVideos;
  bool get isMountBusy => _isMountBusy;
  bool get isClearingCache => _isClearingCache;
  bool get isUpdatingHost => _isUpdatingHost;
  bool get settingsOpen => _settingsOpen;
  DriveVideo? get inspectorVideo => _inspectorVideo;
  String? get loadError => _loadError;
  List<GalleryToast> get toasts => List<GalleryToast>.unmodifiable(_toasts);

  List<DriveVideo> get videos => _queryResult?.videos ?? const <DriveVideo>[];
  List<SubfolderCard> get subfolders =>
      _queryResult?.subfolders ?? const <SubfolderCard>[];
  List<BreadcrumbItem> get breadcrumbs =>
      _queryResult?.breadcrumbs ?? const <BreadcrumbItem>[];

  DriveVideo? get selectedVideo {
    final idx = _selectedVideoIndex;
    final list = videos;
    if (idx == null || idx < 0 || idx >= list.length) return null;
    return list[idx];
  }

  bool get showSyncInHud {
    if (_syncStatus.running) return true;
    if (_syncBannerDismissed) return false;
    return _syncStatus.phase == SyncPhase.done ||
        _syncStatus.phase == SyncPhase.error;
  }

  bool get showHud => showSyncInHud || _downloads.isNotEmpty;

  Future<void> initialize() async {
    _accentSub = hostBridge.accentColorChanges.listen((argb) {
      if (_disposed) return;
      _accentColor = Color(argb);
      _notify();
    });

    _syncSub = libraryService.syncStatusStream.listen(_handleSyncStatus);
    _downloadsSub = libraryService.downloadsStream.listen((jobs) {
      if (_disposed) return;
      _downloads = List<DownloadJob>.of(jobs);
      _notify();
    });

    try {
      final argb = await hostBridge.getAccentColorArgb();
      if (!_disposed) {
        _accentColor = Color(argb);
      }
    } catch (_) {
      // Retain default macOS blue accent.
    }

    try {
      await libraryService.initialize();
      await Future.wait<void>(<Future<void>>[
        refreshFolderTree(),
        refreshStats(),
        refreshMountStatus(),
        _runVideoQuery(),
      ]);
    } catch (e) {
      _loadError = e.toString();
    } finally {
      _isInitializing = false;
      _notify();
    }
  }

  void _handleSyncStatus(SyncStatus status) {
    if (_disposed) return;
    final finishedNow = _wasSyncRunning && !status.running;
    _wasSyncRunning = status.running;
    _syncStatus = status;
    _syncAutoDismissTimer?.cancel();

    if (status.running || status.phase == SyncPhase.error) {
      _syncBannerDismissed = false;
    } else if (status.phase == SyncPhase.done) {
      _syncBannerDismissed = false;
      _syncAutoDismissTimer = Timer(syncAutoDismissDuration, () {
        if (_disposed) return;
        if (!_syncStatus.running && _syncStatus.phase == SyncPhase.done) {
          _syncBannerDismissed = true;
          _notify();
        }
      });
    }
    _notify();

    if (finishedNow) {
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
    try {
      final tree = await libraryService.getFolderTree();
      if (_disposed) return;
      _folderTree = tree;
      _notify();
    } catch (e) {
      _loadError = e.toString();
      _notify();
    }
  }

  Future<void> refreshStats() async {
    try {
      final s = await libraryService.getLibraryStats();
      if (_disposed) return;
      _stats = s;
      _notify();
    } catch (_) {
      // Stats are non-fatal.
    }
  }

  Future<void> refreshMountStatus() async {
    try {
      final status = await mountController.getStatus();
      if (_disposed) return;
      _mountStatus = status;
      _notify();
    } catch (_) {
      // Keep last known mount status.
    }
  }

  Future<void> _runVideoQuery() async {
    final token = ++_queryToken;
    _isLoadingVideos = true;
    _loadError = null;
    _notify();

    try {
      final result = await libraryService.queryVideos(_query);
      if (_disposed || token != _queryToken) return;
      _queryResult = result;
      if (_selectedVideoIndex != null &&
          _selectedVideoIndex! >= result.videos.length) {
        _selectedVideoIndex =
            result.videos.isEmpty ? null : result.videos.length - 1;
      }
      _updateWindowTitle(result);
    } catch (e) {
      if (_disposed || token != _queryToken) return;
      _loadError = e.toString();
    } finally {
      if (!_disposed && token == _queryToken) {
        _isLoadingVideos = false;
        _notify();
      }
    }
  }

  void _updateWindowTitle(VideoQueryResult result) {
    final title = result.breadcrumbs.isNotEmpty
        ? result.breadcrumbs.last.name
        : scopeDisplayName(_query.scope);
    unawaited(hostBridge.setWindowTitle('Drive Glass — $title'));
  }

  void selectScope(LibraryScope scope) {
    _query = _query.copyWith(
      scope: scope,
      folderId: '',
      offset: 0,
    );
    _selectedVideoIndex = null;
    unawaited(_runVideoQuery());
  }

  void navigateToFolder(String folderId) {
    final normalizedId =
        (_folderTree != null && folderId == _folderTree!.rootId) ? '' : folderId;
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
    _syncBannerDismissed = false;
    _notify();
    try {
      final started = await libraryService.startSync(retryFailed: retryFailed);
      if (!started && !_syncStatus.running) {
        showToast('Sync is already running or unavailable.');
      }
    } catch (e) {
      showToast('Sync failed: $e', isError: true);
    }
  }

  void dismissSyncBanner() {
    _syncAutoDismissTimer?.cancel();
    _syncBannerDismissed = true;
    _notify();
  }

  Future<void> playVideo(DriveVideo video) async {
    if (!video.inMyDrive) {
      final opened = await hostBridge.openUrl(video.driveWebUrl);
      if (opened) {
        showToast('Opened in Google Drive Web: ${video.name}');
      } else {
        showToast('Unable to open browser link for ${video.name}', isError: true);
      }
      return;
    }

    final mounted = await mountController.ensureMounted();
    await refreshMountStatus();
    if (!mounted) {
      showToast(
        'RcloneDrive is offline. Open Settings (⌘,) to start the mount.',
        isError: true,
      );
      return;
    }

    final localPath = await libraryService.resolveLocalVideoPath(video.relPath);
    if (localPath == null || localPath.isEmpty) {
      showToast('File not found on RcloneDrive: ${video.relPath}', isError: true);
      return;
    }

    final launched = await hostBridge.openInIina(localPath);
    await libraryService.markVideoOpened(video.id);
    if (launched) {
      showToast('Playing in IINA: ${video.name}');
    } else {
      showToast('Could not launch IINA for ${video.name}', isError: true);
    }

    await refreshFolderTree();
    if (_query.scope == LibraryScope.recentlyWatched ||
        _query.sort == VideoSort.openedDesc) {
      await _runVideoQuery();
    }
  }

  Future<void> quickLookVideo(DriveVideo video) async {
    if (!video.inMyDrive) {
      openInspector(video);
      return;
    }

    final mounted = await mountController.ensureMounted();
    await refreshMountStatus();
    if (!mounted) {
      openInspector(video);
      return;
    }

    final localPath = await libraryService.resolveLocalVideoPath(video.relPath);
    if (localPath == null || localPath.isEmpty) {
      openInspector(video);
      return;
    }

    await hostBridge.showQuickLook(localPath);
  }

  Future<void> revealVideoInFinder(DriveVideo video) async {
    if (!video.inMyDrive) {
      showToast('Shared web-only videos are not mounted locally.', isError: true);
      return;
    }

    final mounted = await mountController.ensureMounted();
    await refreshMountStatus();
    if (!mounted) {
      showToast('RcloneDrive is offline. Start mount in Settings.', isError: true);
      return;
    }

    final localPath = await libraryService.resolveLocalVideoPath(video.relPath);
    if (localPath == null || localPath.isEmpty) {
      showToast('File not found on RcloneDrive.', isError: true);
      return;
    }

    final ok = await hostBridge.revealInFinder(localPath);
    if (!ok) {
      showToast('Could not reveal in Finder.', isError: true);
    }
  }

  Future<void> copyVideoPath(DriveVideo video) async {
    String text;
    if (video.inMyDrive) {
      final resolved = await libraryService.resolveLocalVideoPath(video.relPath);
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

  Future<void> openInDriveWeb(DriveVideo video) async {
    final ok = await hostBridge.openUrl(video.driveWebUrl);
    if (ok) {
      showToast('Opened in Google Drive Web');
    } else {
      showToast('Unable to open Google Drive Web', isError: true);
    }
  }

  Future<void> startDownload(DriveVideo video) async {
    if (!video.inMyDrive) {
      showToast(
        'Direct download is only supported for My Drive videos.',
        isError: true,
      );
      return;
    }
    try {
      await libraryService.startDownload(video);
      showToast('Downloading "${video.name}" to ~/Downloads');
    } catch (e) {
      showToast('Download failed: $e', isError: true);
    }
  }

  Future<void> cancelDownload(String videoId) async {
    await libraryService.cancelDownload(videoId);
    showToast('Download cancelled');
  }

  void clearFinishedDownloads() {
    libraryService.clearFinishedDownloads();
  }

  Future<void> revealDownloadInFinder(DownloadJob job) async {
    if (job.destPath.isEmpty) return;
    await hostBridge.revealInFinder(job.destPath);
  }

  void openSettings() {
    if (_settingsOpen) return;
    _settingsOpen = true;
    _inspectorVideo = null;
    _notify();
    unawaited(Future.wait<void>(<Future<void>>[
      refreshMountStatus(),
      refreshStats(),
    ]));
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

  void openInspector(DriveVideo video) {
    _inspectorVideo = video;
    _settingsOpen = false;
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
    } catch (e) {
      showToast('Mount error: $e', isError: true);
    } finally {
      if (!_disposed) {
        _isMountBusy = false;
        _notify();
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
    } catch (e) {
      showToast('Failed to clear streaming cache: $e', isError: true);
    } finally {
      if (!_disposed) {
        _isClearingCache = false;
        _notify();
      }
    }
  }

  Future<bool> updateMountHost(String newHost) async {
    final trimmed = newHost.trim();
    if (!_validMountHost(trimmed)) {
      showToast('Invalid hostname. Use letters, digits, dots, or hyphens.',
          isError: true);
      return false;
    }
    if (_isUpdatingHost) return false;
    _isUpdatingHost = true;
    _notify();
    try {
      final ok = await mountController.updateMountHost(trimmed);
      if (_disposed) return false;
      await refreshMountStatus();
      if (ok) {
        showToast('Updated MOUNT_HOST to $trimmed');
      } else {
        showToast('Failed to update MOUNT_HOST', isError: true);
      }
      return ok;
    } catch (e) {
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
    for (final timer in _toastTimers.values) {
      timer.cancel();
    }
    _toastTimers.clear();
    unawaited(_accentSub?.cancel());
    unawaited(_syncSub?.cancel());
    unawaited(_downloadsSub?.cancel());
    super.dispose();
  }
}
