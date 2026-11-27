import 'dart:convert' show utf8;
import 'dart:io' show Platform;
import 'dart:math' as math;

/// POSIX single-quote [value] so a shell reads it as one literal word.
String shellQuote(String value) => "'${value.replaceAll("'", r"'\''")}'";

/// `$HOME`, or a StateError (this is a personal macOS app; HOME always exists).
String requireHomeDir() =>
    Platform.environment['HOME'] ??
    (throw StateError('HOME environment variable is not set.'));

enum LibraryScope {
  myDrive,
  allVideos,
  recentlyWatched,
  sharedWebOnly,
  allFiles,
  favorites,
  trash,
}

enum VideoSort {
  modifiedDesc('modified_desc', 'Newest'),
  modifiedAsc('modified_asc', 'Oldest'),
  nameAsc('name_asc', 'Name A–Z'),
  nameDesc('name_desc', 'Name Z–A'),
  durationDesc('duration_desc', 'Longest'),
  durationAsc('duration_asc', 'Shortest'),
  sizeDesc('size_desc', 'Largest'),
  sizeAsc('size_asc', 'Smallest'),
  resolutionDesc('res_desc', 'Highest Res'),
  openedDesc('opened_desc', 'Recently Watched'),
  kindAsc('kind_asc', 'Kind A–Z'),
  kindDesc('kind_desc', 'Kind Z–A');

  const VideoSort(this.apiKey, this.label);
  final String apiKey;
  final String label;
}

/// The "Type" filter chip: which kinds of file a query returns.
enum FileKindFilter { all, videos, images, audio, documents, pdfs }

enum SyncPhase { idle, listing, downloading, done, error }

enum SyncErrorKind {
  none,
  oauthExpired,
  networkOffline,
  rateLimited,
  configMissing,
  sqliteBusy,
  unknown,
}

enum DownloadState { downloading, done, error, cancelled }

/// Floating-point Display P3 (or sRGB fallback) color payload bridged from macOS AppKit.
class P3ColorData {
  const P3ColorData({
    required this.r,
    required this.g,
    required this.b,
    this.a = 1.0,
    this.isDisplayP3 = true,
  });

  factory P3ColorData.fromArgb(int argb, {bool isDisplayP3 = false}) {
    return P3ColorData(
      a: ((argb >> 24) & 0xFF) / 255.0,
      r: ((argb >> 16) & 0xFF) / 255.0,
      g: ((argb >> 8) & 0xFF) / 255.0,
      b: (argb & 0xFF) / 255.0,
      isDisplayP3: isDisplayP3,
    );
  }

  final double r;
  final double g;
  final double b;
  final double a;
  final bool isDisplayP3;

  int toArgb() {
    final ia = (a.clamp(0.0, 1.0) * 255.0).round() & 0xFF;
    final ir = (r.clamp(0.0, 1.0) * 255.0).round() & 0xFF;
    final ig = (g.clamp(0.0, 1.0) * 255.0).round() & 0xFF;
    final ib = (b.clamp(0.0, 1.0) * 255.0).round() & 0xFF;
    return (ia << 24) | (ir << 16) | (ig << 8) | ib;
  }
}

class DriveFolder {
  const DriveFolder({
    required this.id,
    required this.name,
    required this.parentId,
    required this.relPath,
    required this.directCount,
    required this.totalCount,
    this.children = const <DriveFolder>[],
  });

  final String id;
  final String name;
  final String? parentId;
  final String relPath;
  final int directCount;
  final int totalCount;
  final List<DriveFolder> children;
}

class SubfolderCard {
  const SubfolderCard({
    required this.id,
    required this.name,
    required this.relPath,
    required this.videoCount,
    this.previewVideoIds = const <String>[],
  });

  final String id;
  final String name;
  final String relPath;
  final int videoCount;
  final List<String> previewVideoIds;
}

/// Kept until the PR6 rename so existing code compiles unchanged.

/// Any indexed Drive file (video, image, document, ...).
class DriveFile {
  const DriveFile({
    required this.id,
    required this.name,
    required this.parentId,
    required this.relPath,
    required this.inMyDrive,
    required this.mimeType,
    required this.size,
    required this.modifiedTime,
    required this.durationMs,
    required this.width,
    required this.height,
    required this.thumbStatus,
    required this.lastOpened,
    this.createdTime,
    this.starred = false,
    this.trashed = false,
    this.md5,
    this.ownerEmail,
    this.shared = false,
    this.driveId,
  });

  final String id;
  final String name;
  final String? parentId;
  final String relPath;
  final bool inMyDrive;
  final String mimeType;
  final int size;
  final String modifiedTime;
  final int durationMs;
  final int width;
  final int height;
  final String thumbStatus;
  final int lastOpened;
  final String? createdTime;
  final bool starred;
  final bool trashed;
  final String? md5;
  final String? ownerEmail;
  final bool shared;
  final String? driveId;

  bool get isVideo => mimeType.startsWith('video/');
  bool get isImage => mimeType.startsWith('image/');
  bool get isPortrait => height > width && width > 0;
  bool get hasThumb => thumbStatus == 'ok';

  String get resolutionLabel {
    if (width <= 0 || height <= 0) return '';
    final maxDim = math.max(width, height);
    final minDim = math.min(width, height);
    if (maxDim >= 3840 || minDim >= 2160) return '4K';
    if (maxDim >= 2560 || minDim >= 1440) return '1440p';
    if (maxDim >= 1920 || minDim >= 1080) return '1080p';
    if (maxDim >= 1280 || minDim >= 720) return '720p';
    return '${minDim}p';
  }

  String get formattedDuration {
    if (durationMs <= 0) return '';
    final totalSeconds = durationMs ~/ 1000;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  String get formattedSize => formatBytes(size);

  String get driveWebUrl => 'https://drive.google.com/file/d/$id/view';
}

class BreadcrumbItem {
  const BreadcrumbItem({required this.id, required this.name});
  final String id;
  final String name;
}

class FileQuery {
  const FileQuery({
    this.scope = LibraryScope.myDrive,
    this.folderId = '',
    this.recursive = false,
    this.searchQuery = '',
    this.searchAllDrive = false,
    this.sort = VideoSort.modifiedDesc,
    this.limit = 5000,
    this.offset = 0,
    this.kind = FileKindFilter.all,
    this.modifiedAfter,
  });

  final LibraryScope scope;
  final String folderId;
  final bool recursive;
  final String searchQuery;
  final bool searchAllDrive;
  final VideoSort sort;
  final int limit;
  final int offset;
  final FileKindFilter kind;

  /// Only files modified at or after this instant.
  final DateTime? modifiedAfter;

  FileQuery copyWith({
    LibraryScope? scope,
    String? folderId,
    bool? recursive,
    String? searchQuery,
    bool? searchAllDrive,
    VideoSort? sort,
    int? limit,
    int? offset,
    FileKindFilter? kind,
    DateTime? modifiedAfter,
    bool clearModifiedAfter = false,
  }) {
    return FileQuery(
      scope: scope ?? this.scope,
      folderId: folderId ?? this.folderId,
      recursive: recursive ?? this.recursive,
      searchQuery: searchQuery ?? this.searchQuery,
      searchAllDrive: searchAllDrive ?? this.searchAllDrive,
      sort: sort ?? this.sort,
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
      kind: kind ?? this.kind,
      modifiedAfter: clearModifiedAfter
          ? null
          : (modifiedAfter ?? this.modifiedAfter),
    );
  }
}

class FileQueryResult {
  const FileQueryResult({
    required this.breadcrumbs,
    required this.subfolders,
    required this.files,
    required this.total,
    required this.limit,
    required this.offset,
    this.matchedTerms = const <String>[],
    this.queryElapsedMs = 0,
  });

  final List<BreadcrumbItem> breadcrumbs;
  final List<SubfolderCard> subfolders;
  final List<DriveFile> files;
  final int total;
  final int limit;
  final int offset;
  final List<String> matchedTerms;
  final int queryElapsedMs;
}

class FolderTreeResult {
  const FolderTreeResult({
    required this.rootId,
    required this.rootDirectCount,
    required this.totalMyDrive,
    required this.totalShared,
    required this.totalRecent,
    required this.folders,
  });

  final String rootId;
  final int rootDirectCount;
  final int totalMyDrive;
  final int totalShared;
  final int totalRecent;
  final List<DriveFolder> folders;
}

class LibraryStats {
  const LibraryStats({
    required this.totalVideos,
    required this.myDriveVideos,
    required this.sharedOnlyVideos,
    required this.thumbsOk,
    required this.thumbsFailed,
    required this.thumbsNone,
    required this.thumbFiles,
    required this.thumbDiskBytes,
    required this.lastSync,
  });

  final int totalVideos;
  final int myDriveVideos;
  final int sharedOnlyVideos;
  final int thumbsOk;
  final int thumbsFailed;
  final int thumbsNone;
  final int thumbFiles;
  final int thumbDiskBytes;
  final String? lastSync;
}

/// A thumbnail a sync left for the task centre; [link] is '' when the file
/// was not listed in that run (the fetcher then asks Drive for one).
typedef PendingThumb = ({String id, String link, String modTime});

class SyncStatus {
  const SyncStatus({
    this.running = false,
    this.phase = SyncPhase.idle,
    this.message = '',
    this.totalToFetch = 0,
    this.fetched = 0,
    this.failed = 0,
    this.error,
    this.errorKind = SyncErrorKind.none,
    this.recoveryActionLabel,
    this.recoveryCommand,
    this.updatedThumbVideoIds = const <String>[],
    this.apiCalls = 0,
    this.rowsWritten = 0,
    this.quiet = false,
    this.pendingThumbs = const <PendingThumb>[],
  });

  final bool running;
  final SyncPhase phase;
  final String message;
  final int totalToFetch;
  final int fetched;
  final int failed;
  final String? error;
  final SyncErrorKind errorKind;
  final String? recoveryActionLabel;
  final String? recoveryCommand;
  final List<String> updatedThumbVideoIds;

  /// Drive API requests made by this run (including OAuth refreshes).
  final int apiCalls;

  /// Index rows inserted, updated or deleted by this run.
  final int rowsWritten;

  /// Background poll: the UI should not raise the HUD unless it errors.
  final bool quiet;

  /// Thumbnails to fetch as task-centre work; only on a done status of a
  /// run with thumbnail fetching off.
  final List<PendingThumb> pendingThumbs;

  double get progress {
    if (totalToFetch <= 0) return running ? 0 : 1;
    return ((fetched + failed) / totalToFetch).clamp(0.0, 1.0);
  }
}

class DownloadJob {
  const DownloadJob({
    required this.id,
    required this.name,
    required this.relPath,
    required this.destPath,
    required this.state,
    required this.startedAt,
    this.bytesTransferred = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0,
    this.etaSeconds,
    this.error,
  });

  final String id;
  final String name;
  final String relPath;
  final String destPath;
  final DownloadState state;
  final DateTime startedAt;
  final int bytesTransferred;
  final int totalBytes;
  final double speedBytesPerSec;
  final int? etaSeconds;
  final String? error;

  double? get progress {
    if (totalBytes <= 0) return null;
    return (bytesTransferred / totalBytes).clamp(0.0, 1.0);
  }
}

class MountStatus {
  const MountStatus({
    required this.mounted,
    required this.mountDir,
    required this.mountHost,
    required this.vfsCacheBytes,
    required this.vfsCachePolicy,
    required this.launchAgentLoaded,
    this.error,
    this.freeDiskBytes = 0,
    this.availableRemotes = const <String>['gdrive'],
    this.recentLogTail,
    this.rcloneBinaryExists = true,
    this.rcloneConfigExists = true,
  });

  final bool mounted;
  final String mountDir;
  final String mountHost;
  final int vfsCacheBytes;
  final String vfsCachePolicy;
  final bool launchAgentLoaded;
  final String? error;
  final int freeDiskBytes;
  final List<String> availableRemotes;
  final String? recentLogTail;
  final bool rcloneBinaryExists;
  final bool rcloneConfigExists;
}

class RcloneBackendSettings {
  const RcloneBackendSettings({
    required this.remoteName,
    required this.rcloneBinaryPath,
    required this.rcloneConfigPath,
    required this.mountDir,
    required this.mountHost,
    required this.downloadsDir,
    required this.preferredPlayerApp,
    required this.vfsCacheMode,
    required this.vfsCacheMaxAge,
    required this.vfsCacheMaxSize,
    required this.vfsCacheMinFreeSpace,
    required this.vfsReadChunkSize,
    required this.vfsReadChunkSizeLimit,
    required this.vfsReadAhead,
    required this.bufferSize,
    required this.dirCacheTime,
    required this.pollInterval,
    required this.readOnly,
    required this.bwLimit,
    required this.multiThreadStreams,
    required this.maxConcurrentDownloads,
    required this.thumbSyncConcurrency,
    required this.autoSyncOnLaunch,
    this.enableRc = true,
  });

  factory RcloneBackendSettings.defaults({String? homeDir}) {
    homeDir ??= requireHomeDir();
    return RcloneBackendSettings(
      remoteName: 'gdrive',
      rcloneBinaryPath: '/opt/homebrew/bin/rclone',
      rcloneConfigPath: '$homeDir/.config/rclone/rclone.conf',
      mountDir: '$homeDir/RcloneDrive',
      mountHost: 'totally-homework.localhost',
      downloadsDir: '$homeDir/Downloads',
      preferredPlayerApp: '/Applications/IINA.app',
      vfsCacheMode: 'full',
      vfsCacheMaxAge: '24h',
      vfsCacheMaxSize: '10G',
      vfsCacheMinFreeSpace: '10G',
      vfsReadChunkSize: '128M', // measured: docs/phase2/streaming.md
      vfsReadChunkSizeLimit: '64M',
      vfsReadAhead: '16M',
      bufferSize: '16M',
      dirCacheTime: '15m',
      pollInterval: '1m',
      readOnly: false,
      bwLimit: '',
      multiThreadStreams: 8,
      maxConcurrentDownloads: 2,
      thumbSyncConcurrency: 16,
      autoSyncOnLaunch: false,
    );
  }

  factory RcloneBackendSettings.fromJson(
    Map<String, dynamic> json, {
    String? homeDir,
  }) {
    homeDir ??= requireHomeDir();
    final d = RcloneBackendSettings.defaults(homeDir: homeDir);
    return RcloneBackendSettings(
      remoteName: (json['remoteName'] as String?) ?? d.remoteName,
      rcloneBinaryPath:
          (json['rcloneBinaryPath'] as String?) ?? d.rcloneBinaryPath,
      rcloneConfigPath:
          (json['rcloneConfigPath'] as String?) ?? d.rcloneConfigPath,
      mountDir: (json['mountDir'] as String?) ?? d.mountDir,
      mountHost: (json['mountHost'] as String?) ?? d.mountHost,
      downloadsDir: (json['downloadsDir'] as String?) ?? d.downloadsDir,
      preferredPlayerApp:
          (json['preferredPlayerApp'] as String?) ?? d.preferredPlayerApp,
      vfsCacheMode: (json['vfsCacheMode'] as String?) ?? d.vfsCacheMode,
      vfsCacheMaxAge: (json['vfsCacheMaxAge'] as String?) ?? d.vfsCacheMaxAge,
      vfsCacheMaxSize:
          (json['vfsCacheMaxSize'] as String?) ?? d.vfsCacheMaxSize,
      vfsCacheMinFreeSpace:
          (json['vfsCacheMinFreeSpace'] as String?) ?? d.vfsCacheMinFreeSpace,
      vfsReadChunkSize:
          (json['vfsReadChunkSize'] as String?) ?? d.vfsReadChunkSize,
      vfsReadChunkSizeLimit:
          (json['vfsReadChunkSizeLimit'] as String?) ?? d.vfsReadChunkSizeLimit,
      vfsReadAhead: (json['vfsReadAhead'] as String?) ?? d.vfsReadAhead,
      bufferSize: (json['bufferSize'] as String?) ?? d.bufferSize,
      dirCacheTime: (json['dirCacheTime'] as String?) ?? d.dirCacheTime,
      pollInterval: (json['pollInterval'] as String?) ?? d.pollInterval,
      readOnly: (json['readOnly'] as bool?) ?? d.readOnly,
      bwLimit: (json['bwLimit'] as String?) ?? d.bwLimit,
      multiThreadStreams:
          (json['multiThreadStreams'] as int?) ?? d.multiThreadStreams,
      maxConcurrentDownloads:
          (json['maxConcurrentDownloads'] as int?) ?? d.maxConcurrentDownloads,
      thumbSyncConcurrency:
          (json['thumbSyncConcurrency'] as int?) ?? d.thumbSyncConcurrency,
      autoSyncOnLaunch:
          (json['autoSyncOnLaunch'] as bool?) ?? d.autoSyncOnLaunch,
      enableRc: (json['enableRc'] as bool?) ?? d.enableRc,
    );
  }

  final String remoteName;
  final String rcloneBinaryPath;
  final String rcloneConfigPath;
  final String mountDir;
  final String mountHost;
  final String downloadsDir;
  final String preferredPlayerApp;
  final String vfsCacheMode;
  final String vfsCacheMaxAge;

  /// Moves values that were the old defaults to the measured streaming
  /// defaults (docs/phase2/streaming.md). shortcut: a user who deliberately
  /// chose 1M chunks or a 4G cache is upgraded too; add a "customised" flag if
  /// that ever matters.
  RcloneBackendSettings withStreamingDefaults() => copyWith(
    vfsReadChunkSize: vfsReadChunkSize == '1M' ? '128M' : null,
    vfsCacheMaxSize: vfsCacheMaxSize == '4G' ? '10G' : null,
  );

  final String vfsCacheMaxSize;
  final String vfsCacheMinFreeSpace;
  final String vfsReadChunkSize;
  final String vfsReadChunkSizeLimit;
  final String vfsReadAhead;
  final String bufferSize;
  final String dirCacheTime;
  final String pollInterval;
  final bool readOnly;
  final String bwLimit;
  final int multiThreadStreams;
  final int maxConcurrentDownloads;
  final int thumbSyncConcurrency;
  final bool autoSyncOnLaunch;

  /// Serve rclone's remote control API on a private Unix socket.
  final bool enableRc;

  /// `sun_path` holds 104 bytes on macOS, one of which is the NUL.
  static const int maxUnixSocketPathBytes = 103;

  RcloneBackendSettings copyWith({
    String? remoteName,
    String? rcloneBinaryPath,
    String? rcloneConfigPath,
    String? mountDir,
    String? mountHost,
    String? downloadsDir,
    String? preferredPlayerApp,
    String? vfsCacheMode,
    String? vfsCacheMaxAge,
    String? vfsCacheMaxSize,
    String? vfsCacheMinFreeSpace,
    String? vfsReadChunkSize,
    String? vfsReadChunkSizeLimit,
    String? vfsReadAhead,
    String? bufferSize,
    String? dirCacheTime,
    String? pollInterval,
    bool? readOnly,
    String? bwLimit,
    int? multiThreadStreams,
    int? maxConcurrentDownloads,
    int? thumbSyncConcurrency,
    bool? autoSyncOnLaunch,
    bool? enableRc,
  }) {
    return RcloneBackendSettings(
      remoteName: remoteName ?? this.remoteName,
      rcloneBinaryPath: rcloneBinaryPath ?? this.rcloneBinaryPath,
      rcloneConfigPath: rcloneConfigPath ?? this.rcloneConfigPath,
      mountDir: mountDir ?? this.mountDir,
      mountHost: mountHost ?? this.mountHost,
      downloadsDir: downloadsDir ?? this.downloadsDir,
      preferredPlayerApp: preferredPlayerApp ?? this.preferredPlayerApp,
      vfsCacheMode: vfsCacheMode ?? this.vfsCacheMode,
      vfsCacheMaxAge: vfsCacheMaxAge ?? this.vfsCacheMaxAge,
      vfsCacheMaxSize: vfsCacheMaxSize ?? this.vfsCacheMaxSize,
      vfsCacheMinFreeSpace: vfsCacheMinFreeSpace ?? this.vfsCacheMinFreeSpace,
      vfsReadChunkSize: vfsReadChunkSize ?? this.vfsReadChunkSize,
      vfsReadChunkSizeLimit:
          vfsReadChunkSizeLimit ?? this.vfsReadChunkSizeLimit,
      vfsReadAhead: vfsReadAhead ?? this.vfsReadAhead,
      bufferSize: bufferSize ?? this.bufferSize,
      dirCacheTime: dirCacheTime ?? this.dirCacheTime,
      pollInterval: pollInterval ?? this.pollInterval,
      readOnly: readOnly ?? this.readOnly,
      bwLimit: bwLimit ?? this.bwLimit,
      multiThreadStreams: multiThreadStreams ?? this.multiThreadStreams,
      maxConcurrentDownloads:
          maxConcurrentDownloads ?? this.maxConcurrentDownloads,
      thumbSyncConcurrency: thumbSyncConcurrency ?? this.thumbSyncConcurrency,
      autoSyncOnLaunch: autoSyncOnLaunch ?? this.autoSyncOnLaunch,
      enableRc: enableRc ?? this.enableRc,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'remoteName': remoteName,
    'rcloneBinaryPath': rcloneBinaryPath,
    'rcloneConfigPath': rcloneConfigPath,
    'mountDir': mountDir,
    'mountHost': mountHost,
    'downloadsDir': downloadsDir,
    'preferredPlayerApp': preferredPlayerApp,
    'vfsCacheMode': vfsCacheMode,
    'vfsCacheMaxAge': vfsCacheMaxAge,
    'vfsCacheMaxSize': vfsCacheMaxSize,
    'vfsCacheMinFreeSpace': vfsCacheMinFreeSpace,
    'vfsReadChunkSize': vfsReadChunkSize,
    'vfsReadChunkSizeLimit': vfsReadChunkSizeLimit,
    'vfsReadAhead': vfsReadAhead,
    'bufferSize': bufferSize,
    'dirCacheTime': dirCacheTime,
    'pollInterval': pollInterval,
    'readOnly': readOnly,
    'bwLimit': bwLimit,
    'multiThreadStreams': multiThreadStreams,
    'maxConcurrentDownloads': maxConcurrentDownloads,
    'thumbSyncConcurrency': thumbSyncConcurrency,
    'autoSyncOnLaunch': autoSyncOnLaunch,
    'enableRc': enableRc,
  };

  static final RegExp _hostRegex = RegExp(r'^[a-zA-Z0-9.-]+$');
  static final RegExp _sizeRegex = RegExp(
    r'^\d+(\.\d+)?[KMGTP]?$',
    caseSensitive: false,
  );
  static final RegExp _durRegex = RegExp(r'^\d+[smhdw]$', caseSensitive: false);

  static final RegExp remoteNameRegex = RegExp(
    r'^[A-Za-z0-9_][A-Za-z0-9_.+@-]{0,63}$',
  );

  /// [rcSocketPath] is checked only when [enableRc] is set and it is given.
  String? validate({String? rcSocketPath}) {
    if (!remoteNameRegex.hasMatch(remoteName.trim())) {
      return 'Remote name must be 1-64 letters, digits, or _ . + @ - (no colon or spaces).';
    }
    final host = mountHost.trim();
    if (host.isEmpty ||
        host.length > 253 ||
        host.startsWith('-') ||
        host.startsWith('.') ||
        host.endsWith('.') ||
        !_hostRegex.hasMatch(host)) {
      return 'Invalid MOUNT_HOST hostname.';
    }
    if (!<String>{'full', 'writes', 'minimal', 'off'}.contains(vfsCacheMode)) {
      return 'VFS cache mode must be full, writes, minimal, or off.';
    }
    if (!_durRegex.hasMatch(vfsCacheMaxAge.trim())) {
      return 'VFS max age must look like 6h, 24h, 72h, or 7d.';
    }
    if (!_sizeRegex.hasMatch(vfsCacheMaxSize.trim()) ||
        !_sizeRegex.hasMatch(vfsCacheMinFreeSpace.trim()) ||
        !_sizeRegex.hasMatch(vfsReadChunkSize.trim()) ||
        !_sizeRegex.hasMatch(vfsReadChunkSizeLimit.trim()) ||
        !_sizeRegex.hasMatch(vfsReadAhead.trim()) ||
        !_sizeRegex.hasMatch(bufferSize.trim())) {
      return 'Size fields must be valid rclone sizes (e.g. 1M, 64M, 4G).';
    }
    if (!_durRegex.hasMatch(dirCacheTime.trim()) ||
        !_durRegex.hasMatch(pollInterval.trim())) {
      return 'Dir cache time and poll interval must be valid durations (e.g. 15m, 1m).';
    }
    if (bwLimit.trim().isNotEmpty && !_sizeRegex.hasMatch(bwLimit.trim())) {
      return 'Bandwidth limit must be empty or a valid size/s (e.g. 50M).';
    }
    if (multiThreadStreams < 1 || multiThreadStreams > 16) {
      return 'Multi-thread streams must be between 1 and 16.';
    }
    if (maxConcurrentDownloads < 1 || maxConcurrentDownloads > 4) {
      return 'Max concurrent downloads must be between 1 and 4.';
    }
    if (thumbSyncConcurrency < 4 || thumbSyncConcurrency > 24) {
      return 'Thumbnail sync concurrency must be between 4 and 24.';
    }
    if (enableRc &&
        rcSocketPath != null &&
        utf8.encode(rcSocketPath).length > maxUnixSocketPathBytes) {
      return 'The rclone control socket path is longer than $maxUnixSocketPathBytes bytes.';
    }
    return null;
  }

  String buildServeNfsCommandPreview() {
    final parts = <String>[
      rcloneBinaryPath,
      'serve nfs ${remoteName.trim()}:',
      '--addr 127.0.0.1:\${PORT}',
      '--vfs-cache-mode $vfsCacheMode',
      '--vfs-cache-max-size $vfsCacheMaxSize',
      '--vfs-cache-min-free-space $vfsCacheMinFreeSpace',
      '--vfs-cache-max-age $vfsCacheMaxAge',
      '--vfs-cache-poll-interval 1m',
      '--vfs-read-chunk-size $vfsReadChunkSize',
      '--vfs-read-chunk-size-limit $vfsReadChunkSizeLimit',
      '--vfs-read-ahead $vfsReadAhead',
      '--buffer-size $bufferSize',
      '--dir-cache-time $dirCacheTime',
      '--poll-interval $pollInterval',
      '--vfs-fast-fingerprint',
      if (readOnly) '--read-only',
      if (bwLimit.trim().isNotEmpty) '--bwlimit ${bwLimit.trim()}',
      '--log-level NOTICE',
    ];
    return parts.join(' \\\n  ');
  }
}

class MountApplyResult {
  const MountApplyResult({
    required this.success,
    required this.status,
    this.rolledBack = false,
    this.error,
  });

  final bool success;
  final MountStatus status;
  final bool rolledBack;
  final String? error;
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var idx = 0;
  while (value >= 1024 && idx < units.length - 1) {
    value /= 1024;
    idx++;
  }
  final decimals = idx == 0 ? 0 : (value >= 100 ? 0 : 1);
  return '${value.toStringAsFixed(decimals)} ${units[idx]}';
}
