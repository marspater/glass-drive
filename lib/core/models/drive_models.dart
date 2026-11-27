import 'dart:convert' show jsonEncode, utf8;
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
    this.sha1,
    this.sha256,
    this.ownerEmail,
    this.shared = false,
    this.driveId,
    this.thumbScore,
    this.phash,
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
  final String? sha1;
  final String? sha256;
  final String? ownerEmail;
  final bool shared;
  final String? driveId;
  final double? thumbScore;
  final int? phash;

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
    this.vfsReadChunkStreams = 0,
    this.driveChunkSize = '8M',
    this.drivePacerMinSleep = '100ms',
    this.tpsLimit = 0,
    this.timeout = '5m',
    this.connectTimeout = '1m',
    this.retries = 3,
    this.lowLevelRetries = 10,
    this.driveHttp2 = false,
    this.logLevel = 'NOTICE',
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
      vfsReadChunkStreams:
          (json['vfsReadChunkStreams'] as int?) ?? d.vfsReadChunkStreams,
      driveChunkSize: (json['driveChunkSize'] as String?) ?? d.driveChunkSize,
      drivePacerMinSleep:
          (json['drivePacerMinSleep'] as String?) ?? d.drivePacerMinSleep,
      tpsLimit: (json['tpsLimit'] as int?) ?? d.tpsLimit,
      timeout: (json['timeout'] as String?) ?? d.timeout,
      connectTimeout: (json['connectTimeout'] as String?) ?? d.connectTimeout,
      retries: (json['retries'] as int?) ?? d.retries,
      lowLevelRetries: (json['lowLevelRetries'] as int?) ?? d.lowLevelRetries,
      driveHttp2: (json['driveHttp2'] as bool?) ?? d.driveHttp2,
      logLevel: (json['logLevel'] as String?) ?? d.logLevel,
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

  /// `--vfs-read-chunk-streams`; 0 is sequential (measured faster on seeks).
  final int vfsReadChunkStreams;

  /// `--drive-chunk-size` (upload chunk; memory is chunk x uploads).
  final String driveChunkSize;
  final String drivePacerMinSleep;

  /// `--tpslimit`; 0 is off.
  final int tpsLimit;
  final String timeout;

  /// `--contimeout`.
  final String connectTimeout;
  final int retries;
  final int lowLevelRetries;

  /// Renders `--drive-disable-http2=false`; rclone keeps HTTP/2 off for Drive.
  final bool driveHttp2;

  /// One of [logLevels].
  final String logLevel;

  static const logLevels = <String>{'DEBUG', 'INFO', 'NOTICE', 'ERROR'};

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
    int? vfsReadChunkStreams,
    String? driveChunkSize,
    String? drivePacerMinSleep,
    int? tpsLimit,
    String? timeout,
    String? connectTimeout,
    int? retries,
    int? lowLevelRetries,
    bool? driveHttp2,
    String? logLevel,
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
      vfsReadChunkStreams: vfsReadChunkStreams ?? this.vfsReadChunkStreams,
      driveChunkSize: driveChunkSize ?? this.driveChunkSize,
      drivePacerMinSleep: drivePacerMinSleep ?? this.drivePacerMinSleep,
      tpsLimit: tpsLimit ?? this.tpsLimit,
      timeout: timeout ?? this.timeout,
      connectTimeout: connectTimeout ?? this.connectTimeout,
      retries: retries ?? this.retries,
      lowLevelRetries: lowLevelRetries ?? this.lowLevelRetries,
      driveHttp2: driveHttp2 ?? this.driveHttp2,
      logLevel: logLevel ?? this.logLevel,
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
    'vfsReadChunkStreams': vfsReadChunkStreams,
    'driveChunkSize': driveChunkSize,
    'drivePacerMinSleep': drivePacerMinSleep,
    'tpsLimit': tpsLimit,
    'timeout': timeout,
    'connectTimeout': connectTimeout,
    'retries': retries,
    'lowLevelRetries': lowLevelRetries,
    'driveHttp2': driveHttp2,
    'logLevel': logLevel,
  };

  static final RegExp _hostRegex = RegExp(r'^[a-zA-Z0-9.-]+$');
  static final RegExp _sizeRegex = RegExp(
    r'^\d+(\.\d+)?[KMGTP]?$',
    caseSensitive: false,
  );
  static final RegExp _durRegex = RegExp(r'^\d+[smhdw]$', caseSensitive: false);
  static final RegExp _netDurRegex = RegExp(r'^\d+(ms|s|m|h)$');

  /// At least 1 s: rclone reads 0 as no timeout, so a stuck connection after
  /// a route change would hang forever. Assumes [_netDurRegex] matched.
  static bool _atLeastOneSecond(String d) {
    final m = RegExp(r'^(\d+)(ms|s|m|h)$').firstMatch(d)!;
    final n = int.tryParse(m[1]!);
    return n != null && (m[2] == 'ms' ? n >= 1000 : n >= 1);
  }

  /// rclone's drive backend refuses a chunk size that is not a power of two
  /// or is under 256 KiB, and a bare number counts as KiB.
  static bool _validDriveChunk(String v) {
    final m = RegExp(r'^(\d+)([KMG]?)$', caseSensitive: false).firstMatch(v);
    if (m == null) return false;
    final n = int.tryParse(m[1]!);
    if (n == null || n > 1 << 20) return false;
    final unit = m[2]!.isEmpty ? 'K' : m[2]!.toUpperCase();
    final bytes = n << (10 * ('KMG'.indexOf(unit) + 1));
    return bytes >= 256 << 10 && bytes & (bytes - 1) == 0;
  }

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
    final bw = bwLimit.trim();
    final bwParts = bw.split(':');
    if (bw.isNotEmpty &&
        (bwParts.length > 2 || !bwParts.every(_sizeRegex.hasMatch))) {
      return 'Bandwidth limit must be empty, a size/s (e.g. 50M) or UP:DOWN (e.g. 2M:8M).';
    }
    if (vfsReadChunkStreams < 0 || vfsReadChunkStreams > 16) {
      return 'Read chunk streams must be between 0 and 16.';
    }
    // Raw (untrimmed) checks: these are written unquoted into the script.
    if (!_validDriveChunk(driveChunkSize)) {
      return 'Upload chunk size must be a power of two of at least 256K (e.g. 8M).';
    }
    if (!_netDurRegex.hasMatch(drivePacerMinSleep) ||
        !_netDurRegex.hasMatch(timeout) ||
        !_netDurRegex.hasMatch(connectTimeout)) {
      return 'Pacer sleep and timeouts must be durations (e.g. 100ms, 60s, 5m).';
    }
    if (!_atLeastOneSecond(timeout) || !_atLeastOneSecond(connectTimeout)) {
      return 'Timeouts must be at least 1s (0 would turn them off).';
    }
    if (tpsLimit < 0 || tpsLimit > 100) {
      return 'Transactions per second limit must be between 0 (off) and 100.';
    }
    if (retries < 1 || retries > 10) {
      return 'Retries must be between 1 and 10.';
    }
    if (lowLevelRetries < 1 || lowLevelRetries > 100) {
      return 'Low-level retries must be between 1 and 100.';
    }
    if (!logLevels.contains(logLevel)) {
      return 'Log level must be DEBUG, INFO, NOTICE or ERROR.';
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
      ...networkFlags,
    ];
    return parts.join(' \\\n  ');
  }

  /// The Phase 8 tuning flags, shared by the mount script and the preview.
  List<String> get networkFlags => <String>[
    '--vfs-read-chunk-streams $vfsReadChunkStreams',
    '--drive-chunk-size $driveChunkSize',
    '--drive-pacer-min-sleep $drivePacerMinSleep',
    '--tpslimit $tpsLimit',
    '--timeout $timeout',
    '--contimeout $connectTimeout',
    '--retries $retries',
    '--low-level-retries $lowLevelRetries',
    if (driveHttp2) '--drive-disable-http2=false',
    '--log-level $logLevel',
  ];
}

/// A named set of tunable values. The active profile is never stored: it is
/// [match]ed from the settings, so editing any tunable makes it [custom].
enum RcloneProfile {
  balanced('Balanced'),
  performance('Performance'),
  lowResource('Low resource'),
  limitedBandwidth('Limited bandwidth'),
  custom('Custom');

  const RcloneProfile(this.label);
  final String label;

  static const presets = <RcloneProfile>[
    balanced,
    performance,
    lowResource,
    limitedBandwidth,
  ];

  /// [s] with this preset's tunables (the profile table's fields); paths,
  /// switches, cache mode, min free space and dir-cache/poll times are kept.
  /// [custom] returns [s] unchanged.
  RcloneBackendSettings applyTo(RcloneBackendSettings s) {
    if (this == custom) return s;
    final d = RcloneBackendSettings.defaults(homeDir: '/');
    final b = s.copyWith(
      vfsCacheMaxAge: d.vfsCacheMaxAge,
      vfsCacheMaxSize: d.vfsCacheMaxSize,
      vfsReadChunkSize: d.vfsReadChunkSize,
      vfsReadChunkSizeLimit: d.vfsReadChunkSizeLimit,
      vfsReadAhead: d.vfsReadAhead,
      bufferSize: d.bufferSize,
      bwLimit: d.bwLimit,
      multiThreadStreams: d.multiThreadStreams,
      maxConcurrentDownloads: d.maxConcurrentDownloads,
      thumbSyncConcurrency: d.thumbSyncConcurrency,
      vfsReadChunkStreams: d.vfsReadChunkStreams,
      driveChunkSize: d.driveChunkSize,
      drivePacerMinSleep: d.drivePacerMinSleep,
      tpsLimit: d.tpsLimit,
      timeout: d.timeout,
      connectTimeout: d.connectTimeout,
      retries: d.retries,
      lowLevelRetries: d.lowLevelRetries,
      driveHttp2: d.driveHttp2,
      logLevel: d.logLevel,
    );
    // Read-side flags of Performance must equal Balanced (tested).
    return switch (this) {
      performance => b.copyWith(
        maxConcurrentDownloads: 3,
        driveChunkSize: '32M',
      ),
      lowResource => b.copyWith(
        vfsReadChunkSize: '32M',
        bufferSize: '8M',
        vfsCacheMaxSize: '2G',
        multiThreadStreams: 2,
        maxConcurrentDownloads: 1,
        thumbSyncConcurrency: 4,
      ),
      limitedBandwidth => b.copyWith(
        vfsCacheMaxSize: '20G',
        vfsCacheMaxAge: '72h',
        multiThreadStreams: 4,
        maxConcurrentDownloads: 1,
        thumbSyncConcurrency: 8,
        bwLimit: '2M:8M',
      ),
      _ => b,
    };
  }

  static bool _same(RcloneBackendSettings a, RcloneBackendSettings b) =>
      jsonEncode(a.toJson()) == jsonEncode(b.toJson());

  /// The first preset whose tunables equal [s], otherwise [custom].
  static RcloneProfile match(RcloneBackendSettings s) =>
      presets.firstWhere((p) => _same(p.applyTo(s), s), orElse: () => custom);

  /// The pre-Phase-2 defaults become the measured ones, each on its own and
  /// whatever else was tweaked: 1M read chunks -> 128M, 4G cache -> 10G
  /// (docs/phase2/streaming.md).
  static RcloneBackendSettings upgradeLegacy(RcloneBackendSettings s) {
    final d = RcloneBackendSettings.defaults(homeDir: '/');
    return s.copyWith(
      vfsReadChunkSize: s.vfsReadChunkSize == '1M' ? d.vfsReadChunkSize : null,
      vfsCacheMaxSize: s.vfsCacheMaxSize == '4G' ? d.vfsCacheMaxSize : null,
    );
  }
}

class MountApplyResult {
  const MountApplyResult({
    required this.success,
    required this.status,
    this.rolledBack = false,
    this.error,
    this.remounted = true,
  });

  final bool success;
  final MountStatus status;
  final bool rolledBack;
  final String? error;

  /// False when only live fields changed and the LaunchAgent was not restarted.
  final bool remounted;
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

/// Result of scoring a cached thumbnail via the native macOS bridge.
class ThumbnailScoreResult {
  const ThumbnailScoreResult({
    required this.score,
    required this.isBad,
    required this.phash,
    this.reason = '',
  });

  final double score;
  final bool isBad;
  final int phash;
  final String reason;
}

/// Result of sampling video frames via AVFoundation on macOS.
class VideoFrameSampleResult {
  const VideoFrameSampleResult({
    required this.success,
    this.bestScore = 0.0,
    this.phash = 0,
    this.timestampMs = 0,
    this.bytesRead,
    this.unsupported = false,
  });

  final bool success;
  final double bestScore;
  final int phash;
  final int timestampMs;
  final int? bytesRead;
  final bool unsupported;
}

/// Persisted thumbnail quality state for one file.
class ThumbnailScoreInfo {
  const ThumbnailScoreInfo({
    required this.fileId,
    required this.thumbStatus,
    this.score,
    this.isBad = false,
    this.phash,
    this.reason = '',
    this.thumbPath,
  });

  final String fileId;
  final String thumbStatus;
  final double? score;
  final bool isBad;
  final int? phash;
  final String reason;
  final String? thumbPath;
}

/// One extracted video frame candidate for custom thumbnail selection.
class ThumbnailCandidate {
  const ThumbnailCandidate({
    required this.timestampMs,
    required this.position,
    required this.filePath,
    this.score,
    this.phash,
  });

  final int timestampMs;
  final double position;
  final String filePath;
  final double? score;
  final int? phash;
}

enum DuplicateConfidence {
  confirmedIdentical('Confirmed Identical'),
  probable('Probable'),
  visuallySimilar('Visually Similar');

  const DuplicateConfidence(this.label);
  final String label;
}

class DuplicateGroup {
  const DuplicateGroup({
    required this.id,
    required this.confidence,
    required this.files,
    required this.recommendedKeeperId,
    required this.keeperReason,
    required this.reclaimableBytes,
    required this.matchReason,
    this.checksumVerified = false,
    this.hammingDistance,
  });

  final String id;
  final DuplicateConfidence confidence;
  final List<DriveFile> files;
  final String recommendedKeeperId;
  final String keeperReason;
  final int reclaimableBytes;
  final String matchReason;
  final bool checksumVerified;
  final int? hammingDistance;

  DriveFile get recommendedKeeper => files.firstWhere(
    (f) => f.id == recommendedKeeperId,
    orElse: () => files.first,
  );

  List<DriveFile> get removableFiles => <DriveFile>[
    for (final f in files)
      if (f.id != recommendedKeeperId) f,
  ];
}

class DuplicateScanResult {
  const DuplicateScanResult({
    required this.groups,
    required this.totalReclaimableBytes,
    required this.scannedFiles,
    required this.elapsedMs,
    this.lastSync,
    this.bytesDownloaded = 0,
  });

  final List<DuplicateGroup> groups;
  final int totalReclaimableBytes;
  final int scannedFiles;
  final int elapsedMs;
  final String? lastSync;
  final int bytesDownloaded;

  int get confirmedCount => groups
      .where((g) => g.confidence == DuplicateConfidence.confirmedIdentical)
      .length;

  int get probableCount =>
      groups.where((g) => g.confidence == DuplicateConfidence.probable).length;

  int get visuallySimilarCount => groups
      .where((g) => g.confidence == DuplicateConfidence.visuallySimilar)
      .length;

  List<DuplicateGroup> groupsFor(DuplicateConfidence? filter) => filter == null
      ? groups
      : groups.where((g) => g.confidence == filter).toList();
}

enum StorageCategory {
  videos('Videos'),
  images('Images'),
  audio('Audio'),
  documents('Documents'),
  pdfs('PDFs'),
  archives('Archives'),
  other('Other');

  const StorageCategory(this.label);
  final String label;
}

class StorageCategoryStat {
  const StorageCategoryStat({
    required this.category,
    required this.label,
    required this.fileCount,
    required this.totalBytes,
    required this.fraction,
  });

  final StorageCategory category;
  final String label;
  final int fileCount;
  final int totalBytes;
  final double fraction;
}

class ResolutionTierStat {
  const ResolutionTierStat({
    required this.tier,
    required this.fileCount,
    required this.totalBytes,
    required this.fraction,
  });

  final String tier;
  final int fileCount;
  final int totalBytes;
  final double fraction;
}

class FolderStorageStat {
  const FolderStorageStat({
    required this.folderId,
    required this.name,
    required this.relPath,
    required this.directFiles,
    required this.directBytes,
    required this.totalFiles,
    required this.totalBytes,
  });

  final String folderId;
  final String name;
  final String relPath;
  final int directFiles;
  final int directBytes;
  final int totalFiles;
  final int totalBytes;
}

class MonthlyGrowthPoint {
  const MonthlyGrowthPoint({
    required this.month,
    required this.fileCount,
    required this.addedBytes,
    required this.cumulativeBytes,
  });

  final String month;
  final int fileCount;
  final int addedBytes;
  final int cumulativeBytes;
}

class DriveStorageQuota {
  const DriveStorageQuota({
    this.limitBytes,
    required this.usageBytes,
    required this.usageInDriveBytes,
    required this.usageInDriveTrashBytes,
    required this.fetchedAt,
  });

  factory DriveStorageQuota.fromJson(Map<String, dynamic> json) {
    int? parseOptInt(Object? v) {
      if (v == null) return null;
      if (v is int) return v;
      if (v is num) return v.toInt();
      return int.tryParse('$v');
    }

    final limit = parseOptInt(json['limitBytes'] ?? json['limit']);
    return DriveStorageQuota(
      limitBytes: limit != null && limit > 0 ? limit : null,
      usageBytes: parseOptInt(json['usageBytes'] ?? json['usage']) ?? 0,
      usageInDriveBytes:
          parseOptInt(json['usageInDriveBytes'] ?? json['usageInDrive']) ?? 0,
      usageInDriveTrashBytes:
          parseOptInt(
            json['usageInDriveTrashBytes'] ?? json['usageInDriveTrash'],
          ) ??
          0,
      fetchedAt: json['fetchedAt'] is String
          ? (DateTime.tryParse(json['fetchedAt'] as String) ?? DateTime.now())
          : DateTime.now(),
    );
  }

  final int? limitBytes;
  final int usageBytes;
  final int usageInDriveBytes;
  final int usageInDriveTrashBytes;
  final DateTime fetchedAt;

  bool get isUnlimited => limitBytes == null || limitBytes! <= 0;

  double get usageFraction {
    final limit = limitBytes;
    if (limit == null || limit <= 0) return 0.0;
    return (usageBytes / limit).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'limitBytes': limitBytes,
    'usageBytes': usageBytes,
    'usageInDriveBytes': usageInDriveBytes,
    'usageInDriveTrashBytes': usageInDriveTrashBytes,
    'fetchedAt': fetchedAt.toUtc().toIso8601String(),
  };
}

class StorageSnapshot {
  const StorageSnapshot({
    required this.id,
    required this.createdAt,
    required this.label,
    required this.totalBytes,
    required this.totalFiles,
    this.myDriveBytes = 0,
    this.sharedBytes = 0,
    this.trashedBytes = 0,
    this.quotaUsedBytes,
    this.quotaLimitBytes,
    this.categoryBytes = const <String, int>{},
  });

  final int id;
  final DateTime createdAt;
  final String label;
  final int totalBytes;
  final int totalFiles;
  final int myDriveBytes;
  final int sharedBytes;
  final int trashedBytes;
  final int? quotaUsedBytes;
  final int? quotaLimitBytes;
  final Map<String, int> categoryBytes;
}

class StorageAnalyticsReport {
  const StorageAnalyticsReport({
    required this.totalBytes,
    required this.totalFiles,
    required this.myDriveBytes,
    required this.myDriveFiles,
    required this.sharedBytes,
    required this.sharedFiles,
    required this.trashedBytes,
    required this.trashedFiles,
    required this.videoCount,
    required this.videoBytes,
    required this.categories,
    required this.resolutionTiers,
    required this.topFolders,
    required this.monthlyGrowth,
    this.quota,
    this.lastSync,
    this.elapsedMs = 0,
  });

  final int totalBytes;
  final int totalFiles;
  final int myDriveBytes;
  final int myDriveFiles;
  final int sharedBytes;
  final int sharedFiles;
  final int trashedBytes;
  final int trashedFiles;
  final int videoCount;
  final int videoBytes;
  final List<StorageCategoryStat> categories;
  final List<ResolutionTierStat> resolutionTiers;
  final List<FolderStorageStat> topFolders;
  final List<MonthlyGrowthPoint> monthlyGrowth;
  final DriveStorageQuota? quota;
  final String? lastSync;
  final int elapsedMs;
}

enum CleanupCategory {
  duplicates,
  emptyFolders,
  rcloneVfsCache,
  thumbnailCache,
  driveTrash,
  largestFiles,
  oldestFiles,
}

class CleanupItemRef {
  const CleanupItemRef({
    required this.id,
    required this.name,
    required this.relPath,
    required this.size,
    required this.modifiedTime,
    required this.mimeType,
    this.isFolder = false,
  });

  final String id;
  final String name;
  final String relPath;
  final int size;
  final String modifiedTime;
  final String mimeType;
  final bool isFolder;
}

class CleanupSuggestion {
  const CleanupSuggestion({
    required this.id,
    required this.category,
    required this.title,
    required this.reason,
    required this.reclaimableBytes,
    required this.totalBytes,
    required this.itemCount,
    required this.isInformationalOnly,
    this.canMoveToTrash = false,
    this.canClearLocalCache = false,
    this.targetFileIds = const <String>[],
    this.targetItems = const <CleanupItemRef>[],
  });

  final String id;
  final CleanupCategory category;
  final String title;
  final String reason;
  final int reclaimableBytes;
  final int totalBytes;
  final int itemCount;
  final bool isInformationalOnly;
  final bool canMoveToTrash;
  final bool canClearLocalCache;
  final List<String> targetFileIds;
  final List<CleanupItemRef> targetItems;
}

class CleanupReport {
  const CleanupReport({
    required this.suggestions,
    required this.duplicates,
    required this.emptyFolders,
    required this.driveTrashBytes,
    required this.driveTrashCount,
    required this.vfsCacheBytes,
    required this.thumbnailCacheBytes,
    required this.thumbnailCacheFiles,
    required this.orphanedThumbnailBytes,
    required this.orphanedThumbnailFiles,
    required this.largestFiles,
    required this.oldestFiles,
    required this.totalReclaimableBytes,
    this.lastSync,
    this.elapsedMs = 0,
  });

  final List<CleanupSuggestion> suggestions;
  final DuplicateScanResult duplicates;
  final List<DriveFolder> emptyFolders;
  final int driveTrashBytes;
  final int driveTrashCount;
  final int vfsCacheBytes;
  final int thumbnailCacheBytes;
  final int thumbnailCacheFiles;
  final int orphanedThumbnailBytes;
  final int orphanedThumbnailFiles;
  final List<DriveFile> largestFiles;
  final List<DriveFile> oldestFiles;
  final int totalReclaimableBytes;
  final String? lastSync;
  final int elapsedMs;
}
