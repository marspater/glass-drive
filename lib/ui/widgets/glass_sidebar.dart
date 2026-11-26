import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';

/// Left translucent Liquid Glass sidebar (`GlassVariant.sidebar`).
///
/// Includes 44px top clearance for native macOS traffic lights, 4 smart library
/// scopes with live counts, a virtualized collapsible folder tree, and a bottom
/// mount-status pill + Settings trigger (`⌘,`).
class GlassSidebar extends StatelessWidget {
  const GlassSidebar({
    super.key,
    required this.controller,
    required this.hostBridge,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  static const double width = 264.0;
  static const double trafficLightTopClearance = 44.0;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final borderRadius = BorderRadius.circular(GlassRadii.panel);
    final tree = controller.folderTree;
    final stats = controller.stats;
    final mount = controller.mountStatus;
    final visibleFolders = _flattenVisibleFolders(
      tree?.folders ?? const <DriveFolder>[],
      controller.expandedFolderIds,
    );

    final totalMyDrive = tree?.totalMyDrive ?? stats?.myDriveVideos ?? 0;
    final totalShared = tree?.totalShared ?? stats?.sharedOnlyVideos ?? 0;
    final totalAll = stats?.totalVideos ?? (totalMyDrive + totalShared);
    final totalRecent = tree?.totalRecent ?? 0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 0, 10),
      child: SizedBox(
        width: width,
        child: hostBridge.buildGlassSurface(
          variant: GlassVariant.sidebar,
          borderRadius: borderRadius,
          child: DecoratedBox(
            decoration: glassChromeDecoration(
              palette: palette,
              borderRadius: borderRadius,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // Native macOS traffic-light safe top padding (~44px).
                const SizedBox(
                  key: Key('sidebar_traffic_light_spacer'),
                  height: trafficLightTopClearance,
                ),
                _BrandHeader(
                  palette: palette,
                  totalVideos: totalAll,
                  isSyncing: controller.syncStatus.running,
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _SectionLabel(label: 'LIBRARY', palette: palette),
                      const SizedBox(height: 4),
                      _ScopeTile(
                        key: const Key('scope_myDrive'),
                        icon: Icons.folder_rounded,
                        label: 'My Drive',
                        count: totalMyDrive,
                        shortcutHint: '⌘1',
                        selected: controller.query.scope ==
                                LibraryScope.myDrive &&
                            controller.query.folderId.isEmpty,
                        palette: palette,
                        onTap: () =>
                            controller.selectScope(LibraryScope.myDrive),
                      ),
                      _ScopeTile(
                        key: const Key('scope_allVideos'),
                        icon: Icons.video_library_rounded,
                        label: 'All Videos',
                        count: totalAll,
                        shortcutHint: '⌘2',
                        selected:
                            controller.query.scope == LibraryScope.allVideos,
                        palette: palette,
                        onTap: () =>
                            controller.selectScope(LibraryScope.allVideos),
                      ),
                      _ScopeTile(
                        key: const Key('scope_recentlyWatched'),
                        icon: Icons.history_rounded,
                        label: 'Recently Watched',
                        count: totalRecent,
                        shortcutHint: '⌘3',
                        selected: controller.query.scope ==
                            LibraryScope.recentlyWatched,
                        palette: palette,
                        onTap: () => controller
                            .selectScope(LibraryScope.recentlyWatched),
                      ),
                      _ScopeTile(
                        key: const Key('scope_sharedWebOnly'),
                        icon: Icons.people_alt_rounded,
                        label: 'Shared (Web Only)',
                        count: totalShared,
                        shortcutHint: '⌘4',
                        selected: controller.query.scope ==
                            LibraryScope.sharedWebOnly,
                        palette: palette,
                        onTap: () =>
                            controller.selectScope(LibraryScope.sharedWebOnly),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: _SectionLabel(label: 'FOLDERS', palette: palette),
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: visibleFolders.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 12,
                          ),
                          child: Text(
                            controller.isInitializing
                                ? 'Loading folders…'
                                : 'No folders indexed',
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textTertiary,
                            ),
                          ),
                        )
                      : ListView.builder(
                          key: const Key('sidebar_folder_tree'),
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                          itemCount: visibleFolders.length,
                          itemExtent: 30,
                          itemBuilder: (context, index) {
                            final row = visibleFolders[index];
                            final selected =
                                controller.query.scope ==
                                        LibraryScope.myDrive &&
                                    controller.query.folderId == row.folder.id;
                            final expanded = controller.expandedFolderIds
                                .contains(row.folder.id);
                            return _FolderTreeRow(
                              key: Key('folder_row_${row.folder.id}'),
                              folder: row.folder,
                              depth: row.depth,
                              expanded: expanded,
                              selected: selected,
                              palette: palette,
                              onToggleExpand: () => controller
                                  .toggleFolderExpanded(row.folder.id),
                              onSelect: () =>
                                  controller.navigateToFolder(row.folder.id),
                            );
                          },
                        ),
                ),
                _SidebarFooter(
                  palette: palette,
                  mountStatus: mount,
                  stats: stats,
                  onOpenSettings: controller.openSettings,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static List<_FlatFolderNode> _flattenVisibleFolders(
    List<DriveFolder> roots,
    Set<String> expandedIds,
  ) {
    final result = <_FlatFolderNode>[];
    void visit(List<DriveFolder> nodes, int depth) {
      for (final node in nodes) {
        result.add(_FlatFolderNode(folder: node, depth: depth));
        if (node.children.isNotEmpty && expandedIds.contains(node.id)) {
          visit(node.children, depth + 1);
        }
      }
    }

    visit(roots, 0);
    return result;
  }
}

class _FlatFolderNode {
  const _FlatFolderNode({required this.folder, required this.depth});
  final DriveFolder folder;
  final int depth;
}

class _BrandHeader extends StatelessWidget {
  const _BrandHeader({
    required this.palette,
    required this.totalVideos,
    required this.isSyncing,
  });

  final DriveGlassPalette palette;
  final int totalVideos;
  final bool isSyncing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      child: Row(
        children: <Widget>[
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  palette.accent,
                  Color.lerp(palette.accent, const Color(0xFF5E5CE6), 0.45)!,
                ],
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: palette.accent.withValues(alpha: 0.32),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: const Icon(
              Icons.play_arrow_rounded,
              size: 18,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Drive Glass',
                  style: TextStyle(
                    fontFamily: DriveGlassTheme.displayFont,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                    color: palette.textPrimary,
                  ),
                ),
                Text(
                  isSyncing
                      ? 'Syncing library…'
                      : '${formatIntWithCommas(totalVideos)} videos',
                  style: DriveGlassTheme.tabularStyle.copyWith(
                    fontSize: 11,
                    color: isSyncing ? palette.accent : palette.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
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
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.7,
          color: palette.textTertiary,
        ),
      ),
    );
  }
}

class _ScopeTile extends StatefulWidget {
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
  final int count;
  final String shortcutHint;
  final bool selected;
  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  State<_ScopeTile> createState() => _ScopeTileState();
}

class _ScopeTileState extends State<_ScopeTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final bgColor = widget.selected
        ? palette.accentSoft
        : (_hovered ? palette.controlSurface : Colors.transparent);
    final iconColor = widget.selected ? palette.accent : palette.textSecondary;
    final textColor = widget.selected ? palette.textPrimary : palette.textPrimary;

    return Tooltip(
      message: '${widget.label} (${widget.shortcutHint})',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 32,
            margin: const EdgeInsets.symmetric(vertical: 1),
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(GlassRadii.control),
              border: widget.selected
                  ? Border.all(
                      color: palette.accentBorder.withValues(alpha: 0.45),
                      width: 0.75,
                    )
                  : null,
            ),
            child: Row(
              children: <Widget>[
                Icon(widget.icon, size: 15, color: iconColor),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          widget.selected ? FontWeight.w600 : FontWeight.w500,
                      color: textColor,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  formatIntWithCommas(widget.count),
                  style: DriveGlassTheme.tabularStyle.copyWith(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: widget.selected
                        ? palette.accent
                        : palette.textTertiary,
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
  });

  final DriveFolder folder;
  final int depth;
  final bool expanded;
  final bool selected;
  final DriveGlassPalette palette;
  final VoidCallback onToggleExpand;
  final VoidCallback onSelect;

  @override
  State<_FolderTreeRow> createState() => _FolderTreeRowState();
}

class _FolderTreeRowState extends State<_FolderTreeRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final hasChildren = widget.folder.children.isNotEmpty;
    final indent = (widget.depth * 14.0).clamp(0.0, 98.0);
    final bgColor = widget.selected
        ? palette.accentSoft
        : (_hovered ? palette.controlSurface : Colors.transparent);

    return Tooltip(
      message: widget.folder.relPath.isNotEmpty
          ? widget.folder.relPath
          : widget.folder.name,
      waitDuration: const Duration(milliseconds: 650),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onSelect,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            padding: EdgeInsets.fromLTRB(4 + indent, 0, 8, 0),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 18,
                  height: 22,
                  child: hasChildren
                      ? GestureDetector(
                          key: Key('folder_expand_${widget.folder.id}'),
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.onToggleExpand,
                          child: Center(
                            child: AnimatedRotation(
                              duration: const Duration(milliseconds: 140),
                              turns: widget.expanded ? 0.25 : 0.0,
                              child: Icon(
                                Icons.chevron_right_rounded,
                                size: 14,
                                color: palette.textTertiary,
                              ),
                            ),
                          ),
                        )
                      : null,
                ),
                Icon(
                  widget.expanded
                      ? Icons.folder_open_rounded
                      : Icons.folder_outlined,
                  size: 15,
                  color:
                      widget.selected ? palette.accent : palette.textSecondary,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    widget.folder.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight:
                          widget.selected ? FontWeight.w600 : FontWeight.w400,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  formatIntWithCommas(widget.folder.totalCount),
                  style: DriveGlassTheme.tabularStyle.copyWith(
                    fontSize: 11,
                    color: widget.selected
                        ? palette.accent
                        : palette.textTertiary,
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

class _SidebarFooter extends StatefulWidget {
  const _SidebarFooter({
    required this.palette,
    required this.mountStatus,
    required this.stats,
    required this.onOpenSettings,
  });

  final DriveGlassPalette palette;
  final MountStatus? mountStatus;
  final LibraryStats? stats;
  final VoidCallback onOpenSettings;

  @override
  State<_SidebarFooter> createState() => _SidebarFooterState();
}

class _SidebarFooterState extends State<_SidebarFooter> {
  bool _pillHovered = false;
  bool _gearHovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final mounted = widget.mountStatus?.mounted ?? false;
    final dotColor = widget.mountStatus == null
        ? palette.textTertiary
        : (mounted ? palette.statusGreen : palette.statusAmber);
    final statusLabel = widget.mountStatus == null
        ? 'Checking mount…'
        : (mounted ? 'RcloneDrive Mounted' : 'Mount Offline');
    final stats = widget.stats;

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: palette.hairlineBorder, width: 0.75),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (stats != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(
                '${formatIntWithCommas(stats.thumbsOk)} thumbs • ${formatBytes(stats.thumbDiskBytes)} permanent',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DriveGlassTheme.tabularStyle.copyWith(
                  fontSize: 10.5,
                  color: palette.textTertiary,
                ),
              ),
            ),
          Row(
            children: <Widget>[
              Expanded(
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  onEnter: (_) => setState(() => _pillHovered = true),
                  onExit: (_) => setState(() => _pillHovered = false),
                  child: GestureDetector(
                    key: const Key('sidebar_mount_status_pill'),
                    onTap: widget.onOpenSettings,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: _pillHovered
                            ? palette.controlHoverSurface
                            : palette.controlSurface,
                        borderRadius: BorderRadius.circular(GlassRadii.pill),
                        border: Border.all(
                          color: palette.hairlineBorder,
                          width: 0.75,
                        ),
                      ),
                      child: Row(
                        children: <Widget>[
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: dotColor,
                              boxShadow: <BoxShadow>[
                                BoxShadow(
                                  color: dotColor.withValues(alpha: 0.55),
                                  blurRadius: 5,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              statusLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: 'Settings (⌘,)',
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  onEnter: (_) => setState(() => _gearHovered = true),
                  onExit: (_) => setState(() => _gearHovered = false),
                  child: GestureDetector(
                    key: const Key('sidebar_settings_button'),
                    onTap: widget.onOpenSettings,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: _gearHovered
                            ? palette.controlHoverSurface
                            : palette.controlSurface,
                        borderRadius: BorderRadius.circular(GlassRadii.pill),
                        border: Border.all(
                          color: palette.hairlineBorder,
                          width: 0.75,
                        ),
                      ),
                      child: Icon(
                        Icons.tune_rounded,
                        size: 15,
                        color: palette.textSecondary,
                      ),
                    ),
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
