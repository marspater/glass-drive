import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../data/smart_folder_rules.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'drive_prism_emblem.dart';
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'motion_scope.dart';
import 'subfolder_card.dart' show FolderMenuSpec, showFolderContextMenu;

/// Left translucent Liquid Glass sidebar (`GlassVariant.sidebar`).
///
/// Uses 52pt top clearance aligned with the concentrically inset macOS traffic
/// lights (~22pt left inset), draggable window header, Display P3 triangle prism
/// emblem, smart scopes, smooth animated collapsible folder tree with a single
/// [GlassOverlayScrollbar], draggable right-edge resize handle persisted via
/// [GalleryController.sidebarWidth], bottom mount-status pill + Settings
/// trigger (`⌘,`), and comprehensive VoiceOver / keyboard-only navigation.
class GlassSidebar extends StatefulWidget {
  const GlassSidebar({
    super.key,
    required this.controller,
    required this.hostBridge,
    this.onCreateSmartFolder,
    this.onEditSmartFolder,
    this.maxWidth,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final VoidCallback? onCreateSmartFolder;
  final ValueChanged<SmartFolder>? onEditSmartFolder;

  /// Optional upper bound clamped by the shell on narrow windows so sidebar
  /// and preview panel never starve the main workspace.
  final double? maxWidth;

  static const double width = 264.0;
  static const double trafficLightTopClearance = 52.0;

  @override
  State<GlassSidebar> createState() => _GlassSidebarState();
}

class _GlassSidebarState extends State<GlassSidebar> {
  final ScrollController _folderScrollController = ScrollController();

  @override
  void dispose() {
    _folderScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final hostBridge = widget.hostBridge;
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    final tree = controller.folderTree;
    final stats = controller.stats;
    final mount = controller.mountStatus;
    final rootFolders = tree?.folders ?? const <DriveFolder>[];
    final expandedFolderIds = controller.expandedFolderIds;

    final totalMyDrive = tree?.totalMyDrive ?? stats?.myDriveVideos ?? 0;
    final totalShared = tree?.totalShared ?? stats?.sharedOnlyVideos ?? 0;
    final totalAll = stats?.totalVideos ?? (totalMyDrive + totalShared);
    final totalRecent = tree?.totalRecent ?? 0;
    final cap = widget.maxWidth;
    final sidebarWidth = cap == null
        ? controller.sidebarWidth
        : math.min(controller.sidebarWidth, cap);
    final smartFolders = controller.smartFolders;
    final inBrowser = controller.activeSection == WorkspaceSection.browser;
    final dupGroupsCount = controller.duplicateScan?.groups.length;

    return Semantics(
      container: true,
      label: 'Sidebar navigation',
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            GlassSpace.windowInset,
            GlassSpace.windowInset,
            0,
            GlassSpace.windowInset,
          ),
          child: SizedBox(
            key: const Key('glass_sidebar_container'),
            width: sidebarWidth,
            child: Stack(
              children: <Widget>[
                GlassSurface(
                  hostBridge: hostBridge,
                  variant: GlassVariant.sidebar,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      // Draggable traffic-light safe header region (~52pt clearance).
                      GestureDetector(
                        key: const Key('sidebar_drag_region'),
                        behavior: HitTestBehavior.translucent,
                        onPanStart: (_) =>
                            unawaited(hostBridge.performWindowDrag()),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            const SizedBox(
                              key: Key('sidebar_traffic_light_spacer'),
                              height: GlassSidebar.trafficLightTopClearance,
                            ),
                            _BrandHeader(
                              palette: palette,
                              totalVideos: totalAll,
                              isSyncing: controller.syncStatus.running,
                              onCollapse: controller.toggleSidebarCollapsed,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: GlassSpace.sm),
                      // The footer keeps its height and stays pinned; when
                      // large text leaves no room it scrolls in place
                      // instead of overflowing the sidebar.
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, space) => Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Expanded(
                                child: GlassOverlayScrollbar(
                                  key: const Key('sidebar_overlay_scrollbar'),
                                  controller: _folderScrollController,
                                  padding: const EdgeInsets.only(
                                    top: GlassSpace.xs,
                                    bottom: GlassSpace.sm,
                                    right: GlassSpace.xs,
                                  ),
                                  child: ListView(
                                    key: const Key('sidebar_folder_tree'),
                                    controller: _folderScrollController,
                                    padding: const EdgeInsets.fromLTRB(
                                      GlassSpace.smPlus,
                                      0,
                                      GlassSpace.md,
                                      GlassSpace.md,
                                    ),
                                    children: <Widget>[
                                      _SectionLabel(
                                        label: 'LIBRARY',
                                        palette: palette,
                                      ),
                                      const SizedBox(height: GlassSpace.xs),
                                      for (final (i, scope)
                                          in sidebarScopes.indexed)
                                        _ScopeTile(
                                          key: Key('scope_${scope.name}'),
                                          icon: scopeIcon(scope),
                                          label: scopeDisplayName(scope),
                                          count: switch (scope) {
                                            LibraryScope.myDrive =>
                                              totalMyDrive,
                                            LibraryScope.allVideos => totalAll,
                                            LibraryScope.recentlyWatched =>
                                              totalRecent,
                                            LibraryScope.sharedWebOnly =>
                                              totalShared,
                                            _ => null,
                                          },
                                          shortcutHint: '⌃⌘${i + 1}',
                                          selected:
                                              inBrowser &&
                                              controller
                                                      .selectedSmartFolderId ==
                                                  null &&
                                              controller.query.scope == scope &&
                                              ((scope != LibraryScope.myDrive &&
                                                      scope !=
                                                          LibraryScope
                                                              .allFiles) ||
                                                  controller
                                                      .query
                                                      .folderId
                                                      .isEmpty),
                                          palette: palette,
                                          onTap: () =>
                                              controller.selectScope(scope),
                                        ),
                                      const SizedBox(height: GlassSpace.smPlus),
                                      _CollapsibleSectionHeader(
                                        toggleKey: const Key(
                                          'sidebar_storage_section_toggle',
                                        ),
                                        label: 'STORAGE',
                                        collapsed:
                                            controller.storageSectionCollapsed,
                                        palette: palette,
                                        onToggle: controller
                                            .toggleStorageSectionCollapsed,
                                      ),
                                      ClipRect(
                                        child: AnimatedSize(
                                          duration: reduced
                                              ? Duration.zero
                                              : GlassMotion.base,
                                          curve: GlassMotion.standard,
                                          alignment: Alignment.topCenter,
                                          child:
                                              controller.storageSectionCollapsed
                                              ? const SizedBox.shrink()
                                              : Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                        top: GlassSpace.xxs,
                                                      ),
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .stretch,
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: <Widget>[
                                                      _ScopeTile(
                                                        key: const Key(
                                                          'nav_duplicates',
                                                        ),
                                                        icon: Icons
                                                            .copy_all_rounded,
                                                        label: 'Duplicates',
                                                        count: dupGroupsCount,
                                                        shortcutHint:
                                                            'Duplicates',
                                                        selected:
                                                            controller
                                                                .activeSection ==
                                                            WorkspaceSection
                                                                .duplicates,
                                                        palette: palette,
                                                        onTap: () => controller
                                                            .selectWorkspaceSection(
                                                              WorkspaceSection
                                                                  .duplicates,
                                                            ),
                                                      ),
                                                      _ScopeTile(
                                                        key: const Key(
                                                          'nav_analytics',
                                                        ),
                                                        icon: Icons
                                                            .pie_chart_outline_rounded,
                                                        label: 'Analytics',
                                                        count: null,
                                                        shortcutHint:
                                                            'Storage Analytics',
                                                        selected:
                                                            controller
                                                                .activeSection ==
                                                            WorkspaceSection
                                                                .analytics,
                                                        palette: palette,
                                                        onTap: () => controller
                                                            .selectWorkspaceSection(
                                                              WorkspaceSection
                                                                  .analytics,
                                                            ),
                                                      ),
                                                      _ScopeTile(
                                                        key: const Key(
                                                          'nav_cleanup',
                                                        ),
                                                        icon: Icons
                                                            .cleaning_services_rounded,
                                                        label: 'Cleanup',
                                                        count: null,
                                                        shortcutHint:
                                                            'Smart Cleanup',
                                                        selected:
                                                            controller
                                                                .activeSection ==
                                                            WorkspaceSection
                                                                .cleanup,
                                                        palette: palette,
                                                        onTap: () => controller
                                                            .selectWorkspaceSection(
                                                              WorkspaceSection
                                                                  .cleanup,
                                                            ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                        ),
                                      ),
                                      const SizedBox(height: GlassSpace.smPlus),
                                      _CollapsibleSectionHeader(
                                        toggleKey: const Key(
                                          'sidebar_smart_folders_toggle',
                                        ),
                                        label: 'SMART FOLDERS',
                                        collapsed:
                                            controller.smartFoldersCollapsed,
                                        palette: palette,
                                        onToggle: controller
                                            .toggleSmartFoldersCollapsed,
                                        trailing: GlassPressable(
                                          key: const Key(
                                            'sidebar_add_smart_folder_button',
                                          ),
                                          semanticLabel: 'New Smart Folder',
                                          excludeChildSemantics: true,
                                          tooltip: 'New Smart Folder',
                                          borderRadius: GlassRadii.badge,
                                          pressScale: 0.9,
                                          onTap: widget.onCreateSmartFolder,
                                          builder: (context, hovered, _) =>
                                              AnimatedContainer(
                                                duration: reduced
                                                    ? Duration.zero
                                                    : GlassMotion.fast,
                                                width:
                                                    GlassControl.minHitTarget,
                                                height:
                                                    GlassControl.minHitTarget,
                                                decoration: BoxDecoration(
                                                  color: hovered
                                                      ? palette
                                                            .controlHoverSurface
                                                      : Colors.transparent,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        GlassRadii.badge,
                                                      ),
                                                ),
                                                child: Icon(
                                                  Icons.add_rounded,
                                                  size: GlassControl.iconSmall,
                                                  color: hovered
                                                      ? palette.accentText
                                                      : palette.textTertiary,
                                                ),
                                              ),
                                        ),
                                      ),
                                      ClipRect(
                                        child: AnimatedSize(
                                          duration: reduced
                                              ? Duration.zero
                                              : GlassMotion.base,
                                          curve: GlassMotion.standard,
                                          alignment: Alignment.topCenter,
                                          child:
                                              controller.smartFoldersCollapsed
                                              ? const SizedBox.shrink()
                                              : Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                        top: GlassSpace.xxs,
                                                      ),
                                                  child: smartFolders.isEmpty
                                                      ? Padding(
                                                          padding:
                                                              const EdgeInsets.fromLTRB(
                                                                GlassSpace.sm,
                                                                GlassSpace.xxs,
                                                                GlassSpace.sm,
                                                                GlassSpace.xs,
                                                              ),
                                                          child: Text(
                                                            'No smart folders yet',
                                                            style: GlassText.caption(
                                                              color: palette
                                                                  .textTertiary,
                                                            ),
                                                          ),
                                                        )
                                                      : Column(
                                                          crossAxisAlignment:
                                                              CrossAxisAlignment
                                                                  .stretch,
                                                          mainAxisSize:
                                                              MainAxisSize.min,
                                                          children: <Widget>[
                                                            for (final sf
                                                                in smartFolders)
                                                              _SmartFolderTile(
                                                                key: Key(
                                                                  'smart_folder_tile_${sf.id}',
                                                                ),
                                                                folder: sf,
                                                                selected:
                                                                    inBrowser &&
                                                                    controller
                                                                            .selectedSmartFolderId ==
                                                                        sf.id,
                                                                palette:
                                                                    palette,
                                                                hostBridge:
                                                                    hostBridge,
                                                                onTap: () =>
                                                                    controller
                                                                        .selectSmartFolder(
                                                                          sf,
                                                                        ),
                                                                onEdit:
                                                                    widget.onEditSmartFolder !=
                                                                        null
                                                                    ? () =>
                                                                          widget
                                                                              .onEditSmartFolder!(
                                                                            sf,
                                                                          )
                                                                    : null,
                                                                onDelete:
                                                                    sf.id !=
                                                                        null
                                                                    ? () => unawaited(
                                                                        controller.deleteSmartFolder(
                                                                          sf.id!,
                                                                        ),
                                                                      )
                                                                    : null,
                                                              ),
                                                          ],
                                                        ),
                                                ),
                                        ),
                                      ),
                                      const SizedBox(height: GlassSpace.md),
                                      _SectionLabel(
                                        label: 'FOLDERS',
                                        palette: palette,
                                      ),
                                      const SizedBox(height: GlassSpace.xs),
                                      if (rootFolders.isEmpty)
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            GlassSpace.sm,
                                            GlassSpace.xxs,
                                            GlassSpace.sm,
                                            GlassSpace.xs,
                                          ),
                                          child: Text(
                                            controller.isInitializing
                                                ? 'Loading folders…'
                                                : 'No folders indexed',
                                            style: GlassText.caption(
                                              color: palette.textTertiary,
                                            ),
                                          ),
                                        )
                                      else
                                        for (final folder in rootFolders)
                                          _FolderTreeBranch(
                                            folder: folder,
                                            depth: 0,
                                            controller: controller,
                                            hostBridge: hostBridge,
                                            expandedIds: expandedFolderIds,
                                            palette: palette,
                                          ),
                                    ],
                                  ),
                                ),
                              ),
                              ConstrainedBox(
                                // The folder list keeps a usable minimum,
                                // at most half the space.
                                constraints: BoxConstraints(
                                  maxHeight:
                                      space.maxHeight -
                                      math.min(
                                        GlassControl.sidebarListMinHeight,
                                        space.maxHeight / 2,
                                      ),
                                ),
                                child: SingleChildScrollView(
                                  key: const Key('sidebar_footer_scroll'),
                                  child: _SidebarFooter(
                                    palette: palette,
                                    mountStatus: mount,
                                    stats: stats,
                                    quota: controller.driveQuota,
                                    storageCollapsed:
                                        controller.storageCollapsed,
                                    onToggleStorage:
                                        controller.toggleStorageCollapsed,
                                    onOpenAnalytics: () =>
                                        controller.selectWorkspaceSection(
                                          WorkspaceSection.analytics,
                                        ),
                                    onOpenSettings: controller.openSettings,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Right-edge resizable splitter handle.
                Positioned(
                  top: GlassRadii.panel,
                  bottom: GlassRadii.panel,
                  right: 0,
                  width: GlassControl.resizeHandleWidth,
                  child: _SidebarResizeHandle(
                    palette: palette,
                    currentWidth: sidebarWidth,
                    onResizeDelta: (delta) =>
                        controller.setSidebarWidth(sidebarWidth + delta),
                    onResetWidth: () =>
                        controller.setSidebarWidth(GlassSidebar.width),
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

class _SidebarResizeHandle extends StatefulWidget {
  const _SidebarResizeHandle({
    required this.palette,
    required this.currentWidth,
    required this.onResizeDelta,
    required this.onResetWidth,
  });

  final DriveGlassPalette palette;
  final double currentWidth;
  final ValueChanged<double> onResizeDelta;
  final VoidCallback onResetWidth;

  @override
  State<_SidebarResizeHandle> createState() => _SidebarResizeHandleState();
}

class _SidebarResizeHandleState extends State<_SidebarResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;
  bool _focused = false;
  double _dragStartWidth = 0;
  double _dragDx = 0;

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onResizeDelta(GlassControl.resizeKeyStep);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onResizeDelta(-GlassControl.resizeKeyStep);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final active = _hovered || _dragging || _focused;
    final currentPx = widget.currentWidth.round();
    final increasedPx =
        (widget.currentWidth + GlassControl.resizeAccessibilityStep)
            .clamp(
              GalleryController.minSidebarWidth,
              GalleryController.maxSidebarWidth,
            )
            .round();
    final decreasedPx =
        (widget.currentWidth - GlassControl.resizeAccessibilityStep)
            .clamp(
              GalleryController.minSidebarWidth,
              GalleryController.maxSidebarWidth,
            )
            .round();
    return Semantics(
      slider: true,
      label: 'Resize sidebar width',
      value: '$currentPx pixels',
      increasedValue: '$increasedPx pixels',
      decreasedValue: '$decreasedPx pixels',
      hint: 'Drag horizontally or press Left and Right Arrow keys to resize',
      onIncrease: () =>
          widget.onResizeDelta(GlassControl.resizeAccessibilityStep),
      onDecrease: () =>
          widget.onResizeDelta(-GlassControl.resizeAccessibilityStep),
      child: Focus(
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: const Key('sidebar_resize_handle'),
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) => setState(() {
              _dragging = true;
              _dragStartWidth = widget.currentWidth;
              _dragDx = 0;
            }),
            // Total drag from the start width: the width shown can lag a
            // rebuild behind fast updates, and tiny steps would be dropped.
            onHorizontalDragUpdate: (details) {
              _dragDx += details.delta.dx;
              widget.onResizeDelta(
                _dragStartWidth + _dragDx - widget.currentWidth,
              );
            },
            onHorizontalDragEnd: (_) => setState(() => _dragging = false),
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            onDoubleTap: widget.onResetWidth,
            child: Align(
              alignment: Alignment.centerRight,
              child: AnimatedContainer(
                duration: reduced ? Duration.zero : GlassMotion.fast,
                width: _dragging || _focused
                    ? GlassControl.resizeGripActive
                    : GlassControl.resizeGrip,
                height: active ? GlassControl.resizeGripLength : 0.0,
                margin: const EdgeInsets.only(right: GlassSpace.xxs),
                decoration: BoxDecoration(
                  color: _dragging || _focused
                      ? widget.palette.accent
                      : widget.palette.strongHairline,
                  borderRadius: BorderRadius.circular(GlassRadii.pill),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FolderTreeBranch extends StatelessWidget {
  const _FolderTreeBranch({
    required this.folder,
    required this.depth,
    required this.controller,
    required this.hostBridge,
    required this.expandedIds,
    required this.palette,
  });

  final DriveFolder folder;
  final int depth;
  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  /// Read once per sidebar build; the getter copies the set on every call.
  final Set<String> expandedIds;
  final DriveGlassPalette palette;

  String _mountedPath() {
    final base =
        controller.mountStatus?.mountDir ??
        controller.libraryService.mountDirPath;
    if (folder.relPath.isEmpty) return base;
    return p.join(base, folder.relPath);
  }

  SubfolderCard _asSubfolderCard() => SubfolderCard(
    id: folder.id,
    name: folder.name,
    relPath: folder.relPath,
    videoCount: folder.totalCount,
  );

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final expanded = expandedIds.contains(folder.id);
    final selected =
        controller.activeSection == WorkspaceSection.browser &&
        (controller.query.scope == LibraryScope.myDrive ||
            controller.query.scope == LibraryScope.allFiles) &&
        controller.query.folderId == folder.id;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _FolderTreeRow(
          key: Key('folder_row_${folder.id}'),
          folder: folder,
          depth: depth,
          expanded: expanded,
          selected: selected,
          palette: palette,
          onToggleExpand: () => controller.toggleFolderExpanded(folder.id),
          onSelect: () => controller.navigateToFolder(folder.id),
          onContextMenu: (pos, isMounted) {
            final folderPath = _mountedPath();
            final card = _asSubfolderCard();
            unawaited(
              showFolderContextMenu(
                FolderMenuSpec(
                  folder: card,
                  hostBridge: hostBridge,
                  onOpen: () => controller.navigateToFolder(folder.id),
                  onOpenInNewTab: () =>
                      controller.openFolderInNewTab(folder.id),
                  onGetInfo: () => controller.openFolderInspector(card),
                  onRevealInFinder: () =>
                      unawaited(hostBridge.revealInFinder(folderPath)),
                  onCopyPath: () {
                    unawaited(hostBridge.copyToClipboard(folderPath));
                    controller.showToast('Copied folder path to clipboard');
                  },
                  onOpenInDriveWeb: () => unawaited(
                    hostBridge.openUrl(
                      'https://drive.google.com/drive/folders/${folder.id}',
                    ),
                  ),
                  onTrash: controller.fileOps == null
                      ? null
                      : () => unawaited(
                          controller.trashItems(<String>[folder.id]),
                        ),
                ),
                pos,
                isMounted: isMounted,
              ),
            );
          },
        ),
        if (folder.children.isNotEmpty)
          ClipRect(
            child: AnimatedSize(
              duration: reduced ? Duration.zero : GlassMotion.base,
              curve: GlassMotion.standard,
              alignment: Alignment.topCenter,
              child: expanded
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        for (final child in folder.children)
                          _FolderTreeBranch(
                            folder: child,
                            depth: depth + 1,
                            controller: controller,
                            hostBridge: hostBridge,
                            expandedIds: expandedIds,
                            palette: palette,
                          ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ),
      ],
    );
  }
}

class _BrandHeader extends StatelessWidget {
  const _BrandHeader({
    required this.palette,
    required this.totalVideos,
    required this.isSyncing,
    required this.onCollapse,
  });

  final DriveGlassPalette palette;
  final int totalVideos;
  final bool isSyncing;
  final VoidCallback onCollapse;

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final subtitle = isSyncing
        ? 'Syncing library…'
        : '${formatIntWithCommas(totalVideos)} videos';

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.mdPlus,
        0,
        GlassSpace.smPlus,
        GlassSpace.xsPlus,
      ),
      child: Row(
        children: <Widget>[
          const ExcludeSemantics(
            child: DrivePrismEmblem(key: Key('sidebar_prism_emblem')),
          ),
          const SizedBox(width: GlassSpace.smPlus),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(
                    'Glass Drive',
                    style: GlassText.title(color: palette.textPrimary),
                  ),
                ),
                // One live node outside the cross-fade (A11Y-09).
                Semantics(
                  liveRegion: true,
                  label: subtitle,
                  excludeSemantics: true,
                  child: AnimatedSwitcher(
                    duration: reduced ? Duration.zero : GlassMotion.base,
                    switchInCurve: GlassMotion.standard,
                    switchOutCurve: GlassMotion.exit,
                    child: Align(
                      key: ValueKey<String>(subtitle),
                      alignment: Alignment.centerLeft,
                      child: Text(
                        subtitle,
                        style: GlassText.caption(
                          color: isSyncing
                              ? palette.accentText
                              : palette.textSecondary,
                          tabular: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          GlassPressable(
            key: const Key('sidebar_collapse_button'),
            semanticLabel: 'Hide Sidebar',
            semanticHint: 'Shortcut Option Command S',
            excludeChildSemantics: true,
            tooltip: 'Hide Sidebar (⌥⌘S)',
            borderRadius: GlassRadii.small,
            pressScale: 0.92,
            onTap: onCollapse,
            builder: (context, hovered, _) => AnimatedContainer(
              duration: reduced ? Duration.zero : GlassMotion.fast,
              width: GlassControl.minIconTarget,
              height: GlassControl.minIconTarget,
              decoration: BoxDecoration(
                color: hovered
                    ? palette.controlHoverSurface
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(GlassRadii.small),
              ),
              child: Icon(
                Icons.keyboard_double_arrow_left_rounded,
                size: GlassControl.iconLarge,
                color: hovered ? palette.textPrimary : palette.textTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SmartFolderTile extends StatefulWidget {
  const _SmartFolderTile({
    super.key,
    required this.folder,
    required this.selected,
    required this.palette,
    required this.hostBridge,
    required this.onTap,
    this.onEdit,
    this.onDelete,
  });

  final SmartFolder folder;
  final bool selected;
  final DriveGlassPalette palette;
  final HostPlatformBridge hostBridge;
  final VoidCallback onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  State<_SmartFolderTile> createState() => _SmartFolderTileState();
}

class _SmartFolderTileState extends State<_SmartFolderTile> {
  bool _hovered = false;
  bool _focused = false;

  Future<void> _showContextMenu(Offset position) async {
    final items = <NativeMenuEntry>[
      if (widget.onEdit != null)
        const NativeMenuEntry(id: 'edit', title: 'Edit Smart Folder…'),
      if (widget.onDelete != null)
        const NativeMenuEntry(id: 'delete', title: 'Delete Smart Folder'),
    ];
    if (items.isEmpty) return;
    final action = await widget.hostBridge.showNativeContextMenu(
      position: position,
      items: items,
    );
    if (action == 'edit') {
      widget.onEdit?.call();
    } else if (action == 'delete') {
      widget.onDelete?.call();
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.space) {
      widget.onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final reduced = MotionScope.isReduced(context);
    final selected = widget.selected;
    final bgColor = selected
        ? palette.accentSoft
        : (_hovered ? palette.controlSurface : Colors.transparent);

    return Semantics(
      button: true,
      selected: selected,
      focused: _focused,
      label: 'Smart Folder ${widget.folder.name}',
      onTap: widget.onTap,
      child: Focus(
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onSecondaryTapDown: (d) =>
                unawaited(_showContextMenu(d.globalPosition)),
            child: CustomPaint(
              foregroundPainter:
                  _focused &&
                      FocusManager.instance.highlightMode ==
                          FocusHighlightMode.traditional
                  ? GlassFocusRingPainter(
                      accent: palette.accent,
                      contrastHalo: palette.focusHalo(
                        highContrast:
                            MediaQuery.maybeHighContrastOf(context) ?? false,
                      ),
                      borderRadius: GlassRadii.control,
                    )
                  : null,
              child: AnimatedContainer(
                duration: reduced ? Duration.zero : GlassMotion.fast,
                curve: GlassMotion.standard,
                constraints: const BoxConstraints(
                  minHeight: GlassControl.height,
                ),
                margin: const EdgeInsets.symmetric(vertical: GlassSpace.xxs),
                padding: const EdgeInsets.symmetric(
                  horizontal: GlassSpace.smPlus,
                  vertical: GlassSpace.xs,
                ),
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(GlassRadii.control),
                  border: Border.all(
                    color: selected
                        ? palette.accentBorder
                        : (_hovered
                              ? palette.hairlineBorder
                              : Colors.transparent),
                    width: GlassControl.hairlineOf(context),
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    ExcludeSemantics(
                      child: Icon(
                        Icons.auto_awesome_rounded,
                        size: GlassControl.iconBody,
                        color: selected
                            ? palette.accentText
                            : (_hovered
                                  ? palette.textPrimary
                                  : palette.textSecondary),
                      ),
                    ),
                    const SizedBox(width: GlassSpace.smPlus),
                    Expanded(
                      child: ExcludeSemantics(
                        child: Text(
                          widget.folder.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GlassText.body(
                            weight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    // _focused covers a descendant, so Tab can reach the button.
                    if (widget.onEdit != null &&
                        (_hovered || selected || _focused))
                      GlassPill(
                        key: Key('smart_folder_edit_${widget.folder.id}'),
                        icon: Icons.edit_outlined,
                        chip: true,
                        borderless: true,
                        action: true,
                        tooltip: 'Edit ${widget.folder.name}',
                        onTap: widget.onEdit,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.label, required this.palette});

  final String label;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: GlassSpace.sm),
        child: Text(
          label,
          style: GlassText.overline(color: palette.textTertiary),
        ),
      ),
    );
  }
}

/// Interactive collapsible sidebar section header with a rotating disclosure
/// chevron and optional trailing action button (e.g. `+` for Smart Folders).
class _CollapsibleSectionHeader extends StatelessWidget {
  const _CollapsibleSectionHeader({
    required this.toggleKey,
    required this.label,
    required this.collapsed,
    required this.palette,
    required this.onToggle,
    this.trailing,
  });

  final Key toggleKey;
  final String label;
  final bool collapsed;
  final DriveGlassPalette palette;
  final VoidCallback onToggle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final displayTitle = label.toLowerCase();
    return Row(
      children: <Widget>[
        Expanded(
          child: Semantics(
            header: true,
            expanded: !collapsed,
            child: GlassPressable(
              key: toggleKey,
              semanticLabel: collapsed
                  ? 'Show $displayTitle'
                  : 'Hide $displayTitle',
              excludeChildSemantics: true,
              tooltip: collapsed ? 'Show $displayTitle' : 'Hide $displayTitle',
              borderRadius: GlassRadii.badge,
              pressScale: 0.98,
              onTap: onToggle,
              builder: (context, hovered, _) => AnimatedContainer(
                duration: reduced ? Duration.zero : GlassMotion.fast,
                padding: const EdgeInsets.symmetric(
                  horizontal: GlassSpace.sm,
                  vertical: GlassSpace.xxs,
                ),
                decoration: BoxDecoration(
                  color: hovered ? palette.controlSurface : Colors.transparent,
                  borderRadius: BorderRadius.circular(GlassRadii.badge),
                ),
                child: Row(
                  children: <Widget>[
                    AnimatedRotation(
                      duration: reduced ? Duration.zero : GlassMotion.base,
                      curve: GlassMotion.standard,
                      turns: collapsed ? 0.0 : 0.25,
                      child: Icon(
                        Icons.chevron_right_rounded,
                        size: GlassControl.iconCaption,
                        color: hovered
                            ? palette.textPrimary
                            : palette.textTertiary,
                      ),
                    ),
                    const SizedBox(width: GlassSpace.xs),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.overline(
                          color: hovered
                              ? palette.textSecondary
                              : palette.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (trailing != null) ...<Widget>[
          const SizedBox(width: GlassSpace.xs),
          trailing!,
        ],
      ],
    );
  }
}

class _ScopeTile extends StatelessWidget {
  const _ScopeTile({
    super.key,
    required this.icon,
    required this.label,
    required this.count,
    required this.shortcutHint,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final int? count;
  final String shortcutHint;
  final bool selected;
  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    return GlassPressable(
      semanticLabel: count != null
          ? '$label, ${formatIntWithCommas(count!)} items'
          : label,
      semanticHint: 'Shortcut $shortcutHint',
      selected: selected,
      excludeChildSemantics: true,
      tooltip: '$label ($shortcutHint)',
      pressScale: 0.98,
      onTap: onTap,
      builder: (context, hovered, _) {
        final bgColor = selected
            ? palette.accentSoft
            : (hovered ? palette.controlSurface : Colors.transparent);
        final iconColor = selected
            ? palette.accentText
            : (hovered ? palette.textPrimary : palette.textSecondary);
        return AnimatedContainer(
          duration: reduced ? Duration.zero : GlassMotion.fast,
          curve: GlassMotion.standard,
          constraints: const BoxConstraints(minHeight: GlassControl.height),
          margin: const EdgeInsets.symmetric(vertical: GlassSpace.xxs),
          padding: const EdgeInsets.symmetric(
            horizontal: GlassSpace.smPlus,
            vertical: GlassSpace.xs,
          ),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(GlassRadii.control),
            border: Border.all(
              color: selected
                  ? palette.accentBorder
                  : (hovered ? palette.hairlineBorder : Colors.transparent),
              width: GlassControl.hairlineOf(context),
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(icon, size: GlassControl.iconBody, color: iconColor),
              const SizedBox(width: GlassSpace.smPlus),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.body(
                    weight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: GlassSpace.xsPlus),
              if (count != null)
                AnimatedContainer(
                  duration: reduced ? Duration.zero : GlassMotion.fast,
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.xsPlus,
                    vertical: GlassSpace.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? palette.accentSelectedFill
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                  ),
                  child: Text(
                    formatIntWithCommas(count!),
                    style: GlassText.caption(
                      weight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected
                          ? palette.accentText
                          : palette.textTertiary,
                      tabular: true,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _FolderTreeRow extends StatefulWidget {
  const _FolderTreeRow({
    super.key,
    required this.folder,
    required this.depth,
    required this.expanded,
    required this.selected,
    required this.palette,
    required this.onToggleExpand,
    required this.onSelect,
    this.onContextMenu,
  });

  final DriveFolder folder;
  final int depth;
  final bool expanded;
  final bool selected;
  final DriveGlassPalette palette;
  final VoidCallback onToggleExpand;
  final VoidCallback onSelect;
  final void Function(Offset globalPosition, bool Function() isMounted)?
  onContextMenu;

  @override
  State<_FolderTreeRow> createState() => _FolderTreeRowState();
}

class _FolderTreeRowState extends State<_FolderTreeRow> {
  bool _hovered = false;
  bool _focused = false;

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final hasChildren = widget.folder.children.isNotEmpty;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    if (hasChildren &&
        key == LogicalKeyboardKey.arrowRight &&
        !widget.expanded) {
      widget.onToggleExpand();
      return KeyEventResult.handled;
    }
    if (hasChildren && key == LogicalKeyboardKey.arrowLeft && widget.expanded) {
      widget.onToggleExpand();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final reduced = MotionScope.isReduced(context);
    final hasChildren = widget.folder.children.isNotEmpty;
    final indent = (widget.depth * 14.0).clamp(0.0, 98.0);
    final bgColor = widget.selected
        ? palette.accentSoft
        : (_hovered ? palette.controlSurface : Colors.transparent);

    return Semantics(
      container: true,
      button: true,
      selected: widget.selected,
      focused: _focused,
      expanded: hasChildren ? widget.expanded : null,
      label:
          'Folder ${widget.folder.name}, ${formatIntWithCommas(widget.folder.totalCount)} items',
      hint: hasChildren
          ? (widget.expanded
                ? 'Press Left Arrow to collapse or Enter to open'
                : 'Press Right Arrow to expand or Enter to open')
          : 'Press Enter to open folder',
      onTap: widget.onSelect,
      child: Focus(
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: Tooltip(
          message: widget.folder.relPath.isNotEmpty
              ? widget.folder.relPath
              : widget.folder.name,
          waitDuration: GlassAmbientMotion.tooltipWait,
          child: MouseRegion(
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onSelect,
              onSecondaryTapDown: widget.onContextMenu == null
                  ? null
                  : (details) => widget.onContextMenu!(
                      details.globalPosition,
                      () => mounted,
                    ),
              child: CustomPaint(
                foregroundPainter:
                    _focused &&
                        FocusManager.instance.highlightMode ==
                            FocusHighlightMode.traditional
                    ? GlassFocusRingPainter(
                        accent: palette.accent,
                        contrastHalo: palette.focusHalo(
                          highContrast:
                              MediaQuery.maybeHighContrastOf(context) ?? false,
                        ),
                        borderRadius: GlassRadii.control,
                      )
                    : null,
                child: AnimatedContainer(
                  duration: reduced ? Duration.zero : GlassMotion.fast,
                  curve: GlassMotion.standard,
                  constraints: const BoxConstraints(
                    minHeight: GlassControl.height,
                  ),
                  margin: const EdgeInsets.symmetric(vertical: GlassSpace.xxs),
                  padding: EdgeInsets.fromLTRB(
                    GlassSpace.xs + indent,
                    GlassSpace.xs,
                    GlassSpace.sm,
                    GlassSpace.xs,
                  ),
                  decoration: BoxDecoration(
                    color: bgColor,
                    borderRadius: BorderRadius.circular(GlassRadii.control),
                    border: Border.all(
                      color: widget.selected
                          ? palette.accentBorder
                          : (_hovered
                                ? palette.hairlineBorder
                                : Colors.transparent),
                      width: GlassControl.hairlineOf(context),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      SizedBox(
                        width: GlassControl.minHitTarget,
                        height: GlassControl.minHitTarget,
                        child: hasChildren
                            ? Semantics(
                                button: true,
                                label: widget.expanded
                                    ? 'Collapse ${widget.folder.name}'
                                    : 'Expand ${widget.folder.name}',
                                child: GestureDetector(
                                  key: Key('folder_expand_${widget.folder.id}'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: widget.onToggleExpand,
                                  child: Center(
                                    child: AnimatedRotation(
                                      duration: reduced
                                          ? Duration.zero
                                          : GlassMotion.base,
                                      curve: GlassMotion.standard,
                                      turns: widget.expanded ? 0.25 : 0.0,
                                      child: Icon(
                                        Icons.chevron_right_rounded,
                                        size: GlassControl.iconSmall,
                                        color: palette.textTertiary,
                                      ),
                                    ),
                                  ),
                                ),
                              )
                            : null,
                      ),
                      ExcludeSemantics(
                        child: Icon(
                          widget.expanded
                              ? Icons.folder_open_rounded
                              : Icons.folder_outlined,
                          size: GlassControl.iconBody,
                          color: widget.selected
                              ? palette.accentText
                              : (_hovered
                                    ? palette.textPrimary
                                    : palette.textSecondary),
                        ),
                      ),
                      const SizedBox(width: GlassSpace.sm),
                      Expanded(
                        child: ExcludeSemantics(
                          child: Text(
                            widget.folder.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GlassText.body(
                              weight: widget.selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: GlassSpace.xsPlus),
                      ExcludeSemantics(
                        child: Text(
                          formatIntWithCommas(widget.folder.totalCount),
                          style: GlassText.caption(
                            weight: widget.selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: widget.selected
                                ? palette.accentText
                                : palette.textTertiary,
                            tabular: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BreathingStatusDot extends StatefulWidget {
  const _BreathingStatusDot({required this.color, required this.pulsing});

  final Color color;
  final bool pulsing;

  @override
  State<_BreathingStatusDot> createState() => _BreathingStatusDotState();
}

class _BreathingStatusDotState extends State<_BreathingStatusDot>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  bool _ambientEnabled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = MotionScope.isAmbientEnabled(context);
    if (next != _ambientEnabled) {
      _ambientEnabled = next;
    }
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _BreathingStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulsing != widget.pulsing) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    if (widget.pulsing && _ambientEnabled) {
      _controller ??= AnimationController(
        vsync: this,
        duration: GlassAmbientMotion.pulse,
      );
      if (!_controller!.isAnimating) {
        unawaited(_controller!.repeat());
      }
    } else {
      _controller?.stop();
      _controller?.reset();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return ExcludeSemantics(
      child: SizedBox(
        width: GlassControl.pulseDotBox,
        height: GlassControl.pulseDotBox,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            if (widget.pulsing && controller != null && _ambientEnabled)
              AnimatedBuilder(
                animation: controller,
                builder: (context, _) {
                  final t = GlassMotion.standard.transform(controller.value);
                  final scale = 0.9 + (t * 0.95);
                  final alpha = (1.0 - t) * 0.50;
                  return Transform.scale(
                    scale: scale,
                    child: Container(
                      width: GlassControl.pulseDot,
                      height: GlassControl.pulseDot,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: widget.color.withValues(alpha: alpha),
                      ),
                    ),
                  );
                },
              ),
            Container(
              width: GlassControl.dot,
              height: GlassControl.dot,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.color,
                boxShadow: GlassElevation.dotGlow(widget.color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarFooter extends StatelessWidget {
  const _SidebarFooter({
    required this.palette,
    required this.mountStatus,
    required this.stats,
    required this.quota,
    required this.storageCollapsed,
    required this.onToggleStorage,
    required this.onOpenAnalytics,
    required this.onOpenSettings,
  });

  final DriveGlassPalette palette;
  final MountStatus? mountStatus;
  final LibraryStats? stats;
  final DriveStorageQuota? quota;
  final bool storageCollapsed;
  final VoidCallback onToggleStorage;
  final VoidCallback onOpenAnalytics;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final mounted = mountStatus?.mounted ?? false;
    final dotColor = mountStatus == null
        ? palette.textTertiary
        : (mounted ? palette.statusGreen : palette.statusAmber);
    final statusLabel = mountStatus == null
        ? 'Checking mount…'
        : (mounted ? 'RcloneDrive Mounted' : 'Mount Offline');
    final stats = this.stats;
    final quota = this.quota;

    return Container(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.smPlus,
        GlassSpace.sm,
        GlassSpace.smPlus,
        GlassSpace.smPlus,
      ),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(
            color: palette.hairlineBorder,
            width: GlassControl.hairlineOf(context),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Semantics(
            header: true,
            expanded: !storageCollapsed,
            child: GlassPressable(
              key: const Key('sidebar_storage_toggle'),
              semanticLabel: storageCollapsed ? 'Show storage' : 'Hide storage',
              excludeChildSemantics: true,
              borderRadius: GlassRadii.badge,
              onTap: onToggleStorage,
              builder: (context, hovered, _) => AnimatedContainer(
                duration: reduced ? Duration.zero : GlassMotion.fast,
                padding: const EdgeInsets.symmetric(
                  horizontal: GlassSpace.xs,
                  vertical: GlassSpace.xxs,
                ),
                decoration: BoxDecoration(
                  color: hovered ? palette.controlSurface : Colors.transparent,
                  borderRadius: BorderRadius.circular(GlassRadii.badge),
                ),
                child: Row(
                  children: <Widget>[
                    AnimatedRotation(
                      duration: reduced ? Duration.zero : GlassMotion.base,
                      curve: GlassMotion.standard,
                      turns: storageCollapsed ? 0.0 : 0.25,
                      child: Icon(
                        Icons.chevron_right_rounded,
                        size: GlassControl.iconCaption,
                        color: hovered
                            ? palette.textPrimary
                            : palette.textTertiary,
                      ),
                    ),
                    const SizedBox(width: GlassSpace.xs),
                    Expanded(
                      child: Text(
                        'DRIVE QUOTA',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.overline(
                          color: hovered
                              ? palette.textSecondary
                              : palette.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          ClipRect(
            child: AnimatedSize(
              duration: reduced ? Duration.zero : GlassMotion.base,
              curve: GlassMotion.standard,
              alignment: Alignment.topCenter,
              child: storageCollapsed
                  ? const SizedBox(height: GlassSpace.xs)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const SizedBox(height: GlassSpace.xs),
                        _SidebarStorageMeter(
                          palette: palette,
                          quota: quota,
                          lastSync: stats?.lastSync,
                          onTap: onOpenAnalytics,
                        ),
                        const SizedBox(height: GlassSpace.xsPlus),
                        if (stats != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              GlassSpace.xs,
                              0,
                              GlassSpace.xs,
                              GlassSpace.sm,
                            ),
                            child: Text(
                              '${formatIntWithCommas(stats.thumbsOk)} thumbs · ${formatBytes(stats.thumbDiskBytes)} permanent',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GlassText.caption(
                                color: palette.textTertiary,
                                tabular: true,
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
          ),
          Row(
            children: <Widget>[
              Expanded(
                child: GlassPressable(
                  key: const Key('sidebar_mount_status_pill'),
                  semanticLabel: 'Mount status: $statusLabel',
                  semanticHint: 'Open Glass Drive Settings',
                  excludeChildSemantics: true,
                  borderRadius: GlassRadii.pill,
                  pressScale: 0.97,
                  onTap: onOpenSettings,
                  builder: (context, hovered, _) => AnimatedContainer(
                    duration: reduced ? Duration.zero : GlassMotion.fast,
                    constraints: const BoxConstraints(
                      minHeight: GlassControl.height,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: GlassSpace.smPlus,
                      vertical: GlassSpace.xs,
                    ),
                    decoration: BoxDecoration(
                      color: hovered
                          ? palette.controlHoverSurface
                          : palette.controlSurface,
                      borderRadius: BorderRadius.circular(GlassRadii.pill),
                      border: Border.all(
                        color: hovered
                            ? palette.strongHairline
                            : palette.hairlineBorder,
                        width: GlassControl.hairlineOf(context),
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        // Pulse only while the state is unknown; a steady
                        // mount must not schedule a frame every vsync.
                        RepaintBoundary(
                          child: _BreathingStatusDot(
                            color: dotColor,
                            pulsing: mountStatus == null,
                          ),
                        ),
                        const SizedBox(width: GlassSpace.xsPlus),
                        Expanded(
                          child: Text(
                            statusLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GlassText.caption(
                              weight: FontWeight.w500,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: GlassSpace.xsPlus),
              GlassPressable(
                key: const Key('sidebar_settings_button'),
                semanticLabel: 'Settings',
                semanticHint: 'Shortcut Command Comma',
                excludeChildSemantics: true,
                tooltip: 'Settings (⌘,)',
                borderRadius: GlassRadii.pill,
                hoverScale: 1.08,
                onTap: onOpenSettings,
                builder: (context, hovered, _) => AnimatedContainer(
                  duration: reduced ? Duration.zero : GlassMotion.fast,
                  width: GlassControl.height,
                  height: GlassControl.height,
                  decoration: BoxDecoration(
                    color: hovered
                        ? palette.controlHoverSurface
                        : palette.controlSurface,
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                    border: Border.all(
                      color: hovered
                          ? palette.accentBorderHover
                          : palette.hairlineBorder,
                      width: GlassControl.hairlineOf(context),
                    ),
                  ),
                  child: Icon(
                    Icons.tune_rounded,
                    size: GlassControl.iconBody,
                    color: hovered ? palette.accentText : palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SidebarStorageMeter extends StatelessWidget {
  const _SidebarStorageMeter({
    required this.palette,
    required this.quota,
    required this.lastSync,
    required this.onTap,
  });

  final DriveGlassPalette palette;
  final DriveStorageQuota? quota;
  final String? lastSync;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final q = quota;
    final hasLimit = q != null && !q.isUnlimited;
    final fraction = hasLimit ? q.usageFraction.clamp(0.0, 1.0) : 0.0;
    final barColor = fraction >= 0.90
        ? palette.statusRed
        : (fraction >= 0.75 ? palette.statusAmber : palette.accent);

    final String usageText;
    if (q == null) {
      usageText = 'Quota unavailable';
    } else if (hasLimit) {
      usageText =
          '${formatBytes(q.usageBytes)} / ${formatBytes(q.limitBytes!)}';
    } else {
      usageText = '${formatBytes(q.usageBytes)} used';
    }

    final freshnessText = q != null
        ? 'Updated ${formatIsoDateTime(q.fetchedAt.toIso8601String())}'
        : (lastSync != null && lastSync!.isNotEmpty
              ? 'Synced ${formatIsoDateTime(lastSync)}'
              : 'Not synced yet');

    return GlassPressable(
      key: const Key('sidebar_storage_meter'),
      semanticLabel:
          'Drive Storage: $usageText. $freshnessText. Open Storage Analytics.',
      excludeChildSemantics: true,
      tooltip: 'Open Storage Analytics',
      pressScale: 0.98,
      onTap: onTap,
      builder: (_, hovered, _) => AnimatedContainer(
        duration: reduced ? Duration.zero : GlassMotion.fast,
        padding: const EdgeInsets.symmetric(
          horizontal: GlassSpace.smPlus,
          vertical: GlassSpace.xsPlus,
        ),
        decoration: BoxDecoration(
          color: hovered ? palette.controlHoverSurface : palette.controlSurface,
          borderRadius: BorderRadius.circular(GlassRadii.control),
          border: Border.all(
            color: hovered ? palette.strongHairline : palette.hairlineBorder,
            width: GlassControl.hairlineOf(context),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.cloud_outlined,
                  size: GlassControl.iconCaption,
                  color: hovered ? palette.accentText : palette.textSecondary,
                ),
                const SizedBox(width: GlassSpace.xs),
                Expanded(
                  child: Text(
                    usageText,
                    key: const Key('sidebar_storage_usage_text'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GlassText.captionStrong(
                      color: palette.textPrimary,
                      tabular: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: GlassSpace.xs),
            ClipRRect(
              key: const Key('sidebar_storage_meter_bar'),
              borderRadius: BorderRadius.circular(GlassRadii.pill),
              child: SizedBox(
                height: GlassSpace.xs,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    ColoredBox(color: palette.wellSurface),
                    if (hasLimit)
                      TweenAnimationBuilder<double>(
                        tween: Tween<double>(end: fraction),
                        duration: reduced ? Duration.zero : GlassMotion.slow,
                        curve: GlassMotion.standard,
                        builder: (context, value, _) => FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: value,
                          child: ColoredBox(color: barColor),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: GlassSpace.xs),
            Text(
              freshnessText,
              key: const Key('sidebar_storage_freshness'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GlassText.micro(
                weight: FontWeight.w400,
                color: palette.textTertiary,
                tabular: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
