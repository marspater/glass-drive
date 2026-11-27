import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/models/drive_models.dart';
import '../../core/perf/perf_marks.dart';
import '../../data/upload_service.dart';
import '../utils/formatters.dart';
import '../widgets/main_pane_header.dart' show HeaderModifiedFilter;
import 'app_state.dart';
import 'file_selection.dart';

enum GalleryViewMode { grid, list }

/// One file browser (a window tab): its query and results, selection, view
/// options and scroll offsets. App-wide state lives in [app].
///
/// Listeners of this notifier hear query, result, selection and view-option
/// changes. [cardMinWidth] and [placeholders] notify on their own.
class BrowserState extends ChangeNotifier {
  BrowserState(this.app) {
    selection.addListener(_notify);
  }

  final AppState app;

  static const double minCardWidth = 160.0;
  static const double maxCardWidth = 360.0;
  static const double defaultCardWidth = 240.0;
  static const Duration searchDebounceDuration = Duration(milliseconds: 160);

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

  FileQuery _query = const FileQuery();
  FileQueryResult? _queryResult;
  int _queryToken = 0;
  bool _isLoadingVideos = false;
  Timer? _searchDebounce;
  bool _searchPopoverOpen = false;
  int _gridCrossAxisCount = 4;
  bool _detailsOpen = true;
  String? _resultViewKey;
  GalleryViewMode _viewMode = GalleryViewMode.grid;
  HeaderModifiedFilter _modifiedFilter = HeaderModifiedFilter.any;
  bool _disposed = false;

  final List<({LibraryScope scope, String folderId})> _navHistory =
      <({LibraryScope scope, String folderId})>[
        (scope: LibraryScope.myDrive, folderId: ''),
      ];
  int _navHistoryIndex = 0;

  bool get isActive => app.activeBrowser.value == this;
  bool get canGoBack => _navHistoryIndex > 0;
  bool get canGoForward => _navHistoryIndex < _navHistory.length - 1;
  bool get canGoToEnclosingFolder =>
      (_query.scope == LibraryScope.myDrive ||
          _query.scope == LibraryScope.allFiles) &&
      _query.folderId.isNotEmpty;

  /// The grid view key (`scope:folderId`) of [q]: scroll offsets and
  /// skeletons go by it.
  static String viewKeyOf(FileQuery q) => '${q.scope.name}:${q.folderId}';

  /// The view key of the current query.
  String get viewKey => viewKeyOf(_query);

  /// The view key of the query [queryResult] came from; differs from
  /// [viewKey] while a newly opened view's results are on the way.
  String? get resultViewKey => _resultViewKey;
  FileQuery get query => _query;
  FileQueryResult? get queryResult => _queryResult;
  bool get isLoadingVideos => _isLoadingVideos;
  bool get searchPopoverOpen => _searchPopoverOpen;
  int get gridCrossAxisCount => _gridCrossAxisCount;
  GalleryViewMode get viewMode => _viewMode;
  FileKindFilter get kindFilter => _query.kind;
  HeaderModifiedFilter get modifiedFilter => _modifiedFilter;

  /// The docked details panel shows while something is selected, unless the
  /// user closed it ([closeDetails]); [showDetails] opens it again.
  bool get detailsOpen => _detailsOpen && !selection.isEmpty;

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
    if (focus == null) return null;
    final i = videos.indexWhere((v) => v.id == focus);
    return i < 0 ? null : i;
  }

  /// Shim over [selection]'s focus, when it is a file.
  DriveFile? get selectedVideo {
    final idx = selectedVideoIndex;
    return idx == null ? null : videos[idx];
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
      'item';

  /// Runs the query again and replaces the results.
  Future<void> requery() async {
    stale = false;
    final token = ++_queryToken;
    _isLoadingVideos = true;
    app.loadError = null;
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
      selection.order = <String>[
        for (final f in result.subfolders) f.id,
        for (final f in result.files) f.id,
      ];
      selection.retain(selection.order);
      refreshPlaceholders();
      if (isActive) updateWindowTitle();
    } catch (e, st) {
      if (_disposed || token != _queryToken) return;
      AppLogger.instance.error('BrowserState', 'Video query error', e, st);
      app.loadError = e.toString();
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
    final title = result.breadcrumbs.isNotEmpty
        ? result.breadcrumbs.last.name
        : scopeDisplayName(_query.scope);
    unawaited(app.hostBridge.setWindowTitle('Glass Drive — $title'));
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
    required bool pushHistory,
  }) {
    _searchPopoverOpen = false;
    final tree = app.folderTree;
    final isFolderScope =
        scope == LibraryScope.myDrive || scope == LibraryScope.allFiles;
    final normalizedId =
        isFolderScope && tree != null && folderId == tree.rootId
        ? ''
        : (isFolderScope ? folderId : '');
    if (isFolderScope && normalizedId.isNotEmpty) {
      app.expandAncestorsOf(normalizedId);
    }
    if (pushHistory) {
      final current = _navHistory[_navHistoryIndex];
      if (current.scope != scope || current.folderId != normalizedId) {
        if (_navHistoryIndex < _navHistory.length - 1) {
          _navHistory.removeRange(_navHistoryIndex + 1, _navHistory.length);
        }
        _navHistory.add((scope: scope, folderId: normalizedId));
        _navHistoryIndex = _navHistory.length - 1;
      }
    }
    _query = _query.copyWith(
      scope: scope,
      folderId: normalizedId,
      offset: 0,
    );
    selection.clear();
    unawaited(requery());
  }

  void selectScope(LibraryScope scope) {
    _applyNavigationTarget(scope, '', pushHistory: true);
  }

  /// Opens [folderId]; All files keeps browsing every type, anything else
  /// browses Home.
  void navigateToFolder(String folderId) {
    final targetScope = _query.scope == LibraryScope.allFiles
        ? LibraryScope.allFiles
        : LibraryScope.myDrive;
    _applyNavigationTarget(targetScope, folderId, pushHistory: true);
  }

  void goBack() {
    if (!canGoBack) return;
    _navHistoryIndex--;
    final target = _navHistory[_navHistoryIndex];
    _applyNavigationTarget(target.scope, target.folderId, pushHistory: false);
  }

  void goForward() {
    if (!canGoForward) return;
    _navHistoryIndex++;
    final target = _navHistory[_navHistoryIndex];
    _applyNavigationTarget(target.scope, target.folderId, pushHistory: false);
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
    unawaited(requery());
  }

  void setCardMinWidth(double width) {
    final clamped = width.clamp(minCardWidth, maxCardWidth);
    if ((clamped - cardMinWidth.value).abs() < 0.5) return;
    cardMinWidth.value = clamped;
    app.updateUiPreferences(cardMinWidth: clamped);
    app.saveViewPrefsSoon();
  }

  /// Applies saved Phase 5 UI preferences without saving them back.
  void applyUiPreferences(UiPreferences prefs) {
    cardMinWidth.value = prefs.cardMinWidth.clamp(minCardWidth, maxCardWidth);
    _query = _query.copyWith(
      sort: prefs.defaultSort,
      recursive: prefs.recursiveDefault,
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
  // shortcut: one step covers folders and files with the file grid's column
  // count; give folder cards their own count if their grid feels off.
  void moveSelection({
    required int deltaRow,
    required int deltaCol,
    bool extend = false,
  }) {
    final step = _viewMode == GalleryViewMode.list
        ? deltaRow
        : deltaCol + deltaRow * _gridCrossAxisCount;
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
    if (_detailsOpen) return;
    _detailsOpen = true;
    _notify();
  }

  void closeDetails() {
    if (!_detailsOpen) return;
    _detailsOpen = false;
    _notify();
  }

  /// Selects [id] and opens the details panel.
  void showItemDetails(String id) {
    _detailsOpen = true;
    selection.click(id);
  }

  void setViewMode(GalleryViewMode mode) {
    if (_viewMode == mode) return;
    _viewMode = mode;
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
    if (_query.kind == kind) return;
    _query = _query.copyWith(kind: kind, offset: 0);
    unawaited(requery());
  }

  /// The header's Modified chip; [now] is a clock override for tests.
  void setModifiedFilter(HeaderModifiedFilter filter, {DateTime? now}) {
    if (_modifiedFilter == filter) return;
    _modifiedFilter = filter;
    final after = modifiedAfterFor(filter, now ?? DateTime.now());
    _query = after == null
        ? _query.copyWith(clearModifiedAfter: true, offset: 0)
        : _query.copyWith(modifiedAfter: after, offset: 0);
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
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _searchDebounce?.cancel();
    selection.dispose();
    cardMinWidth.dispose();
    placeholders.dispose();
    super.dispose();
  }
}
