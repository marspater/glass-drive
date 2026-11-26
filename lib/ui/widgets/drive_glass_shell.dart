import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'floating_hud.dart';
import 'glass_sidebar.dart';
import 'glass_toolbar.dart';
import 'settings_sheet.dart';
import 'subfolder_card.dart';
import 'video_card.dart';
import 'video_inspector_sheet.dart';

/// Main workspace shell integrating native macOS `PlatformMenuBar`, keyboard
/// ergonomics, Hybrid Liquid Glass chrome, and the 120Hz virtualized video grid.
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
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _workspaceFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _focusSearch() {
    widget.controller.closeSettings();
    widget.controller.closeInspector();
    _searchFocusNode.requestFocus();
    _searchController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _searchController.text.length,
    );
  }

  void _clearSearch() {
    _searchController.clear();
    widget.controller.clearSearchImmediately();
    if (_searchFocusNode.hasFocus) {
      _workspaceFocusNode.requestFocus();
    }
  }

  void _handleEscape() {
    final controller = widget.controller;
    if (controller.settingsOpen) {
      controller.closeSettings();
      _workspaceFocusNode.requestFocus();
      return;
    }
    if (controller.inspectorVideo != null) {
      controller.closeInspector();
      _workspaceFocusNode.requestFocus();
      return;
    }
    if (_searchController.text.isNotEmpty ||
        controller.query.searchQuery.isNotEmpty ||
        _searchFocusNode.hasFocus) {
      _clearSearch();
      return;
    }
    if (controller.selectedVideoIndex != null) {
      controller.selectVideoIndex(null);
    }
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

    if (_isEditingText() ||
        widget.controller.settingsOpen ||
        widget.controller.inspectorVideo != null) {
      return KeyEventResult.ignored;
    }

    final controller = widget.controller;
    if (key == LogicalKeyboardKey.arrowRight) {
      controller.moveSelection(deltaRow: 0, deltaCol: 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      controller.moveSelection(deltaRow: 0, deltaCol: -1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      controller.moveSelection(deltaRow: 1, deltaCol: 0);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      controller.moveSelection(deltaRow: -1, deltaCol: 0);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final selected = controller.selectedVideo;
      if (selected != null) {
        unawaited(controller.playVideo(selected));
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
        label: 'Drive Glass',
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
                ? () => unawaited(controller.playVideo(selected))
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
                onSelected: () => controller
                    .setCardMinWidth(GalleryController.defaultCardWidth),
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
          PlatformMenuItem(
            label: 'My Drive',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.digit1,
              meta: true,
            ),
            onSelected: () => controller.selectScope(LibraryScope.myDrive),
          ),
          PlatformMenuItem(
            label: 'All Videos',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.digit2,
              meta: true,
            ),
            onSelected: () => controller.selectScope(LibraryScope.allVideos),
          ),
          PlatformMenuItem(
            label: 'Recently Watched',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.digit3,
              meta: true,
            ),
            onSelected: () =>
                controller.selectScope(LibraryScope.recentlyWatched),
          ),
          PlatformMenuItem(
            label: 'Shared (Web Only)',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.digit4,
              meta: true,
            ),
            onSelected: () =>
                controller.selectScope(LibraryScope.sharedWebOnly),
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
        PlatformMenu(
          label: 'Window',
          menus: windowItems,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final palette = DriveGlassPalette.of(context);

    final shortcuts = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _focusSearch,
      const SingleActivator(LogicalKeyboardKey.keyR, meta: true): () =>
          unawaited(controller.triggerSync()),
      const SingleActivator(LogicalKeyboardKey.comma, meta: true):
          controller.toggleSettings,
      const SingleActivator(LogicalKeyboardKey.digit1, meta: true): () =>
          controller.selectScope(LibraryScope.myDrive),
      const SingleActivator(LogicalKeyboardKey.digit2, meta: true): () =>
          controller.selectScope(LibraryScope.allVideos),
      const SingleActivator(LogicalKeyboardKey.digit3, meta: true): () =>
          controller.selectScope(LibraryScope.recentlyWatched),
      const SingleActivator(LogicalKeyboardKey.digit4, meta: true): () =>
          controller.selectScope(LibraryScope.sharedWebOnly),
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

    return PlatformMenuBar(
      menus: _buildPlatformMenus(controller),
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
                          _GalleryContentGrid(
                            controller: controller,
                            scrollController: _scrollController,
                            onClearSearch: _clearSearch,
                          ),
                          Positioned(
                            top: 10,
                            left: 14,
                            right: 14,
                            child: GlassToolbar(
                              controller: controller,
                              hostBridge: widget.hostBridge,
                              searchController: _searchController,
                              searchFocusNode: _searchFocusNode,
                              onClearSearch: _clearSearch,
                            ),
                          ),
                          Positioned(
                            right: 16,
                            bottom: 16,
                            child: FloatingHud(
                              controller: controller,
                              hostBridge: widget.hostBridge,
                            ),
                          ),
                          Positioned(
                            left: 16,
                            bottom: 16,
                            child: _ToastStack(
                              toasts: controller.toasts,
                              palette: palette,
                              onDismiss: controller.dismissToast,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                // Settings Popover / Sheet overlay
                if (controller.settingsOpen)
                  _ModalScrim(
                    onDismiss: controller.closeSettings,
                    child: SettingsSheet(
                      controller: controller,
                      hostBridge: widget.hostBridge,
                    ),
                  ),
                // Fallback Video Inspector overlay (Quick Look for offline/shared)
                if (controller.inspectorVideo != null)
                  _ModalScrim(
                    onDismiss: controller.closeInspector,
                    child: VideoInspectorSheet(
                      video: controller.inspectorVideo!,
                      controller: controller,
                      hostBridge: widget.hostBridge,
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

class _GalleryContentGrid extends StatelessWidget {
  const _GalleryContentGrid({
    required this.controller,
    required this.scrollController,
    required this.onClearSearch,
  });

  final GalleryController controller;
  final ScrollController scrollController;
  final VoidCallback onClearSearch;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final subfolders = controller.subfolders;
    final videos = controller.videos;
    final total = controller.queryResult?.total ?? videos.length;
    final showFolderPath = controller.query.scope != LibraryScope.myDrive ||
        controller.query.recursive ||
        controller.query.searchQuery.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        const horizontalPadding = 18.0;
        const gridSpacing = 14.0;
        final availableWidth =
            math.max(200.0, constraints.maxWidth - (horizontalPadding * 2));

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
        final videoMetaHeight = showFolderPath ? 92.0 : 76.0;
        final videoCardExtent = videoThumbHeight + videoMetaHeight;

        final folderCrossAxisCount = math.max(
          1,
          ((availableWidth + 12.0) / (216.0 + 12.0)).floor(),
        );
        final actualFolderCardWidth =
            (availableWidth - 12.0 * (folderCrossAxisCount - 1)) /
                folderCrossAxisCount;
        final folderCardExtent = (actualFolderCardWidth * 9 / 16) + 42.0;

        return Scrollbar(
          controller: scrollController,
          child: CustomScrollView(
            key: const Key('gallery_scroll_view'),
            controller: scrollController,
            scrollCacheExtent: const ScrollCacheExtent.pixels(600),
            slivers: <Widget>[
              // Spacer so initial content clears the floating GlassToolbar while
              // scrolling underneath it.
              const SliverToBoxAdapter(
                child: SizedBox(height: GlassToolbar.height + 24),
              ),
              if (controller.loadError != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      horizontalPadding,
                      0,
                      horizontalPadding,
                      14,
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: palette.statusRed.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: palette.statusRed.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        controller.loadError!,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: palette.statusRed,
                        ),
                      ),
                    ),
                  ),
                ),
              if (controller.isInitializing)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: palette.accent,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Loading Drive library…',
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.textSecondary,
                          ),
                        ),
                      ],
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
                      22,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: folderCrossAxisCount,
                        mainAxisSpacing: 12,
                        crossAxisSpacing: 12,
                        mainAxisExtent: folderCardExtent,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          final folder = subfolders[index];
                          return SubfolderMosaicCard(
                            key: Key('subfolder_card_${folder.id}'),
                            folder: folder,
                            thumbsDirPath:
                                controller.libraryService.thumbsDirPath,
                            targetCardWidth: actualFolderCardWidth,
                            onTap: () => controller.navigateToFolder(folder.id),
                          );
                        },
                        childCount: subfolders.length,
                      ),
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
                          ? _FilterChipPill(
                              label: 'Search: "${controller.query.searchQuery}"',
                              palette: palette,
                              onClear: onClearSearch,
                            )
                          : null,
                    ),
                  ),
                if (videos.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: horizontalPadding,
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: videoCrossAxisCount,
                        mainAxisSpacing: gridSpacing,
                        crossAxisSpacing: gridSpacing,
                        mainAxisExtent: videoCardExtent,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          final video = videos[index];
                          return VideoGridCard(
                            key: Key('video_card_${video.id}'),
                            video: video,
                            thumbsDirPath:
                                controller.libraryService.thumbsDirPath,
                            targetCardWidth: actualVideoCardWidth,
                            selected: controller.selectedVideoIndex == index,
                            showFolderPath: showFolderPath,
                            onSelect: () => controller.selectVideoIndex(index),
                            onPlay: () =>
                                unawaited(controller.playVideo(video)),
                            onDownload: () =>
                                unawaited(controller.startDownload(video)),
                            onQuickLook: () =>
                                unawaited(controller.quickLookVideo(video)),
                            onRevealInFinder: () => unawaited(
                              controller.revealVideoInFinder(video),
                            ),
                            onCopyPath: () =>
                                unawaited(controller.copyVideoPath(video)),
                            onOpenInDriveWeb: () =>
                                unawaited(controller.openInDriveWeb(video)),
                          );
                        },
                        childCount: videos.length,
                      ),
                    ),
                  )
                else if (subfolders.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: _EmptyGalleryState(
                      controller: controller,
                      palette: palette,
                      onClearSearch: onClearSearch,
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 112)),
              ],
            ],
          ),
        );
      },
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
      padding: const EdgeInsets.fromLTRB(18, 2, 18, 12),
      child: Row(
        children: <Widget>[
          Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.7,
              color: palette.textTertiary,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: palette.controlSurface,
              borderRadius: BorderRadius.circular(GlassRadii.pill),
            ),
            child: Text(
              formatIntWithCommas(count),
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: palette.textSecondary,
              ),
            ),
          ),
          if (isLoading) ...<Widget>[
            const SizedBox(width: 8),
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.6,
                color: palette.accent,
              ),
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
      padding: const EdgeInsets.fromLTRB(9, 3, 6, 3),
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
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: palette.textPrimary,
            ),
          ),
          const SizedBox(width: 5),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: onClear,
              child: Icon(
                Icons.cancel_rounded,
                size: 15,
                color: palette.accent,
              ),
            ),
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
    final canEnableRecursive =
        controller.query.scope == LibraryScope.myDrive &&
            !controller.query.recursive;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: palette.controlSurface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: palette.hairlineBorder),
              ),
              child: Icon(
                Icons.movie_creation_outlined,
                size: 26,
                color: palette.textTertiary,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'No videos found',
              style: TextStyle(
                fontFamily: DriveGlassTheme.displayFont,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              hasSearch
                  ? 'No videos match "${controller.query.searchQuery}".'
                  : 'Try enabling Include Subfolders or running Incremental Sync.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              children: <Widget>[
                if (hasSearch)
                  OutlinedButton(
                    onPressed: onClearSearch,
                    child: const Text('Clear Search'),
                  ),
                if (canEnableRecursive)
                  FilledButton(
                    onPressed: () => controller.setRecursive(true),
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.accent,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('Include Subfolders'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ModalScrim extends StatelessWidget {
  const _ModalScrim({
    required this.onDismiss,
    required this.child,
  });

  final VoidCallback onDismiss;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Stack(
        children: <Widget>[
          GestureDetector(
            key: const Key('modal_scrim'),
            behavior: HitTestBehavior.opaque,
            onTap: onDismiss,
            child: ColoredBox(
              color: Colors.black.withValues(alpha: 0.42),
            ),
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}

class _ToastStack extends StatelessWidget {
  const _ToastStack({
    required this.toasts,
    required this.palette,
    required this.onDismiss,
  });

  final List<GalleryToast> toasts;
  final DriveGlassPalette palette;
  final ValueChanged<int> onDismiss;

  @override
  Widget build(BuildContext context) {
    if (toasts.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final toast in toasts)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: GestureDetector(
              onTap: () => onDismiss(toast.id),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 360),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: palette.isDark
                      ? const Color(0xFF1F232D).withValues(alpha: 0.95)
                      : const Color(0xFF1A1D24).withValues(alpha: 0.93),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(
                    color: toast.isError
                        ? palette.statusRed.withValues(alpha: 0.75)
                        : Colors.white.withValues(alpha: 0.14),
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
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
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        toast.message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
