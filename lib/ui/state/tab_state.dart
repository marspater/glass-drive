import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/models/drive_models.dart';
import '../../data/smart_folder_rules.dart';
import '../utils/formatters.dart';

/// Pure, immutable data model for a single browser tab.
///
/// Inactive tabs hold no timers, listeners, scroll controllers, or widgets and
/// perform zero background work while another tab is active.
@immutable
class BrowserTabState {
  const BrowserTabState({
    required this.id,
    required this.title,
    this.query = const FileQuery(),
    this.backStack = const <FileQuery>[],
    this.forwardStack = const <FileQuery>[],
    this.scrollOffset = 0.0,
    this.selectedIndices = const <int>{},
    this.selectedVideoIndex,
    this.queryResult,
  });

  factory BrowserTabState.fromJson(Map<String, dynamic> json) {
    final rawQuery = json['query'];
    final query = rawQuery is Map<String, dynamic>
        ? videoQueryFromJson(rawQuery)
        : const FileQuery();
    final rawBack = json['backStack'];
    final rawForward = json['forwardStack'];
    final rawOffset = json['scrollOffset'];
    final parsedOffset = rawOffset is num ? rawOffset.toDouble() : 0.0;
    return BrowserTabState(
      id: (json['id'] as String?)?.trim().isNotEmpty == true
          ? (json['id'] as String).trim()
          : 'tab_restored',
      title: (json['title'] as String?)?.trim().isNotEmpty == true
          ? (json['title'] as String).trim()
          : deriveTabTitle(query),
      query: query,
      backStack: rawBack is List
          ? List<FileQuery>.unmodifiable(
              rawBack.whereType<Map<String, dynamic>>().map(videoQueryFromJson),
            )
          : const <FileQuery>[],
      forwardStack: rawForward is List
          ? List<FileQuery>.unmodifiable(
              rawForward.whereType<Map<String, dynamic>>().map(
                videoQueryFromJson,
              ),
            )
          : const <FileQuery>[],
      scrollOffset: parsedOffset.isFinite && parsedOffset > 0
          ? parsedOffset
          : 0.0,
    );
  }

  final String id;
  final String title;
  final FileQuery query;
  final List<FileQuery> backStack;
  final List<FileQuery> forwardStack;
  final double scrollOffset;
  final Set<int> selectedIndices;
  final int? selectedVideoIndex;
  final FileQueryResult? queryResult;

  BrowserTabState copyWith({
    String? id,
    String? title,
    FileQuery? query,
    List<FileQuery>? backStack,
    List<FileQuery>? forwardStack,
    double? scrollOffset,
    Set<int>? selectedIndices,
    int? selectedVideoIndex,
    bool clearSelectedVideoIndex = false,
    FileQueryResult? queryResult,
    bool clearQueryResult = false,
  }) {
    return BrowserTabState(
      id: id ?? this.id,
      title: title ?? this.title,
      query: query ?? this.query,
      backStack: backStack != null
          ? List<FileQuery>.unmodifiable(backStack)
          : this.backStack,
      forwardStack: forwardStack != null
          ? List<FileQuery>.unmodifiable(forwardStack)
          : this.forwardStack,
      scrollOffset: scrollOffset ?? this.scrollOffset,
      selectedIndices: selectedIndices != null
          ? Set<int>.unmodifiable(selectedIndices)
          : this.selectedIndices,
      selectedVideoIndex: clearSelectedVideoIndex
          ? null
          : (selectedVideoIndex ?? this.selectedVideoIndex),
      queryResult: clearQueryResult ? null : (queryResult ?? this.queryResult),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'query': videoQueryToJson(query),
    'backStack': <Map<String, dynamic>>[
      for (final entry in backStack) videoQueryToJson(entry),
    ],
    'forwardStack': <Map<String, dynamic>>[
      for (final entry in forwardStack) videoQueryToJson(entry),
    ],
    'scrollOffset': scrollOffset,
  };
}

/// Decoded persisted tab session payload.
@immutable
class TabsSessionData {
  const TabsSessionData({required this.tabs, required this.activeTabIndex});

  final List<BrowserTabState> tabs;
  final int activeTabIndex;

  /// [encode] without the per-tab scroll offsets: what the session is, rather
  /// than where each tab is scrolled to. A scroll only moves offsets, and a
  /// write per pause between a fling's throws is waste.
  static String encodeStructure(
    List<BrowserTabState> tabs,
    int activeTabIndex,
  ) => encode(<BrowserTabState>[
    for (final tab in tabs) tab.copyWith(scrollOffset: 0),
  ], activeTabIndex);

  static String encode(List<BrowserTabState> tabs, int activeTabIndex) {
    final safeIndex = tabs.isEmpty
        ? 0
        : activeTabIndex.clamp(0, tabs.length - 1);
    return jsonEncode(<String, dynamic>{
      'version': 1,
      'activeTabIndex': safeIndex,
      'tabs': <Map<String, dynamic>>[for (final tab in tabs) tab.toJson()],
    });
  }

  static TabsSessionData? tryDecode(String? rawJson) {
    if (rawJson == null || rawJson.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final rawTabs = decoded['tabs'];
      if (rawTabs is! List) return null;
      final tabs = <BrowserTabState>[];
      final seenIds = <String>{};
      final rawIdx = decoded['activeTabIndex'];
      final savedIdx = rawIdx is num ? rawIdx.toInt() : 0;
      // Tabs kept before the saved one: its index once unreadable tabs drop.
      var idx = 0;
      for (var i = 0; i < rawTabs.length; i++) {
        final item = rawTabs[i];
        if (item is! Map<String, dynamic>) continue;
        BrowserTabState tab;
        try {
          tab = BrowserTabState.fromJson(item);
        } catch (_) {
          continue; // One unreadable tab must not cost the others.
        }
        if (!seenIds.add(tab.id)) {
          tab = tab.copyWith(id: '${tab.id}_$i');
          seenIds.add(tab.id);
        }
        if (i < savedIdx) idx++;
        tabs.add(tab);
      }
      if (tabs.isEmpty) return null;
      return TabsSessionData(
        tabs: tabs,
        activeTabIndex: idx.clamp(0, tabs.length - 1),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Derives a concise human-readable tab title from [query] and optional
/// [result] / [smartFolders]; [folderName] names the folder when no result
/// has loaded yet.
String deriveTabTitle(
  FileQuery query, {
  FileQueryResult? result,
  List<SmartFolder> smartFolders = const <SmartFolder>[],
  String? folderName,
}) {
  if (query.smartFolderId != null) {
    for (final sf in smartFolders) {
      if (sf.id == query.smartFolderId && sf.name.trim().isNotEmpty) {
        return sf.name.trim();
      }
    }
    if (result != null && result.breadcrumbs.isNotEmpty) {
      return result.breadcrumbs.last.name;
    }
    return 'Smart Folder';
  }
  if (result != null && result.breadcrumbs.isNotEmpty) {
    return result.breadcrumbs.last.name;
  }
  final search = query.searchQuery.trim();
  if (search.isNotEmpty) {
    return 'Search: $search';
  }
  // A tab that has not loaded yet (restored, or opened in the background)
  // has no breadcrumbs: name it by its folder, not by its scope.
  if (folderName != null && folderName.isNotEmpty) return folderName;
  return scopeDisplayName(query.scope);
}

Map<String, dynamic> videoQueryToJson(FileQuery query) => <String, dynamic>{
  'scope': query.scope.name,
  'folderId': query.folderId,
  'recursive': query.recursive,
  'searchQuery': query.searchQuery,
  'searchAllDrive': query.searchAllDrive,
  'sort': query.sort.apiKey,
  'foldersFirst': query.foldersFirst,
  if (query.smartFolderId != null) 'smartFolderId': query.smartFolderId,
  'limit': query.limit,
  'offset': query.offset,
};

FileQuery videoQueryFromJson(Map<String, dynamic> json) {
  final rawScope = json['scope'] as String?;
  var scope = LibraryScope.myDrive;
  if (rawScope != null) {
    for (final value in LibraryScope.values) {
      if (value.name == rawScope) {
        scope = value;
        break;
      }
    }
  }
  final rawLimit = json['limit'];
  final rawOffset = json['offset'];
  return FileQuery(
    scope: scope,
    folderId: (json['folderId'] as String?) ?? '',
    recursive: (json['recursive'] as bool?) ?? false,
    searchQuery: (json['searchQuery'] as String?) ?? '',
    searchAllDrive: (json['searchAllDrive'] as bool?) ?? false,
    sort: VideoSort.fromApiKey(json['sort'] as String?),
    foldersFirst: (json['foldersFirst'] as bool?) ?? true,
    smartFolderId: (json['smartFolderId'] as num?)?.toInt(),
    limit: rawLimit is num ? rawLimit.toInt().clamp(1, 5000) : 5000,
    offset: rawOffset is num ? mathMaxZero(rawOffset.toInt()) : 0,
  );
}

int mathMaxZero(int value) => value < 0 ? 0 : value;
