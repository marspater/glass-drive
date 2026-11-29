import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show formatBytes;
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'glass_toolbar.dart';

/// Confidence tier for a duplicate group shown in [DuplicatesView].
enum DuplicateTier {
  confirmedIdentical('Confirmed Identical'),
  probable('Probable'),
  visuallySimilar('Visually Similar');

  const DuplicateTier(this.label);
  final String label;
}

/// One file inside a [DuplicateGroupItem].
class DuplicateFileItem {
  const DuplicateFileItem({
    required this.id,
    required this.name,
    required this.relPath,
    required this.sizeBytes,
    this.modifiedTime = '',
    this.isRecommendedKeeper = false,
    this.keeperReason,
    this.shared = false,
    this.starred = false,
    this.tagged = false,
    this.resolutionLabel = '',
  });

  final String id;
  final String name;
  final String relPath;
  final int sizeBytes;
  final String modifiedTime;
  final bool isRecommendedKeeper;
  final String? keeperReason;
  final bool shared;
  final bool starred;
  final bool tagged;
  final String resolutionLabel;
}

/// One duplicate group card in [DuplicatesView].
class DuplicateGroupItem {
  const DuplicateGroupItem({
    required this.id,
    required this.tier,
    required this.files,
    required this.reclaimableBytes,
    this.keeperReason = '',
    this.canVerifyHash = false,
    this.hashVerificationQueued = false,
  });

  final String id;
  final DuplicateTier tier;
  final List<DuplicateFileItem> files;
  final int reclaimableBytes;
  final String keeperReason;
  final bool canVerifyHash;
  final bool hashVerificationQueued;
}

/// Plain descriptor for one item named in [TrashConfirmationDialog].
class TrashConfirmItem {
  const TrashConfirmItem({
    required this.id,
    required this.name,
    this.sizeBytes = 0,
    this.path = '',
    this.isFolder = false,
  });

  final String id;
  final String name;
  final int sizeBytes;
  final String path;
  final bool isFolder;
}

/// Explicit Liquid Glass confirmation dialog naming every file or folder
/// before moving them to Google Drive Trash (never permanent delete).
class TrashConfirmationDialog extends StatelessWidget {
  const TrashConfirmationDialog({
    super.key,
    required this.hostBridge,
    required this.items,
    required this.onConfirm,
    required this.onCancel,
    this.title = 'Move to Google Drive Trash?',
    this.explanation,
  });

  final HostPlatformBridge hostBridge;
  final List<TrashConfirmItem> items;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;
  final String title;
  final String? explanation;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final totalBytes = items.fold<int>(0, (sum, i) => sum + i.sizeBytes);
    final summary =
        explanation ??
        '${items.length == 1 ? 'This item' : 'These ${items.length} items'} will be moved to Google Drive Trash (undoable and recoverable). Nothing is permanently deleted.';

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): onCancel,
        const SingleActivator(LogicalKeyboardKey.enter): onConfirm,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): onConfirm,
      },
      child: Focus(
        autofocus: true,
        child: Semantics(
          scopesRoute: true,
          explicitChildNodes: true,
          label: '$title ${items.length} items',
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480, maxHeight: 500),
            child: GlassSurface(
              key: const Key('trash_confirm_dialog'),
              hostBridge: hostBridge,
              variant: GlassVariant.popover,
              elevated: true,
              child: Padding(
                padding: const EdgeInsets.all(GlassSpace.lgPlus),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: palette.statusAmber.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(
                              GlassRadii.control,
                            ),
                          ),
                          child: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: palette.statusAmber,
                          ),
                        ),
                        const SizedBox(width: GlassSpace.md),
                        Expanded(
                          child: Text(
                            title,
                            style: TextStyle(
                              fontFamily: DriveGlassTheme.displayFont,
                              fontSize: GlassType.title,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: GlassSpace.smPlus),
                    Text(
                      summary,
                      style: TextStyle(
                        fontSize: GlassType.callout,
                        height: 1.4,
                        color: palette.textSecondary,
                      ),
                    ),
                    const SizedBox(height: GlassSpace.md),
                    Flexible(
                      child: Container(
                        constraints: const BoxConstraints(maxHeight: 240),
                        decoration: BoxDecoration(
                          color: palette.wellSurface,
                          borderRadius: BorderRadius.circular(
                            GlassRadii.control,
                          ),
                          border: Border.all(
                            color: palette.hairlineBorder,
                            width: GlassControl.hairline,
                          ),
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(
                            vertical: GlassSpace.xs,
                          ),
                          itemCount: items.length,
                          separatorBuilder: (_, _) =>
                              Divider(height: 1, color: palette.hairlineBorder),
                          itemBuilder: (context, index) {
                            final item = items[index];
                            return Padding(
                              key: Key('trash_confirm_item_${item.id}'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: GlassSpace.md,
                                vertical: GlassSpace.xsPlus,
                              ),
                              child: Row(
                                children: <Widget>[
                                  Icon(
                                    item.isFolder
                                        ? Icons.folder_outlined
                                        : Icons.insert_drive_file_outlined,
                                    size: 15,
                                    color: palette.textSecondary,
                                  ),
                                  const SizedBox(width: GlassSpace.sm),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          item.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: GlassType.callout,
                                            fontWeight: FontWeight.w500,
                                            color: palette.textPrimary,
                                          ),
                                        ),
                                        if (item.path.isNotEmpty)
                                          Text(
                                            item.path,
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
                                  if (!item.isFolder && item.sizeBytes > 0) ...[
                                    const SizedBox(width: GlassSpace.sm),
                                    Text(
                                      formatBytes(item.sizeBytes),
                                      style: DriveGlassTheme.tabularStyle
                                          .copyWith(
                                            fontSize: GlassType.caption,
                                            color: palette.textSecondary,
                                          ),
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    if (totalBytes > 0) ...<Widget>[
                      const SizedBox(height: GlassSpace.sm),
                      Text(
                        'Total space moved to Trash: ${formatBytes(totalBytes)}',
                        style: DriveGlassTheme.tabularStyle.copyWith(
                          fontSize: GlassType.caption,
                          fontWeight: FontWeight.w600,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: GlassSpace.lg),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: GlassSpace.sm,
                      runSpacing: GlassSpace.sm,
                      children: <Widget>[
                        GlassPill(
                          key: const Key('trash_confirm_cancel'),
                          label: 'Cancel',
                          borderless: true,
                          onTap: onCancel,
                        ),
                        GlassPill(
                          key: const Key('trash_confirm_submit'),
                          icon: Icons.delete_rounded,
                          label:
                              'Move ${items.length == 1 ? '1 Item' : '${items.length} Items'} to Trash',
                          prominent: true,
                          tint: palette.statusRed,
                          onTap: onConfirm,
                        ),
                      ],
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

/// Phase 7 Duplicates Finder view with confidence filter chips, reclaimable
/// space banner, group cards with recommended keeper badges, opt-in content
/// hash verification, and explicit Trash confirmation naming every file.
class DuplicatesView extends StatefulWidget {
  const DuplicatesView({
    super.key,
    required this.hostBridge,
    required this.groups,
    required this.onMoveToTrash,
    this.isLoading = false,
    this.isRescanning = false,
    this.trashProgress,
    this.lastSynced,
    this.scanElapsedMs,
    this.onRescan,
    this.onSyncNow,
    this.onVerifyHash,
    this.onOpenFile,
    this.topInset = GlassToolbar.height + GlassSpace.xl,
  });

  final HostPlatformBridge hostBridge;
  final List<DuplicateGroupItem> groups;
  final Future<void> Function(List<String> fileIds) onMoveToTrash;
  final bool isLoading;
  final bool isRescanning;
  final ({int done, int total, String label})? trashProgress;
  final String? lastSynced;
  final int? scanElapsedMs;
  final VoidCallback? onRescan;
  final VoidCallback? onSyncNow;
  final void Function(DuplicateGroupItem group)? onVerifyHash;

  /// Opens (plays) the file of a double-clicked row.
  final void Function(String fileId)? onOpenFile;
  final double topInset;

  @override
  State<DuplicatesView> createState() => _DuplicatesViewState();
}

class _DuplicatesViewState extends State<DuplicatesView> {
  final ScrollController _scrollController = ScrollController();
  DuplicateTier? _activeFilter;
  final Set<String> _selectedForTrash = <String>{};
  List<TrashConfirmItem>? _pendingConfirmItems;
  bool _trashing = false;
  late Set<String> _eligibleIds = _computeEligibleIds();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  List<DuplicateGroupItem> get _filteredGroups {
    final filter = _activeFilter;
    if (filter == null) return widget.groups;
    return widget.groups.where((g) => g.tier == filter).toList();
  }

  int _countForTier(DuplicateTier tier) =>
      widget.groups.where((g) => g.tier == tier).length;

  int get _totalReclaimable => _filteredGroups.fold<int>(
    0,
    (sum, g) =>
        sum +
        (g.tier == DuplicateTier.confirmedIdentical ? g.reclaimableBytes : 0),
  );

  int get _totalRedundantFiles => _filteredGroups.fold<int>(
    0,
    (sum, g) =>
        sum +
        (g.tier == DuplicateTier.confirmedIdentical && g.files.length > 1
            ? g.files.length - 1
            : 0),
  );

  /// Same rule as the controller: identical, checksum verified (the shell
  /// sets [DuplicateGroupItem.canVerifyHash] only while unverified), keeper known.
  Set<String> _computeEligibleIds() => {
    for (final g in widget.groups)
      if (g.tier == DuplicateTier.confirmedIdentical &&
          !g.canVerifyHash &&
          g.files.any((f) => f.isRecommendedKeeper))
        for (final f in g.files)
          if (!f.isRecommendedKeeper) f.id,
  };

  /// Non-keeper (grey) files currently visible under [_activeFilter] that are
  /// eligible for Trash.
  Set<String> get _visibleEligibleIds => {
    for (final g in _filteredGroups)
      if (g.tier == DuplicateTier.confirmedIdentical &&
          !g.canVerifyHash &&
          g.files.any((f) => f.isRecommendedKeeper))
        for (final f in g.files)
          if (!f.isRecommendedKeeper) f.id,
  };

  @override
  void didUpdateWidget(covariant DuplicatesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.groups, widget.groups)) {
      _eligibleIds = _computeEligibleIds();
    }
    _selectedForTrash.retainAll(_eligibleIds);
  }

  void _toggleFileSelection(String fileId) {
    if (!_eligibleIds.contains(fileId)) return;
    setState(() {
      if (!_selectedForTrash.remove(fileId)) {
        _selectedForTrash.add(fileId);
      }
    });
  }

  void _requestTrashConfirmation(List<DuplicateFileItem> files) {
    if (files.isEmpty || !files.every((f) => _eligibleIds.contains(f.id))) {
      return;
    }
    setState(() {
      _pendingConfirmItems = <TrashConfirmItem>[
        for (final f in files)
          TrashConfirmItem(
            id: f.id,
            name: f.name,
            sizeBytes: f.sizeBytes,
            path: f.relPath,
          ),
      ];
    });
  }

  void _requestTrashSelected() {
    final byId = <String, DuplicateFileItem>{
      for (final g in widget.groups)
        for (final f in g.files) f.id: f,
    };
    final chosen = <DuplicateFileItem>[
      for (final id in _selectedForTrash)
        if (byId.containsKey(id)) byId[id]!,
    ];
    _requestTrashConfirmation(chosen);
  }

  Future<void> _confirmTrash() async {
    final items = _pendingConfirmItems;
    if (items == null || items.isEmpty || _trashing) return;
    final ids = <String>[for (final i in items) i.id];
    if (!ids.every(_eligibleIds.contains)) {
      setState(() => _pendingConfirmItems = null);
      return;
    }
    setState(() {
      _pendingConfirmItems = null;
      _selectedForTrash.removeAll(ids);
      _trashing = true;
    });
    try {
      await widget.onMoveToTrash(ids);
    } finally {
      if (mounted) setState(() => _trashing = false);
    }
  }

  Color _tierColor(DriveGlassPalette palette, DuplicateTier tier) =>
      switch (tier) {
        DuplicateTier.confirmedIdentical => palette.statusGreen,
        DuplicateTier.probable => palette.statusAmber,
        DuplicateTier.visuallySimilar => palette.accent,
      };

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final groups = _filteredGroups;
    final pending = _pendingConfirmItems;

    return Stack(
      children: <Widget>[
        GlassOverlayScrollbar(
          controller: _scrollController,
          padding: EdgeInsets.only(
            top: widget.topInset,
            bottom: GlassSpace.lg,
            right: GlassSpace.xs,
          ),
          child: CustomScrollView(
            key: const Key('duplicates_scroll_view'),
            controller: _scrollController,
            slivers: <Widget>[
              SliverToBoxAdapter(child: SizedBox(height: widget.topInset)),
              SliverPadding(
                padding: const EdgeInsets.symmetric(
                  horizontal: GlassSpace.lgPlus,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _buildHeader(palette),
                      if (widget.isRescanning ||
                          widget.trashProgress != null ||
                          _trashing) ...<Widget>[
                        const SizedBox(height: GlassSpace.sm),
                        _buildProgressStrip(palette),
                      ],
                      const SizedBox(height: GlassSpace.md),
                      _buildReclaimableBanner(palette, groups),
                      const SizedBox(height: GlassSpace.md),
                      _buildFilterRow(palette),
                      const SizedBox(height: GlassSpace.lg),
                    ],
                  ),
                ),
              ),
              if (widget.isLoading)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: CircularProgressIndicator(
                      key: Key('duplicates_loading'),
                    ),
                  ),
                )
              else if (groups.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _buildEmptyState(palette),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(
                    GlassSpace.lgPlus,
                    0,
                    GlassSpace.lgPlus,
                    GlassSpace.xxl * 2,
                  ),
                  sliver: SliverList.separated(
                    itemCount: groups.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: GlassSpace.md),
                    itemBuilder: (context, index) =>
                        _buildGroupCard(palette, groups[index]),
                  ),
                ),
            ],
          ),
        ),
        if (pending != null)
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _pendingConfirmItems = null),
              child: ColoredBox(
                color: GlassMedia.scrimSoft,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(GlassSpace.xl),
                    child: GestureDetector(
                      onTap: () {},
                      child: TrashConfirmationDialog(
                        hostBridge: widget.hostBridge,
                        items: pending,
                        onCancel: () =>
                            setState(() => _pendingConfirmItems = null),
                        onConfirm: () => unawaited(_confirmTrash()),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildHeader(DriveGlassPalette palette) {
    final freshness = widget.lastSynced != null && widget.lastSynced!.isNotEmpty
        ? 'Last synced ${formatIsoDateTime(widget.lastSynced)}'
        : 'Read from local index (0 bytes downloaded)';
    return Semantics(
      header: true,
      child: Wrap(
        spacing: GlassSpace.md,
        runSpacing: GlassSpace.sm,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Duplicates',
                key: const Key('duplicates_title'),
                style: TextStyle(
                  fontFamily: DriveGlassTheme.displayFont,
                  fontSize: GlassType.display,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: GlassSpace.xxs),
              Text(
                '$freshness${widget.scanElapsedMs != null ? ' · Scanned in ${widget.scanElapsedMs}ms' : ''}',
                key: const Key('duplicates_freshness'),
                style: TextStyle(
                  fontSize: GlassType.callout,
                  color: palette.textTertiary,
                ),
              ),
            ],
          ),
          Wrap(
            spacing: GlassSpace.sm,
            runSpacing: GlassSpace.xs,
            children: <Widget>[
              if (_selectedForTrash.isNotEmpty)
                GlassPill(
                  key: const Key('duplicates_trash_selected'),
                  icon: Icons.delete_outline_rounded,
                  label: (_trashing || widget.trashProgress != null)
                      ? 'Moving to Trash…'
                      : 'Move ${_selectedForTrash.length} to Trash…',
                  tint: palette.statusRed,
                  onTap: (_trashing || widget.trashProgress != null)
                      ? null
                      : _requestTrashSelected,
                ),
              if (widget.onRescan != null)
                GlassPill(
                  key: const Key('duplicates_rescan'),
                  icon: Icons.refresh_rounded,
                  label: widget.isRescanning ? 'Rescanning…' : 'Rescan Index',
                  active: widget.isRescanning,
                  onTap: widget.isRescanning ? null : widget.onRescan,
                ),
              if (widget.onSyncNow != null)
                GlassPill(
                  key: const Key('duplicates_sync_now'),
                  icon: Icons.sync_rounded,
                  label: 'Sync Now',
                  onTap: widget.onSyncNow,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProgressStrip(DriveGlassPalette palette) {
    final tp = widget.trashProgress;
    final label = tp != null
        ? tp.label
        : (_trashing
              ? 'Moving selected duplicates to Trash…'
              : 'Rescanning local index for duplicates…');
    final double? value = tp != null && tp.total > 0
        ? (tp.done / tp.total).clamp(0.0, 1.0)
        : null;
    return Container(
      key: const Key('duplicates_progress_strip'),
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.md,
        vertical: GlassSpace.sm,
      ),
      decoration: BoxDecoration(
        color: palette.cardSurface,
        borderRadius: BorderRadius.circular(GlassRadii.control),
        border: Border.all(
          color: palette.hairlineBorder,
          width: GlassControl.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: tp != null || _trashing
                      ? palette.statusRed
                      : palette.accent,
                ),
              ),
              const SizedBox(width: GlassSpace.sm),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: GlassType.caption,
                    fontWeight: FontWeight.w500,
                    color: palette.textSecondary,
                  ),
                ),
              ),
              if (value != null)
                Text(
                  '${(value * 100).round()}%',
                  style: DriveGlassTheme.tabularStyle.copyWith(
                    fontSize: GlassType.caption,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: GlassSpace.xsPlus),
          ClipRRect(
            borderRadius: BorderRadius.circular(GlassRadii.pill),
            child: LinearProgressIndicator(
              value: value,
              minHeight: 4,
              backgroundColor: palette.controlSurface,
              color: tp != null || _trashing
                  ? palette.statusRed
                  : palette.accent,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReclaimableBanner(
    DriveGlassPalette palette,
    List<DuplicateGroupItem> groups,
  ) {
    final reclaimable = _totalReclaimable;
    final redundantCount = _totalRedundantFiles;
    return Semantics(
      label:
          'Reclaimable space ${formatBytes(reclaimable)} across ${groups.length} duplicate groups and $redundantCount redundant files',
      child: Container(
        key: const Key('duplicates_reclaimable_banner'),
        padding: const EdgeInsets.all(GlassSpace.lg),
        decoration: BoxDecoration(
          color: palette.cardSurface,
          borderRadius: BorderRadius.circular(GlassRadii.card),
          border: Border.all(
            color: palette.hairlineBorder,
            width: GlassControl.hairline,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: palette.accentSoft,
                    borderRadius: BorderRadius.circular(GlassRadii.control),
                  ),
                  child: Icon(
                    Icons.copy_all_rounded,
                    size: 20,
                    color: palette.accent,
                  ),
                ),
                const SizedBox(width: GlassSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        formatBytes(reclaimable),
                        key: const Key('duplicates_reclaimable_bytes'),
                        style: DriveGlassTheme.tabularStyle.copyWith(
                          fontFamily: DriveGlassTheme.displayFont,
                          fontSize: GlassType.headline,
                          fontWeight: FontWeight.w700,
                          color: palette.textPrimary,
                        ),
                      ),
                      Text(
                        'Reclaimable across ${formatIntWithCommas(groups.length)} '
                        '${groups.length == 1 ? 'group' : 'groups'} '
                        '(${formatIntWithCommas(redundantCount)} redundant '
                        '${redundantCount == 1 ? 'file' : 'files'})',
                        style: TextStyle(
                          fontSize: GlassType.callout,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: GlassSpace.sm),
            Text(
              'Files are never auto-deleted — every removal goes to Trash after confirmation.',
              style: TextStyle(
                fontSize: GlassType.caption,
                color: palette.textTertiary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterRow(DriveGlassPalette palette) {
    final visibleEligible = _visibleEligibleIds;
    final allSelected =
        visibleEligible.isNotEmpty &&
        visibleEligible.every(_selectedForTrash.contains);
    return Wrap(
      spacing: GlassSpace.sm,
      runSpacing: GlassSpace.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        GlassPill(
          key: const Key('dup_filter_all'),
          chip: true,
          active: _activeFilter == null,
          label: 'All (${widget.groups.length})',
          onTap: () => setState(() => _activeFilter = null),
        ),
        for (final tier in DuplicateTier.values)
          GlassPill(
            key: Key('dup_filter_${tier.name}'),
            chip: true,
            active: _activeFilter == tier,
            label: '${tier.label} (${_countForTier(tier)})',
            onTap: () => setState(
              () => _activeFilter = _activeFilter == tier ? null : tier,
            ),
          ),
        if (visibleEligible.isNotEmpty)
          GlassPill(
            key: const Key('dup_select_all_redundant'),
            chip: true,
            active: allSelected,
            icon: allSelected
                ? Icons.deselect_rounded
                : Icons.select_all_rounded,
            label: allSelected
                ? 'Deselect All'
                : 'Select All Redundant (${formatIntWithCommas(visibleEligible.length)})',
            onTap: () => setState(() {
              if (allSelected) {
                _selectedForTrash.removeAll(visibleEligible);
              } else {
                _selectedForTrash.addAll(visibleEligible);
              }
            }),
          ),
      ],
    );
  }

  Widget _buildGroupCard(DriveGlassPalette palette, DuplicateGroupItem group) {
    final tierColor = _tierColor(palette, group.tier);
    final nonKeepers = group.files
        .where((f) => !f.isRecommendedKeeper)
        .toList();
    final keeper = group.files.where((f) => f.isRecommendedKeeper).firstOrNull;
    final keeperReason = group.keeperReason.isNotEmpty
        ? group.keeperReason
        : (keeper?.keeperReason ?? 'Recommended keeper');

    return Container(
      key: Key('dup_group_${group.id}'),
      padding: const EdgeInsets.all(GlassSpace.lg),
      decoration: BoxDecoration(
        color: palette.cardSurface,
        borderRadius: BorderRadius.circular(GlassRadii.card),
        border: Border.all(
          color: palette.hairlineBorder,
          width: GlassControl.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            spacing: GlassSpace.sm,
            runSpacing: GlassSpace.sm,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Wrap(
                spacing: GlassSpace.sm,
                runSpacing: GlassSpace.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: GlassSpace.sm,
                      vertical: GlassSpace.xxs,
                    ),
                    decoration: BoxDecoration(
                      color: tierColor.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(GlassRadii.pill),
                      border: Border.all(
                        color: tierColor.withValues(alpha: 0.4),
                        width: GlassControl.hairline,
                      ),
                    ),
                    child: Text(
                      group.tier.label,
                      style: TextStyle(
                        fontSize: GlassType.caption,
                        fontWeight: FontWeight.w600,
                        color: tierColor,
                      ),
                    ),
                  ),
                  Text(
                    group.tier == DuplicateTier.confirmedIdentical
                        ? '${group.files.length} copies · Save ${formatBytes(group.reclaimableBytes)}'
                        : '${group.files.length} candidates · Verify before cleanup',
                    style: DriveGlassTheme.tabularStyle.copyWith(
                      fontSize: GlassType.callout,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: GlassSpace.sm,
                runSpacing: GlassSpace.xs,
                children: <Widget>[
                  if (group.canVerifyHash && widget.onVerifyHash != null)
                    GlassPill(
                      key: Key('dup_verify_hash_${group.id}'),
                      chip: true,
                      icon: Icons.fingerprint_rounded,
                      label: group.hashVerificationQueued
                          ? 'Hash Check Queued'
                          : 'Verify Content Hash',
                      onTap: group.hashVerificationQueued
                          ? null
                          : () => widget.onVerifyHash!(group),
                    ),
                  if (group.tier == DuplicateTier.confirmedIdentical &&
                      keeper != null)
                    GlassPill(
                      key: Key('dup_trash_group_${group.id}'),
                      chip: true,
                      icon: Icons.delete_outline_rounded,
                      label: _trashing ? 'Moving to Trash…' : 'Move to Trash…',
                      tint: palette.statusRed,
                      onTap:
                          _trashing ||
                              nonKeepers.isEmpty ||
                              !nonKeepers.every(
                                (f) => _eligibleIds.contains(f.id),
                              )
                          ? null
                          : () => _requestTrashConfirmation(nonKeepers),
                    ),
                ],
              ),
            ],
          ),
          if (keeperReason.isNotEmpty) ...<Widget>[
            const SizedBox(height: GlassSpace.xsPlus),
            Text(
              'Keeper reason: $keeperReason',
              style: TextStyle(
                fontSize: GlassType.caption,
                color: palette.textSecondary,
              ),
            ),
          ],
          const SizedBox(height: GlassSpace.smPlus),
          for (final file in group.files) ...<Widget>[
            _buildFileRow(palette, file),
            const SizedBox(height: GlassSpace.xsPlus),
          ],
        ],
      ),
    );
  }

  Widget _buildFileRow(DriveGlassPalette palette, DuplicateFileItem file) {
    final selected = _selectedForTrash.contains(file.id);
    final isKeeper = file.isRecommendedKeeper;
    return Semantics(
      label:
          '${file.name}, ${formatBytes(file.sizeBytes)}, ${isKeeper ? 'recommended keeper' : (selected ? 'selected for trash' : 'duplicate copy')}',
      child: Container(
        key: Key('dup_file_${file.id}'),
        padding: const EdgeInsets.symmetric(
          horizontal: GlassSpace.md,
          vertical: GlassSpace.sm,
        ),
        decoration: BoxDecoration(
          color: isKeeper
              ? palette.statusGreen.withValues(alpha: 0.08)
              : (selected ? palette.accentSoft : palette.controlSurface),
          borderRadius: BorderRadius.circular(GlassRadii.control),
          border: Border.all(
            color: isKeeper
                ? palette.statusGreen.withValues(alpha: 0.35)
                : (selected ? palette.accentBorder : palette.hairlineBorder),
            width: GlassControl.hairline,
          ),
        ),
        child: Row(
          children: <Widget>[
            GlassPressable(
              key: Key('dup_select_${file.id}'),
              tooltip: !_eligibleIds.contains(file.id)
                  ? 'Keeper or unverified file'
                  : selected
                  ? 'Deselect for Trash'
                  : 'Select to Move to Trash',
              onTap: _eligibleIds.contains(file.id)
                  ? () => _toggleFileSelection(file.id)
                  : null,
              builder: (_, _, _) => Icon(
                selected
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                size: 18,
                color: selected ? palette.accent : palette.textTertiary,
              ),
            ),
            const SizedBox(width: GlassSpace.smPlus),
            Expanded(
              // Not on the checkbox: a double-tap there would delay its tap.
              child: GestureDetector(
                key: Key('dup_open_${file.id}'),
                behavior: HitTestBehavior.opaque,
                onDoubleTap: widget.onOpenFile == null
                    ? null
                    : () => widget.onOpenFile!(file.id),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Wrap(
                      spacing: GlassSpace.xsPlus,
                      runSpacing: GlassSpace.xxs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: GlassType.body,
                            fontWeight: FontWeight.w500,
                            color: palette.textPrimary,
                          ),
                        ),
                        if (isKeeper)
                          Container(
                            key: Key('dup_keeper_badge_${file.id}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: GlassSpace.xsPlus,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: palette.statusGreen.withValues(
                                alpha: 0.18,
                              ),
                              borderRadius: BorderRadius.circular(
                                GlassRadii.pill,
                              ),
                            ),
                            child: Text(
                              file.keeperReason != null &&
                                      file.keeperReason!.isNotEmpty
                                  ? 'Keep · ${file.keeperReason}'
                                  : 'Recommended Keeper',
                              style: TextStyle(
                                fontSize: GlassType.micro,
                                fontWeight: FontWeight.w600,
                                color: palette.statusGreen,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: GlassSpace.xxs),
                    Text(
                      <String>[
                        if (file.relPath.isNotEmpty)
                          parentFolderLabel(file.relPath),
                        formatBytes(file.sizeBytes),
                        if (file.modifiedTime.isNotEmpty)
                          formatIsoDate(file.modifiedTime),
                        if (file.resolutionLabel.isNotEmpty)
                          file.resolutionLabel,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontSize: GlassType.caption,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (file.shared)
              Padding(
                padding: const EdgeInsets.only(left: GlassSpace.xs),
                child: Tooltip(
                  message: 'Shared',
                  child: Icon(
                    Icons.people_alt_rounded,
                    size: 14,
                    color: palette.textSecondary,
                  ),
                ),
              ),
            if (file.starred)
              Padding(
                padding: const EdgeInsets.only(left: GlassSpace.xs),
                child: Tooltip(
                  message: 'Starred',
                  child: Icon(
                    Icons.star_rounded,
                    size: 14,
                    color: palette.statusAmber,
                  ),
                ),
              ),
            if (file.tagged)
              Padding(
                padding: const EdgeInsets.only(left: GlassSpace.xs),
                child: Tooltip(
                  message: 'Tagged',
                  child: Icon(
                    Icons.label_rounded,
                    size: 14,
                    color: palette.accent,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(DriveGlassPalette palette) {
    final filtered = _activeFilter != null;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Padding(
          padding: const EdgeInsets.all(GlassSpace.xxl),
          child: Column(
            key: const Key('duplicates_empty_state'),
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.verified_rounded,
                size: 40,
                color: palette.statusGreen,
              ),
              const SizedBox(height: GlassSpace.md),
              Text(
                filtered
                    ? 'No ${_activeFilter!.label.toLowerCase()} duplicates'
                    : 'No duplicates found',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: DriveGlassTheme.displayFont,
                  fontSize: GlassType.headline,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: GlassSpace.xsPlus),
              Text(
                filtered
                    ? 'Switch to All to inspect other duplicate confidence tiers.'
                    : 'Your indexed Google Drive library has no duplicate files right now.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: GlassType.body,
                  color: palette.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
