import 'dart:async' show TimeoutException;
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io'
    show
        Directory,
        File,
        FileSystemEntity,
        FileSystemEntityType,
        FileSystemException,
        Link,
        Platform;
import 'dart:isolate' show Isolate;
import 'dart:math' as math;

import 'package:path/path.dart' as p;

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
  // Newest/Oldest go by when a file reached Drive (createdTime). An upload
  // keeps the file's old Mac modification date, so modifiedTime cannot.
  createdDesc('created_desc', 'Newest'),
  createdAsc('created_asc', 'Oldest'),
  modifiedDesc('mtime_desc', 'Recently Modified'),
  modifiedAsc('mtime_asc', 'Oldest Modified'),
  nameAsc('name_asc', 'Name A–Z'),
  nameDesc('name_desc', 'Name Z–A'),
  durationDesc('duration_desc', 'Longest'),
  durationAsc('duration_asc', 'Shortest'),
  sizeDesc('size_desc', 'Largest'),
  sizeAsc('size_asc', 'Smallest'),
  resolutionDesc('res_desc', 'Highest Res'),
  openedDesc('opened_desc', 'Recently Watched'),
  ratingDesc('rating_desc', 'Highest Rated'),
  kindAsc('kind_asc', 'Kind A–Z'),
  kindDesc('kind_desc', 'Kind Z–A');

  const VideoSort(this.apiKey, this.label);
  final String apiKey;
  final String label;

  static VideoSort fromApiKey(String? key) {
    for (final value in VideoSort.values) {
      if (value.apiKey == key) return value;
    }
    // Saved before Newest/Oldest meant date added: whoever picked them
    // keeps them.
    return switch (key) {
      'modified_asc' => VideoSort.createdAsc,
      _ => VideoSort.createdDesc,
    };
  }
}

/// When [f] reached Drive: its createdTime, else (older rows) modifiedTime.
String addedSortKey(DriveFile f) {
  final c = f.createdTime;
  return c == null || c.isEmpty ? f.modifiedTime : c;
}

/// Natural numeric, case-insensitive string comparison (e.g. `clip2` < `clip10`).
int compareNatural(String a, String b) {
  if (identical(a, b)) return 0;
  var ia = 0;
  var ib = 0;
  final la = a.length;
  final lb = b.length;

  while (ia < la && ib < lb) {
    final ca = a.codeUnitAt(ia);
    final cb = b.codeUnitAt(ib);
    final da = ca >= 0x30 && ca <= 0x39;
    final db = cb >= 0x30 && cb <= 0x39;

    if (da && db) {
      final startA = ia;
      final startB = ib;
      while (ia < la && a.codeUnitAt(ia) == 0x30) {
        ia++;
      }
      while (ib < lb && b.codeUnitAt(ib) == 0x30) {
        ib++;
      }
      final sigStartA = ia;
      final sigStartB = ib;
      while (ia < la && _isAsciiDigit(a.codeUnitAt(ia))) {
        ia++;
      }
      while (ib < lb && _isAsciiDigit(b.codeUnitAt(ib))) {
        ib++;
      }

      final sigLenA = ia - sigStartA;
      final sigLenB = ib - sigStartB;
      if (sigLenA != sigLenB) {
        return sigLenA.compareTo(sigLenB);
      }

      for (var k = 0; k < sigLenA; k++) {
        final cmp = a
            .codeUnitAt(sigStartA + k)
            .compareTo(b.codeUnitAt(sigStartB + k));
        if (cmp != 0) return cmp;
      }

      // Numerically equal: fewer leading zeros sorts first for determinism.
      final rawLenA = ia - startA;
      final rawLenB = ib - startB;
      if (rawLenA != rawLenB) {
        return rawLenA.compareTo(rawLenB);
      }
      continue;
    }

    if (ca < 0x80 && cb < 0x80) {
      final fa = (ca >= 0x41 && ca <= 0x5A) ? ca + 0x20 : ca;
      final fb = (cb >= 0x41 && cb <= 0x5A) ? cb + 0x20 : cb;
      if (fa != fb) return fa < fb ? -1 : 1;
      ia++;
      ib++;
      continue;
    }

    final lowerA = a.substring(ia, ia + 1).toLowerCase();
    final lowerB = b.substring(ib, ib + 1).toLowerCase();
    final cmp = lowerA.compareTo(lowerB);
    if (cmp != 0) return cmp;
    ia++;
    ib++;
  }

  if (ia < la) return 1;
  if (ib < lb) return -1;
  return a.compareTo(b);
}

bool _isAsciiDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

enum AppThemeMode {
  system('system', 'System'),
  light('light', 'Light'),
  dark('dark', 'Dark');

  const AppThemeMode(this.apiKey, this.label);
  final String apiKey;
  final String label;

  static AppThemeMode fromApiKey(String? key) {
    for (final value in AppThemeMode.values) {
      if (value.apiKey == key) return value;
    }
    return AppThemeMode.system;
  }
}

/// Persisted UI layout and view preferences stored in SQLite `meta`.
class UiPreferences {
  const UiPreferences({
    this.themeMode = AppThemeMode.system,
    this.sidebarWidth = defaultSidebarWidth,
    this.cardMinWidth = defaultCardMinWidth,
    this.defaultSort = VideoSort.createdDesc,
    this.recursiveDefault = false,
    this.sidebarCollapsed = false,
    this.previewPanelOpen = false,
    this.previewPanelWidth = defaultPreviewPanelWidth,
    this.foldersFirst = true,
    this.fixThumbnails = false,
    this.useGenericFolderArt = false,
    this.storageCollapsed = false,
    this.storageSectionCollapsed = false,
    this.smartFoldersCollapsed = false,
    this.genericArtFolderIds = const <String>{},
  });

  factory UiPreferences.fromJson(Map<String, dynamic> json) {
    final rawSidebar = json['sidebarWidth'];
    final rawCard = json['cardMinWidth'];
    final rawPreview = json['previewPanelWidth'];
    final rawFolderIds = json['genericArtFolderIds'];
    final genericIds = rawFolderIds is List
        ? Set<String>.unmodifiable(
            rawFolderIds
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty),
          )
        : const <String>{};
    return UiPreferences(
      themeMode: AppThemeMode.fromApiKey(json['themeMode'] as String?),
      sidebarWidth:
          (rawSidebar is num ? rawSidebar.toDouble() : defaultSidebarWidth)
              .clamp(minSidebarWidth, maxSidebarWidth),
      cardMinWidth: (rawCard is num ? rawCard.toDouble() : defaultCardMinWidth)
          .clamp(minCardWidth, maxCardWidth),
      defaultSort: VideoSort.fromApiKey(json['defaultSort'] as String?),
      recursiveDefault: (json['recursiveDefault'] as bool?) ?? false,
      sidebarCollapsed: (json['sidebarCollapsed'] as bool?) ?? false,
      previewPanelOpen: (json['previewPanelOpen'] as bool?) ?? false,
      previewPanelWidth:
          (rawPreview is num ? rawPreview.toDouble() : defaultPreviewPanelWidth)
              .clamp(minPreviewPanelWidth, maxPreviewPanelWidth),
      foldersFirst: (json['foldersFirst'] as bool?) ?? true,
      fixThumbnails: (json['fixThumbnails'] as bool?) ?? false,
      useGenericFolderArt: (json['useGenericFolderArt'] as bool?) ?? false,
      storageCollapsed: (json['storageCollapsed'] as bool?) ?? false,
      storageSectionCollapsed:
          (json['storageSectionCollapsed'] as bool?) ?? false,
      smartFoldersCollapsed: (json['smartFoldersCollapsed'] as bool?) ?? false,
      genericArtFolderIds: genericIds,
    );
  }

  static const double defaultSidebarWidth = 264.0;
  static const double minSidebarWidth = 200.0;
  static const double maxSidebarWidth = 420.0;
  static const double defaultCardMinWidth = 240.0;
  static const double minCardWidth = 160.0;
  static const double maxCardWidth = 360.0;
  static const double defaultPreviewPanelWidth = 300.0;
  static const double minPreviewPanelWidth = 220.0;
  static const double maxPreviewPanelWidth = 520.0;

  final AppThemeMode themeMode;
  final double sidebarWidth;
  final double cardMinWidth;
  final VideoSort defaultSort;
  final bool recursiveDefault;
  final bool sidebarCollapsed;
  final bool previewPanelOpen;
  final double previewPanelWidth;
  final bool foldersFirst;

  /// Score cached thumbnails in the background and replace poor ones.
  final bool fixThumbnails;

  /// Render on-theme Liquid Glass artwork on all folder cards by default.
  final bool useGenericFolderArt;

  /// The sidebar's storage meter is folded away.
  final bool storageCollapsed;

  /// The sidebar's STORAGE nav category (Duplicates, Analytics, Cleanup) is rolled up.
  final bool storageSectionCollapsed;

  /// The sidebar's SMART FOLDERS nav category is rolled up.
  final bool smartFoldersCollapsed;

  /// Folder ids explicitly chosen to render generic Liquid Glass artwork
  /// instead of a video thumbnail mosaic.
  final Set<String> genericArtFolderIds;

  UiPreferences copyWith({
    AppThemeMode? themeMode,
    double? sidebarWidth,
    double? cardMinWidth,
    VideoSort? defaultSort,
    bool? recursiveDefault,
    bool? sidebarCollapsed,
    bool? previewPanelOpen,
    double? previewPanelWidth,
    bool? foldersFirst,
    bool? fixThumbnails,
    bool? useGenericFolderArt,
    bool? storageCollapsed,
    bool? storageSectionCollapsed,
    bool? smartFoldersCollapsed,
    Set<String>? genericArtFolderIds,
  }) {
    return UiPreferences(
      themeMode: themeMode ?? this.themeMode,
      sidebarWidth: (sidebarWidth ?? this.sidebarWidth).clamp(
        minSidebarWidth,
        maxSidebarWidth,
      ),
      cardMinWidth: (cardMinWidth ?? this.cardMinWidth).clamp(
        minCardWidth,
        maxCardWidth,
      ),
      defaultSort: defaultSort ?? this.defaultSort,
      recursiveDefault: recursiveDefault ?? this.recursiveDefault,
      sidebarCollapsed: sidebarCollapsed ?? this.sidebarCollapsed,
      previewPanelOpen: previewPanelOpen ?? this.previewPanelOpen,
      previewPanelWidth: (previewPanelWidth ?? this.previewPanelWidth).clamp(
        minPreviewPanelWidth,
        maxPreviewPanelWidth,
      ),
      foldersFirst: foldersFirst ?? this.foldersFirst,
      fixThumbnails: fixThumbnails ?? this.fixThumbnails,
      useGenericFolderArt: useGenericFolderArt ?? this.useGenericFolderArt,
      storageCollapsed: storageCollapsed ?? this.storageCollapsed,
      storageSectionCollapsed:
          storageSectionCollapsed ?? this.storageSectionCollapsed,
      smartFoldersCollapsed:
          smartFoldersCollapsed ?? this.smartFoldersCollapsed,
      genericArtFolderIds: genericArtFolderIds != null
          ? Set<String>.unmodifiable(genericArtFolderIds)
          : this.genericArtFolderIds,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'themeMode': themeMode.apiKey,
    'sidebarWidth': sidebarWidth,
    'cardMinWidth': cardMinWidth,
    'defaultSort': defaultSort.apiKey,
    'recursiveDefault': recursiveDefault,
    'sidebarCollapsed': sidebarCollapsed,
    'previewPanelOpen': previewPanelOpen,
    'previewPanelWidth': previewPanelWidth,
    'foldersFirst': foldersFirst,
    'fixThumbnails': fixThumbnails,
    'useGenericFolderArt': useGenericFolderArt,
    'storageCollapsed': storageCollapsed,
    'storageSectionCollapsed': storageSectionCollapsed,
    'smartFoldersCollapsed': smartFoldersCollapsed,
    'genericArtFolderIds': (genericArtFolderIds.toList()..sort()),
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is UiPreferences &&
            other.themeMode == themeMode &&
            _q(other.sidebarWidth) == _q(sidebarWidth) &&
            _q(other.cardMinWidth) == _q(cardMinWidth) &&
            other.defaultSort == defaultSort &&
            other.recursiveDefault == recursiveDefault &&
            other.sidebarCollapsed == sidebarCollapsed &&
            other.previewPanelOpen == previewPanelOpen &&
            _q(other.previewPanelWidth) == _q(previewPanelWidth) &&
            other.foldersFirst == foldersFirst &&
            other.fixThumbnails == fixThumbnails &&
            other.useGenericFolderArt == useGenericFolderArt &&
            other.storageCollapsed == storageCollapsed &&
            other.storageSectionCollapsed == storageSectionCollapsed &&
            other.smartFoldersCollapsed == smartFoldersCollapsed &&
            _setEquals(other.genericArtFolderIds, genericArtFolderIds));
  }

  static bool _setEquals(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  /// Widths compare in hundredths of a point, the same in == and hashCode.
  static int _q(double width) => (width * 100).round();

  @override
  int get hashCode => Object.hash(
    themeMode,
    _q(sidebarWidth),
    _q(cardMinWidth),
    defaultSort,
    recursiveDefault,
    sidebarCollapsed,
    previewPanelOpen,
    _q(previewPanelWidth),
    foldersFirst,
    fixThumbnails,
    useGenericFolderArt,
    Object.hashAllUnordered(genericArtFolderIds),
    storageCollapsed,
    storageSectionCollapsed,
    smartFoldersCollapsed,
  );
}

/// Installed macOS application capable of opening a file via LaunchServices.
class OpenWithApp {
  const OpenWithApp({
    required this.name,
    required this.path,
    this.bundleId = '',
    this.isDefault = false,
  });

  factory OpenWithApp.fromMap(Map<Object?, Object?> raw) {
    return OpenWithApp(
      name: (raw['name'] as String?) ?? '',
      path: (raw['path'] as String?) ?? '',
      bundleId: (raw['bundleId'] as String?) ?? '',
      isDefault: (raw['isDefault'] as bool?) ?? false,
    );
  }

  final String name;
  final String path;
  final String bundleId;
  final bool isDefault;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'name': name,
    'path': path,
    'bundleId': bundleId,
    'isDefault': isDefault,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is OpenWithApp &&
            other.name == name &&
            other.path == path &&
            other.bundleId == bundleId &&
            other.isDefault == isDefault);
  }

  @override
  int get hashCode => Object.hash(name, path, bundleId, isDefault);
}

/// Entry descriptor for presenting a native AppKit `NSMenu` context menu.
class NativeMenuEntry {
  const NativeMenuEntry({
    this.id = '',
    this.title = '',
    this.enabled = true,
    this.isSeparator = false,
    this.shortcut,
    this.checked = false,
    this.children = const <NativeMenuEntry>[],
  });

  const NativeMenuEntry.separator({this.id = ''})
    : title = '',
      enabled = false,
      isSeparator = true,
      shortcut = null,
      checked = false,
      children = const <NativeMenuEntry>[];

  final String id;
  final String title;
  final bool enabled;
  final bool isSeparator;
  final String? shortcut;

  /// Draws the native checkmark (`NSMenuItem.state = .on`); the title does
  /// not move.
  final bool checked;

  /// Child entries become a submenu; the drawn menu does not autofill them.
  final List<NativeMenuEntry> children;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id,
    'title': title,
    'enabled': enabled,
    'isSeparator': isSeparator,
    if (shortcut != null) 'shortcut': shortcut,
    if (checked) 'checked': true,
    if (children.isNotEmpty)
      'children': children.map((e) => e.toMap()).toList(growable: false),
  };

  static bool _sameChildren(List<NativeMenuEntry> a, List<NativeMenuEntry> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is NativeMenuEntry &&
            other.id == id &&
            other.title == title &&
            other.enabled == enabled &&
            other.isSeparator == isSeparator &&
            other.shortcut == shortcut &&
            other.checked == checked &&
            _sameChildren(other.children, children));
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    enabled,
    isSeparator,
    shortcut,
    checked,
    Object.hashAll(children),
  );
}

/// Result of checking a mounted file for external edits or re-linking.
class ExternalEditStatus {
  const ExternalEditStatus({
    required this.fileId,
    required this.localPath,
    required this.modifiedExternally,
    this.localSize,
    this.localModifiedTime,
    this.localMd5,
    this.relinked = false,
  });

  final String fileId;
  final String localPath;
  final bool modifiedExternally;
  final int? localSize;
  final String? localModifiedTime;
  final String? localMd5;
  final bool relinked;
}

/// The "Type" filter chip: which kinds of file a query returns.
enum FileKindFilter { all, videos, images, audio, documents, pdfs }

/// The header's Length chip: [minMs] inclusive, [maxMs] exclusive (none for
/// the last). Files of unknown duration match only [any].
enum DurationFilter {
  any('Any length', 0, null),
  short('Under 5 min', 1, 300000),
  medium('5–20 min', 300000, 1200000),
  long('20–60 min', 1200000, 3600000),
  feature('Over 1 hour', 3600000, null);

  const DurationFilter(this.label, this.minMs, this.maxMs);
  final String label;
  final int minMs;
  final int? maxMs;

  bool matches(int durationMs) =>
      this == any ||
      (durationMs >= minMs && (maxMs == null || durationMs < maxMs!));
}

/// The header's Quality chip, in [DriveFile.resolutionLabel]'s buckets.
enum QualityFilter {
  any('Any quality'),
  uhd('4K'),
  qhd('1440p'),
  fullHd('1080p'),
  hd('720p'),
  sd('Below 720p');

  const QualityFilter(this.label);
  final String label;

  bool matches(DriveFile f) {
    if (this == any) return true;
    final r = f.resolutionLabel;
    return switch (this) {
      sd => r.isNotEmpty && !const {'4K', '1440p', '1080p', '720p'}.contains(r),
      _ => r == label,
    };
  }
}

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
    this.totalBytes = 0,
    this.previewVideoIds = const <String>[],
    this.modifiedTime = '',
  });

  final String id;
  final String name;
  final String relPath;
  final int videoCount;
  final int totalBytes;
  final List<String> previewVideoIds;
  final String modifiedTime;
}

/// Local tag stored in the SQLite `tags` table.
class TagItem {
  const TagItem({required this.id, required this.name, this.color});

  factory TagItem.fromJson(Map<String, dynamic> json) => switch (json) {
    {'id': final num id} => TagItem(
      id: id.toInt(),
      name: json['name'] is String ? json['name'] as String : '',
      color: json['color'] is String ? json['color'] as String : null,
    ),
    _ => throw const FormatException('TagItem JSON missing numeric id'),
  };

  final int id;
  final String name;
  final String? color;

  TagItem copyWith({
    int? id,
    String? name,
    String? color,
    bool clearColor = false,
  }) {
    return TagItem(
      id: id ?? this.id,
      name: name ?? this.name,
      color: clearColor ? null : (color ?? this.color),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    if (color != null) 'color': color,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is TagItem &&
            other.id == id &&
            other.name == name &&
            other.color == color);
  }

  @override
  int get hashCode => Object.hash(id, name, color);
}

/// Kept until the PR6 rename so existing code compiles unchanged.

/// Unified order for the mixed browser view. Folder-only metadata not indexed
/// (size, dates, ratings) sorts as zero/empty, consistently with missing files.
List<DriveFile> mixedBrowserFiles(
  List<SubfolderCard> folders,
  List<DriveFile> files,
  VideoSort sort,
) {
  if (folders.isEmpty) return files;
  final fileIds = {for (final file in files) file.id};
  final items = <DriveFile>[
    for (final f in folders)
      if (!fileIds.contains(f.id))
        DriveFile(
          id: f.id,
          name: f.name,
          parentId: null,
          relPath: f.relPath,
          inMyDrive: true,
          mimeType: 'application/vnd.google-apps.folder',
          size: 0,
          modifiedTime: f.modifiedTime,
          durationMs: 0,
          width: 0,
          height: 0,
          thumbStatus: 'pending',
          lastOpened: 0,
        ),
    ...files,
  ];
  items.sort((a, b) {
    final cmp = switch (sort) {
      VideoSort.nameAsc => compareNatural(a.name, b.name),
      VideoSort.nameDesc => compareNatural(b.name, a.name),
      VideoSort.modifiedDesc => b.modifiedTime.compareTo(a.modifiedTime),
      VideoSort.modifiedAsc => a.modifiedTime.compareTo(b.modifiedTime),
      VideoSort.createdDesc => addedSortKey(b).compareTo(addedSortKey(a)),
      VideoSort.createdAsc => addedSortKey(a).compareTo(addedSortKey(b)),
      VideoSort.sizeDesc => b.size.compareTo(a.size),
      VideoSort.sizeAsc => a.size.compareTo(b.size),
      VideoSort.durationDesc => b.durationMs.compareTo(a.durationMs),
      VideoSort.durationAsc => a.durationMs.compareTo(b.durationMs),
      VideoSort.resolutionDesc => (b.width * b.height).compareTo(
        a.width * a.height,
      ),
      VideoSort.openedDesc => b.lastOpened.compareTo(a.lastOpened),
      VideoSort.ratingDesc => b.rating.compareTo(a.rating),
      VideoSort.kindAsc => a.mimeType.toLowerCase().compareTo(
        b.mimeType.toLowerCase(),
      ),
      VideoSort.kindDesc => b.mimeType.toLowerCase().compareTo(
        a.mimeType.toLowerCase(),
      ),
    };
    if (cmp != 0) return cmp;
    final name = compareNatural(a.name, b.name);
    return name != 0 ? name : a.id.compareTo(b.id);
  });
  return items;
}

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
    this.rating = 0,
    this.colorLabel,
    this.tags = const <String>[],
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
  final int rating;
  final String? colorLabel;
  final List<String> tags;

  bool get isVideo => mimeType.startsWith('video/');
  bool get isImage => mimeType.startsWith('image/');
  bool get isFolder => mimeType == 'application/vnd.google-apps.folder';
  bool get isGoogleWorkspaceFile =>
      mimeType.startsWith('application/vnd.google-apps.');
  bool get isPortrait => height > width && width > 0;
  bool get hasThumb => thumbStatus == 'ok';

  DriveFile copyWith({
    String? id,
    String? name,
    String? parentId,
    bool clearParentId = false,
    String? relPath,
    bool? inMyDrive,
    String? mimeType,
    int? size,
    String? modifiedTime,
    int? durationMs,
    int? width,
    int? height,
    String? thumbStatus,
    int? lastOpened,
    String? createdTime,
    bool clearCreatedTime = false,
    bool? starred,
    bool? trashed,
    String? md5,
    String? sha1,
    String? sha256,
    String? ownerEmail,
    bool? shared,
    String? driveId,
    double? thumbScore,
    int? phash,
    int? rating,
    String? colorLabel,
    bool clearColorLabel = false,
    List<String>? tags,
  }) {
    return DriveFile(
      id: id ?? this.id,
      name: name ?? this.name,
      parentId: clearParentId ? null : (parentId ?? this.parentId),
      relPath: relPath ?? this.relPath,
      inMyDrive: inMyDrive ?? this.inMyDrive,
      mimeType: mimeType ?? this.mimeType,
      size: size ?? this.size,
      modifiedTime: modifiedTime ?? this.modifiedTime,
      durationMs: durationMs ?? this.durationMs,
      width: width ?? this.width,
      height: height ?? this.height,
      thumbStatus: thumbStatus ?? this.thumbStatus,
      lastOpened: lastOpened ?? this.lastOpened,
      createdTime: clearCreatedTime ? null : (createdTime ?? this.createdTime),
      starred: starred ?? this.starred,
      trashed: trashed ?? this.trashed,
      md5: md5 ?? this.md5,
      sha1: sha1 ?? this.sha1,
      sha256: sha256 ?? this.sha256,
      ownerEmail: ownerEmail ?? this.ownerEmail,
      shared: shared ?? this.shared,
      driveId: driveId ?? this.driveId,
      thumbScore: thumbScore ?? this.thumbScore,
      phash: phash ?? this.phash,
      rating: rating ?? this.rating,
      colorLabel: clearColorLabel ? null : (colorLabel ?? this.colorLabel),
      tags: tags ?? this.tags,
    );
  }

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
  /// Default row limit for queries. High enough that personal libraries load
  /// without silent truncation while keeping a finite upper bound.
  static const int defaultLimit = 250000;

  const FileQuery({
    this.scope = LibraryScope.myDrive,
    this.folderId = '',
    this.recursive = false,
    this.searchQuery = '',
    this.searchAllDrive = false,
    this.sort = VideoSort.createdDesc,
    this.foldersFirst = true,
    this.smartFolderId,
    this.limit = defaultLimit,
    this.offset = 0,
    this.kind = FileKindFilter.all,
    this.modifiedAfter,
    this.addedAfter,
    this.duration = DurationFilter.any,
    this.quality = QualityFilter.any,
  });

  final LibraryScope scope;
  final String folderId;
  final bool recursive;
  final String searchQuery;
  final bool searchAllDrive;
  final VideoSort sort;
  final bool foldersFirst;
  final int? smartFolderId;
  final int limit;
  final int offset;
  final FileKindFilter kind;

  /// Only files modified at or after this instant.
  final DateTime? modifiedAfter;

  /// Only files added to Drive (createdTime) at or after this instant.
  final DateTime? addedAfter;
  final DurationFilter duration;
  final QualityFilter quality;

  FileQuery copyWith({
    LibraryScope? scope,
    String? folderId,
    bool? recursive,
    String? searchQuery,
    bool? searchAllDrive,
    VideoSort? sort,
    bool? foldersFirst,
    int? smartFolderId,
    bool clearSmartFolderId = false,
    int? limit,
    int? offset,
    FileKindFilter? kind,
    DateTime? modifiedAfter,
    bool clearModifiedAfter = false,
    DateTime? addedAfter,
    bool clearAddedAfter = false,
    DurationFilter? duration,
    QualityFilter? quality,
  }) {
    return FileQuery(
      scope: scope ?? this.scope,
      folderId: folderId ?? this.folderId,
      recursive: recursive ?? this.recursive,
      searchQuery: searchQuery ?? this.searchQuery,
      searchAllDrive: searchAllDrive ?? this.searchAllDrive,
      sort: sort ?? this.sort,
      foldersFirst: foldersFirst ?? this.foldersFirst,
      smartFolderId: clearSmartFolderId
          ? null
          : (smartFolderId ?? this.smartFolderId),
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
      kind: kind ?? this.kind,
      modifiedAfter: clearModifiedAfter
          ? null
          : (modifiedAfter ?? this.modifiedAfter),
      addedAfter: clearAddedAfter ? null : (addedAfter ?? this.addedAfter),
      duration: duration ?? this.duration,
      quality: quality ?? this.quality,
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

  FileQueryResult copyWith({
    List<BreadcrumbItem>? breadcrumbs,
    List<SubfolderCard>? subfolders,
    List<DriveFile>? files,
    int? total,
    int? limit,
    int? offset,
    List<String>? matchedTerms,
    int? queryElapsedMs,
  }) {
    return FileQueryResult(
      breadcrumbs: breadcrumbs ?? this.breadcrumbs,
      subfolders: subfolders ?? this.subfolders,
      files: files ?? this.files,
      total: total ?? this.total,
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
      matchedTerms: matchedTerms ?? this.matchedTerms,
      queryElapsedMs: queryElapsedMs ?? this.queryElapsedMs,
    );
  }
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
      vfsReadChunkSize: '128M', // measured, not rclone's default
      vfsReadChunkSizeLimit: '256M',
      vfsReadAhead: '16M',
      bufferSize: '16M',
      // rclone hears of Drive changes through --poll-interval, so listings
      // can stay cached far longer than the old 15m.
      dirCacheTime: '24h',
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
    String str(String key, String fallback) =>
        json[key] is String ? json[key] as String : fallback;
    bool flag(String key, bool fallback) =>
        json[key] is bool ? json[key] as bool : fallback;
    int numInt(String key, int fallback) =>
        json[key] is num ? (json[key] as num).toInt() : fallback;
    return RcloneBackendSettings(
      remoteName: str('remoteName', d.remoteName),
      rcloneBinaryPath: str('rcloneBinaryPath', d.rcloneBinaryPath),
      rcloneConfigPath: str('rcloneConfigPath', d.rcloneConfigPath),
      mountDir: str('mountDir', d.mountDir),
      mountHost: str('mountHost', d.mountHost),
      downloadsDir: str('downloadsDir', d.downloadsDir),
      preferredPlayerApp: str('preferredPlayerApp', d.preferredPlayerApp),
      vfsCacheMode: str('vfsCacheMode', d.vfsCacheMode),
      vfsCacheMaxAge: str('vfsCacheMaxAge', d.vfsCacheMaxAge),
      vfsCacheMaxSize: str('vfsCacheMaxSize', d.vfsCacheMaxSize),
      vfsCacheMinFreeSpace: str('vfsCacheMinFreeSpace', d.vfsCacheMinFreeSpace),
      vfsReadChunkSize: str('vfsReadChunkSize', d.vfsReadChunkSize),
      vfsReadChunkSizeLimit: str(
        'vfsReadChunkSizeLimit',
        d.vfsReadChunkSizeLimit,
      ),
      vfsReadAhead: str('vfsReadAhead', d.vfsReadAhead),
      bufferSize: str('bufferSize', d.bufferSize),
      dirCacheTime: str('dirCacheTime', d.dirCacheTime),
      pollInterval: str('pollInterval', d.pollInterval),
      readOnly: flag('readOnly', d.readOnly),
      bwLimit: str('bwLimit', d.bwLimit),
      multiThreadStreams: numInt('multiThreadStreams', d.multiThreadStreams),
      maxConcurrentDownloads: numInt(
        'maxConcurrentDownloads',
        d.maxConcurrentDownloads,
      ),
      thumbSyncConcurrency: numInt(
        'thumbSyncConcurrency',
        d.thumbSyncConcurrency,
      ),
      autoSyncOnLaunch: flag('autoSyncOnLaunch', d.autoSyncOnLaunch),
      enableRc: flag('enableRc', d.enableRc),
      vfsReadChunkStreams: numInt('vfsReadChunkStreams', d.vfsReadChunkStreams),
      driveChunkSize: str('driveChunkSize', d.driveChunkSize),
      drivePacerMinSleep: str('drivePacerMinSleep', d.drivePacerMinSleep),
      tpsLimit: numInt('tpsLimit', d.tpsLimit),
      timeout: str('timeout', d.timeout),
      connectTimeout: str('connectTimeout', d.connectTimeout),
      retries: numInt('retries', d.retries),
      lowLevelRetries: numInt('lowLevelRetries', d.lowLevelRetries),
      driveHttp2: flag('driveHttp2', d.driveHttp2),
      logLevel: str('logLevel', d.logLevel),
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

  /// Written with every save; JSON without it predates [RcloneProfile.upgradeLegacy].
  static const int settingsVersion = 2;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'settingsVersion': settingsVersion,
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
  static final RegExp _netDurRegex = RegExp(r'^(\d+)(ms|s|m|h)$');
  static final RegExp _driveChunkRegex = RegExp(
    r'^(\d+)([KMG]?)$',
    caseSensitive: false,
  );

  /// At least 1 s: rclone reads 0 as no timeout, so a stuck connection after
  /// a route change would hang forever. Assumes [_netDurRegex] matched.
  static bool _atLeastOneSecond(String d) {
    final m = _netDurRegex.firstMatch(d)!;
    final n = int.tryParse(m[1]!);
    return n != null && (m[2] == 'ms' ? n >= 1000 : n >= 1);
  }

  /// rclone's drive backend refuses a chunk size that is not a power of two
  /// or is under 256 KiB, and a bare number counts as KiB.
  static bool _validDriveChunk(String v) {
    final m = _driveChunkRegex.firstMatch(v);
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

  /// [path] trimmed and normalised, with a leading `~/` expanded to [homeDir].
  static String expandHome(String path, String homeDir) {
    final t = path.trim();
    if (t == '~') return p.normalize(homeDir);
    return p.normalize(
      t.startsWith('~/') ? p.join(homeDir, t.substring(2)) : t,
    );
  }

  static const _systemRoots = <String>[
    '/Applications',
    '/Library',
    '/usr',
    '/bin',
    '/private',
    '/Volumes',
    '/System',
  ];

  /// Resolves symlinks on [path] and its existing ancestors asynchronously,
  /// including dangling symlinks whose targets do not yet exist.
  static Future<String> _resolveSymlinksBestEffortAsync(
    String path, {
    int depth = 0,
  }) async {
    if (depth > 16) return p.normalize(path);
    var current = p.normalize(path);
    final tail = <String>[];
    while (true) {
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        final parent = p.dirname(current);
        if (parent == current) break;
        tail.add(p.basename(current));
        current = parent;
        continue;
      }
      if (type == FileSystemEntityType.link) {
        try {
          final target = await Link(current).target();
          final next = p.isAbsolute(target)
              ? target
              : p.join(p.dirname(current), target);
          final resolvedTarget = await _resolveSymlinksBestEffortAsync(
            next,
            depth: depth + 1,
          );
          return p.normalize(
            p.joinAll(<String>[resolvedTarget, ...tail.reversed]),
          );
        } on FileSystemException {
          break;
        }
      }
      try {
        final resolved = await Directory(current).resolveSymbolicLinks();
        return p.normalize(p.joinAll(<String>[resolved, ...tail.reversed]));
      } on FileSystemException {
        try {
          final resolved = await File(current).resolveSymbolicLinks();
          return p.normalize(p.joinAll(<String>[resolved, ...tail.reversed]));
        } on FileSystemException {
          break;
        }
      }
    }
    return p.normalize(path);
  }

  static String? _checkMountDirPair(
    String rawMount,
    String rawHome, {
    required String expandedMount,
    required bool resolved,
  }) {
    // Lowercased: the Mac volume is case-insensitive.
    final m = rawMount.toLowerCase();
    final home = rawHome.toLowerCase();
    bool atOrUnder(String root) =>
        m == root.toLowerCase() || p.isWithin(root.toLowerCase(), m);

    if (m.contains('drivegallery')) {
      return 'Mount folder cannot reference DriveGallery.';
    }
    if (m == home || p.isWithin(m, home)) {
      return 'Mount folder cannot be your home folder or a folder that contains it.';
    }
    if (atOrUnder(p.join(home, 'Library'))) {
      return 'Mount folder cannot be inside ~/Library or a system folder.';
    }
    for (final root in _systemRoots) {
      final r = root.toLowerCase();
      if (m == r || p.isWithin(r, m)) {
        // Allow macOS per-user temp directories (/var/folders/... which
        // resolve to /private/var/folders/...) when homeDir is inside them
        // or when the input path itself was already under /var/folders/.
        if (resolved &&
            (p.isWithin('/private/var/folders', m) &&
                    p.isWithin('/var/folders', expandedMount.toLowerCase()) ||
                (p.isWithin(home, m) && p.isWithin(r, home)))) {
          continue;
        }
        return 'Mount folder cannot be inside ~/Library or a system folder.';
      }
    }
    return null;
  }

  /// Pure lexical check for why [mountDir] must not be mounted over, or null
  /// when the path syntax is safe. Does not touch the filesystem; use
  /// [mountDirErrorAsync] before actually mounting to resolve symlinks.
  static String? mountDirError(String mountDir, String homeDir) {
    final expandedMount = expandHome(mountDir, homeDir);
    if (!p.isAbsolute(expandedMount)) {
      return 'Mount folder must be an absolute path (or start with ~/).';
    }
    final normHome = p.normalize(homeDir);
    return _checkMountDirPair(
      expandedMount,
      normHome,
      expandedMount: expandedMount,
      resolved: false,
    );
  }

  /// Checks both lexical rules ([mountDirError]) and symlink resolution off
  /// the UI isolate so hung network mounts cannot freeze frames.
  ///
  /// When [activeMountDir] matches [mountDir], only its parent directory and
  /// [homeDir] are resolved on local APFS — avoiding an NFS RPC against the
  /// mounted root vnode itself.
  static Future<String?> mountDirErrorAsync(
    String mountDir,
    String homeDir, {
    String? activeMountDir,
  }) async {
    final lexicalErr = mountDirError(mountDir, homeDir);
    if (lexicalErr != null) return lexicalErr;

    final expandedMount = expandHome(mountDir, homeDir);
    final normHome = p.normalize(homeDir);
    final normActive = activeMountDir == null
        ? null
        : p.normalize(expandHome(activeMountDir, homeDir)).toLowerCase();
    final isActiveMount =
        normActive != null && normActive == expandedMount.toLowerCase();
    final parentDir = p.dirname(expandedMount);
    final baseName = p.basename(expandedMount);

    final String resolvedHome;
    final String resolvedParent;
    try {
      (resolvedParent, resolvedHome) = await Isolate.run(() async {
        final parent = await _resolveSymlinksBestEffortAsync(parentDir);
        final home = await _resolveSymlinksBestEffortAsync(normHome);
        return (parent, home);
      }).timeout(const Duration(seconds: 3));
    } on TimeoutException {
      return 'Could not verify mount folder (filesystem did not respond in time).';
    } on Object catch (e) {
      return 'Could not verify mount folder: $e';
    }

    final parentResolvedMount = p.normalize(p.join(resolvedParent, baseName));
    // lstat only, so a live mount is never probed through. A remembered
    // mountpoint that has since become a link takes the full check below; a
    // timeout means the leaf is a stalled mountpoint, not a link.
    if (isActiveMount &&
        !await FileSystemEntity.isLink(
          expandedMount,
        ).timeout(const Duration(milliseconds: 1500), onTimeout: () => false)) {
      return _checkMountDirPair(
        parentResolvedMount,
        resolvedHome,
        expandedMount: expandedMount,
        resolved: true,
      );
    }

    String resolvedMount;
    try {
      resolvedMount = await Isolate.run(
        () => _resolveSymlinksBestEffortAsync(expandedMount),
      ).timeout(const Duration(milliseconds: 1500));
    } on TimeoutException {
      // A local APFS symlink resolves in <1ms; a timeout means the leaf itself
      // is likely an active or stalled network mountpoint, so validate using
      // the resolved parent path instead of returning a false error.
      resolvedMount = parentResolvedMount;
    } on Object catch (e) {
      return 'Could not verify mount folder: $e';
    }
    return _checkMountDirPair(
      resolvedMount,
      resolvedHome,
      expandedMount: expandedMount,
      resolved: true,
    );
  }

  /// [rcSocketPath] is checked only when [enableRc] is set and it is given.
  /// [homeDir] defaults to `$HOME`.
  String? validate({String? rcSocketPath, String? homeDir}) {
    if (!remoteNameRegex.hasMatch(remoteName.trim())) {
      return 'Remote name must be 1-64 letters, digits, or _ . + @ - (no colon or spaces).';
    }
    final home = homeDir ?? requireHomeDir();
    final mountErr = mountDirError(mountDir, home);
    if (mountErr != null) return mountErr;
    if (!p.isAbsolute(expandHome(downloadsDir, home))) {
      return 'Downloads folder must be an absolute path (or start with ~/).';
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
  /// whatever else was tweaked: 1M read chunks -> 128M, 4G cache -> 10G.
  /// Version 2 raised the folder listing cache from 15m to 24h. Only the old
  /// default moves; any other saved value is the user's own.
  static RcloneBackendSettings upgradeTo2(RcloneBackendSettings s) =>
      s.dirCacheTime.trim() == '15m' ? s.copyWith(dirCacheTime: '24h') : s;

  static RcloneBackendSettings upgradeLegacy(RcloneBackendSettings s) {
    final d = RcloneBackendSettings.defaults(homeDir: '/');
    return s.copyWith(
      vfsReadChunkSize: s.vfsReadChunkSize == '1M' ? d.vfsReadChunkSize : null,
      vfsReadChunkSizeLimit: s.vfsReadChunkSizeLimit == '64M'
          ? d.vfsReadChunkSizeLimit
          : null,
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
  // Round first: 1023.99 KB would print as "1024 KB", 99.97 KB as "100.0 KB".
  if (idx < units.length - 1 && value.round() >= 1024) {
    value /= 1024;
    idx++;
  }
  final oneDecimal = double.parse(value.toStringAsFixed(1));
  final decimals = idx == 0 || oneDecimal >= 100 ? 0 : 1;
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
    this.unsupported = false,
  });

  final bool success;
  final double bestScore;
  final int phash;
  final int timestampMs;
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
    this.totalFolders = 0,
    this.quota,
    this.lastSync,
    this.elapsedMs = 0,
  });

  /// Live (untrashed) folders in the index.
  final int totalFolders;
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
  transientArtifacts,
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
    this.transientArtifacts = const <CleanupItemRef>[],
    this.lastSync,
    this.elapsedMs = 0,
  });

  final List<CleanupSuggestion> suggestions;
  final DuplicateScanResult duplicates;
  final List<DriveFolder> emptyFolders;

  /// Stale upload temporaries left on Drive by another client. They never
  /// reach the grid, search or counts; this is the one place they are listed.
  final List<CleanupItemRef> transientArtifacts;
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
