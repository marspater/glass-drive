import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show formatBytes;
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'duplicates_view.dart'
    show TrashConfirmItem, TrashConfirmationDialog, TrashConfirmationItem;
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'glass_toolbar.dart';
import 'motion_scope.dart';
import '../../core/platform/glass_environment.dart';

export 'duplicates_view.dart' show TrashConfirmItem, TrashConfirmationItem;

/// One empty folder eligible to be moved to Trash.
class EmptyFolderEntry {
  const EmptyFolderEntry({
    required this.id,
    required this.name,
    required this.relPath,
  });

  final String id;
  final String name;
  final String relPath;
}

/// One stale upload temporary: a file another client left half-written on
/// Drive. It is never in the library index, only in the cleanup report.
class TransientArtifactEntry {
  const TransientArtifactEntry({
    required this.id,
    required this.name,
    required this.relPath,
    required this.sizeBytes,
  });

  final String id;
  final String name;
  final String relPath;
  final int sizeBytes;
}

/// Informational-only file row (Largest / Oldest — never recommended for deletion).
class CleanupInfoFileEntry {
  const CleanupInfoFileEntry({
    required this.id,
    required this.name,
    required this.relPath,
    required this.sizeBytes,
    this.modifiedTime = '',
    this.isInformationalOnly = true,
  });

  final String id;
  final String name;
  final String relPath;
  final int sizeBytes;
  final String modifiedTime;
  final bool isInformationalOnly;
}

/// Complete view-model rendered by [CleanupView] straight from the local index.
class CleanupAssistantData {
  const CleanupAssistantData({
    required this.duplicateGroupCount,
    required this.duplicateRedundantCount,
    required this.duplicateReclaimableBytes,
    required this.emptyFolders,
    this.transientArtifacts = const <TransientArtifactEntry>[],
    required this.vfsCacheBytes,
    required this.thumbCacheBytes,
    required this.driveTrashBytes,
    this.driveTrashCount = 0,
    this.vfsCachePolicy = '',
    this.thumbFileCount = 0,
    this.largestFiles = const <CleanupInfoFileEntry>[],
    this.oldestFiles = const <CleanupInfoFileEntry>[],
    this.lastSynced,
  });

  final int duplicateGroupCount;
  final int duplicateRedundantCount;
  final int duplicateReclaimableBytes;
  final List<EmptyFolderEntry> emptyFolders;

  /// Upload temporaries hidden from the library; trashable, never deletable.
  final List<TransientArtifactEntry> transientArtifacts;
  final int vfsCacheBytes;
  final String vfsCachePolicy;
  final int thumbCacheBytes;
  final int thumbFileCount;
  final int driveTrashBytes;
  final int driveTrashCount;
  final List<CleanupInfoFileEntry> largestFiles;
  final List<CleanupInfoFileEntry> oldestFiles;
  final String? lastSynced;
}

/// Phase 7 Smart Cleanup Assistant view.
///
/// Shows actionable cleanup cards (duplicates, empty folders, local caches,
/// Drive trash info) with clear reasons and byte savings, plus strictly
/// informational-only Largest & Oldest sections (never recommended for
/// deletion). Every Drive removal goes strictly through Trash after explicit
/// confirmation naming every item.
class CleanupView extends StatefulWidget {
  const CleanupView({
    super.key,
    required this.hostBridge,
    required this.data,
    required this.onMoveToTrash,
    this.onTrashTransientArtifacts,
    this.onRequestTrashConfirmation,
    this.isLoading = false,
    this.loadFailed = false,
    this.isRefreshing = false,
    this.isClearingVfs = false,
    this.isClearingThumbs = false,
    this.onReviewDuplicates,
    this.onClearVfsCache,
    this.onClearThumbnailCache,
    this.onOpenDriveTrash,
    this.onViewTrashScope,
    this.onSyncNow,
    this.onRefresh,
    this.onInspectFile,
    this.topInset = GlassToolbar.height + GlassSpace.xl,
  });

  final HostPlatformBridge hostBridge;
  final CleanupAssistantData? data;
  final Future<void> Function(List<String> ids) onMoveToTrash;

  /// Moves stale upload temporaries to the Trash. They are not library items,
  /// so they do not go through the empty-folder path.
  final Future<void> Function(List<String> ids)? onTrashTransientArtifacts;
  final Future<bool> Function({
    required String title,
    required List<TrashConfirmationItem> items,
  })?
  onRequestTrashConfirmation;
  final bool isLoading;

  /// The last load failed: say so and offer a retry.
  final bool loadFailed;
  final bool isRefreshing;
  final bool isClearingVfs;
  final bool isClearingThumbs;
  final VoidCallback? onReviewDuplicates;
  final VoidCallback? onClearVfsCache;
  final VoidCallback? onClearThumbnailCache;
  final VoidCallback? onOpenDriveTrash;
  final VoidCallback? onViewTrashScope;
  final VoidCallback? onSyncNow;
  final VoidCallback? onRefresh;
  final ValueChanged<String>? onInspectFile;
  final double topInset;

  @override
  State<CleanupView> createState() => _CleanupViewState();
}

class _CleanupViewState extends State<CleanupView> {
  final ScrollController _scrollController = ScrollController();
  List<TrashConfirmItem>? _pendingConfirmItems;
  String _pendingConfirmTitle = _emptyFoldersTrashTitle;
  Future<void> Function(List<String> ids)? _pendingConfirmAction;
  bool _trashing = false;
  bool _confirmingClearThumbs = false;
  final FocusNode _cancelClearThumbs = FocusNode(
    debugLabel: 'cancel_clear_thumbs',
  );

  static const String _emptyFoldersTrashTitle = 'Move Empty Folders to Trash?';
  static const String _artifactsTrashTitle =
      'Move Upload Temporaries to Trash?';

  @override
  void dispose() {
    _scrollController.dispose();
    _cancelClearThumbs.dispose();
    super.dispose();
  }

  void _confirmTrashFolders(List<EmptyFolderEntry> folders) {
    if (folders.isEmpty) return;
    final items = <TrashConfirmItem>[
      for (final f in folders)
        TrashConfirmItem(
          id: f.id,
          name: f.name,
          path: f.relPath,
          isFolder: true,
        ),
    ];
    final hostConfirm = widget.onRequestTrashConfirmation;
    if (hostConfirm != null) {
      unawaited(_confirmViaHost(hostConfirm, items));
      return;
    }
    setState(() {
      _pendingConfirmItems = items;
      _pendingConfirmTitle = _emptyFoldersTrashTitle;
      _pendingConfirmAction = widget.onMoveToTrash;
    });
  }

  void _confirmTrashArtifacts(List<TransientArtifactEntry> artifacts) {
    final action = widget.onTrashTransientArtifacts;
    if (artifacts.isEmpty || action == null) return;
    setState(() {
      _pendingConfirmItems = <TrashConfirmItem>[
        for (final a in artifacts)
          TrashConfirmItem(
            id: a.id,
            name: a.name,
            path: a.relPath,
            sizeBytes: a.sizeBytes,
          ),
      ];
      _pendingConfirmTitle = _artifactsTrashTitle;
      _pendingConfirmAction = action;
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
      title: 'Move Empty Folders to Trash?',
      items: items,
    );
    if (!confirmed || !mounted) return;
    await _executeTrashIds(<String>[for (final i in items) i.id]);
  }

  Future<void> _executeConfirmTrash() async {
    final items = _pendingConfirmItems;
    if (items == null || items.isEmpty || _trashing) return;
    final ids = <String>[for (final i in items) i.id];
    final action = _pendingConfirmAction ?? widget.onMoveToTrash;
    setState(() => _pendingConfirmItems = null);
    await _executeTrashIds(ids, action);
  }

  Future<void> _executeTrashIds(
    List<String> ids, [
    Future<void> Function(List<String> ids)? action,
  ]) async {
    if (ids.isEmpty || _trashing) return;
    setState(() => _trashing = true);
    try {
      await (action ?? widget.onMoveToTrash)(ids);
    } finally {
      if (mounted) setState(() => _trashing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final data = widget.data;
    final pending = _pendingConfirmItems;
    final showProgress = (widget.isRefreshing || _trashing) && data != null;
    final retry = widget.isRefreshing ? null : widget.onRefresh;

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
            key: const Key('cleanup_scroll_view'),
            controller: _scrollController,
            slivers: <Widget>[
              SliverToBoxAdapter(child: SizedBox(height: widget.topInset)),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  GlassSpace.lgPlus,
                  0,
                  GlassSpace.lgPlus,
                  GlassSpace.xxl * 2,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _buildHeader(palette, data),
                      Padding(
                        padding: EdgeInsets.only(
                          top: showProgress ? GlassSpace.md : 0,
                        ),
                        child: _buildProgressStrip(palette, showProgress),
                      ),
                      const SizedBox(height: GlassSpace.lg),
                      if (widget.isLoading && data == null)
                        _buildLoadingSkeleton(palette)
                      else if (data == null && widget.loadFailed)
                        GlassLoadFailure(
                          message: 'Could not load cleanup suggestions',
                          onRetry: retry,
                        )
                      else if (data == null)
                        Padding(
                          padding: const EdgeInsets.all(GlassSpace.xxl),
                          child: Center(
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                'No cleanup suggestions loaded yet.',
                                style: GlassText.body(
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        )
                      else ...<Widget>[
                        if (widget.loadFailed) ...<Widget>[
                          GlassLoadFailure(
                            compact: true,
                            message: 'Could not refresh. These are earlier suggestions.',
                            onRetry: retry,
                          ),
                          const SizedBox(height: GlassSpace.md),
                        ],
                        _buildSectionLabel(palette, 'RECOMMENDED CLEANUP'),
                        const SizedBox(height: GlassSpace.sm),
                        _buildDuplicatesCard(palette, data),
                        const SizedBox(height: GlassSpace.md),
                        _buildEmptyFoldersCard(palette, data),
                        const SizedBox(height: GlassSpace.md),
                        _buildTransientArtifactsCard(palette, data),
                        const SizedBox(height: GlassSpace.md),
                        _buildLocalCachesCard(palette, data),
                        const SizedBox(height: GlassSpace.md),
                        _buildDriveTrashCard(palette, data),
                        const SizedBox(height: GlassSpace.xl),
                        _buildSectionLabel(
                          palette,
                          'INFORMATIONAL ONLY — NOT RECOMMENDED FOR DELETION',
                        ),
                        const SizedBox(height: GlassSpace.xs),
                        Text(
                          'Largest and oldest files are shown for visibility only and are never recommended for removal.',
                          key: const Key('cleanup_info_disclaimer'),
                          style: GlassText.caption(color: palette.textTertiary),
                        ),
                        const SizedBox(height: GlassSpace.md),
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final wide = constraints.maxWidth >= 620;
                            final largest = _buildInfoFilesCard(
                              key: const Key('cleanup_largest_card'),
                              palette: palette,
                              title: 'Largest Files',
                              emptyText: 'No indexed files yet.',
                              files: data.largestFiles,
                            );
                            final oldest = _buildInfoFilesCard(
                              key: const Key('cleanup_oldest_card'),
                              palette: palette,
                              title: 'Oldest Files',
                              emptyText: 'No indexed files yet.',
                              files: data.oldestFiles,
                            );
                            if (wide) {
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Expanded(child: largest),
                                  const SizedBox(width: GlassSpace.md),
                                  Expanded(child: oldest),
                                ],
                              );
                            }
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                largest,
                                const SizedBox(height: GlassSpace.md),
                                oldest,
                              ],
                            );
                          },
                        ),
                      ],
                    ],
                  ),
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
                    key: const ValueKey<String>('cleanup_trash_confirm_modal'),
                    semanticLabel: _pendingConfirmTitle,
                    onDismiss: () =>
                        setState(() => _pendingConfirmItems = null),
                    child: Padding(
                      padding: const EdgeInsets.all(GlassSpace.xl),
                      child: TrashConfirmationDialog(
                        hostBridge: widget.hostBridge,
                        title: _pendingConfirmTitle,
                        items: pending,
                        onCancel: () =>
                            setState(() => _pendingConfirmItems = null),
                        onConfirm: () => unawaited(_executeConfirmTrash()),
                      ),
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildLoadingSkeleton(DriveGlassPalette palette) {
    Widget cardSkeleton() => Container(
      padding: const EdgeInsets.all(GlassSpace.lg),
      decoration: ShapeDecoration(
        color: palette.cardSurface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(GlassRadii.card),
          side: BorderSide(
            color: palette.hairlineBorder,
            width: GlassEnvironment.hairlineOf(context),
          ),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          GlassShimmerBox(
            width: 36,
            height: 36,
            borderRadius: BorderRadius.circular(GlassRadii.control),
          ),
          const SizedBox(width: GlassSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                GlassShimmerBox(
                  width: 160,
                  height: 15,
                  borderRadius: BorderRadius.circular(GlassRadii.badge),
                ),
                const SizedBox(height: GlassSpace.sm),
                GlassShimmerBox(
                  height: 12,
                  borderRadius: BorderRadius.circular(GlassRadii.badge),
                ),
                const SizedBox(height: GlassSpace.xsPlus),
                GlassShimmerBox(
                  width: 240,
                  height: 12,
                  borderRadius: BorderRadius.circular(GlassRadii.badge),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return Semantics(
      key: const Key('cleanup_loading'),
      label: 'Loading cleanup suggestions',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            cardSkeleton(),
            const SizedBox(height: GlassSpace.md),
            cardSkeleton(),
            const SizedBox(height: GlassSpace.md),
            cardSkeleton(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(DriveGlassPalette palette, CleanupAssistantData? data) {
    final lastSynced = data?.lastSynced;
    final freshness = lastSynced != null && lastSynced.isNotEmpty
        ? 'Last synced ${formatIsoDateTime(lastSynced)}'
        : 'Read from local index';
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
                'Smart Cleanup',
                key: const Key('cleanup_title'),
                style: GlassText.display(color: palette.textPrimary),
              ),
            ),
            const SizedBox(height: GlassSpace.xxs),
            Text(
              freshness,
              key: const Key('cleanup_freshness'),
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
            if (widget.onRefresh != null)
              GlassSpinRefreshPill(
                key: const Key('cleanup_refresh'),
                busy: widget.isRefreshing,
                label: widget.isRefreshing ? 'Refreshing…' : 'Refresh',
                onTap: widget.isRefreshing ? null : widget.onRefresh,
              ),
            if (widget.onSyncNow != null)
              GlassSpinRefreshPill(
                key: const Key('cleanup_sync_now'),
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
    final label = _trashing
        ? 'Moving empty folders to Trash…'
        : 'Refreshing cleanup suggestions…';
    return GlassProgressStrip(
      key: const Key('cleanup_progress_strip'),
      visible: visible,
      label: label,
      icon: _trashing ? Icons.delete_outline_rounded : Icons.sync_rounded,
      accentColor: _trashing ? palette.statusRed : palette.accent,
    );
  }

  Widget _buildSectionLabel(DriveGlassPalette palette, String text) {
    return Semantics(
      header: true,
      child: Text(text, style: GlassText.overline(color: palette.textTertiary)),
    );
  }

  Widget _buildDuplicatesCard(
    DriveGlassPalette palette,
    CleanupAssistantData data,
  ) {
    final hasDups = data.duplicateGroupCount > 0;
    return _SuggestionCard(
      key: const Key('cleanup_duplicates_card'),
      palette: palette,
      icon: Icons.copy_all_rounded,
      accentColor: palette.accentText,
      title: 'Duplicate Files',
      savingsLabel: formatBytes(data.duplicateReclaimableBytes),
      reason: hasDups
          ? 'Found ${formatIntWithCommas(data.duplicateGroupCount)} duplicate '
                '${data.duplicateGroupCount == 1 ? 'group' : 'groups'} '
                '(${formatIntWithCommas(data.duplicateRedundantCount)} redundant '
                '${data.duplicateRedundantCount == 1 ? 'copy' : 'copies'}) '
                'using indexed checksums and metadata with zero downloads.'
          : 'No confirmed duplicates in your local index.',
      actions: <Widget>[
        if (hasDups && widget.onReviewDuplicates != null)
          GlassPill(
            key: const Key('cleanup_review_duplicates'),
            prominent: true,
            icon: Icons.manage_search_rounded,
            label: 'Review Duplicates',
            onTap: widget.onReviewDuplicates,
          ),
      ],
    );
  }

  Widget _buildEmptyFoldersCard(
    DriveGlassPalette palette,
    CleanupAssistantData data,
  ) {
    final folders = data.emptyFolders;
    return _SuggestionCard(
      key: const Key('cleanup_empty_folders_card'),
      palette: palette,
      icon: Icons.folder_off_outlined,
      accentColor: palette.statusAmber,
      title: 'Empty Folders (${formatIntWithCommas(folders.length)})',
      savingsLabel: '0 B',
      reason: folders.isEmpty
          ? 'All indexed folders contain at least one file or subfolder.'
          : 'These folders contain no files or nested folders. Moving them to Trash keeps your Drive tree tidy and is undoable.',
      body: folders.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (final f in folders.take(5))
                  Padding(
                    padding: const EdgeInsets.only(top: GlassSpace.xs),
                    child: Row(
                      children: <Widget>[
                        ExcludeSemantics(
                          child: Icon(
                            Icons.folder_outlined,
                            size: GlassControl.iconSmall,
                            color: palette.textTertiary,
                          ),
                        ),
                        const SizedBox(width: GlassSpace.xsPlus),
                        Expanded(
                          child: Text(
                            f.relPath.isNotEmpty ? f.relPath : f.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GlassText.caption(
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (folders.length > 5)
                  Padding(
                    padding: const EdgeInsets.only(top: GlassSpace.xs),
                    child: Text(
                      '+ ${folders.length - 5} more empty folders',
                      style: GlassText.caption(
                        color: palette.textTertiary,
                        tabular: true,
                      ),
                    ),
                  ),
              ],
            ),
      actions: <Widget>[
        if (folders.isNotEmpty)
          GlassPill(
            key: const Key('cleanup_trash_empty_folders'),
            icon: Icons.delete_outline_rounded,
            label: _trashing ? 'Moving to Trash…' : 'Move to Trash…',
            tint: palette.statusRed,
            action: true,
            onTap: _trashing ? null : () => _confirmTrashFolders(folders),
          ),
      ],
    );
  }

  /// Stale upload temporaries: hidden from the library, so this card is the
  /// only place they show up. Trash is the only action that ever touches them.
  Widget _buildTransientArtifactsCard(
    DriveGlassPalette palette,
    CleanupAssistantData data,
  ) {
    final artifacts = data.transientArtifacts;
    final bytes = artifacts.fold<int>(0, (s, a) => s + a.sizeBytes);
    return _SuggestionCard(
      key: const Key('cleanup_transient_artifacts_card'),
      palette: palette,
      icon: Icons.upload_file_outlined,
      accentColor: palette.statusAmber,
      title:
          'Stale Upload Temporaries '
          '(${formatIntWithCommas(artifacts.length)})',
      savingsLabel: formatBytes(bytes),
      reason: artifacts.isEmpty
          ? 'No half-written uploads left on Drive.'
          : 'Another client started these uploads and never finished them. '
                'They are hidden from the grid, search and counts; moving them '
                'to the Trash is the only way to clear them, and it is '
                'undoable.',
      body: artifacts.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (final a in artifacts.take(5))
                  Padding(
                    padding: const EdgeInsets.only(top: GlassSpace.xs),
                    child: Row(
                      children: <Widget>[
                        ExcludeSemantics(
                          child: Icon(
                            Icons.insert_drive_file_outlined,
                            size: 14,
                            color: palette.textTertiary,
                          ),
                        ),
                        const SizedBox(width: GlassSpace.xsPlus),
                        Expanded(
                          child: Text(
                            a.relPath.isNotEmpty ? a.relPath : a.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GlassText.caption(
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: GlassSpace.xsPlus),
                        Text(
                          formatBytes(a.sizeBytes),
                          style: GlassText.caption(
                            color: palette.textTertiary,
                            tabular: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (artifacts.length > 5)
                  Padding(
                    padding: const EdgeInsets.only(top: GlassSpace.xs),
                    child: Text(
                      '+ ${artifacts.length - 5} more temporary uploads',
                      style: GlassText.caption(
                        color: palette.textTertiary,
                        tabular: true,
                      ),
                    ),
                  ),
              ],
            ),
      actions: <Widget>[
        if (artifacts.isNotEmpty && widget.onTrashTransientArtifacts != null)
          GlassPill(
            key: const Key('cleanup_trash_transient_artifacts'),
            icon: Icons.delete_outline_rounded,
            label: _trashing ? 'Moving to Trash…' : 'Move to Trash…',
            tint: palette.statusRed,
            action: true,
            onTap: _trashing ? null : () => _confirmTrashArtifacts(artifacts),
          ),
      ],
    );
  }

  Widget _buildLocalCachesCard(
    DriveGlassPalette palette,
    CleanupAssistantData data,
  ) {
    final totalLocal = data.vfsCacheBytes + data.thumbCacheBytes;
    return _SuggestionCard(
      key: const Key('cleanup_local_caches_card'),
      palette: palette,
      icon: Icons.cleaning_services_rounded,
      accentColor: palette.statusGreen,
      title: 'Local Disk Caches',
      savingsLabel: formatBytes(totalLocal),
      reason: 'Local caches speed up playback and browsing on this Mac and never affect your Google Drive files.',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _CacheSubRow(
            palette: palette,
            label: 'rclone VFS Streaming Cache',
            detail: data.vfsCachePolicy.isNotEmpty
                ? 'Policy: ${data.vfsCachePolicy}'
                : 'Temporary read-ahead cache rebuilt automatically on play',
            bytes: data.vfsCacheBytes,
          ),
          const SizedBox(height: GlassSpace.sm),
          _CacheSubRow(
            palette: palette,
            label: 'Thumbnail Cache',
            detail:
                '${formatIntWithCommas(data.thumbFileCount)} cached previews stored locally',
            bytes: data.thumbCacheBytes,
          ),
        ],
      ),
      actions: <Widget>[
        if (widget.onClearVfsCache != null)
          GlassPill(
            key: const Key('cleanup_clear_vfs_cache'),
            icon: Icons.delete_sweep_rounded,
            label: widget.isClearingVfs
                ? 'Clearing VFS Cache…'
                : 'Clear VFS Cache (${formatBytes(data.vfsCacheBytes)})',
            action: true,
            onTap: widget.isClearingVfs || data.vfsCacheBytes <= 0
                ? null
                : widget.onClearVfsCache,
          ),
        if (_confirmingClearThumbs && widget.onClearThumbnailCache != null)
          _buildClearThumbsConfirmation(palette, data)
        else if (widget.onClearThumbnailCache != null)
          GlassPill(
            key: const Key('cleanup_clear_thumb_cache'),
            icon: Icons.photo_library_outlined,
            label: widget.isClearingThumbs
                ? 'Clearing Thumbnails…'
                : 'Clear Thumbnails (${formatBytes(data.thumbCacheBytes)})',
            action: true,
            onTap: widget.isClearingThumbs || data.thumbCacheBytes <= 0
                ? null
                : () {
                    setState(() => _confirmingClearThumbs = true);
                    // The pressed button is gone: keep a keyboard user here,
                    // on the harmless choice.
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) _cancelClearThumbs.requestFocus();
                    });
                  },
          ),
      ],
    );
  }

  Widget _buildClearThumbsConfirmation(
    DriveGlassPalette palette,
    CleanupAssistantData data,
  ) {
    final count = data.thumbFileCount;
    return Wrap(
      spacing: GlassSpace.sm,
      runSpacing: GlassSpace.xsPlus,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Semantics(
          liveRegion: true,
          child: Text(
            'Delete ${formatIntWithCommas(count)} cached '
            '${count == 1 ? 'thumbnail' : 'thumbnails'} '
            '(${formatBytes(data.thumbCacheBytes)})?',
            style: GlassText.callout(color: palette.textPrimary),
          ),
        ),
        GlassPill(
          key: const Key('cleanup_confirm_clear_thumb_cache'),
          prominent: true,
          tint: palette.statusRed,
          label: 'Delete',
          onTap: () {
            setState(() => _confirmingClearThumbs = false);
            widget.onClearThumbnailCache?.call();
          },
        ),
        GlassPill(
          key: const Key('cleanup_cancel_clear_thumb_cache'),
          focusNode: _cancelClearThumbs,
          borderless: true,
          label: 'Cancel',
          onTap: () => setState(() => _confirmingClearThumbs = false),
        ),
      ],
    );
  }

  Widget _buildDriveTrashCard(
    DriveGlassPalette palette,
    CleanupAssistantData data,
  ) {
    return _SuggestionCard(
      key: const Key('cleanup_drive_trash_card'),
      palette: palette,
      icon: Icons.delete_outline_rounded,
      accentColor: palette.textSecondary,
      title: 'Google Drive Trash',
      savingsLabel: formatBytes(data.driveTrashBytes),
      reason: 'Items in Google Drive Trash still count toward your Drive storage quota until emptied in Google Drive Web. Glass Drive never permanently deletes files.',
      actions: <Widget>[
        if (widget.onViewTrashScope != null)
          GlassPill(
            key: const Key('cleanup_view_trash'),
            icon: Icons.restore_from_trash_rounded,
            label: 'View Trash',
            action: true,
            onTap: widget.onViewTrashScope,
          ),
        if (widget.onOpenDriveTrash != null)
          GlassPill(
            key: const Key('cleanup_open_drive_trash_web'),
            icon: Icons.open_in_new_rounded,
            label: 'Open in Drive Web',
            action: true,
            onTap: widget.onOpenDriveTrash,
          ),
      ],
    );
  }

  Widget _buildInfoFilesCard({
    required Key key,
    required DriveGlassPalette palette,
    required String title,
    required String emptyText,
    required List<CleanupInfoFileEntry> files,
  }) {
    return Semantics(
      label: '$title, informational only, not recommended for deletion',
      child: Container(
        key: key,
        padding: const EdgeInsets.all(GlassSpace.lg),
        decoration: ShapeDecoration(
          color: palette.cardSurface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(GlassRadii.card),
            side: BorderSide(
              color: palette.hairlineBorder,
              width: GlassEnvironment.hairlineOf(context),
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      title,
                      style: GlassText.title(color: palette.textPrimary),
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.xsPlus,
                    vertical: GlassSpace.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: palette.controlSurface,
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                  ),
                  child: Text(
                    'Info only',
                    style: GlassText.micro(color: palette.textTertiary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: GlassSpace.smPlus),
            if (files.isEmpty)
              Text(
                emptyText,
                style: GlassText.callout(color: palette.textTertiary),
              )
            else
              for (final (i, f) in files.indexed) ...<Widget>[
                if (i > 0) const GlassDivider(spacing: GlassSpace.md),
                GlassPressable(
                  onTap: widget.onInspectFile == null
                      ? null
                      : () => widget.onInspectFile!(f.id),
                  borderRadius: GlassRadii.small,
                  builder: (_, hovered, _) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: GlassSpace.xs,
                      vertical: GlassSpace.xxs,
                    ),
                    decoration: BoxDecoration(
                      color: hovered && widget.onInspectFile != null
                          ? palette.controlSurface
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(GlassRadii.small),
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                f.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GlassText.callout(
                                  weight: FontWeight.w500,
                                  color: palette.textPrimary,
                                ),
                              ),
                              if (f.relPath.isNotEmpty ||
                                  f.modifiedTime.isNotEmpty)
                                Text(
                                  <String>[
                                    if (f.relPath.isNotEmpty)
                                      parentFolderLabel(f.relPath),
                                    if (f.modifiedTime.isNotEmpty)
                                      formatIsoDate(f.modifiedTime),
                                  ].join(' · '),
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
                        const SizedBox(width: GlassSpace.sm),
                        Text(
                          formatBytes(f.sizeBytes),
                          style: GlassText.calloutStrong(
                            color: palette.textSecondary,
                            tabular: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
          ],
        ),
      ),
    );
  }
}

class _SuggestionCard extends StatelessWidget {
  const _SuggestionCard({
    super.key,
    required this.palette,
    required this.icon,
    required this.accentColor,
    required this.title,
    required this.savingsLabel,
    required this.reason,
    this.body,
    this.actions = const <Widget>[],
  });

  final DriveGlassPalette palette;
  final IconData icon;
  final Color accentColor;
  final String title;
  final String savingsLabel;
  final String reason;
  final Widget? body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(GlassSpace.lg),
      decoration: ShapeDecoration(
        color: palette.cardSurface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(GlassRadii.card),
          side: BorderSide(
            color: palette.hairlineBorder,
            width: GlassEnvironment.hairlineOf(context),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              GlassIconTile(icon: icon, tint: accentColor),
              const SizedBox(width: GlassSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              title,
                              style: GlassText.title(
                                color: palette.textPrimary,
                                tabular: true,
                              ),
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: GlassSpace.sm,
                            vertical: GlassSpace.xxs,
                          ),
                          decoration: BoxDecoration(
                            color: palette.controlSurface,
                            borderRadius: BorderRadius.circular(
                              GlassRadii.pill,
                            ),
                          ),
                          child: Text(
                            savingsLabel,
                            style: GlassText.calloutStrong(
                              color: savingsLabel == '0 B'
                                  ? palette.textTertiary
                                  : palette.textPrimary,
                              tabular: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: GlassSpace.xs),
                    Text(
                      reason,
                      style: GlassText.callout(
                        height: 1.4,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (body != null) ...<Widget>[
            const SizedBox(height: GlassSpace.md),
            body!,
          ],
          if (actions.isNotEmpty) ...<Widget>[
            const SizedBox(height: GlassSpace.md),
            Wrap(
              spacing: GlassSpace.sm,
              runSpacing: GlassSpace.sm,
              children: actions,
            ),
          ],
        ],
      ),
    );
  }
}

class _CacheSubRow extends StatelessWidget {
  const _CacheSubRow({
    required this.palette,
    required this.label,
    required this.detail,
    required this.bytes,
  });

  final DriveGlassPalette palette;
  final String label;
  final String detail;
  final int bytes;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.md,
        vertical: GlassSpace.sm,
      ),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.control),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  label,
                  style: GlassText.callout(
                    weight: FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
                Text(
                  detail,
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
          const SizedBox(width: GlassSpace.sm),
          Text(
            formatBytes(bytes),
            style: GlassText.calloutStrong(
              color: palette.textPrimary,
              tabular: true,
            ),
          ),
        ],
      ),
    );
  }
}
