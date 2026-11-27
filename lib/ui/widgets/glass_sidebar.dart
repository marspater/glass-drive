import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import '../utils/formatters.dart';
import 'drive_prism_emblem.dart';
import 'glass_overlay_scrollbar.dart';

/// Left translucent Liquid Glass sidebar (`GlassVariant.sidebar`).
///
/// Uses 52pt top clearance aligned with the concentrically inset macOS traffic
/// lights (~22pt left inset), draggable window header, Display P3 triangle prism
/// emblem, 4 smart scopes, smooth animated collapsible folder tree with a single
/// [GlassOverlayScrollbar], and bottom mount-status pill + Settings trigger (`⌘,`).
class GlassSidebar extends StatefulWidget {
  const GlassSidebar({
    super.key,
    required this.controller,
    required this.hostBridge,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;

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
    final tree = controller.folderTree;
    final stats = controller.stats;
    final mount = controller.mountStatus;
    final rootFolders = tree?.folders ?? const <DriveFolder>[];

    final totalMyDrive = tree?.totalMyDrive ?? stats?.myDriveVideos ?? 0;
    final totalShared = tree?.totalShared ?? stats?.sharedOnlyVideos ?? 0;
    final totalAll = stats?.totalVideos ?? (totalMyDrive + totalShared);
    final totalRecent = tree?.totalRecent ?? 0;
    final inBrowser = controller.activeSection == WorkspaceSection.browser;
    final dupGroupsCount = controller.duplicateScan?.groups.length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.windowInset,
        GlassSpace.windowInset,
        0,
        GlassSpace.windowInset,
      ),
      child: SizedBox(
        width: GlassSidebar.width,
        child: GlassSurface(
          hostBridge: hostBridge,
          variant: GlassVariant.sidebar,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Draggable traffic-light safe header region (~52pt clearance).
              GestureDetector(
                key: const Key('sidebar_drag_region'),
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => unawaited(hostBridge.performWindowDrag()),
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
                    ),
                  ],
                ),
              ),
              const SizedBox(height: GlassSpace.xs),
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
                      GlassSpace.xs,
                      GlassSpace.md,
                      GlassSpace.md,
                    ),
                    children: <Widget>[
                      _SectionLabel(label: 'LIBRARY', palette: palette),
                      const SizedBox(height: GlassSpace.xs),
                      for (final (i, scope) in sidebarScopes.indexed)
                        _ScopeTile(
                          key: Key('scope_${scope.name}'),
                          icon: scopeIcon(scope),
                          label: scopeDisplayName(scope),
                          count: switch (scope) {
                            LibraryScope.myDrive => totalMyDrive,
                            LibraryScope.allVideos => totalAll,
                            LibraryScope.recentlyWatched => totalRecent,
                            LibraryScope.sharedWebOnly => totalShared,
                            _ => null,
                          },
                          shortcutHint: '⌃⌘${i + 1}',
                          selected:
                              inBrowser &&
                              controller.query.scope == scope &&
                              (scope != LibraryScope.myDrive ||
                                  controller.query.folderId.isEmpty),
                          palette: palette,
                          onTap: () => controller.selectScope(scope),
                        ),
                      const SizedBox(height: GlassSpace.md),
                      _SectionLabel(label: 'STORAGE', palette: palette),
                      const SizedBox(height: GlassSpace.xs),
                      _ScopeTile(
                        key: const Key('nav_duplicates'),
                        icon: Icons.copy_all_rounded,
                        label: 'Duplicates',
                        count: dupGroupsCount,
                        shortcutHint: 'Duplicates',
                        selected:
                            controller.activeSection ==
                            WorkspaceSection.duplicates,
                        palette: palette,
                        onTap: () => controller.selectWorkspaceSection(
                          WorkspaceSection.duplicates,
                        ),
                      ),
                      _ScopeTile(
                        key: const Key('nav_analytics'),
                        icon: Icons.pie_chart_outline_rounded,
                        label: 'Analytics',
                        count: null,
                        shortcutHint: 'Storage Analytics',
                        selected:
                            controller.activeSection ==
                            WorkspaceSection.analytics,
                        palette: palette,
                        onTap: () => controller.selectWorkspaceSection(
                          WorkspaceSection.analytics,
                        ),
                      ),
                      _ScopeTile(
                        key: const Key('nav_cleanup'),
                        icon: Icons.cleaning_services_rounded,
                        label: 'Cleanup',
                        count: null,
                        shortcutHint: 'Smart Cleanup',
                        selected:
                            controller.activeSection ==
                            WorkspaceSection.cleanup,
                        palette: palette,
                        onTap: () => controller.selectWorkspaceSection(
                          WorkspaceSection.cleanup,
                        ),
                      ),
                      const SizedBox(height: GlassSpace.md),
                      _SectionLabel(label: 'FOLDERS', palette: palette),
                      const SizedBox(height: GlassSpace.xs),
                      if (rootFolders.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: GlassSpace.sm,
                            vertical: GlassSpace.sm,
                          ),
                          child: Text(
                            controller.isInitializing
                                ? 'Loading folders…'
                                : 'No folders indexed',
                            style: TextStyle(
                              fontSize: GlassType.callout,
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
                            palette: palette,
                          ),
                    ],
                  ),
                ),
              ),
              _SidebarFooter(
                palette: palette,
                mountStatus: mount,
                stats: stats,
                quota: controller.driveQuota,
                onOpenAnalytics: () => controller.selectWorkspaceSection(
                  WorkspaceSection.analytics,
                ),
                onOpenSettings: controller.openSettings,
              ),
            ],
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
    required this.palette,
  });

  final DriveFolder folder;
  final int depth;
  final GalleryController controller;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final expanded = controller.expandedFolderIds.contains(folder.id);
    final selected =
        controller.activeSection == WorkspaceSection.browser &&
        controller.query.scope == LibraryScope.myDrive &&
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
        ),
        if (folder.children.isNotEmpty)
          ClipRect(
            child: AnimatedSize(
              duration: GlassMotion.base,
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
  });

  final DriveGlassPalette palette;
  final int totalVideos;
  final bool isSyncing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.mdPlus,
        0,
        GlassSpace.mdPlus,
        GlassSpace.xsPlus,
      ),
      child: Row(
        children: <Widget>[
          const DrivePrismEmblem(key: Key('sidebar_prism_emblem')),
          const SizedBox(width: GlassSpace.smPlus),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Glass Drive',
                  style: TextStyle(
                    fontFamily: DriveGlassTheme.displayFont,
                    fontSize: GlassType.title,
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
                    fontSize: GlassType.caption,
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
      padding: const EdgeInsets.symmetric(horizontal: GlassSpace.sm),
      child: Text(
        label,
        style: TextStyle(
          fontSize: GlassType.caption,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.7,
          color: palette.textTertiary,
        ),
      ),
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
    return GlassPressable(
      tooltip: '$label ($shortcutHint)',
      pressScale: 0.98,
      onTap: onTap,
      builder: (context, hovered, _) {
        final bgColor = selected
            ? palette.accentSoft
            : (hovered ? palette.controlSurface : Colors.transparent);
        final iconColor = selected
            ? palette.accent
            : (hovered ? palette.textPrimary : palette.textSecondary);
        return Semantics(
          button: true,
          selected: selected,
          label: count != null ? '$label, $count items' : label,
          child: AnimatedContainer(
            duration: GlassMotion.fast,
            curve: GlassMotion.standard,
            height: 30,
            margin: const EdgeInsets.symmetric(vertical: 1.0),
            padding: const EdgeInsets.symmetric(horizontal: GlassSpace.smPlus),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(GlassRadii.control),
            border: Border.all(
              color: selected
                  ? palette.accentBorder.withValues(alpha: 0.52)
                  : (hovered ? palette.hairlineBorder : Colors.transparent),
              width: 0.75,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(icon, size: 15, color: iconColor),
              const SizedBox(width: GlassSpace.smPlus),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: GlassType.body,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: GlassSpace.xsPlus),
              if (count != null)
                AnimatedContainer(
                  duration: GlassMotion.fast,
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.xsPlus,
                    vertical: GlassSpace.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? palette.accent.withValues(alpha: 0.16)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                  ),
                  child: Text(
                    formatIntWithCommas(count!),
                    style: DriveGlassTheme.tabularStyle.copyWith(
                      fontSize: GlassType.caption,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? palette.accent : palette.textTertiary,
                    ),
                  ),
                ),
            ],
          ),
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
            duration: GlassMotion.fast,
            curve: GlassMotion.standard,
            height: 30,
            padding: EdgeInsets.fromLTRB(
              GlassSpace.xs + indent,
              0,
              GlassSpace.sm,
              0,
            ),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(GlassRadii.small),
              border: Border.all(
                color: widget.selected
                    ? palette.accentBorder.withValues(alpha: 0.45)
                    : Colors.transparent,
                width: 0.7,
              ),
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
                              duration: GlassMotion.base,
                              curve: GlassMotion.standard,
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
                  color: widget.selected
                      ? palette.accent
                      : palette.textSecondary,
                ),
                const SizedBox(width: GlassSpace.sm),
                Expanded(
                  child: Text(
                    widget.folder.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: GlassType.body,
                      fontWeight: widget.selected
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: GlassSpace.xsPlus),
                Text(
                  formatIntWithCommas(widget.folder.totalCount),
                  style: DriveGlassTheme.tabularStyle.copyWith(
                    fontSize: GlassType.caption,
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

  @override
  void initState() {
    super.initState();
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
    if (widget.pulsing && isAmbientMotionEnabled) {
      _controller ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 2200),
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
    return SizedBox(
      width: 12,
      height: 12,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          if (widget.pulsing && controller != null)
            AnimatedBuilder(
              animation: controller,
              builder: (context, _) {
                final t = GlassMotion.standard.transform(controller.value);
                final scale = 0.9 + (t * 0.95);
                final alpha = (1.0 - t) * 0.50;
                return Transform.scale(
                  scale: scale,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.color.withValues(alpha: alpha),
                    ),
                  ),
                );
              },
            ),
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.color,
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: widget.color.withValues(alpha: 0.55),
                  blurRadius: 5,
                ),
              ],
            ),
          ),
        ],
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
    required this.onOpenAnalytics,
    required this.onOpenSettings,
  });

  final DriveGlassPalette palette;
  final MountStatus? mountStatus;
  final LibraryStats? stats;
  final DriveStorageQuota? quota;
  final VoidCallback onOpenAnalytics;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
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
          top: BorderSide(color: palette.hairlineBorder, width: 0.75),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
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
                style: DriveGlassTheme.tabularStyle.copyWith(
                  fontSize: GlassType.caption,
                  color: palette.textTertiary,
                ),
              ),
            ),
          Row(
            children: <Widget>[
              Expanded(
                child: GlassPressable(
                  key: const Key('sidebar_mount_status_pill'),
                  pressScale: 0.97,
                  onTap: onOpenSettings,
                  builder: (context, hovered, _) => AnimatedContainer(
                    duration: GlassMotion.fast,
                    height: GlassControl.height,
                    padding: const EdgeInsets.symmetric(
                      horizontal: GlassSpace.smPlus,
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
                        width: 0.75,
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        _BreathingStatusDot(color: dotColor, pulsing: mounted),
                        const SizedBox(width: GlassSpace.xsPlus),
                        Expanded(
                          child: Text(
                            statusLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: GlassType.caption,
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
              const SizedBox(width: GlassSpace.xsPlus),
              GlassPressable(
                key: const Key('sidebar_settings_button'),
                tooltip: 'Settings (⌘,)',
                pressScale: 0.94,
                onTap: onOpenSettings,
                builder: (context, hovered, _) => AnimatedContainer(
                  duration: GlassMotion.fast,
                  width: GlassControl.height,
                  height: GlassControl.height,
                  decoration: BoxDecoration(
                    color: hovered
                        ? palette.controlHoverSurface
                        : palette.controlSurface,
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                    border: Border.all(
                      color: hovered
                          ? palette.accentBorder.withValues(alpha: 0.45)
                          : palette.hairlineBorder,
                      width: 0.75,
                    ),
                  ),
                  child: Icon(
                    Icons.tune_rounded,
                    size: 15,
                    color: hovered ? palette.accent : palette.textSecondary,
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
    final q = quota;
    final hasLimit = q != null && !q.isUnlimited;
    final fraction = hasLimit ? q.usageFraction : 0.0;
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

    return Semantics(
      button: true,
      label: 'Drive Storage: $usageText. $freshnessText. Open Storage Analytics.',
      child: GlassPressable(
        key: const Key('sidebar_storage_meter'),
        tooltip: 'Open Storage Analytics',
        pressScale: 0.98,
        onTap: onTap,
        builder: (_, hovered, _) => AnimatedContainer(
          duration: GlassMotion.fast,
          padding: const EdgeInsets.symmetric(
            horizontal: GlassSpace.smPlus,
            vertical: GlassSpace.xsPlus,
          ),
          decoration: BoxDecoration(
            color: hovered
                ? palette.controlHoverSurface
                : palette.controlSurface,
            borderRadius: BorderRadius.circular(GlassRadii.control),
            border: Border.all(
              color: hovered ? palette.strongHairline : palette.hairlineBorder,
              width: 0.75,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    Icons.cloud_outlined,
                    size: 13,
                    color: hovered ? palette.accent : palette.textSecondary,
                  ),
                  const SizedBox(width: GlassSpace.xs),
                  Expanded(
                    child: Text(
                      usageText,
                      key: const Key('sidebar_storage_usage_text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontSize: GlassType.caption,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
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
                  height: 4,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      ColoredBox(color: palette.wellSurface),
                      if (hasLimit)
                        FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: fraction,
                          child: ColoredBox(color: barColor),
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
                style: TextStyle(
                  fontSize: GlassType.micro,
                  color: palette.textTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
