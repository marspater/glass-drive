import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show NativeMenuEntry, formatBytes;
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'glass_toolbar.dart';
import 'motion_scope.dart';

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

/// Canonical alias for [TrashConfirmItem] used by shell modal hoisting.
typedef TrashConfirmationItem = TrashConfirmItem;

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
      },
      child: Material(
        type: MaterialType.transparency,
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
                          child: ExcludeSemantics(
                            child: Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                              color: palette.statusAmber,
                            ),
                          ),
                        ),
                        const SizedBox(width: GlassSpace.md),
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              title,
                              style: GlassText.title(
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: GlassSpace.smPlus),
                    Text(
                      summary,
                      style: GlassText.callout(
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
                        child: items.length <= 4
                            ? SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(
                                  vertical: GlassSpace.xs,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    for (var i = 0; i < items.length; i++) ...[
                                      if (i > 0)
                                        Divider(
                                          height: 1,
                                          color: palette.hairlineBorder,
                                        ),
                                      _buildTrashItemRow(items[i], palette),
                                    ],
                                  ],
                                ),
                              )
                            : ListView.separated(
                                padding: const EdgeInsets.symmetric(
                                  vertical: GlassSpace.xs,
                                ),
                                itemCount: items.length,
                                separatorBuilder: (_, _) => Divider(
                                  height: 1,
                                  color: palette.hairlineBorder,
                                ),
                                itemBuilder: (context, index) =>
                                    _buildTrashItemRow(items[index], palette),
                              ),
                      ),
                    ),
                    if (totalBytes > 0) ...<Widget>[
                      const SizedBox(height: GlassSpace.sm),
                      Text(
                        'Total space moved to Trash: ${formatBytes(totalBytes)}',
                        style: GlassText.captionStrong(
                          color: palette.textSecondary,
                          tabular: true,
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
                          action: true,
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

  Widget _buildTrashItemRow(TrashConfirmItem item, DriveGlassPalette palette) {
    return Padding(
      key: Key('trash_confirm_item_${item.id}'),
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.md,
        vertical: GlassSpace.xsPlus,
      ),
      child: Row(
        children: <Widget>[
          ExcludeSemantics(
            child: Icon(
              item.isFolder
                  ? Icons.folder_outlined
                  : Icons.insert_drive_file_outlined,
              size: 15,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(width: GlassSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.callout(
                    weight: FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
                if (item.path.isNotEmpty)
                  Text(
                    item.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GlassText.micro(
                      weight: FontWeight.w400,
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
              style: GlassText.caption(
                color: palette.textSecondary,
                tabular: true,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Thrown by [DuplicatesView.onMoveToTrash] when nothing was moved to Trash:
/// the view puts the checkboxes back.
class DuplicateTrashFailed implements Exception {
  const DuplicateTrashFailed();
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
    this.onRequestTrashConfirmation,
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
  final Future<bool> Function({
    required String title,
    required List<TrashConfirmationItem> items,
  })?
  onRequestTrashConfirmation;
  final bool isLoading;
  final bool isRescanning;
  final ({int done, int total, String label})? trashProgress;
  final String? lastSynced;
  final int? scanElapsedMs;
  final VoidCallback? onRescan;
  final VoidCallback? onSyncNow;
  final void Function(DuplicateGroupItem group)? onVerifyHash;

  /// Opens (plays) the file of a double-clicked row or keyboard Open button.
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
    final items = <TrashConfirmItem>[
      for (final f in files)
        TrashConfirmItem(
          id: f.id,
          name: f.name,
          sizeBytes: f.sizeBytes,
          path: f.relPath,
        ),
    ];
    final hostConfirm = widget.onRequestTrashConfirmation;
    if (hostConfirm != null) {
      unawaited(_confirmViaHost(hostConfirm, items));
      return;
    }
    setState(() {
      _pendingConfirmItems = items;
    });
  }

  Future<void> _confirmViaHost(
    Future<bool> Function({
      required String title,
      required List<TrashConfirmationItem> items,
    })
    hostConfirm,
    List<TrashConfirmItem> items,
  ) async {
    if (_trashing) return;
    final confirmed = await hostConfirm(
      title: 'Move to Google Drive Trash?',
      items: items,
    );
    if (!confirmed || !mounted) return;
    await _executeTrashItems(items);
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
    setState(() => _pendingConfirmItems = null);
    await _executeTrashItems(items);
  }

  Future<void> _executeTrashItems(List<TrashConfirmItem> items) async {
    if (items.isEmpty || _trashing) return;
    final ids = <String>[for (final i in items) i.id];
    if (!ids.every(_eligibleIds.contains)) return;
    setState(() {
      _selectedForTrash.removeAll(ids);
      _trashing = true;
    });
    try {
      await widget.onMoveToTrash(ids);
    } on DuplicateTrashFailed {
      if (mounted) setState(() => _selectedForTrash.addAll(ids));
    } finally {
      if (mounted) setState(() => _trashing = false);
    }
  }

  Color _tierColor(DriveGlassPalette palette, DuplicateTier tier) =>
      switch (tier) {
        DuplicateTier.confirmedIdentical => palette.statusGreen,
        DuplicateTier.probable => palette.statusAmber,
        DuplicateTier.visuallySimilar => palette.accentText,
      };

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final groups = _filteredGroups;
    final pending = _pendingConfirmItems;
    final showProgress =
        widget.isRescanning || widget.trashProgress != null || _trashing;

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
                      Padding(
                        padding: EdgeInsets.only(
                          top: showProgress ? GlassSpace.sm : 0,
                        ),
                        child: _buildProgressStrip(palette, showProgress),
                      ),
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
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(
                    GlassSpace.lgPlus,
                    0,
                    GlassSpace.lgPlus,
                    GlassSpace.xxl * 2,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: _buildLoadingSkeleton(palette),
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
        Positioned.fill(
          child: GlassModalHost(
            modal: pending == null
                ? null
                : GlassModalScrim(
                    key: const ValueKey<String>(
                      'duplicates_trash_confirm_modal',
                    ),
                    semanticLabel: 'Move to Google Drive Trash?',
                    onDismiss: () =>
                        setState(() => _pendingConfirmItems = null),
                    child: Padding(
                      padding: const EdgeInsets.all(GlassSpace.xl),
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
      ],
    );
  }

  Widget _buildLoadingSkeleton(DriveGlassPalette palette) {
    Widget groupSkeleton() => Container(
      padding: const EdgeInsets.all(GlassSpace.lg),
      decoration: ShapeDecoration(
        color: palette.cardSurface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(GlassRadii.card),
          side: BorderSide(
            color: palette.hairlineBorder,
            width: GlassControl.hairline,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              GlassShimmerBox(
                width: 120,
                height: 20,
                borderRadius: BorderRadius.circular(GlassRadii.pill),
              ),
              const SizedBox(width: GlassSpace.sm),
              GlassShimmerBox(
                width: 150,
                height: 14,
                borderRadius: BorderRadius.circular(GlassRadii.badge),
              ),
            ],
          ),
          const SizedBox(height: GlassSpace.md),
          GlassShimmerBox(
            height: 52,
            borderRadius: BorderRadius.circular(GlassRadii.control),
          ),
          const SizedBox(height: GlassSpace.xsPlus),
          GlassShimmerBox(
            height: 52,
            borderRadius: BorderRadius.circular(GlassRadii.control),
          ),
        ],
      ),
    );

    return Semantics(
      key: const Key('duplicates_loading'),
      label: 'Scanning for duplicate files',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            groupSkeleton(),
            const SizedBox(height: GlassSpace.md),
            groupSkeleton(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(DriveGlassPalette palette) {
    final freshness = widget.lastSynced != null && widget.lastSynced!.isNotEmpty
        ? 'Last synced ${formatIsoDateTime(widget.lastSynced)}'
        : 'Read from local index (0 bytes downloaded)';
    return Wrap(
      spacing: GlassSpace.md,
      runSpacing: GlassSpace.sm,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Semantics(
              header: true,
              child: Text(
                'Duplicates',
                key: const Key('duplicates_title'),
                style: GlassText.display(color: palette.textPrimary),
              ),
            ),
            const SizedBox(height: GlassSpace.xxs),
            Text(
              '$freshness${widget.scanElapsedMs != null ? ' · Scanned in ${widget.scanElapsedMs}ms' : ''}',
              key: const Key('duplicates_freshness'),
              style: GlassText.callout(
                color: palette.textTertiary,
                tabular: true,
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
                action: true,
                onTap: (_trashing || widget.trashProgress != null)
                    ? null
                    : _requestTrashSelected,
              ),
            if (widget.onRescan != null)
              GlassSpinRefreshPill(
                key: const Key('duplicates_rescan'),
                busy: widget.isRescanning,
                label: widget.isRescanning ? 'Rescanning…' : 'Rescan Index',
                onTap: widget.isRescanning ? null : widget.onRescan,
              ),
            if (widget.onSyncNow != null)
              GlassSpinRefreshPill(
                key: const Key('duplicates_sync_now'),
                icon: Icons.sync_rounded,
                label: 'Sync Now',
                onTap: widget.onSyncNow,
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildProgressStrip(DriveGlassPalette palette, bool visible) {
    final tp = widget.trashProgress;
    final isTrash = tp != null || _trashing;
    final label = tp != null
        ? tp.label
        : (_trashing
              ? 'Moving selected duplicates to Trash…'
              : 'Rescanning local index for duplicates…');
    final double? value = tp != null && tp.total > 0
        ? (tp.done / tp.total).clamp(0.0, 1.0)
        : null;
    return GlassProgressStrip(
      key: const Key('duplicates_progress_strip'),
      visible: visible,
      label: label,
      progress: value,
      icon: isTrash ? Icons.delete_outline_rounded : Icons.sync_rounded,
      accentColor: isTrash ? palette.statusRed : palette.accent,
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
        decoration: ShapeDecoration(
          color: palette.cardSurface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(GlassRadii.card),
            side: BorderSide(
              color: palette.hairlineBorder,
              width: GlassControl.hairline,
            ),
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
                  child: ExcludeSemantics(
                    child: Icon(
                      Icons.copy_all_rounded,
                      size: 20,
                      color: palette.accentText,
                    ),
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
                        style: GlassText.headline(
                          weight: FontWeight.w700,
                          color: palette.textPrimary,
                          tabular: true,
                        ),
                      ),
                      Text(
                        'Reclaimable across ${formatIntWithCommas(groups.length)} '
                        '${groups.length == 1 ? 'group' : 'groups'} '
                        '(${formatIntWithCommas(redundantCount)} redundant '
                        '${redundantCount == 1 ? 'file' : 'files'})',
                        style: GlassText.callout(
                          color: palette.textSecondary,
                          tabular: true,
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
              style: GlassText.caption(color: palette.textTertiary),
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
          action: true,
          active: _activeFilter == null,
          label: 'All (${widget.groups.length})',
          onTap: () => setState(() => _activeFilter = null),
        ),
        for (final tier in DuplicateTier.values)
          GlassPill(
            key: Key('dup_filter_${tier.name}'),
            chip: true,
            action: true,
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
            action: true,
            active: allSelected,
            toggled: allSelected,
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
      decoration: ShapeDecoration(
        color: palette.cardSurface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(GlassRadii.card),
          side: BorderSide(
            color: palette.hairlineBorder,
            width: GlassControl.hairline,
          ),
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
                      style: GlassText.captionStrong(color: tierColor),
                    ),
                  ),
                  Text(
                    group.tier == DuplicateTier.confirmedIdentical
                        ? '${group.files.length} copies · Save ${formatBytes(group.reclaimableBytes)}'
                        : '${group.files.length} candidates · Verify before cleanup',
                    style: GlassText.calloutStrong(
                      color: palette.textPrimary,
                      tabular: true,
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
                      action: true,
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
                      action: true,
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
              style: GlassText.caption(color: palette.textSecondary),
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

  /// The row's own menu: the actions a duplicate copy actually has here.
  Future<void> _showFileMenu(DuplicateFileItem file, Offset position) async {
    final selected = _selectedForTrash.contains(file.id);
    final eligible = _eligibleIds.contains(file.id);
    final action = await widget.hostBridge.showNativeContextMenu(
      position: position,
      items: <NativeMenuEntry>[
        NativeMenuEntry(
          id: 'open',
          title: 'Open',
          enabled: widget.onOpenFile != null,
          shortcut: '⌘O',
        ),
        const NativeMenuEntry.separator(),
        NativeMenuEntry(
          id: 'toggle_trash',
          title: selected ? 'Deselect for Trash' : 'Select for Trash',
          enabled: eligible,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'open':
        widget.onOpenFile?.call(file.id);
      case 'toggle_trash':
        _toggleFileSelection(file.id);
    }
  }

  Widget _buildFileRow(DriveGlassPalette palette, DuplicateFileItem file) {
    final selected = _selectedForTrash.contains(file.id);
    final isKeeper = file.isRecommendedKeeper;
    final eligible = _eligibleIds.contains(file.id);
    return Semantics(
      label:
          '${file.name}, ${formatBytes(file.sizeBytes)}, ${isKeeper ? 'recommended keeper' : (selected ? 'selected for trash' : 'duplicate copy')}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapDown: (details) =>
            unawaited(_showFileMenu(file, details.globalPosition)),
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
              GlassCheckbox(
                key: Key('dup_select_${file.id}'),
                value: selected,
                tooltip: !eligible
                    ? 'Keeper or unverified file'
                    : selected
                    ? 'Deselect for Trash'
                    : 'Select to Move to Trash',
                semanticLabel: !eligible
                    ? '${file.name}, keeper or unverified file, cannot select for Trash'
                    : 'Select ${file.name} to move to Trash',
                onChanged: eligible
                    ? (_) => _toggleFileSelection(file.id)
                    : null,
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
                            style: GlassText.bodyMedium(
                              color: palette.textPrimary,
                            ),
                          ),
                          if (isKeeper)
                            Container(
                              key: Key('dup_keeper_badge_${file.id}'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: GlassSpace.xsPlus,
                                vertical: GlassSpace.xxs,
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
                                style: GlassText.micro(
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
                        style: GlassText.caption(
                          color: palette.textSecondary,
                          tabular: true,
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
                      color: palette.accentText,
                    ),
                  ),
                ),
              if (widget.onOpenFile != null)
                Padding(
                  padding: const EdgeInsets.only(left: GlassSpace.xs),
                  child: GlassPill(
                    key: Key('dup_open_btn_${file.id}'),
                    chip: true,
                    borderless: true,
                    action: true,
                    icon: Icons.open_in_new_rounded,
                    tooltip: 'Open ${file.name}',
                    semanticLabel: 'Open ${file.name}',
                    onTap: () => widget.onOpenFile!(file.id),
                  ),
                ),
            ],
          ),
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
          child: Semantics(
            liveRegion: true,
            child: Column(
              key: const Key('duplicates_empty_state'),
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ExcludeSemantics(
                  child: Icon(
                    Icons.verified_rounded,
                    size: 40,
                    color: palette.statusGreen,
                  ),
                ),
                const SizedBox(height: GlassSpace.md),
                Text(
                  filtered
                      ? 'No ${_activeFilter!.label.toLowerCase()} duplicates'
                      : 'No duplicates found',
                  textAlign: TextAlign.center,
                  style: GlassText.headline(color: palette.textPrimary),
                ),
                const SizedBox(height: GlassSpace.xsPlus),
                Text(
                  filtered
                      ? 'Switch to All to inspect other duplicate confidence tiers.'
                      : 'Your indexed Google Drive library has no duplicate files right now.',
                  textAlign: TextAlign.center,
                  style: GlassText.body(color: palette.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
