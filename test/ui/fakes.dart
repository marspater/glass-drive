import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/services/drive_library_service.dart';

/// Lightweight fake [HostPlatformBridge] recording every platform call, Display
/// P3 accent update, player launch, Terminal recovery command, and mounted
/// [GlassVariant] surface.
class FakeHostPlatformBridge implements HostPlatformBridge {
  FakeHostPlatformBridge({
    this.initialAccentArgb = 0xFF007AFF,
    P3ColorData? initialAccentP3,
    this.liquidGlassSupported = true,
    this.failPreferredPlayer = false,
  }) : initialAccentP3 =
           initialAccentP3 ??
           P3ColorData.fromArgb(initialAccentArgb, isDisplayP3: true);

  final int initialAccentArgb;
  final P3ColorData initialAccentP3;
  final bool liquidGlassSupported;
  bool failPreferredPlayer;

  final StreamController<int> accentController =
      StreamController<int>.broadcast();
  final StreamController<P3ColorData> accentP3Controller =
      StreamController<P3ColorData>.broadcast();

  final List<String> quickLookPaths = <String>[];
  final List<String> openedInIinaPaths = <String>[];
  final List<(String filePath, String? playerAppPath)> openedInPlayerCalls =
      <(String, String?)>[];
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
    RcloneBackendSettings nextSettings,
  ) async {
    appliedSettings.add(nextSettings);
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
    return MountApplyResult(success: true, status: status);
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
    this.thumbsDirPath = '',
    this.mountDirPath = '/Users/marspater/RcloneDrive',
    this.resolvePaths = true,
  }) : _videos = List<DriveFile>.of(videos ?? sampleVideos),
       _folders = List<DriveFolder>.of(folders ?? sampleFolders),
       _recentSearches = List<String>.of(
         initialRecentSearches ?? <String>['Kyoto', '4k'],
       );

  final List<DriveFile> _videos;
  final List<DriveFolder> _folders;
  final List<String> _recentSearches;
  final bool resolvePaths;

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

  @override
  Future<FileQueryResult> queryFiles(FileQuery query) async {
    recordedQueries.add(query);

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
        case LibraryScope.favorites:
          filtered = filtered.where((v) => v.starred);
        case LibraryScope.trash:
          break;
      }
      filtered = filtered.where(
        (v) => v.trashed == (query.scope == LibraryScope.trash),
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
    list.sort(
      (a, b) => switch (query.sort) {
        VideoSort.modifiedDesc => b.modifiedTime.compareTo(a.modifiedTime),
        VideoSort.modifiedAsc => a.modifiedTime.compareTo(b.modifiedTime),
        VideoSort.nameAsc => a.name.compareTo(b.name),
        VideoSort.nameDesc => b.name.compareTo(a.name),
        VideoSort.durationDesc => b.durationMs.compareTo(a.durationMs),
        VideoSort.durationAsc => a.durationMs.compareTo(b.durationMs),
        VideoSort.sizeDesc => b.size.compareTo(a.size),
        VideoSort.sizeAsc => a.size.compareTo(b.size),
        VideoSort.resolutionDesc => (b.width * b.height).compareTo(
          a.width * a.height,
        ),
        VideoSort.openedDesc => b.lastOpened.compareTo(a.lastOpened),
        VideoSort.kindAsc => a.mimeType.compareTo(b.mimeType),
        VideoSort.kindDesc => b.mimeType.compareTo(a.mimeType),
      },
    );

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

  List<BreadcrumbItem> _buildBreadcrumbs(FileQuery query) {
    if (query.scope != LibraryScope.myDrive) {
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
      const BreadcrumbItem(id: '', name: 'My Drive'),
    ];
    if (query.folderId.isEmpty) return crumbs;
    final path = _findFolderPath(_folders, query.folderId);
    for (final folder in path) {
      crumbs.add(BreadcrumbItem(id: folder.id, name: folder.name));
    }
    return crumbs;
  }

  List<SubfolderCard> _buildSubfolders(FileQuery query) {
    if (query.scope != LibraryScope.myDrive || query.searchQuery.isNotEmpty) {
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
      final v = _videos[idx];
      _videos[idx] = DriveFile(
        id: v.id,
        name: v.name,
        parentId: v.parentId,
        relPath: v.relPath,
        inMyDrive: v.inMyDrive,
        mimeType: v.mimeType,
        size: v.size,
        modifiedTime: v.modifiedTime,
        durationMs: v.durationMs,
        width: v.width,
        height: v.height,
        thumbStatus: v.thumbStatus,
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
