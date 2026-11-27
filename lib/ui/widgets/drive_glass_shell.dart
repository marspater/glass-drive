import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../data/drive_api_client.dart' show DrivePermission;
import '../../data/file_operations_service.dart' show NameConflict;
import '../../data/upload_service.dart' show UploadPlaceholder;
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import 'analytics_view.dart';
import 'cleanup_view.dart';
import 'conflict_dialog.dart';
import 'custom_thumbnail_sheet.dart';
import 'duplicates_view.dart';
import 'file_details_panel.dart';
import 'file_list_view.dart';
import 'glass_controls.dart';
import '../utils/formatters.dart';
import 'floating_hud.dart';
import 'glass_overlay_scrollbar.dart';
import 'glass_sidebar.dart';
import 'glass_toolbar.dart';
import 'main_pane_header.dart';
import 'move_to_sheet.dart';
import 'rubber_band.dart';
import 'search_popover.dart';
import 'settings_sheet.dart';
import 'share_sheet.dart';
import 'subfolder_card.dart';
import 'task_panel.dart';
import 'thumbnail_image.dart';
import 'video_card.dart';

/// Width of the docked details panel plus its gap to the content.
const double _detailsInset = 300 + GlassSpace.lg * 2;

/// Shift extends and Cmd (or Ctrl) toggles, as in Finder.
void _clickWithModifiers(GalleryController c, String id) {
  final keys = HardwareKeyboard.instance;
  c.selectItem(
    id,
    extend: keys.isShiftPressed,
    toggle: keys.isMetaPressed || keys.isControlPressed,
  );
}

/// Main workspace shell integrating native macOS `PlatformMenuBar`, keyboard
/// ergonomics, Hybrid Liquid Glass chrome, smart search popover, actionable
/// OAuth/mount recovery banners, single [GlassOverlayScrollbar], smooth top
/// scroll scrim, 180ms cross-fade view transitions, and 120Hz virtualized grid.
const List<LogicalKeyboardKey> _digitKeys = <LogicalKeyboardKey>[
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6,
  LogicalKeyboardKey.digit7,
];

class DriveGlassShell extends StatefulWidget {
  const DriveGlassShell({
    super.key,
    required this.controller,
    required this.hostBridge,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  @override
  State<DriveGlassShell> createState() => _DriveGlassShellState();
}

class _DriveGlassShellState extends State<DriveGlassShell> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'search');
  final FocusNode _workspaceFocusNode = FocusNode(debugLabel: 'workspace');
  bool _tasksOpen = false;

  /// The item the share sheet is open for.
  String? _shareId;

  /// The items the Move to sheet is open for.
  List<String>? _moveIds;

  /// The file the custom thumbnail picker sheet is open for.
  DriveFile? _customThumbFile;

  ({NameConflict conflict, Completer<ConflictPromptAnswer?> answer})? _conflict;

  /// The platform menus and the inputs they were built from: rebuilding them
  /// only on a key change keeps `Menu.setMenus` off the channel otherwise.
  List<PlatformMenu>? _menus;
  Object? _menusKey;

  /// [AppState.isInitializing] swaps the whole grid; no narrower signal has it.
  late bool _initializing;

  bool get _modalOpen =>
      _conflict != null ||
      _tasksOpen ||
      _shareId != null ||
      _moveIds != null ||
      _customThumbFile != null ||
      widget.controller.settingsOpen;

  @override
  void initState() {
    super.initState();
    widget.controller.conflictPrompt = _promptConflict;
    _initializing = widget.controller.isInitializing;
    widget.controller.app.addListener(_onAppChanged);
  }

  void _onAppChanged() {
    if (_initializing == widget.controller.isInitializing) return;
    setState(() => _initializing = !_initializing);
  }

  @override
  void didUpdateWidget(DriveGlassShell old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller.conflictPrompt == _promptConflict) {
        old.controller.conflictPrompt = null;
      }
      widget.controller.conflictPrompt = _promptConflict;
      old.controller.app.removeListener(_onAppChanged);
      widget.controller.app.addListener(_onAppChanged);
      _initializing = widget.controller.isInitializing;
    }
  }

  @override
  void dispose() {
    if (widget.controller.conflictPrompt == _promptConflict) {
      widget.controller.conflictPrompt = null;
    }
    widget.controller.app.removeListener(_onAppChanged);
    _conflict?.answer.complete(null);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _workspaceFocusNode.dispose();
    super.dispose();
  }

  /// Shows [ConflictDialog]; Cancel, Esc and the scrim answer null.
  Future<ConflictPromptAnswer?> _promptConflict(NameConflict conflict) {
    _conflict?.answer.complete(null);
    final answer = Completer<ConflictPromptAnswer?>();
    if (!mounted) return Future<ConflictPromptAnswer?>.value();
    setState(() => _conflict = (conflict: conflict, answer: answer));
    return answer.future;
  }

  void _answerConflict(ConflictPromptAnswer? a) {
    final pending = _conflict;
    if (pending == null) return;
    setState(() => _conflict = null);
    pending.answer.complete(a);
    _workspaceFocusNode.requestFocus();
  }

  void _closeSheets() {
    setState(() {
      _shareId = null;
      _moveIds = null;
      _customThumbFile = null;
    });
    _workspaceFocusNode.requestFocus();
  }

  void _openCustomThumbnail(DriveFile file) {
    widget.controller.closeSettings();
    setState(() {
      _shareId = null;
      _moveIds = null;
      _tasksOpen = false;
      _customThumbFile = file;
    });
  }

  void _focusSearch() {
    widget.controller.closeSettings();
    widget.controller.openSearchPopover();
    _searchFocusNode.requestFocus();
    _searchController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _searchController.text.length,
    );
  }

  void _openTasks() {
    widget.controller.closeSettings();
    setState(() => _tasksOpen = true);
  }

  void _closeTasks() {
    setState(() => _tasksOpen = false);
    _workspaceFocusNode.requestFocus();
  }

  void _toggleTasks() => _tasksOpen ? _closeTasks() : _openTasks();

  void _applySearchQuery(String query, {bool saveHistory = false}) {
    _searchController.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    widget.controller.setSearchQueryImmediate(query, saveHistory: saveHistory);
  }

  void _submitSearch(String value) {
    widget.controller.setSearchQueryImmediate(value, saveHistory: true);
    widget.controller.closeSearchPopover();
    _workspaceFocusNode.requestFocus();
  }

  void _clearSearch() {
    _searchController.clear();
    widget.controller.clearSearchImmediately();
    widget.controller.closeSearchPopover();
    if (_searchFocusNode.hasFocus) {
      _workspaceFocusNode.requestFocus();
    }
  }

  void _closeSearchPopover() {
    widget.controller.closeSearchPopover();
    if (_searchFocusNode.hasFocus) {
      _workspaceFocusNode.requestFocus();
    }
  }

  void _handleEscape() {
    final controller = widget.controller;
    if (_conflict != null) {
      _answerConflict(null);
      return;
    }
    if (controller.settingsOpen) {
      controller.closeSettings();
      _workspaceFocusNode.requestFocus();
      return;
    }
    if (_shareId != null || _moveIds != null || _customThumbFile != null) {
      _closeSheets();
      return;
    }
    if (_tasksOpen) {
      _closeTasks();
      return;
    }
    if (controller.searchPopoverOpen &&
        _searchController.text.isEmpty &&
        controller.query.searchQuery.isEmpty) {
      _closeSearchPopover();
      return;
    }
    if (_searchController.text.isNotEmpty ||
        controller.query.searchQuery.isNotEmpty ||
        _searchFocusNode.hasFocus) {
      _clearSearch();
      return;
    }
    controller.clearSelection();
  }

  bool _isEditingText() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    if (primary == _searchFocusNode) return true;
    final ctx = primary.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _handleWorkspaceKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _handleEscape();
      return KeyEventResult.handled;
    }

    if (_isEditingText() || _modalOpen) {
      return KeyEventResult.ignored;
    }

    final controller = widget.controller;
    final keys = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.keyA && keys.isMetaPressed) {
      controller.selectAll();
      return KeyEventResult.handled;
    }
    final extend = keys.isShiftPressed;
    final (int, int)? arrow = switch (key) {
      LogicalKeyboardKey.arrowRight => (0, 1),
      LogicalKeyboardKey.arrowLeft => (0, -1),
      LogicalKeyboardKey.arrowDown => (1, 0),
      LogicalKeyboardKey.arrowUp => (-1, 0),
      _ => null,
    };
    if (arrow != null) {
      controller.moveSelection(
        deltaRow: arrow.$1,
        deltaCol: arrow.$2,
        extend: extend,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final selected = controller.selectedVideo;
      if (selected != null) {
        unawaited(controller.openFile(selected));
        return KeyEventResult.handled;
      }
      final focus = controller.selection.focus;
      if (focus != null &&
          controller.subfolders.any((f) => f.id == focus) &&
          controller.query.scope != LibraryScope.trash) {
        controller.navigateToFolder(focus);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.space) {
      final selected = controller.selectedVideo;
      if (selected != null) {
        unawaited(controller.quickLookVideo(selected));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  List<PlatformMenuItem> _providedItems(
    List<PlatformProvidedMenuItemType> types,
  ) {
    return <PlatformMenuItem>[
      for (final type in types)
        if (PlatformProvidedMenuItem.hasMenu(type))
          PlatformProvidedMenuItem(type: type),
    ];
  }

  List<PlatformMenu> _buildPlatformMenus(GalleryController controller) {
    final selected = controller.selectedVideo;
    final hideItems = _providedItems(const <PlatformProvidedMenuItemType>[
      PlatformProvidedMenuItemType.hide,
      PlatformProvidedMenuItemType.hideOtherApplications,
      PlatformProvidedMenuItemType.showAllApplications,
    ]);
    final quitItems = _providedItems(const <PlatformProvidedMenuItemType>[
      PlatformProvidedMenuItemType.quit,
    ]);
    final windowItems = _providedItems(const <PlatformProvidedMenuItemType>[
      PlatformProvidedMenuItemType.minimizeWindow,
      PlatformProvidedMenuItemType.zoomWindow,
    ]);

    return <PlatformMenu>[
      PlatformMenu(
        label: 'Glass Drive',
        menus: <PlatformMenuItem>[
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Settings…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.comma,
                  meta: true,
                ),
                onSelected: controller.toggleSettings,
              ),
            ],
          ),
          if (hideItems.isNotEmpty) PlatformMenuItemGroup(members: hideItems),
          if (quitItems.isNotEmpty) PlatformMenuItemGroup(members: quitItems),
        ],
      ),
      PlatformMenu(
        label: 'File',
        menus: <PlatformMenuItem>[
          PlatformMenuItem(
            label: 'Play Selected in IINA',
            onSelected: selected != null
                ? () => unawaited(controller.openFile(selected))
                : null,
          ),
          PlatformMenuItem(
            label: 'Quick Look Selected',
            onSelected: selected != null
                ? () => unawaited(controller.quickLookVideo(selected))
                : null,
          ),
          PlatformMenuItem(
            label: 'Fast Download to ~/Downloads',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyD,
              meta: true,
            ),
            onSelected: (selected != null && selected.inMyDrive)
                ? () => unawaited(controller.startDownload(selected))
                : null,
          ),
          PlatformMenuItem(
            label: 'Reveal in Finder',
            onSelected: (selected != null && selected.inMyDrive)
                ? () => unawaited(controller.revealVideoInFinder(selected))
                : null,
          ),
          PlatformMenuItem(
            label: 'Open in Google Drive Web',
            onSelected: selected != null
                ? () => unawaited(controller.openInDriveWeb(selected))
                : null,
          ),
        ],
      ),
      PlatformMenu(
        label: 'View',
        menus: <PlatformMenuItem>[
          PlatformMenuItem(
            label: controller.query.recursive
                ? 'Hide Nested Subfolders'
                : 'Include Subfolders',
            onSelected: controller.query.scope == LibraryScope.myDrive
                ? controller.toggleRecursive
                : null,
          ),
          PlatformMenuItem(
            label: 'Tasks',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyT,
              meta: true,
              alt: true,
            ),
            onSelected: _toggleTasks,
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Larger Thumbnails',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.equal,
                  meta: true,
                ),
                onSelected: () => controller.adjustCardMinWidth(24),
              ),
              PlatformMenuItem(
                label: 'Smaller Thumbnails',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.minus,
                  meta: true,
                ),
                onSelected: () => controller.adjustCardMinWidth(-24),
              ),
              PlatformMenuItem(
                label: 'Default Thumbnail Size',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.digit0,
                  meta: true,
                ),
                onSelected: () => controller.setCardMinWidth(
                  GalleryController.defaultCardWidth,
                ),
              ),
            ],
          ),
          PlatformMenu(
            label: 'Sort By',
            menus: VideoSort.values
                .map(
                  (sort) => PlatformMenuItem(
                    label: sort.label,
                    onSelected: () => controller.setSort(sort),
                  ),
                )
                .toList(growable: false),
          ),
        ],
      ),
      PlatformMenu(
        label: 'Library',
        menus: <PlatformMenuItem>[
          for (final (i, scope) in sidebarScopes.indexed)
            PlatformMenuItem(
              label: scopeDisplayName(scope),
              shortcut: SingleActivator(
                _digitKeys[i],
                meta: true,
                control: true,
              ),
              onSelected: () => controller.selectScope(scope),
            ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Duplicates',
                onSelected: () => controller.selectWorkspaceSection(
                  WorkspaceSection.duplicates,
                ),
              ),
              PlatformMenuItem(
                label: 'Storage Analytics',
                onSelected: () => controller.selectWorkspaceSection(
                  WorkspaceSection.analytics,
                ),
              ),
              PlatformMenuItem(
                label: 'Smart Cleanup',
                onSelected: () => controller.selectWorkspaceSection(
                  WorkspaceSection.cleanup,
                ),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Search Library…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyF,
                  meta: true,
                ),
                onSelected: _focusSearch,
              ),
              PlatformMenuItem(
                label: 'Incremental Sync Now',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyR,
                  meta: true,
                ),
                onSelected: () => unawaited(controller.triggerSync()),
              ),
            ],
          ),
        ],
      ),
      if (windowItems.isNotEmpty)
        PlatformMenu(label: 'Window', menus: windowItems),
    ];
  }

  /// [_buildPlatformMenus], rebuilt only when what it reads changes.
  List<PlatformMenu> _platformMenus(GalleryController c) {
    final key = (c, c.selectedVideo, c.query.recursive, c.query.scope);
    if (key != _menusKey) {
      _menusKey = key;
      _menus = _buildPlatformMenus(c);
    }
    return _menus!;
  }

  /// The Home folder tree for Move to, rooted at My Drive.
  FolderNode _folderRoot(GalleryController c) {
    FolderNode node(DriveFolder f) => FolderNode(
      id: f.id,
      name: f.name,
      children: <FolderNode>[for (final ch in f.children) node(ch)],
    );
    final tree = c.folderTree;
    return FolderNode(
      id: tree?.rootId ?? 'root',
      name: 'My Drive',
      children: <FolderNode>[
        for (final f in tree?.folders ?? const []) node(f),
      ],
    );
  }

  bool _showsDetails(GalleryController c) =>
      c.activeSection == WorkspaceSection.browser &&
      c.detailsOpen &&
      (c.selectedFolders.isNotEmpty || c.selectedFiles.isNotEmpty);

  /// The docked File details panel for the selection, or null.
  Widget? _detailsPanel(GalleryController c, DriveGlassPalette palette) {
    if (c.activeSection != WorkspaceSection.browser || !c.detailsOpen) {
      return null;
    }
    final folders = c.selectedFolders;
    final files = c.selectedFiles;
    final count = folders.length + files.length;
    if (count == 0) return null;
    final inTrash = c.query.scope == LibraryScope.trash;
    final ids = c.selectedIds;
    final file = count == 1 ? files.firstOrNull : null;
    final folder = count == 1 ? folders.firstOrNull : null;
    FileSyncState sync(String id, {bool webOnly = false}) => inTrash
        ? FileSyncState.inTrash
        : c.pendingIds.contains(id)
        ? FileSyncState.saving
        : webOnly
        ? FileSyncState.webOnly
        : FileSyncState.synced;
    final item = file != null
        ? FileDetailsData(
            id: file.id,
            name: file.name,
            location: file.inMyDrive
                ? parentFolderLabel(file.relPath)
                : 'Shared with me',
            modified: formatIsoDateTime(file.modifiedTime),
            sizeBytes: file.size,
            sync: sync(file.id, webOnly: !file.inMyDrive),
            thumbnailScore: file.thumbScore,
          )
        : folder != null
        ? FileDetailsData(
            id: folder.id,
            name: folder.name,
            location: parentFolderLabel(folder.relPath),
            modified: '—',
            isFolder: true,
            sync: sync(folder.id),
          )
        : null;
    final Widget preview = file != null && (file.isVideo || file.isImage)
        ? ThumbnailImage(
            thumbsDirPath: c.libraryService.thumbsDirPath,
            videoId: file.id,
            hasThumb: file.hasThumb,
            isPortrait: file.isPortrait,
            targetLogicalWidth: 300,
          )
        : ColoredBox(
            color: palette.cardInsetSurface,
            child: Center(
              child: Icon(
                file == null
                    ? Icons.folder_rounded
                    : fileTypeIcon(file.mimeType),
                size: 48,
                color: palette.textTertiary,
              ),
            ),
          );
    final id = item?.id;
    return FileDetailsPanel(
      hostBridge: widget.hostBridge,
      preview: preview,
      item: item,
      count: count,
      totalBytes: files.fold<int>(0, (sum, f) => sum + f.size),
      inTrash: inTrash,
      onRename: id == null || inTrash
          ? null
          : (name) => unawaited(c.renameItem(id, name)),
      onShare: id == null || !c.canShare
          ? null
          : () => setState(() => _shareId = id),
      onDownload: id == null ? null : () => unawaited(c.downloadItem(id)),
      onMoveTo: inTrash || c.fileOps == null
          ? null
          : () => setState(() => _moveIds = ids),
      // Drive cannot copy folders.
      onCopy: inTrash || folders.isNotEmpty || c.fileOps == null
          ? null
          : () => unawaited(c.copyItems(<String>[for (final f in files) f.id])),
      onTrash: c.fileOps == null ? null : () => unawaited(c.trashItems(ids)),
      onRestore: c.fileOps == null
          ? null
          : () => unawaited(c.restoreItems(ids)),
      onChooseThumbnail:
          file != null && !inTrash && (file.isVideo || file.isImage)
          ? () => _openCustomThumbnail(file)
          : null,
      onClose: c.closeDetails,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    // A tab switch rebuilds everything; otherwise each part listens narrowly.
    return ListenableBuilder(
      listenable: controller.app.activeBrowser,
      builder: (context, _) {
        final browser = controller.browser;
        return ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[controller.app, browser]),
          // An identical child: app chrome changes never rebuild the grid.
          child: ListenableBuilder(
            listenable: Listenable.merge(<Listenable>[
              browser,
              browser.cardMinWidth,
              controller.app.density,
              controller.app.activeSectionNotifier,
              controller.app.phase7DataVersion,
            ]),
            builder: (context, _) => _buildGridLayer(controller),
          ),
          builder: (context, grid) => _buildChrome(context, grid!),
        );
      },
    );
  }

  Widget _buildGridLayer(GalleryController controller) {
    final section = controller.activeSection;
    if (section == WorkspaceSection.duplicates) {
      return _buildDuplicatesLayer(controller);
    }
    if (section == WorkspaceSection.analytics) {
      return _buildAnalyticsLayer(controller);
    }
    if (section == WorkspaceSection.cleanup) {
      return _buildCleanupLayer(controller);
    }
    final viewKey = controller.browser.viewKey;
    // Cross-fade view transitions across scope/folder switches.
    return Padding(
      padding: EdgeInsets.only(
        right: _showsDetails(controller) ? _detailsInset : 0,
      ),
      child: AnimatedSwitcher(
        duration: GlassMotion.base,
        switchInCurve: GlassMotion.standard,
        switchOutCurve: GlassMotion.exit,
        child: _GalleryContentGrid(
          key: ValueKey<String>(viewKey),
          viewKey: viewKey,
          controller: controller,
          onClearSearch: _clearSearch,
          onChooseThumbnail: _openCustomThumbnail,
        ),
      ),
    );
  }

  Widget _buildDuplicatesLayer(GalleryController controller) {
    final scan = controller.duplicateScan;
    final queued = controller.hashCheckQueuedGroupIds;
    final groupMap = <String, DuplicateGroup>{
      for (final g in scan?.groups ?? const <DuplicateGroup>[]) g.id: g,
    };
    final groups = <DuplicateGroupItem>[
      for (final g in scan?.groups ?? const <DuplicateGroup>[])
        DuplicateGroupItem(
          id: g.id,
          tier: switch (g.confidence) {
            DuplicateConfidence.confirmedIdentical =>
              DuplicateTier.confirmedIdentical,
            DuplicateConfidence.probable => DuplicateTier.probable,
            DuplicateConfidence.visuallySimilar =>
              DuplicateTier.visuallySimilar,
          },
          reclaimableBytes: g.reclaimableBytes,
          keeperReason: g.keeperReason,
          canVerifyHash: !g.checksumVerified,
          hashVerificationQueued: queued.contains(g.id),
          files: <DuplicateFileItem>[
            for (final f in g.files)
              DuplicateFileItem(
                id: f.id,
                name: f.name,
                relPath: f.relPath,
                sizeBytes: f.size,
                modifiedTime: f.modifiedTime,
                isRecommendedKeeper: f.id == g.recommendedKeeperId,
                keeperReason:
                    f.id == g.recommendedKeeperId ? g.keeperReason : null,
                shared: f.shared,
                starred: f.starred,
                resolutionLabel: f.isVideo ? f.resolutionLabel : '',
              ),
          ],
        ),
    ];
    return DuplicatesView(
      key: const Key('workspace_duplicates_view'),
      hostBridge: widget.hostBridge,
      groups: groups,
      isLoading: controller.isLoadingDuplicates && scan == null,
      lastSynced: scan?.lastSync ?? controller.stats?.lastSync,
      scanElapsedMs: scan?.elapsedMs,
      onRescan: () => unawaited(controller.loadDuplicates()),
      onSyncNow: () => unawaited(controller.triggerSync()),
      onVerifyHash: (item) {
        final raw = groupMap[item.id];
        if (raw != null) unawaited(controller.queueDuplicateHashCheck(raw));
      },
      onMoveToTrash: (ids) async {
        await controller.trashConfirmedDuplicates(ids);
      },
    );
  }

  Widget _buildAnalyticsLayer(GalleryController controller) {
    final report = controller.storageAnalytics;
    final snaps = controller.storageSnapshots;
    final quota = report?.quota ?? controller.driveQuota;
    final data = report == null
        ? null
        : StorageAnalyticsData(
            totalIndexedBytes: report.totalBytes,
            totalFiles: report.totalFiles,
            totalFolders: report.topFolders.length,
            lastSynced: report.lastSync ?? controller.stats?.lastSync,
            loadElapsedMs: report.elapsedMs,
            quota: quota == null
                ? null
                : StorageQuotaInfo(
                    usedBytes: quota.usageBytes,
                    limitBytes: quota.limitBytes ?? 0,
                    driveBytes: quota.usageInDriveBytes,
                    trashBytes: quota.usageInDriveTrashBytes,
                    fetchedAt: quota.fetchedAt.toIso8601String(),
                  ),
            categories: <StorageCategorySlice>[
              for (final c in report.categories)
                StorageCategorySlice(
                  name: c.label,
                  bytes: c.totalBytes,
                  fileCount: c.fileCount,
                ),
            ],
            resolutionTiers: <ResolutionTierSlice>[
              for (final r in report.resolutionTiers)
                ResolutionTierSlice(
                  label: r.tier,
                  bytes: r.totalBytes,
                  fileCount: r.fileCount,
                ),
            ],
            topFolders: <TopFolderSlice>[
              for (final f in report.topFolders)
                TopFolderSlice(
                  folderId: f.folderId,
                  name: f.name,
                  relPath: f.relPath,
                  bytes: f.totalBytes,
                  fileCount: f.totalFiles,
                ),
            ],
            monthlyGrowth: <AnalyticsMonthlyPoint>[
              for (final m in report.monthlyGrowth)
                AnalyticsMonthlyPoint(
                  month: m.month,
                  bytes: m.addedBytes,
                  fileCount: m.fileCount,
                ),
            ],
            dailySnapshots: <DailySnapshotPoint>[
              for (final s in snaps)
                DailySnapshotPoint(
                  date: s.label.isNotEmpty
                      ? s.label
                      : s.createdAt.toIso8601String().substring(0, 10),
                  totalBytes: s.totalBytes,
                  fileCount: s.totalFiles,
                ),
            ],
          );
    return AnalyticsView(
      key: const Key('workspace_analytics_view'),
      data: data,
      isLoading: controller.isLoadingAnalytics && data == null,
      onSyncNow: () => unawaited(controller.triggerSync()),
      onRefresh: () => unawaited(controller.loadStorageAnalytics()),
      onOpenFolder: controller.navigateToFolder,
    );
  }

  Widget _buildCleanupLayer(GalleryController controller) {
    final report = controller.cleanupReport;
    final data = report == null
        ? null
        : CleanupAssistantData(
            duplicateGroupCount: report.duplicates.groups.length,
            duplicateRedundantCount: report.duplicates.groups.where((g) => g.checksumVerified && g.confidence == DuplicateConfidence.confirmedIdentical).fold<int>(
              0,
              (s, g) => s + g.removableFiles.length,
            ),
            duplicateReclaimableBytes: report.duplicates.groups.where((g) => g.checksumVerified && g.confidence == DuplicateConfidence.confirmedIdentical).fold<int>(0, (s, g) => s + g.reclaimableBytes),
            emptyFolders: <EmptyFolderEntry>[
              for (final f in report.emptyFolders)
                EmptyFolderEntry(id: f.id, name: f.name, relPath: f.relPath),
            ],
            vfsCacheBytes: report.vfsCacheBytes,
            vfsCachePolicy: controller.mountStatus?.vfsCachePolicy ?? '',
            thumbCacheBytes: report.thumbnailCacheBytes,
            thumbFileCount: report.thumbnailCacheFiles,
            driveTrashBytes: report.driveTrashBytes,
            driveTrashCount: report.driveTrashCount,
            lastSynced: report.lastSync ?? controller.stats?.lastSync,
            largestFiles: <CleanupInfoFileEntry>[
              for (final f in report.largestFiles)
                CleanupInfoFileEntry(
                  id: f.id,
                  name: f.name,
                  relPath: f.relPath,
                  sizeBytes: f.size,
                  modifiedTime: f.modifiedTime,
                ),
            ],
            oldestFiles: <CleanupInfoFileEntry>[
              for (final f in report.oldestFiles)
                CleanupInfoFileEntry(
                  id: f.id,
                  name: f.name,
                  relPath: f.relPath,
                  sizeBytes: f.size,
                  modifiedTime: f.modifiedTime,
                ),
            ],
          );
    return CleanupView(
      key: const Key('workspace_cleanup_view'),
      hostBridge: widget.hostBridge,
      data: data,
      isLoading: controller.isLoadingCleanup && data == null,
      isClearingVfs: controller.isClearingCache,
      isClearingThumbs: controller.isClearingThumbCache,
      onReviewDuplicates: () =>
          controller.selectWorkspaceSection(WorkspaceSection.duplicates),
      onClearVfsCache: () => unawaited(controller.clearVfsStreamingCache()),
      onClearThumbnailCache: () => unawaited(controller.clearThumbnailCache()),
      onViewTrashScope: () => controller.selectScope(LibraryScope.trash),
      onOpenDriveTrash: () =>
          unawaited(widget.hostBridge.openUrl('https://drive.google.com/drive/trash')),
      onSyncNow: () => unawaited(controller.triggerSync()),
      onRefresh: () => unawaited(controller.loadCleanupAssistant()),
      onMoveToTrash: (ids) async {
        await controller.trashEmptyFolders(ids);
      },
    );
  }

  /// Everything but the grid, which arrives as [grid].
  Widget _buildChrome(BuildContext context, Widget grid) {
    final controller = widget.controller;
    final palette = DriveGlassPalette.of(context);
    final details = _detailsPanel(controller, palette);

    final shortcuts = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _focusSearch,
      const SingleActivator(LogicalKeyboardKey.keyR, meta: true): () =>
          unawaited(controller.triggerSync()),
      const SingleActivator(LogicalKeyboardKey.comma, meta: true):
          controller.toggleSettings,
      const SingleActivator(LogicalKeyboardKey.keyT, meta: true, alt: true):
          _toggleTasks,
      for (final (i, scope) in sidebarScopes.indexed)
        SingleActivator(_digitKeys[i], meta: true, control: true): () =>
            controller.selectScope(scope),
      const SingleActivator(LogicalKeyboardKey.equal, meta: true): () =>
          controller.adjustCardMinWidth(24),
      const SingleActivator(LogicalKeyboardKey.minus, meta: true): () =>
          controller.adjustCardMinWidth(-24),
      const SingleActivator(LogicalKeyboardKey.digit0, meta: true): () =>
          controller.setCardMinWidth(GalleryController.defaultCardWidth),
      const SingleActivator(LogicalKeyboardKey.keyD, meta: true): () {
        final selected = controller.selectedVideo;
        if (selected != null && selected.inMyDrive) {
          unawaited(controller.startDownload(selected));
        }
      },
    };

    Widget? activeModal;
    VoidCallback? modalDismiss;
    var modalKey = 'none';
    final conflict = _conflict?.conflict;
    final shareId = _shareId;
    final moveIds = _moveIds;
    final customThumbFile = _customThumbFile;
    if (conflict != null) {
      modalKey = 'conflict_${conflict.name}';
      modalDismiss = () => _answerConflict(null);
      activeModal = ConflictDialog(
        hostBridge: widget.hostBridge,
        name: conflict.name,
        existingIsFolder: conflict.existingIsFolder,
        remaining: conflict.remaining,
        onChoose: (action, all) =>
            _answerConflict((action: action, applyToAll: all)),
        onCancel: () => _answerConflict(null),
      );
    } else if (controller.settingsOpen) {
      modalKey = 'settings';
      modalDismiss = controller.closeSettings;
      activeModal = SettingsSheet(
        controller: controller,
        hostBridge: widget.hostBridge,
      );
    } else if (shareId != null) {
      modalKey = 'share_$shareId';
      modalDismiss = _closeSheets;
      activeModal = _ShareSheetHost(
        controller: controller,
        hostBridge: widget.hostBridge,
        itemId: shareId,
        onClose: _closeSheets,
      );
    } else if (moveIds != null) {
      modalKey = 'move';
      modalDismiss = _closeSheets;
      activeModal = MoveToSheet(
        hostBridge: widget.hostBridge,
        root: _folderRoot(controller),
        currentFolderId: controller.currentFolderId,
        movingFolderIds: <String>{
          for (final f in controller.subfolders)
            if (moveIds.contains(f.id)) f.id,
        },
        onMove: (dest) {
          _closeSheets();
          unawaited(controller.moveItems(moveIds, dest));
        },
        onCancel: _closeSheets,
      );
    } else if (customThumbFile != null) {
      modalKey = 'custom_thumb_${customThumbFile.id}';
      modalDismiss = _closeSheets;
      activeModal = _CustomThumbnailSheetHost(
        controller: controller,
        hostBridge: widget.hostBridge,
        file: customThumbFile,
        onClose: _closeSheets,
      );
    } else if (_tasksOpen) {
      modalKey = 'tasks';
      modalDismiss = _closeTasks;
      activeModal = TaskPanel(
        controller: controller,
        hostBridge: widget.hostBridge,
        onClose: _closeTasks,
      );
    }

    return PlatformMenuBar(
      menus: _platformMenus(controller),
      child: CallbackShortcuts(
        bindings: shortcuts,
        child: Focus(
          focusNode: _workspaceFocusNode,
          autofocus: true,
          onKeyEvent: _handleWorkspaceKeyEvent,
          child: Scaffold(
            backgroundColor: palette.canvasBackground,
            body: Stack(
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    GlassSidebar(
                      controller: controller,
                      hostBridge: widget.hostBridge,
                    ),
                    Expanded(
                      child: Stack(
                        children: <Widget>[
                          grid,
                          if (details != null)
                            Positioned(
                              top: GlassToolbar.height + GlassSpace.xl,
                              right: GlassSpace.mdPlus,
                              bottom: GlassSpace.lg,
                              child: details,
                            ),
                          // Progressive top fade scrim so scrolled thumbnails melt
                          // softly behind the floating Liquid Glass toolbar.
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            height: 82,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                key: const Key('content_top_scroll_scrim'),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: <Color>[
                                      palette.canvasBackground.withValues(
                                        alpha: 0.96,
                                      ),
                                      palette.canvasBackground.withValues(
                                        alpha: 0.76,
                                      ),
                                      palette.canvasBackground.withValues(
                                        alpha: 0.30,
                                      ),
                                      palette.canvasBackground.withValues(
                                        alpha: 0.0,
                                      ),
                                    ],
                                    stops: const <double>[0.0, 0.42, 0.76, 1.0],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Tap-outside detector to close smart search popover cleanly.
                          if (controller.searchPopoverOpen)
                            Positioned.fill(
                              child: GestureDetector(
                                key: const Key('search_popover_backdrop'),
                                behavior: HitTestBehavior.translucent,
                                onTap: _closeSearchPopover,
                              ),
                            ),
                          Positioned(
                            top: GlassSpace.windowInset,
                            left: GlassSpace.mdPlus,
                            right: GlassSpace.mdPlus,
                            child: GlassToolbar(
                              controller: controller,
                              hostBridge: widget.hostBridge,
                              searchController: _searchController,
                              searchFocusNode: _searchFocusNode,
                              onClearSearch: _clearSearch,
                              onSubmitSearch: _submitSearch,
                            ),
                          ),
                          // Floating Liquid Glass smart search popover.
                          if (controller.searchPopoverOpen)
                            Positioned(
                              top: GlassToolbar.height + GlassSpace.lgPlus,
                              right: GlassSpace.lgPlus,
                              child: SearchPopover(
                                controller: controller,
                                hostBridge: widget.hostBridge,
                                searchController: _searchController,
                                onApplyQuery: (q) => _applySearchQuery(
                                  q,
                                  saveHistory: q.isNotEmpty,
                                ),
                                onClose: _closeSearchPopover,
                              ),
                            ),
                          Positioned(
                            right: details == null
                                ? GlassSpace.lg
                                : _detailsInset + GlassSpace.xs,
                            bottom: GlassSpace.lg,
                            child: FloatingHud(
                              controller: controller,
                              hostBridge: widget.hostBridge,
                              onOpenTaskPanel: _openTasks,
                            ),
                          ),
                          Positioned(
                            left: GlassSpace.lg,
                            bottom: GlassSpace.lg,
                            child: ValueListenableBuilder<List<GalleryToast>>(
                              valueListenable: controller.app.toasts,
                              builder: (context, toasts, _) => _ToastStack(
                                toasts: toasts,
                                palette: palette,
                                onDismiss: controller.dismissToast,
                                onAction: controller.runToastAction,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                // Spring-animated modal overlay with blurred scrim for Settings / Inspector.
                Positioned.fill(
                  child: AnimatedSwitcher(
                    duration: GlassMotion.slow,
                    reverseDuration: GlassMotion.base,
                    transitionBuilder: (child, animation) {
                      return FadeTransition(
                        opacity: CurvedAnimation(
                          parent: animation,
                          curve: GlassMotion.standard,
                          reverseCurve: GlassMotion.exit,
                        ),
                        child: child,
                      );
                    },
                    child: activeModal != null
                        ? _ModalScrim(
                            key: ValueKey<String>(modalKey),
                            onDismiss: modalDismiss!,
                            child: activeModal,
                          )
                        : const SizedBox.shrink(
                            key: ValueKey<String>('modal_none'),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GalleryContentGrid extends StatefulWidget {
  const _GalleryContentGrid({
    super.key,
    required this.viewKey,
    required this.controller,
    required this.onClearSearch,
    required this.onChooseThumbnail,
  });

  /// `scope:folderId` this grid shows; keys its saved scroll offset.
  final String viewKey;
  final GalleryController controller;
  final VoidCallback onClearSearch;
  final ValueChanged<DriveFile> onChooseThumbnail;

  @override
  State<_GalleryContentGrid> createState() => _GalleryContentGridState();
}

class _GalleryContentGridState extends State<_GalleryContentGrid> {
  final ScrollController _scrollController = ScrollController();

  /// Set once this view's own results arrived and its saved offset (if any)
  /// was applied; nothing is saved before that.
  bool _restored = false;

  /// Last offset over this view's own results, saved on dispose.
  double? _offset;

  bool get _ownResults =>
      widget.controller.browser.resultViewKey == widget.viewKey;

  bool get _canSave =>
      _restored && _ownResults && widget.controller.query.searchQuery.isEmpty;

  /// Jumps to the saved offset after the frame that lays out this view's
  /// own results (stale ones from the previous view would clamp it).
  void _restoreOnce() {
    if (_restored || !_ownResults) return;
    _restored = true;
    final saved = widget.controller.browser.scrollOffsets[widget.viewKey];
    if (saved == null || widget.controller.query.searchQuery.isNotEmpty) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final max = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(saved.clamp(0.0, max));
    });
  }

  bool _onScroll(ScrollNotification n) {
    final c = widget.controller;
    if (n is ScrollStartNotification) {
      c.taskCentre.setScrolling(true);
    } else if (n is ScrollEndNotification) {
      c.taskCentre.setScrolling(false);
    }
    if (n.depth == 0 && _canSave) {
      _offset = n.metrics.pixels;
      if (n is ScrollEndNotification) {
        c.browser.scrollOffsets[widget.viewKey] = n.metrics.pixels;
      }
    }
    return false;
  }

  @override
  void dispose() {
    // The scroll position is already detached here, so use the last offset.
    final offset = _offset;
    if (offset != null) {
      widget.controller.browser.scrollOffsets[widget.viewKey] = offset;
    }
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    _restoreOnce();
    final palette = DriveGlassPalette.of(context);
    final density = controller.density.value;
    // A newly opened view shows skeletons until its own results land.
    final showSkeleton =
        controller.isInitializing ||
        (controller.isLoadingVideos && !_ownResults);
    final subfolders = controller.subfolders;
    final videos = controller.videos;
    final total = controller.queryResult?.total ?? videos.length;
    final matchedTerms = controller.matchedTerms;
    final showFolderPath =
        controller.query.scope != LibraryScope.myDrive ||
        controller.query.recursive ||
        controller.query.searchQuery.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        const horizontalPadding = GlassSpace.lgPlus;
        final gridSpacing = density.gridSpacing;
        final availableWidth = math.max(
          200.0,
          constraints.maxWidth - (horizontalPadding * 2),
        );

        final videoCrossAxisCount = math.max(
          1,
          ((availableWidth + gridSpacing) /
                  (controller.cardMinWidth + gridSpacing))
              .floor(),
        );
        controller.updateGridCrossAxisCount(videoCrossAxisCount);

        final actualVideoCardWidth =
            (availableWidth - gridSpacing * (videoCrossAxisCount - 1)) /
            videoCrossAxisCount;
        final videoThumbHeight = actualVideoCardWidth * 9 / 16;
        final videoMetaHeight = showFolderPath
            ? density.metaHeightWithPath
            : density.metaHeight;
        final videoCardExtent = videoThumbHeight + videoMetaHeight;

        final folderCrossAxisCount = math.max(
          1,
          ((availableWidth + gridSpacing) / (216.0 + gridSpacing)).floor(),
        );
        final actualFolderCardWidth =
            (availableWidth - gridSpacing * (folderCrossAxisCount - 1)) /
            folderCrossAxisCount;
        final folderCardExtent =
            (actualFolderCardWidth * 9 / 16) +
            SubfolderMosaicCard.metaHeightFor(density);

        final selection = controller.selection;
        final listMode = controller.viewMode == GalleryViewMode.list;
        final inTrash = controller.query.scope == LibraryScope.trash;

        // The grid hears its browser and card width (from the shell); app
        // state reaches only the slivers below that listen to it.
        return ValueListenableBuilder<bool>(
          valueListenable: controller.app.hudVisible,
          builder: (context, hud, scroll) => GlassOverlayScrollbar(
            key: const Key('main_overlay_scrollbar'),
            controller: _scrollController,
            padding: EdgeInsets.only(
              top: GlassToolbar.height + GlassSpace.lg,
              bottom: hud ? 92 : GlassSpace.lgPlus,
              right: GlassSpace.xs,
            ),
            child: scroll!,
          ),
          child: RubberBandArea(
            onHits: selection.rubberBand,
            onEnd: selection.endRubberBand,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              // Taps no card or control claims land here: clear, as in Finder.
              child: GestureDetector(
                key: const Key('gallery_background'),
                onTap: controller.clearSelection,
                child: CustomScrollView(
                  key: const Key('gallery_scroll_view'),
                  controller: _scrollController,
                  scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                  slivers: <Widget>[
                    const SliverToBoxAdapter(
                      child: SizedBox(
                        height: GlassToolbar.height + GlassSpace.xl,
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          horizontalPadding,
                          0,
                          horizontalPadding,
                          GlassSpace.lg,
                        ),
                        child: ListenableBuilder(
                          listenable: controller.app,
                          builder: (context, _) =>
                              _PaneHeader(controller: controller),
                        ),
                      ),
                    ),
                    ListenableBuilder(
                      listenable: controller.app,
                      builder: (context, _) =>
                          !controller.hasActionableRecoveryBanner
                          ? const SliverToBoxAdapter()
                          : SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  horizontalPadding,
                                  0,
                                  horizontalPadding,
                                  GlassSpace.mdPlus,
                                ),
                                child: _RecoveryBanner(
                                  controller: controller,
                                  palette: palette,
                                ),
                              ),
                            ),
                    ),
                    ListenableBuilder(
                      listenable: controller.app,
                      builder: (context, _) => controller.loadError == null
                          ? const SliverToBoxAdapter()
                          : SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  horizontalPadding,
                                  0,
                                  horizontalPadding,
                                  GlassSpace.mdPlus,
                                ),
                                child: Container(
                                  padding: const EdgeInsets.all(GlassSpace.md),
                                  decoration: BoxDecoration(
                                    color: palette.statusRed.withValues(
                                      alpha: 0.12,
                                    ),
                                    borderRadius: BorderRadius.circular(
                                      GlassRadii.menu,
                                    ),
                                    border: Border.all(
                                      color: palette.statusRed.withValues(
                                        alpha: 0.35,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    controller.loadError!,
                                    style: TextStyle(
                                      fontSize: GlassType.body,
                                      color: palette.statusRed,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
                    if (showSkeleton)
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: horizontalPadding,
                        ),
                        sliver: SliverSemantics(
                          label: 'Loading',
                          sliver: SliverGrid(
                            key: const Key('gallery_skeleton'),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: videoCrossAxisCount,
                                  mainAxisSpacing: gridSpacing,
                                  crossAxisSpacing: gridSpacing,
                                  mainAxisExtent: videoCardExtent,
                                ),
                            delegate: SliverChildBuilderDelegate(
                              (context, _) => _SkeletonCard(palette: palette),
                              childCount: 12,
                            ),
                          ),
                        ),
                      )
                    else ...<Widget>[
                      if (subfolders.isNotEmpty) ...<Widget>[
                        SliverToBoxAdapter(
                          child: _GridSectionHeader(
                            title: 'Folders',
                            count: subfolders.length,
                            palette: palette,
                          ),
                        ),
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(
                            horizontalPadding,
                            0,
                            horizontalPadding,
                            GlassSpace.xl,
                          ),
                          sliver: SliverGrid(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: folderCrossAxisCount,
                                  mainAxisSpacing: gridSpacing,
                                  crossAxisSpacing: gridSpacing,
                                  mainAxisExtent: folderCardExtent,
                                ),
                            delegate: SliverChildBuilderDelegate((
                              context,
                              index,
                            ) {
                              final folder = subfolders[index];
                              return RubberBandItem(
                                id: folder.id,
                                child: SubfolderMosaicCard(
                                  key: Key('subfolder_card_${folder.id}'),
                                  folder: folder,
                                  density: density,
                                  thumbsDirPath:
                                      controller.libraryService.thumbsDirPath,
                                  targetCardWidth: actualFolderCardWidth,
                                  selected: selection.contains(folder.id),
                                  onSelect: () => _clickWithModifiers(
                                    controller,
                                    folder.id,
                                  ),
                                  // A trashed folder is selected, never opened.
                                  onTap: inTrash
                                      ? () {}
                                      : () => controller.navigateToFolder(
                                          folder.id,
                                        ),
                                ),
                              );
                            }, childCount: subfolders.length),
                          ),
                        ),
                      ],
                      if (videos.isNotEmpty || subfolders.isEmpty)
                        SliverToBoxAdapter(
                          child: _GridSectionHeader(
                            title: 'Videos',
                            count: total,
                            palette: palette,
                            isLoading: controller.isLoadingVideos,
                            trailing: controller.query.searchQuery.isNotEmpty
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Container(
                                        key: const Key(
                                          'header_search_timing_pill',
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: GlassSpace.sm,
                                          vertical: GlassSpace.xs,
                                        ),
                                        decoration: BoxDecoration(
                                          color: palette.controlSurface,
                                          borderRadius: BorderRadius.circular(
                                            GlassRadii.pill,
                                          ),
                                          border: Border.all(
                                            color: palette.hairlineBorder,
                                            width: 0.7,
                                          ),
                                        ),
                                        child: Text(
                                          '${controller.queryElapsedMs}ms',
                                          style: DriveGlassTheme.tabularStyle
                                              .copyWith(
                                                fontSize: GlassType.caption,
                                                fontWeight: FontWeight.w600,
                                                color: palette.textSecondary,
                                              ),
                                        ),
                                      ),
                                      const SizedBox(width: GlassSpace.sm),
                                      _FilterChipPill(
                                        label:
                                            'Search: "${controller.query.searchQuery}"',
                                        palette: palette,
                                        onClear: widget.onClearSearch,
                                      ),
                                    ],
                                  )
                                : null,
                          ),
                        ),
                      ValueListenableBuilder<List<UploadPlaceholder>>(
                        valueListenable: controller.browser.placeholders,
                        builder: (context, placeholders, _) =>
                            placeholders.isEmpty
                            ? const SliverToBoxAdapter()
                            : SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  horizontalPadding,
                                  0,
                                  horizontalPadding,
                                  GlassSpace.md,
                                ),
                                sliver: SliverList.list(
                                  children: <Widget>[
                                    for (final u in placeholders)
                                      _UploadPlaceholderRow(
                                        key: Key(
                                          'upload_placeholder_${u.taskId}',
                                        ),
                                        name: u.name,
                                        isFolder: u.isFolder,
                                        progress: u.progress,
                                        height: density.listRowHeight,
                                        palette: palette,
                                      ),
                                  ],
                                ),
                              ),
                      ),
                      if (videos.isNotEmpty && listMode)
                        SliverPadding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: horizontalPadding,
                          ),
                          sliver: FileListView(
                            key: const Key('gallery_file_list'),
                            asSliver: true,
                            files: videos,
                            selection: selection,
                            sort: controller.query.sort,
                            rowExtent: density.listRowHeight,
                            onSortChanged: controller.setSort,
                            onOpen: (f) => unawaited(controller.openFile(f)),
                          ),
                        )
                      else if (videos.isNotEmpty)
                        SliverPadding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: horizontalPadding,
                          ),
                          sliver: SliverGrid(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: videoCrossAxisCount,
                                  mainAxisSpacing: gridSpacing,
                                  crossAxisSpacing: gridSpacing,
                                  mainAxisExtent: videoCardExtent,
                                ),
                            delegate: SliverChildBuilderDelegate((
                              context,
                              index,
                            ) {
                              final video = videos[index];
                              return RubberBandItem(
                                id: video.id,
                                child: VideoGridCard(
                                  key: Key('video_card_${video.id}'),
                                  video: video,
                                  thumbsDirPath:
                                      controller.libraryService.thumbsDirPath,
                                  targetCardWidth: actualVideoCardWidth,
                                  selected: selection.contains(video.id),
                                  showFolderPath: showFolderPath,
                                  density: density,
                                  matchedTerms: matchedTerms,
                                  onSelect: () =>
                                      _clickWithModifiers(controller, video.id),
                                  onPlay: () =>
                                      unawaited(controller.openFile(video)),
                                  onDownload: () => unawaited(
                                    controller.startDownload(video),
                                  ),
                                  onQuickLook: () => unawaited(
                                    controller.quickLookVideo(video),
                                  ),
                                  onRevealInFinder: () => unawaited(
                                    controller.revealVideoInFinder(video),
                                  ),
                                  onCopyPath: () => unawaited(
                                    controller.copyVideoPath(video),
                                  ),
                                  onOpenInDriveWeb: () => unawaited(
                                    controller.openInDriveWeb(video),
                                  ),
                                  onChooseThumbnail:
                                      (video.isVideo || video.isImage)
                                      ? () => widget.onChooseThumbnail(video)
                                      : null,
                                ),
                              );
                            }, childCount: videos.length),
                          ),
                        )
                      else if (subfolders.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: _EmptyGalleryState(
                            controller: controller,
                            palette: palette,
                            onClearSearch: widget.onClearSearch,
                          ),
                        ),
                      const SliverToBoxAdapter(child: SizedBox(height: 112)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A static card-shaped placeholder (no shimmer) while results load.
class _SkeletonCard extends StatelessWidget {
  const _SkeletonCard({required this.palette});

  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.cardSurface,
        borderRadius: BorderRadius.circular(GlassRadii.card),
        border: Border.all(color: palette.hairlineBorder, width: 0.8),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(GlassRadii.card - 1.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ColoredBox(color: palette.cardInsetSurface),
            ),
          ],
        ),
      ),
    );
  }
}

/// Breadcrumb, title, status line and Type / Modified chips.
class _PaneHeader extends StatelessWidget {
  const _PaneHeader({required this.controller});

  final GalleryController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final crumbs = c.breadcrumbs;
    final sync = c.syncStatus;
    return MainPaneHeader(
      breadcrumb: <BreadcrumbSegment>[
        for (final (i, crumb) in crumbs.indexed)
          BreadcrumbSegment(
            crumb.name,
            onTap: i == crumbs.length - 1 || crumb.id.isEmpty
                ? null
                : () => c.navigateToFolder(crumb.id),
          ),
      ],
      title: crumbs.isNotEmpty
          ? crumbs.last.name
          : scopeDisplayName(c.query.scope),
      itemCount: c.subfolders.length + (c.queryResult?.total ?? 0),
      status: sync.running && !sync.quiet
          ? HeaderSyncStatus.syncing
          : sync.errorKind == SyncErrorKind.networkOffline
          ? HeaderSyncStatus.offline
          : HeaderSyncStatus.synced,
      lastSynced: DateTime.tryParse(c.stats?.lastSync ?? '')?.toLocal(),
      pendingChanges: c.pendingIds.length,
      type: HeaderTypeFilter.values.byName(c.kindFilter.name),
      modified: c.modifiedFilter,
      onTypeChanged: (t) =>
          c.setKindFilter(FileKindFilter.values.byName(t.name)),
      onModifiedChanged: c.setModifiedFilter,
    );
  }
}

/// An upload in flight in the folder shown, until its synced row lands.
class _UploadPlaceholderRow extends StatelessWidget {
  const _UploadPlaceholderRow({
    super.key,
    required this.name,
    required this.isFolder,
    required this.progress,
    required this.height,
    required this.palette,
  });

  final String name;
  final bool isFolder;
  final double? progress;
  final double height;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final pct = progress == null ? '' : ' ${(progress! * 100).round()}%';
    return SizedBox(
      height: height,
      child: Row(
        children: <Widget>[
          Icon(
            isFolder ? Icons.drive_folder_upload_rounded : Icons.upload_rounded,
            size: 16,
            color: palette.accent,
          ),
          const SizedBox(width: GlassSpace.lg),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: GlassType.body,
                color: palette.textSecondary,
              ),
            ),
          ),
          Text(
            'Uploading$pct',
            style: TextStyle(
              fontSize: GlassType.callout,
              color: palette.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}

/// Loads current thumbnail score and wires [CustomThumbnailSheet] to
/// [GalleryController].
class _CustomThumbnailSheetHost extends StatefulWidget {
  const _CustomThumbnailSheetHost({
    required this.controller,
    required this.hostBridge,
    required this.file,
    required this.onClose,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final DriveFile file;
  final VoidCallback onClose;

  @override
  State<_CustomThumbnailSheetHost> createState() =>
      _CustomThumbnailSheetHostState();
}

class _CustomThumbnailSheetHostState extends State<_CustomThumbnailSheetHost> {
  ThumbnailScoreInfo? _scoreInfo;

  @override
  void initState() {
    super.initState();
    unawaited(_loadScore());
  }

  Future<void> _loadScore() async {
    final info = await widget.controller.getThumbnailScore(widget.file.id);
    if (!mounted || info == null) return;
    setState(() => _scoreInfo = info);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final file = widget.file;
    final info = _scoreInfo;
    return CustomThumbnailSheet(
      hostBridge: widget.hostBridge,
      file: file,
      thumbsDirPath: c.libraryService.thumbsDirPath,
      currentScore: info?.score ?? file.thumbScore,
      currentReason: info?.reason,
      isBadQuality: info?.isBad ?? ((file.thumbScore ?? 1.0) < 0.35),
      onSampleCandidates: () async {
        final raw = await c.extractThumbnailCandidates(file.id);
        if (raw.isEmpty) return const <ThumbnailCandidateFrame>[];
        double bestScore = -1.0;
        var bestIdx = 0;
        for (var i = 0; i < raw.length; i++) {
          final s = raw[i].score ?? 0.0;
          if (s > bestScore) {
            bestScore = s;
            bestIdx = i;
          }
        }
        return <ThumbnailCandidateFrame>[
          for (var i = 0; i < raw.length; i++)
            ThumbnailCandidateFrame(
              position: raw[i].position,
              timestampMs: raw[i].timestampMs,
              imagePath: raw[i].filePath,
              score: raw[i].score,
              isBest: i == bestIdx,
            ),
        ];
      },
      onExtractFrameAt: (ms) async {
        final candidate = await c.extractThumbnailAt(file.id, ms);
        return candidate?.filePath;
      },
      onPickCustomImage: c.pickCustomThumbnailImage,
      onScoreCurrent: () async {
        final res = await c.getThumbnailScore(file.id);
        if (res == null || res.score == null) return null;
        return (score: res.score!, isBad: res.isBad, reason: res.reason);
      },
      onApplyThumbnail: (path) =>
          c.setCustomThumbnail(file.id, sourceImagePath: path),
      onClose: widget.onClose,
    );
  }
}

/// Loads a file's people and link for [ShareSheet], and adds or removes
/// people through the controller.
class _ShareSheetHost extends StatefulWidget {
  const _ShareSheetHost({
    required this.controller,
    required this.hostBridge,
    required this.itemId,
    required this.onClose,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final String itemId;
  final VoidCallback onClose;

  @override
  State<_ShareSheetHost> createState() => _ShareSheetHostState();
}

class _ShareSheetHostState extends State<_ShareSheetHost> {
  List<DrivePermission> _people = const <DrivePermission>[];
  String? _link;
  bool _busy = true;

  static const _roles = <ShareRole, String>{
    ShareRole.viewer: 'reader',
    ShareRole.commenter: 'commenter',
    ShareRole.editor: 'writer',
  };

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final c = widget.controller;
    final people = await c.sharePermissions(widget.itemId);
    final link = await c.shareLink(widget.itemId);
    if (!mounted) return;
    setState(() {
      _people = people;
      _link = link;
      _busy = false;
    });
  }

  Future<void> _run(Future<bool> Function() change) async {
    setState(() => _busy = true);
    if (await change()) {
      await _load();
    } else if (mounted) {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final name =
        c.subfolders.where((f) => f.id == widget.itemId).firstOrNull?.name ??
        c.videos.where((f) => f.id == widget.itemId).firstOrNull?.name ??
        '';
    final link = _link;
    return ShareSheet(
      hostBridge: widget.hostBridge,
      itemName: name,
      busy: _busy,
      linkUrl: link,
      onCopyLink: link == null ? null : () => unawaited(c.copyShareLink(link)),
      people: <SharePerson>[
        for (final p in _people)
          if (!p.deleted)
            SharePerson(
              id: p.id,
              name: p.displayName ?? p.emailAddress ?? p.domain ?? p.type,
              email: p.emailAddress,
              role:
                  _roles.entries
                      .where((e) => e.value == p.role)
                      .firstOrNull
                      ?.key ??
                  ShareRole.editor,
              isOwner: p.role == 'owner',
            ),
      ],
      onAddPerson: (email, role, notify) => unawaited(
        _run(
          () => c.addSharePermission(
            widget.itemId,
            email: email,
            role: _roles[role]!,
            notify: notify,
          ),
        ),
      ),
      onRemove: (pid) =>
          unawaited(_run(() => c.removeSharePermission(widget.itemId, pid))),
      onClose: widget.onClose,
    );
  }
}

/// Actionable recovery banner for expired OAuth tokens, missing rclone config,
/// or offline/rate-limit sync failures.
class _RecoveryBanner extends StatelessWidget {
  const _RecoveryBanner({required this.controller, required this.palette});

  final GalleryController controller;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final sync = controller.syncStatus;
    final mount = controller.mountStatus;
    final isOauth = controller.hasOauthExpiredError;
    final missingConfig =
        sync.errorKind == SyncErrorKind.configMissing ||
        (mount != null &&
            (!mount.rcloneBinaryExists || !mount.rcloneConfigExists));
    final color = isOauth || missingConfig
        ? palette.statusAmber
        : palette.statusRed;

    final String title;
    final String detail;
    if (isOauth) {
      title = 'Google Drive OAuth Token Expired';
      detail =
          'Your Google OAuth refresh token expired. Re-authenticate with `${controller.oauthReconnectCommand}` and retry sync.';
    } else if (missingConfig) {
      title = 'rclone Configuration Needs Attention';
      detail = sync.error ?? 'Check that rclone and rclone.conf paths are configured correctly in Settings (⌘,).';
    } else if (sync.errorKind == SyncErrorKind.networkOffline) {
      title = 'Offline — Cannot Reach Google Drive';
      detail = sync.error ?? 'Your cached local thumbnails remain browsable. Retry sync once online.';
    } else {
      title = 'Library Sync Interrupted';
      detail = sync.error ?? sync.message;
    }

    return Container(
      key: Key(isOauth ? 'oauth_recovery_banner' : 'sync_recovery_banner'),
      padding: const EdgeInsets.all(GlassSpace.mdPlus),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(GlassRadii.card),
        border: Border.all(color: color.withValues(alpha: 0.42), width: 0.9),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            isOauth ? Icons.key_off_rounded : Icons.warning_amber_rounded,
            size: 18,
            color: color,
          ),
          const SizedBox(width: GlassSpace.smPlus),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: GlassType.body,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: GlassSpace.xs),
                Text(
                  detail,
                  style: TextStyle(
                    fontSize: GlassType.caption,
                    height: 1.35,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(height: GlassSpace.smPlus),
                Wrap(
                  spacing: GlassSpace.sm,
                  runSpacing: GlassSpace.xsPlus,
                  children: <Widget>[
                    if (isOauth) ...<Widget>[
                      GlassPill(
                        key: const Key('oauth_open_terminal_button'),
                        prominent: true,
                        icon: Icons.terminal_rounded,
                        label: 'Open Terminal',
                        onTap: () =>
                            unawaited(controller.openOauthRecoveryTerminal()),
                      ),
                      GlassPill(
                        key: const Key('oauth_copy_command_button'),
                        icon: Icons.content_copy_rounded,
                        label: 'Copy `${controller.oauthReconnectCommand}`',
                        onTap: () => unawaited(controller.copyOauthCommand()),
                      ),
                    ] else if (missingConfig) ...<Widget>[
                      GlassPill(
                        prominent: true,
                        icon: Icons.tune_rounded,
                        label: 'Open Settings',
                        onTap: controller.openSettings,
                      ),
                    ],
                    GlassPill(
                      icon: Icons.sync_rounded,
                      label: 'Retry Sync',
                      onTap: () =>
                          unawaited(controller.triggerSync(retryFailed: true)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: controller.dismissSyncRecoveryBanner,
            icon: Icon(
              Icons.close_rounded,
              size: 15,
              color: palette.textTertiary,
            ),
          ),
        ],
      ),
    );
  }
}

class _GridSectionHeader extends StatelessWidget {
  const _GridSectionHeader({
    required this.title,
    required this.count,
    required this.palette,
    this.isLoading = false,
    this.trailing,
  });

  final String title;
  final int count;
  final DriveGlassPalette palette;
  final bool isLoading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.lgPlus,
        GlassSpace.xxs,
        GlassSpace.lgPlus,
        GlassSpace.md,
      ),
      child: Row(
        children: <Widget>[
          Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: GlassType.caption,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.7,
              color: palette.textTertiary,
            ),
          ),
          const SizedBox(width: GlassSpace.sm),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: GlassSpace.sm,
              vertical: GlassSpace.xxs,
            ),
            decoration: BoxDecoration(
              color: palette.controlSurface,
              borderRadius: BorderRadius.circular(GlassRadii.pill),
            ),
            child: Text(
              formatIntWithCommas(count),
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontSize: GlassType.caption,
                fontWeight: FontWeight.w500,
                color: palette.textSecondary,
              ),
            ),
          ),
          if (isLoading) ...<Widget>[
            const SizedBox(width: GlassSpace.sm),
            const SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(strokeWidth: 1.6),
            ),
          ],
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }
}

class _FilterChipPill extends StatelessWidget {
  const _FilterChipPill({
    required this.label,
    required this.palette,
    required this.onClear,
  });

  final String label;
  final DriveGlassPalette palette;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.smPlus,
        GlassSpace.xs,
        GlassSpace.xsPlus,
        GlassSpace.xs,
      ),
      decoration: BoxDecoration(
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(color: palette.accentBorder, width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            style: TextStyle(
              fontSize: GlassType.caption,
              fontWeight: FontWeight.w500,
              color: palette.textPrimary,
            ),
          ),
          const SizedBox(width: GlassSpace.xsPlus),
          GlassPressable(
            onTap: onClear,
            builder: (context, _, _) =>
                Icon(Icons.cancel_rounded, size: 15, color: palette.accent),
          ),
        ],
      ),
    );
  }
}

class _EmptyGalleryState extends StatelessWidget {
  const _EmptyGalleryState({
    required this.controller,
    required this.palette,
    required this.onClearSearch,
  });

  final GalleryController controller;
  final DriveGlassPalette palette;
  final VoidCallback onClearSearch;

  @override
  Widget build(BuildContext context) {
    final hasSearch = controller.query.searchQuery.isNotEmpty;
    final scope = controller.query.scope;
    final isAtMyDriveRoot =
        scope == LibraryScope.myDrive && controller.query.folderId.isEmpty;
    final canEnableRecursive =
        scope == LibraryScope.myDrive && !controller.query.recursive;

    final IconData icon;
    final String title;
    final String subtitle;

    if (hasSearch) {
      icon = Icons.search_off_rounded;
      title = 'No matching videos';
      subtitle = 'No videos match "${controller.query.searchQuery}".';
    } else if (scope == LibraryScope.recentlyWatched) {
      icon = Icons.history_rounded;
      title = 'Nothing watched yet';
      subtitle = 'Videos you play in IINA will appear here automatically.';
    } else if (scope == LibraryScope.sharedWebOnly) {
      icon = Icons.people_outline_rounded;
      title = 'No shared web-only videos';
      subtitle = 'Shared videos outside My Drive will appear here.';
    } else {
      icon = Icons.movie_creation_outlined;
      title = 'No videos in this folder';
      subtitle = 'Try enabling Include Subfolders or running Incremental Sync.';
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Padding(
          padding: const EdgeInsets.all(GlassSpace.xxl),
          child: Column(
            key: const Key('empty_gallery_state'),
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      palette.controlHoverSurface,
                      palette.controlSurface,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(GlassRadii.panel),
                  border: Border.all(color: palette.strongHairline, width: 0.8),
                ),
                child: Icon(icon, size: 28, color: palette.textSecondary),
              ),
              const SizedBox(height: GlassSpace.lg),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: DriveGlassTheme.displayFont,
                  fontSize: GlassType.headline,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.25,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: GlassSpace.xsPlus),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: GlassType.body,
                  height: 1.4,
                  color: palette.textSecondary,
                ),
              ),
              const SizedBox(height: GlassSpace.lgPlus),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: GlassSpace.smPlus,
                runSpacing: GlassSpace.sm,
                children: <Widget>[
                  if (hasSearch)
                    GlassPill(
                      key: const Key('empty_clear_search_button'),
                      prominent: true,
                      icon: Icons.close_rounded,
                      label: 'Clear Search',
                      onTap: onClearSearch,
                    ),
                  if (canEnableRecursive && !hasSearch)
                    GlassPill(
                      prominent: true,
                      icon: Icons.layers_rounded,
                      label: 'Include Subfolders',
                      onTap: () => controller.setRecursive(true),
                    ),
                  if (!isAtMyDriveRoot)
                    GlassPill(
                      key: const Key('empty_browse_mydrive_button'),
                      icon: Icons.folder_rounded,
                      label: 'Browse My Drive',
                      onTap: () {
                        if (hasSearch) onClearSearch();
                        controller.selectScope(LibraryScope.myDrive);
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModalScrim extends StatelessWidget {
  const _ModalScrim({super.key, required this.onDismiss, required this.child});

  final VoidCallback onDismiss;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: GestureDetector(
            key: const Key('modal_scrim'),
            behavior: HitTestBehavior.opaque,
            onTap: onDismiss,
            child: ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: const ColoredBox(color: GlassMedia.scrimSoft),
              ),
            ),
          ),
        ),
        Center(
          child: Padding(
            padding: const EdgeInsets.all(GlassSpace.xl),
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.94, end: 1.0),
              duration: GlassMotion.slow,
              curve: GlassMotion.spring,
              builder: (context, scale, modalChild) {
                return Transform.scale(scale: scale, child: modalChild);
              },
              child: child,
            ),
          ),
        ),
      ],
    );
  }
}

class _ToastStack extends StatelessWidget {
  const _ToastStack({
    required this.toasts,
    required this.palette,
    required this.onDismiss,
    required this.onAction,
  });

  final List<GalleryToast> toasts;
  final DriveGlassPalette palette;
  final ValueChanged<int> onDismiss;
  final ValueChanged<int> onAction;

  @override
  Widget build(BuildContext context) {
    if (toasts.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final toast in toasts)
          Padding(
            padding: const EdgeInsets.only(top: GlassSpace.xsPlus),
            child: GestureDetector(
              onTap: () => onDismiss(toast.id),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 380),
                padding: const EdgeInsets.symmetric(
                  horizontal: GlassSpace.md,
                  vertical: GlassSpace.smPlus,
                ),
                decoration: BoxDecoration(
                  color: palette.overlaySurface,
                  borderRadius: BorderRadius.circular(GlassRadii.control),
                  border: Border.all(
                    color: toast.isError
                        ? palette.statusRed.withValues(alpha: 0.75)
                        : GlassMedia.hairline,
                  ),
                  boxShadow: GlassElevation.floating,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      toast.isError
                          ? Icons.error_rounded
                          : Icons.check_circle_rounded,
                      size: 15,
                      color: toast.isError
                          ? palette.statusRed
                          : palette.statusGreen,
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    Flexible(
                      child: Text(
                        toast.message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: GlassType.callout,
                          color: GlassMedia.onMedia,
                        ),
                      ),
                    ),
                    if (toast.actionLabel != null) ...<Widget>[
                      const SizedBox(width: GlassSpace.md),
                      GlassPressable(
                        key: Key('toast_action_${toast.id}'),
                        onTap: () => onAction(toast.id),
                        builder: (context, _, _) => Text(
                          toast.actionLabel!,
                          style: TextStyle(
                            fontSize: GlassType.callout,
                            fontWeight: FontWeight.w600,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
