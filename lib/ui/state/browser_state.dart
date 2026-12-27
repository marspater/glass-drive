import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/models/drive_models.dart';
import '../../core/perf/perf_marks.dart';
import '../../core/models/smart_folder_rules.dart';
import '../../data/upload_service.dart';
import '../widgets/main_pane_header.dart' show HeaderModifiedFilter;
import 'app_state.dart';
import 'file_selection.dart';
import 'tab_state.dart';

enum GalleryViewMode { grid, list }

/// One file browser (a window tab): its query and results, selection, view
/// options and scroll offsets. App-wide state lives in [app].
///
/// Listeners of this notifier hear query, result, selection and view-option
/// changes. [cardMinWidth] and [placeholders] notify on their own.
class BrowserState extends ChangeNotifier {
  BrowserState(
    this.app, {
    this.id = 'tab_1',
    FileQuery? initialQuery,
    List<FileQuery>? backStack,
    List<FileQuery>? forwardStack,
    double scrollOffset = 0.0,
    FileQueryResult? initialResult,
    Set<int>? initialSelectedIndices,
    int? initialSelectedVideoIndex,
    bool initialStale = true,
  }) : _query = initialQuery ?? const FileQuery(),
       _queryResult = initialResult,
       stale = initialStale {
    if (backStack != null) {
      _backStack.addAll(
        backStack.skip(
          (backStack.length - maxHistory).clamp(0, backStack.length),
        ),
      );
    }
    if (forwardStack != null) {
      _forwardStack.addAll(forwardStack.take(maxHistory));
    }
    if (scrollOffset.isFinite && scrollOffset > 0) {
      scrollOffsets[viewKeyOf(_query)] = scrollOffset;
    }
    if (initialResult != null) {
      _resultViewKey = viewKeyOf(_query);
      selection.order = _orderedIds(initialResult);
      if (initialSelectedIndices != null && initialSelectedIndices.isNotEmpty) {
        final ids = <String>[
          for (final i in initialSelectedIndices)
            if (i >= 0 && i < initialResult.files.length)
              initialResult.files[i].id,
        ];
        final focus =
            initialSelectedVideoIndex != null &&
                initialSelectedVideoIndex >= 0 &&
                initialSelectedVideoIndex < initialResult.files.length
            ? initialResult.files[initialSelectedVideoIndex].id
            : null;
        selection.restore(ids, focus: focus);
      }
    }
    selection.addListener(_onSelectionChanged);
  }

  void _onSelectionChanged() {
    if (_disposed) return;
    _selectedFileCount = _selectedVideoCount = null;
    _inspectedFolderOverride = null;
    if (isActive) {
      final candidate = selection.length == 1 ? selectedVideo : null;
      app.scheduleVideoPrewarm(candidate);
    }
    // Not [_notify]: the content is the same, only the marks on it moved.
    notifyListeners();
  }

  /// Moves with every change but a selection change, for listeners that
  /// follow [selection] item by item.
  final ValueNotifier<int> contentVersion = ValueNotifier<int>(0);

  final AppState app;
  final String id;

  static const double minCardWidth = 160.0;
  static const double maxCardWidth = 360.0;
  static const double defaultCardWidth = 240.0;
  static const Duration searchDebounceDuration = Duration(milliseconds: 160);

  /// Back and forward each keep this many steps.
  static const int maxHistory = 50;

  /// Selected folders and files, by id, in display order.
  final FileSelection selection = FileSelection();

  /// The grid's minimum card width (the toolbar slider).
  final ValueNotifier<double> cardMinWidth = ValueNotifier<double>(
    defaultCardWidth,
  );

  /// Uploads into the folder shown, before their synced rows exist. Notifies
  /// only when a row or its whole-percent progress changes.
  final ValueNotifier<List<UploadPlaceholder>> placeholders =
      ValueNotifier<List<UploadPlaceholder>>(const <UploadPlaceholder>[]);

  /// Grid scroll offsets by view key (`scope:folderId`), for restoring them.
  final Map<String, double> scrollOffsets = <String, double>{};

  /// True when the index changed since this browser last queried; it
  /// requeries when it becomes active.
  bool stale = true;

  /// This tab's last query error; the next query clears it.
  String? loadError;

  FileQuery _query = const FileQuery();
  FileQueryResult? _queryResult;
  int _queryToken = 0;
  bool _isLoadingVideos = false;
  Timer? _searchDebounce;
  bool _searchPopoverOpen = false;
  int _gridCrossAxisCount = 4;
  int _folderCrossAxisCount = 4;
  bool _detailsOpen = false;
  SubfolderCard? _inspectedFolderOverride;
  String? _resultViewKey;
  GalleryViewMode _viewMode = GalleryViewMode.grid;
  HeaderModifiedFilter _modifiedFilter = HeaderModifiedFilter.any;
  HeaderModifiedFilter _addedFilter = HeaderModifiedFilter.any;
  bool _disposed = false;

  final List<FileQuery> _backStack = <FileQuery>[];
  final List<FileQuery> _forwardStack = <FileQuery>[];

  bool get isActive => app.activeBrowser.value == this;
  bool get canGoBack => _backStack.isNotEmpty;
  bool get canGoForward => _forwardStack.isNotEmpty;
  List<FileQuery> get backStack => List<FileQuery>.unmodifiable(_backStack);
  List<FileQuery> get forwardStack =>
      List<FileQuery>.unmodifiable(_forwardStack);
  bool get canGoToEnclosingFolder =>
      _query.smartFolderId == null &&
      (_query.scope == LibraryScope.myDrive ||
          _query.scope == LibraryScope.allFiles) &&
      _query.folderId.isNotEmpty;

  /// The grid view key (`scope:folderId` or `smart:id`) of [q]: scroll offsets
  /// and skeletons go by it.
  static String viewKeyOf(FileQuery q) => q.smartFolderId != null
      ? 'smart:${q.smartFolderId}'
      : '${q.scope.name}:${q.folderId}';

  /// The view key of the current query.
  String get viewKey => viewKeyOf(_query);

  /// The scroll offset of the currently active view in this tab.
  double get scrollOffset => scrollOffsets[viewKey] ?? 0.0;

  /// Human-readable title for the tab strip and window title bar.
  String get title => deriveTabTitle(
    _query,
    result: _queryResult,
    smartFolders: app.smartFolders,
    folderName: _queryResult == null && _query.folderId.isNotEmpty
        ? app.findFolderById(_query.folderId)?.name
        : null,
  );

  /// Produces an immutable [BrowserTabState] snapshot for the tab strip and
  /// session persistence.
  BrowserTabState toTabState({bool includeTransient = true}) {
    return BrowserTabState(
      id: id,
      title: title,
      query: _query,
      backStack: backStack,
      forwardStack: forwardStack,
      scrollOffset: scrollOffset,
      selectedIndices: includeTransient ? selectedIndices : const <int>{},
      selectedVideoIndex: includeTransient ? selectedVideoIndex : null,
      queryResult: includeTransient ? _queryResult : null,
    );
  }

  /// Creates an independent duplicate of this browser tab with [newId].
  BrowserState cloneWithId(String newId) {
    return BrowserState(
        app,
        id: newId,
        initialQuery: _query,
        backStack: _backStack,
        forwardStack: _forwardStack,
        scrollOffset: scrollOffset,
        initialResult: _queryResult,
        initialSelectedIndices: selectedIndices,
        initialSelectedVideoIndex: selectedVideoIndex,
        // A query in flight belongs to this tab: the copy runs its own.
        initialStale: stale || _isLoadingVideos,
      )
      ..cardMinWidth.value = cardMinWidth.value
      .._viewMode = _viewMode
      .._modifiedFilter = _modifiedFilter
      .._addedFilter = _addedFilter
      .._detailsOpen = _detailsOpen
      .._gridCrossAxisCount = _gridCrossAxisCount
      .._folderCrossAxisCount = _folderCrossAxisCount
      ..scrollOffsets.addAll(scrollOffsets);
  }

  /// The view key of the query [queryResult] came from; differs from
  /// [viewKey] while a newly opened view's results are on the way.
  String? get resultViewKey => _resultViewKey;
  FileQuery get query => _query;
  FileQueryResult? get queryResult => _queryResult;
  bool get isLoadingVideos => _isLoadingVideos;
  bool get searchPopoverOpen => _searchPopoverOpen;
  int get gridCrossAxisCount => _gridCrossAxisCount;
  int get folderCrossAxisCount => _folderCrossAxisCount;
  GalleryViewMode get viewMode => _viewMode;
  FileKindFilter get kindFilter => _query.kind;
  HeaderModifiedFilter get modifiedFilter => _modifiedFilter;
  HeaderModifiedFilter get addedFilter => _addedFilter;
  DurationFilter get durationFilter => _query.duration;
  QualityFilter get qualityFilter => _query.quality;

  /// The docked details panel shows while something is selected, unless the
  /// user closed it ([closeDetails]); [showDetails] opens it again.
  bool get detailsOpen =>
      _detailsOpen && (!selection.isEmpty || _inspectedFolderOverride != null);

  /// Whether the user keeps the details panel docked, selection or not.
  bool get detailsPinned => _detailsOpen;

  /// Folder explicitly opened in Get Info from outside the current grid (e.g.
  /// the sidebar folder tree). Cleared automatically on selection change or
  /// closing the details panel.
  SubfolderCard? get inspectedFolderOverride => _inspectedFolderOverride;

  List<DriveFile> get videos => _queryResult?.files ?? const <DriveFile>[];
  List<SubfolderCard> get subfolders =>
      _queryResult?.subfolders ?? const <SubfolderCard>[];
  List<BreadcrumbItem> get breadcrumbs =>
      _queryResult?.breadcrumbs ?? const <BreadcrumbItem>[];
  List<String> get matchedTerms =>
      _queryResult?.matchedTerms ?? const <String>[];
  int get queryElapsedMs => _queryResult?.queryElapsedMs ?? 0;

  /// Shim over [selection]'s focus: its index in [videos], if it is a file.
  int? get selectedVideoIndex {
    final focus = selection.focus;
    if (focus == null || !selection.contains(focus)) return null;
    final i = videos.indexWhere((v) => v.id == focus);
    return i < 0 ? null : i;
  }

  /// Shim over [selection]'s focus, when it is a file.
  DriveFile? get selectedVideo {
    final focus = selection.focus;
    _refreshCache();
    if (focus != null && selection.contains(focus)) return _filesById[focus];
    // ⌘-click deselected the focused item: the commands act on a file that
    // is still selected.
    for (final id in selection.ids) {
      final f = _filesById[id];
      if (f != null) return f;
    }
    return null;
  }

  // Per-result lookups for the grid and menus, so a selection change does
  // not re-sort or rescan the results; rebuilt when the result or sort changes.
  FileQueryResult? _cacheResult;
  VideoSort? _cacheSort;
  List<DriveFile> _mixedItems = const <DriveFile>[];
  Map<String, DriveFile> _filesById = const <String, DriveFile>{};
  bool _anyTags = false;

  void _refreshCache() {
    final r = _queryResult;
    if (identical(r, _cacheResult) && _cacheSort == _query.sort) return;
    _cacheResult = r;
    _cacheSort = _query.sort;
    _selectedFileCount = _selectedVideoCount = null;
    _mixedItems = mixedBrowserFiles(subfolders, videos, _query.sort);
    _filesById = <String, DriveFile>{for (final f in videos) f.id: f};
    _anyTags = videos.any((v) => v.tags.isNotEmpty);
  }

  /// Folders and files in one sorted list (Keep Folders First off).
  List<DriveFile> get mixedItems {
    _refreshCache();
    return _mixedItems;
  }

  /// Whether any file in the results has a tag (cards then reserve a row).
  bool get anyFileHasTags {
    _refreshCache();
    return _anyTags;
  }

  /// Selected files (not folders), counted over the selection only.
  int get selectedFileCount {
    _refreshCache();
    return _selectedFileCount ??= selection.ids
        .where(_filesById.containsKey)
        .length;
  }

  // Every selected card asks, so they are counted once per change.
  int? _selectedFileCount;
  int? _selectedVideoCount;

  /// Selected videos, which Fix Thumbnail acts on.
  int get selectedVideoCount {
    _refreshCache();
    return _selectedVideoCount ??= selection.ids
        .where((id) => _filesById[id]?.isVideo ?? false)
        .length;
  }

  /// Selected ids in display order (folders first).
  List<String> get selectedIds => <String>[
    for (final id in selection.order)
      if (selection.contains(id)) id,
  ];

  List<SubfolderCard> get selectedFolders => <SubfolderCard>[
    for (final f in subfolders)
      if (selection.contains(f.id)) f,
  ];

  List<DriveFile> get selectedFiles => <DriveFile>[
    for (final f in videos)
      if (selection.contains(f.id)) f,
  ];

  /// The folder being browsed (Home or All files, not searching), which is
  /// where uploads, new folders and pastes go. Null elsewhere.
  String? get currentFolderId {
    final scope = _query.scope;
    if (_query.searchQuery.isNotEmpty ||
        _query.smartFolderId != null ||
        (scope != LibraryScope.myDrive && scope != LibraryScope.allFiles)) {
      return null;
    }
    if (_query.folderId.isNotEmpty) return _query.folderId;
    final root = app.folderTree?.rootId ?? '';
    return root.isEmpty ? null : root;
  }

  /// The name of a folder or file in the results, for toasts.
  String nameOf(String id) =>
      subfolders.where((f) => f.id == id).firstOrNull?.name ??
      videos.where((f) => f.id == id).firstOrNull?.name ??
      (_inspectedFolderOverride?.id == id
          ? _inspectedFolderOverride!.name
          : null) ??
      app.findFolderById(id)?.name ??
      'item';

  List<String> _orderedIds(FileQueryResult result) => _query.foldersFirst
      ? <String>[
          for (final f in result.subfolders) f.id,
          for (final f in result.files) f.id,
        ]
      : mixedBrowserFiles(
          result.subfolders,
          result.files,
          _query.sort,
        ).map((f) => f.id).toList();

  /// Runs the query again and replaces the results.
  Future<void> requery() async {
    stale = false;
    final token = ++_queryToken;
    _isLoadingVideos = true;
    loadError = null;
    app.loadError = null;
    // Another view's results are still loaded: commands must not act on them.
    final loaded = _queryResult;
    if (_resultViewKey != viewKey) {
      selection.order = const <String>[];
    } else if (selection.order.isEmpty && loaded != null) {
      // Back before the other view answered: these results are current again.
      selection.order = _orderedIds(loaded);
    }
    _notify();

    try {
      final perf = PerfMarks.stopwatch();
      final q = _query;
      final result = await app.libraryService.queryFiles(q);
      if (perf != null) {
        PerfMarks.mark(
          'query',
          'ms=${perf.elapsedMilliseconds} n=${result.total} '
              'search=${_query.searchQuery.isNotEmpty}',
        );
      }
      if (_disposed || token != _queryToken) return;
      _queryResult = result;
      _resultViewKey = viewKeyOf(q);
      selection.order = _orderedIds(result);
      selection.retain(selection.order);
      refreshPlaceholders();
      if (isActive) updateWindowTitle();
      app.persistTabsSessionSoon();
    } catch (e, st) {
      if (_disposed || token != _queryToken) return;
      AppLogger.instance.error('BrowserState', 'Video query error', e, st);
      loadError = e.toString();
      if (_resultViewKey != viewKey) {
        _queryResult = null;
        _resultViewKey = null;
        selection.clear();
      }
    } finally {
      if (!_disposed && token == _queryToken) {
        _isLoadingVideos = false;
        _notify();
      }
    }
  }

  /// Shows this browser's folder in the window title (once it has results).
  void updateWindowTitle() {
    final result = _queryResult;
    if (result == null) return;
    unawaited(app.hostBridge.setWindowTitle('Glass Drive — $title'));
  }

  /// Updates files in the current query result in place for optimistic edits.
  Map<String, DriveFile> applyOptimisticFileUpdates(
    Set<String> targetIds,
    DriveFile Function(DriveFile file) transform,
  ) {
    final previous = <String, DriveFile>{};
    final result = _queryResult;
    if (result == null) return previous;
    var changed = false;
    final nextFiles = <DriveFile>[
      for (final file in result.files)
        if (targetIds.contains(file.id))
          (() {
            previous[file.id] = file;
            changed = true;
            return transform(file);
          })()
        else
          file,
    ];
    if (changed) {
      _queryResult = FileQueryResult(
        breadcrumbs: result.breadcrumbs,
        subfolders: result.subfolders,
        files: nextFiles,
        total: result.total,
        limit: result.limit,
        offset: result.offset,
        matchedTerms: result.matchedTerms,
        queryElapsedMs: result.queryElapsedMs,
      );
      _notify();
    }
    return previous;
  }

  /// Restores previously snapshotted files after a failed optimistic update.
  void restoreFileSnapshots(
    Map<String, DriveFile> previousById, {
    String? fileIdFallback,
    DriveFile Function(DriveFile file)? rollback,
  }) {
    final result = _queryResult;
    if (result == null) return;
    var changed = false;
    final nextFiles = <DriveFile>[
      for (final file in result.files)
        if (previousById.containsKey(file.id))
          (() {
            changed = true;
            return previousById[file.id]!;
          })()
        else if (file.id == fileIdFallback && rollback != null)
          (() {
            changed = true;
            return rollback(file);
          })()
        else
          file,
    ];
    if (changed) {
      _queryResult = FileQueryResult(
        breadcrumbs: result.breadcrumbs,
        subfolders: result.subfolders,
        files: nextFiles,
        total: result.total,
        limit: result.limit,
        offset: result.offset,
        matchedTerms: result.matchedTerms,
        queryElapsedMs: result.queryElapsedMs,
      );
      _notify();
    }
  }

  void saveActiveScrollOffset(double offset, {String? forViewKey}) {
    final key = forViewKey ?? viewKey;
    final normalized = offset.isFinite && offset > 0 ? offset : 0.0;
    if (((scrollOffsets[key] ?? 0.0) - normalized).abs() < 0.5) return;
    scrollOffsets[key] = normalized;
    app.persistTabsSessionAfterScroll();
  }

  void refreshPlaceholders() {
    if (_disposed) return; // a tab closed while an upload was being planned
    final up = app.uploads;
    final dest = currentFolderId;
    final next = up == null || dest == null
        ? const <UploadPlaceholder>[]
        : up.placeholders(dest);
    if (!_samePlaceholders(placeholders.value, next)) placeholders.value = next;
  }

  static bool _samePlaceholders(
    List<UploadPlaceholder> a,
    List<UploadPlaceholder> b,
  ) {
    int? pct(UploadPlaceholder u) =>
        u.progress == null ? null : (u.progress! * 100).round();
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].taskId != b[i].taskId ||
          a[i].state != b[i].state ||
          pct(a[i]) != pct(b[i])) {
        return false;
      }
    }
    return true;
  }

  void _applyNavigationTarget(
    LibraryScope scope,
    String folderId, {
    int? smartFolderId,
    VideoSort? overrideSort,
    String? overrideSearchQuery,
    required bool pushHistory,
  }) {
    _searchDebounce?.cancel();
    _searchPopoverOpen = false;
    final isSmartFolder = smartFolderId != null;
    final effectiveScope = isSmartFolder ? LibraryScope.allFiles : scope;
    final tree = app.folderTree;
    final isFolderScope =
        effectiveScope == LibraryScope.myDrive ||
        effectiveScope == LibraryScope.allFiles;
    final normalizedId = isSmartFolder
        ? ''
        : (isFolderScope && tree != null && folderId == tree.rootId
              ? ''
              : (isFolderScope ? folderId : ''));
    if (!isSmartFolder && isFolderScope && normalizedId.isNotEmpty) {
      app.expandAncestorsOf(normalizedId);
    }
    final currentQuery = _query;
    if (pushHistory) {
      final changedTarget =
          currentQuery.scope != effectiveScope ||
          currentQuery.folderId != normalizedId ||
          currentQuery.smartFolderId != smartFolderId;
      if (changedTarget) {
        _backStack.add(currentQuery);
        if (_backStack.length > maxHistory) _backStack.removeAt(0);
        _forwardStack.clear();
      }
    }
    _query = currentQuery.copyWith(
      scope: effectiveScope,
      folderId: normalizedId,
      smartFolderId: smartFolderId,
      clearSmartFolderId: !isSmartFolder,
      // Videos AND Images matches nothing.
      kind:
          effectiveScope == LibraryScope.allVideos &&
              currentQuery.kind != FileKindFilter.videos
          ? FileKindFilter.all
          : currentQuery.kind,
      sort: overrideSort ?? currentQuery.sort,
      searchQuery: overrideSearchQuery ?? currentQuery.searchQuery,
      offset: 0,
    );
    selection.clear();
    app.persistTabsSessionSoon();
    unawaited(requery());
  }

  void selectScope(LibraryScope scope) {
    _applyNavigationTarget(scope, '', pushHistory: true);
  }

  void selectSmartFolder(SmartFolder folder) {
    final smartId = folder.id;
    if (smartId == null) return;
    _applyNavigationTarget(
      LibraryScope.allFiles,
      '',
      smartFolderId: smartId,
      overrideSort: folder.sort,
      overrideSearchQuery: '',
      pushHistory: true,
    );
  }

  /// Clears a deleted smart folder from an inactive tab if it was viewing it.
  void resetDeletedSmartFolder(int smartFolderId) {
    if (_query.smartFolderId != smartFolderId) return;
    _query = _query.copyWith(
      scope: LibraryScope.myDrive,
      folderId: '',
      clearSmartFolderId: true,
      offset: 0,
    );
    _queryResult = null;
    stale = true;
  }

  /// Opens [folderId]; All files keeps browsing every type, anything else
  /// browses Home.
  void navigateToFolder(String folderId) {
    final targetScope = _query.scope == LibraryScope.allFiles
        ? LibraryScope.allFiles
        : LibraryScope.myDrive;
    _applyNavigationTarget(targetScope, folderId, pushHistory: true);
    app.warmFolderListing(folderId);
  }

  void goBack() {
    if (!canGoBack) return;
    final target = _backStack.removeLast();
    _forwardStack.insert(0, _query);
    if (_forwardStack.length > maxHistory) _forwardStack.removeLast();
    _applyNavigationTarget(
      target.scope,
      target.folderId,
      smartFolderId: target.smartFolderId,
      overrideSort: target.sort,
      overrideSearchQuery: target.searchQuery,
      pushHistory: false,
    );
  }

  void goForward() {
    if (!canGoForward) return;
    final target = _forwardStack.removeAt(0);
    _backStack.add(_query);
    if (_backStack.length > maxHistory) _backStack.removeAt(0);
    _applyNavigationTarget(
      target.scope,
      target.folderId,
      smartFolderId: target.smartFolderId,
      overrideSort: target.sort,
      overrideSearchQuery: target.searchQuery,
      pushHistory: false,
    );
  }

  void goToEnclosingFolder() {
    if (!canGoToEnclosingFolder) return;
    String parentId = '';
    final crumbs = breadcrumbs;
    final tree = app.folderTree;
    if (crumbs.length >= 2) {
      final candidate = crumbs[crumbs.length - 2].id;
      parentId = (tree != null && candidate == tree.rootId) ? '' : candidate;
    } else if (tree != null) {
      final currentNode = app.findFolderNode(tree.folders, _query.folderId);
      final rawParent = currentNode?.parentId ?? '';
      parentId = rawParent == tree.rootId ? '' : rawParent;
    }
    navigateToFolder(parentId);
  }

  void openSearchPopover() {
    if (_searchPopoverOpen) return;
    _searchPopoverOpen = true;
    _notify();
    unawaited(app.loadRecentSearches());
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
      unawaited(requery());
    });
  }

  void setSearchQueryImmediate(String value, {bool saveHistory = false}) {
    final trimmed = value.trim();
    _searchDebounce?.cancel();
    final changed = trimmed != _query.searchQuery;
    if (changed) {
      _query = _query.copyWith(searchQuery: trimmed, offset: 0);
      unawaited(requery());
    }
    if (saveHistory && trimmed.isNotEmpty) {
      unawaited(app.commitSearchToHistory(trimmed));
    }
  }

  void setSearchAllDrive(bool allDrive) {
    if (_query.searchAllDrive == allDrive) return;
    _query = _query.copyWith(searchAllDrive: allDrive, offset: 0);
    unawaited(requery());
  }

  void clearSearchImmediately() {
    _searchDebounce?.cancel();
    if (_query.searchQuery.isEmpty) return;
    _query = _query.copyWith(searchQuery: '', offset: 0);
    unawaited(requery());
  }

  void setRecursive(bool recursive) {
    if (_query.recursive == recursive) return;
    _query = _query.copyWith(recursive: recursive, offset: 0);
    app.updateUiPreferences(recursiveDefault: recursive);
    unawaited(requery());
  }

  void toggleRecursive() => setRecursive(!_query.recursive);

  void setSort(VideoSort sort) {
    if (_query.sort == sort) return;
    _query = _query.copyWith(sort: sort, offset: 0);
    app.updateUiPreferences(defaultSort: sort);
    app.persistTabsSessionSoon();
    unawaited(requery());
  }

  void setFoldersFirst(bool value) {
    if (_query.foldersFirst == value) return;
    _query = _query.copyWith(foldersFirst: value, offset: 0);
    app.updateUiPreferences(foldersFirst: value);
    app.persistTabsSessionSoon();
    unawaited(requery());
  }

  void toggleFoldersFirst() => setFoldersFirst(!_query.foldersFirst);

  void setCardMinWidth(double width) {
    final clamped = width.clamp(minCardWidth, maxCardWidth);
    if ((clamped - cardMinWidth.value).abs() < 0.5) return;
    cardMinWidth.value = clamped;
    app.updateUiPreferences(cardMinWidth: clamped);
    app.saveViewPrefsSoon();
  }

  /// Applies saved Phase 5/6 UI preferences without saving them back.
  void applyUiPreferences(UiPreferences prefs) {
    cardMinWidth.value = prefs.cardMinWidth.clamp(minCardWidth, maxCardWidth);
    _query = _query.copyWith(
      sort: prefs.defaultSort,
      recursive: prefs.recursiveDefault,
      foldersFirst: prefs.foldersFirst,
    );
  }

  /// Applies saved view options without saving them back.
  void applyViewPrefs(Map<String, Object?> prefs) {
    final width = prefs['cardMinWidth'];
    if (width is num) {
      cardMinWidth.value = width.toDouble().clamp(minCardWidth, maxCardWidth);
    }
    final mode = GalleryViewMode.values.asNameMap()[prefs['viewMode']];
    if (mode != null && mode != _viewMode) {
      _viewMode = mode;
      _notify();
    }
  }

  void adjustCardMinWidth(double delta) =>
      setCardMinWidth(cardMinWidth.value + delta);

  void updateGridCrossAxisCount(int count) {
    final normalized = count.clamp(1, 16);
    if (_gridCrossAxisCount == normalized) return;
    _gridCrossAxisCount = normalized;
  }

  /// The folder section's own column count (Keep Folders First).
  void updateFolderCrossAxisCount(int count) {
    _folderCrossAxisCount = count.clamp(1, 16);
  }

  /// Shim: selects the file at [index] in [videos], or clears on null.
  void selectVideoIndex(int? index) {
    final list = videos;
    if (index != null && index >= 0 && index < list.length) {
      selection.click(list[index].id);
    } else {
      selection.clear();
    }
  }

  /// Compatibility shims over [selection] for index-based Phase 5 callers.
  Set<int> get selectedIndices => <int>{
    for (var i = 0; i < videos.length; i++)
      if (selection.contains(videos[i].id)) i,
  };

  bool isIndexSelected(int index) =>
      index >= 0 &&
      index < videos.length &&
      selection.contains(videos[index].id);

  void toggleVideoSelection(int index) {
    final list = videos;
    if (index < 0 || index >= list.length) return;
    selection.toggle(list[index].id);
  }

  void selectVideoRangeTo(int index) {
    final list = videos;
    if (index < 0 || index >= list.length) return;
    selection.extendTo(list[index].id);
  }

  /// Arrow keys. [extend] (Shift) grows the selection from the anchor.
  // shortcut: a vertical step from a folder uses the folder grid's columns;
  // stepping from the first file row up lands by index, not by column.
  void moveSelection({
    required int deltaRow,
    required int deltaCol,
    bool extend = false,
  }) {
    final inFolderGrid =
        _query.foldersFirst &&
        selection.focus != null &&
        subfolders.any((f) => f.id == selection.focus);
    final columns = inFolderGrid ? _folderCrossAxisCount : _gridCrossAxisCount;
    final int step;
    if (_viewMode != GalleryViewMode.list) {
      step = deltaCol + deltaRow * columns;
    } else if (inFolderGrid) {
      // Folders stay cards above the list: rows step by row, and the last
      // one leads to the first file.
      final i = subfolders.indexWhere((f) => f.id == selection.focus);
      final last = subfolders.length - 1;
      final lands = i + deltaCol + deltaRow * columns;
      step = deltaRow > 0 && lands > last
          ? (i ~/ columns == last ~/ columns ? last + 1 : last) - i
          : lands - i;
    } else {
      step = deltaRow;
    }
    if (step == 0) return;
    selection.move(step, extend: extend);
  }

  /// A click on [id]: [extend] is Shift (range from the anchor), [toggle] is
  /// Cmd; both together add the range to the selection.
  void selectItem(String id, {bool extend = false, bool toggle = false}) {
    if (extend) {
      selection.extendTo(id, additive: toggle);
    } else if (toggle) {
      selection.toggle(id);
    } else {
      selection.click(id);
    }
  }

  void selectAll() => selection.selectAll();

  void clearSelection() => selection.clear();

  void showDetails() {
    if (app.previewPanelOpen) {
      app.setPreviewPanelOpen(false);
    }
    if (_detailsOpen) return;
    _detailsOpen = true;
    _notify();
  }

  void closeDetails() {
    if (!_detailsOpen && _inspectedFolderOverride == null) return;
    _detailsOpen = false;
    _inspectedFolderOverride = null;
    _notify();
  }

  /// Clears any sidebar-folder Get Info override whose ID is in [ids].
  void clearInspectedFolderIfIn(Iterable<String> ids) {
    final override = _inspectedFolderOverride;
    if (override == null) return;
    if (ids.contains(override.id)) {
      _inspectedFolderOverride = null;
      _notify();
    }
  }

  /// Selects [id] and opens the details panel, hiding Preview & Organize if open.
  void showItemDetails(String id) {
    if (app.previewPanelOpen) {
      app.setPreviewPanelOpen(false);
    }
    _inspectedFolderOverride = null;
    _detailsOpen = true;
    selection.click(id);
    _notify();
  }

  /// Opens the details panel for [folder], selecting it when present in the
  /// current view or pinning it as an inspected folder when invoked from the
  /// sidebar tree.
  void showFolderDetails(SubfolderCard folder) {
    if (app.previewPanelOpen) {
      app.setPreviewPanelOpen(false);
    }
    _detailsOpen = true;
    if (selection.order.contains(folder.id)) {
      _inspectedFolderOverride = null;
      selection.click(folder.id);
    } else {
      _inspectedFolderOverride = folder;
    }
    _notify();
  }

  void setViewMode(GalleryViewMode mode) {
    if (_viewMode == mode) return;
    _viewMode = mode;
    // Pixel offsets do not carry over to the other layout: the views not on
    // screen open at the top. The grid re-anchors the one that is.
    scrollOffsets.removeWhere((key, _) => key != viewKey);
    _notify();
    app.saveViewPrefsSoon();
  }

  void toggleViewMode() => setViewMode(
    _viewMode == GalleryViewMode.grid
        ? GalleryViewMode.list
        : GalleryViewMode.grid,
  );

  /// The header's Type chip.
  void setKindFilter(FileKindFilter kind) {
    // Another type leaves Videos; "All files" only clears the filter.
    if (_query.scope == LibraryScope.allVideos &&
        kind != FileKindFilter.videos &&
        kind != FileKindFilter.all) {
      _query = _query.copyWith(
        scope: LibraryScope.myDrive,
        kind: kind,
        recursive: true,
        offset: 0,
      );
      selection.clear(); // another view, as in [_applyNavigationTarget]
      unawaited(requery());
      return;
    }
    if (_query.kind == kind) return;
    _query = _query.copyWith(kind: kind, offset: 0);
    unawaited(requery());
  }

  /// The header's Modified chip; [now] is a clock override for tests.
  void setModifiedFilter(HeaderModifiedFilter filter, {DateTime? now}) {
    // Any must always clear, even if a date filter came in with the query.
    if (_modifiedFilter == filter &&
        (filter != HeaderModifiedFilter.any || _query.modifiedAfter == null)) {
      return;
    }
    _modifiedFilter = filter;
    final after = modifiedAfterFor(filter, now ?? DateTime.now());
    _query = after == null
        ? _query.copyWith(clearModifiedAfter: true, offset: 0)
        : _query.copyWith(modifiedAfter: after, offset: 0);
    unawaited(requery());
  }

  /// The header's Added chip: when files reached Drive.
  void setAddedFilter(HeaderModifiedFilter filter, {DateTime? now}) {
    if (_addedFilter == filter &&
        (filter != HeaderModifiedFilter.any || _query.addedAfter == null)) {
      return;
    }
    _addedFilter = filter;
    final after = modifiedAfterFor(filter, now ?? DateTime.now());
    _query = after == null
        ? _query.copyWith(clearAddedAfter: true, offset: 0)
        : _query.copyWith(addedAfter: after, offset: 0);
    unawaited(requery());
  }

  /// The header's Length chip.
  void setDurationFilter(DurationFilter filter) {
    if (_query.duration == filter) return;
    _query = _query.copyWith(duration: filter, offset: 0);
    unawaited(requery());
  }

  /// The header's Quality chip.
  void setQualityFilter(QualityFilter filter) {
    if (_query.quality == filter) return;
    _query = _query.copyWith(quality: filter, offset: 0);
    unawaited(requery());
  }

  /// Whether a header chip narrows the view.
  bool get hasFilters =>
      _query.kind != FileKindFilter.all ||
      _query.modifiedAfter != null ||
      _query.addedAfter != null ||
      _query.duration != DurationFilter.any ||
      _query.quality != QualityFilter.any;

  /// Every header chip back to "any".
  void clearFilters() {
    _modifiedFilter = _addedFilter = HeaderModifiedFilter.any;
    _query = _query.copyWith(
      kind: FileKindFilter.all,
      clearModifiedAfter: true,
      clearAddedAfter: true,
      duration: DurationFilter.any,
      quality: QualityFilter.any,
      offset: 0,
    );
    unawaited(requery());
  }

  static DateTime? modifiedAfterFor(HeaderModifiedFilter f, DateTime now) =>
      switch (f) {
        HeaderModifiedFilter.any => null,
        HeaderModifiedFilter.today => DateTime(now.year, now.month, now.day),
        HeaderModifiedFilter.last7 => now.subtract(const Duration(days: 7)),
        HeaderModifiedFilter.last30 => now.subtract(const Duration(days: 30)),
        HeaderModifiedFilter.thisYear => DateTime(now.year),
      };

  void _notify() {
    if (_disposed) return;
    contentVersion.value++;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _searchDebounce?.cancel();
    selection.dispose();
    cardMinWidth.dispose();
    contentVersion.dispose();
    placeholders.dispose();
    super.dispose();
  }
}
