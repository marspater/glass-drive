import 'dart:math' as math;

enum LibraryScope {
  myDrive,
  allVideos,
  recentlyWatched,
  sharedWebOnly,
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
  openedDesc('opened_desc', 'Recently Watched');

  const VideoSort(this.apiKey, this.label);
  final String apiKey;
  final String label;
}

enum SyncPhase {
  idle,
  listing,
  downloading,
  done,
  error,
}

enum DownloadState {
  downloading,
  done,
  error,
  cancelled,
}

class DriveFolder {
  const DriveFolder({
    required this.id,
    required this.name,
    required this.parentId,
    required this.relPath,
    required this.directCount,
    required this.totalCount,
    this.children = const [],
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
    this.previewVideoIds = const [],
  });

  final String id;
  final String name;
  final String relPath;
  final int videoCount;
  final List<String> previewVideoIds;
}

class DriveVideo {
  const DriveVideo({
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

class VideoQuery {
  const VideoQuery({
    this.scope = LibraryScope.myDrive,
    this.folderId = '',
    this.recursive = false,
    this.searchQuery = '',
    this.sort = VideoSort.modifiedDesc,
    this.limit = 5000,
    this.offset = 0,
  });

  final LibraryScope scope;
  final String folderId;
  final bool recursive;
  final String searchQuery;
  final VideoSort sort;
  final int limit;
  final int offset;

  VideoQuery copyWith({
    LibraryScope? scope,
    String? folderId,
    bool? recursive,
    String? searchQuery,
    VideoSort? sort,
    int? limit,
    int? offset,
  }) {
    return VideoQuery(
      scope: scope ?? this.scope,
      folderId: folderId ?? this.folderId,
      recursive: recursive ?? this.recursive,
      searchQuery: searchQuery ?? this.searchQuery,
      sort: sort ?? this.sort,
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
    );
  }
}

class VideoQueryResult {
  const VideoQueryResult({
    required this.breadcrumbs,
    required this.subfolders,
    required this.videos,
    required this.total,
    required this.limit,
    required this.offset,
  });

  final List<BreadcrumbItem> breadcrumbs;
  final List<SubfolderCard> subfolders;
  final List<DriveVideo> videos;
  final int total;
  final int limit;
  final int offset;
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

class SyncStatus {
  const SyncStatus({
    this.running = false,
    this.phase = SyncPhase.idle,
    this.message = '',
    this.totalToFetch = 0,
    this.fetched = 0,
    this.failed = 0,
    this.error,
  });

  final bool running;
  final SyncPhase phase;
  final String message;
  final int totalToFetch;
  final int fetched;
  final int failed;
  final String? error;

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
  });

  final bool mounted;
  final String mountDir;
  final String mountHost;
  final int vfsCacheBytes;
  final String vfsCachePolicy;
  final bool launchAgentLoaded;
  final String? error;
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var idx = 0;
  while (value >= 1024 && idx < units.length - 1) {
    value /= 1024;
    idx++;
  }
  final decimals = idx == 0 ? 0 : (value >= 100 ? 0 : 1);
  return '${value.toStringAsFixed(decimals)} ${units[idx]}';
}
