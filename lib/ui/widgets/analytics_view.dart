import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show formatBytes;
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'glass_toolbar.dart';
import 'motion_scope.dart';
import '../../core/platform/glass_environment.dart';

/// Quota summary shown in both [AnalyticsView] and the sidebar footer meter.
class StorageQuotaInfo {
  const StorageQuotaInfo({
    required this.usedBytes,
    required this.limitBytes,
    this.driveBytes = 0,
    this.trashBytes = 0,
    this.fetchedAt,
  });

  final int usedBytes;
  final int limitBytes;
  final int driveBytes;
  final int trashBytes;
  final String? fetchedAt;

  double get usedFraction =>
      limitBytes <= 0 ? 0.0 : (usedBytes / limitBytes).clamp(0.0, 1.0);
}

/// One file category slice (Videos, Images, Documents, etc.).
class StorageCategorySlice {
  const StorageCategorySlice({
    required this.name,
    required this.bytes,
    required this.fileCount,
  });

  final String name;
  final int bytes;
  final int fileCount;
}

/// One resolution tier bucket (4K, 1080p, 720p, etc.).
class ResolutionTierSlice {
  const ResolutionTierSlice({
    required this.label,
    required this.bytes,
    required this.fileCount,
  });

  final String label;
  final int bytes;
  final int fileCount;
}

/// One top folder ranked by total bytes.
class TopFolderSlice {
  const TopFolderSlice({
    required this.folderId,
    required this.name,
    required this.relPath,
    required this.bytes,
    required this.fileCount,
  });

  final String folderId;
  final String name;
  final String relPath;
  final int bytes;
  final int fileCount;
}

/// One month bucket of indexed creation growth.
class AnalyticsMonthlyPoint {
  const AnalyticsMonthlyPoint({
    required this.month,
    required this.bytes,
    required this.fileCount,
  });

  /// `YYYY-MM` label.
  final String month;
  final int bytes;
  final int fileCount;
}

/// One daily storage snapshot point.
class DailySnapshotPoint {
  const DailySnapshotPoint({
    required this.date,
    required this.totalBytes,
    required this.fileCount,
  });

  /// `YYYY-MM-DD` label.
  final String date;
  final int totalBytes;
  final int fileCount;
}

/// Complete view-model rendered by [AnalyticsView] straight from SQLite index.
class StorageAnalyticsData {
  const StorageAnalyticsData({
    required this.totalIndexedBytes,
    required this.totalFiles,
    required this.totalFolders,
    required this.categories,
    this.resolutionTiers = const <ResolutionTierSlice>[],
    this.topFolders = const <TopFolderSlice>[],
    this.monthlyGrowth = const <AnalyticsMonthlyPoint>[],
    this.dailySnapshots = const <DailySnapshotPoint>[],
    this.quota,
    this.lastSynced,
    this.loadElapsedMs,
  });

  final int totalIndexedBytes;
  final int totalFiles;
  final int totalFolders;
  final List<StorageCategorySlice> categories;
  final List<ResolutionTierSlice> resolutionTiers;
  final List<TopFolderSlice> topFolders;
  final List<AnalyticsMonthlyPoint> monthlyGrowth;
  final List<DailySnapshotPoint> dailySnapshots;
  final StorageQuotaInfo? quota;
  final String? lastSynced;
  final int? loadElapsedMs;
}

/// Phase 7 Storage Analytics Dashboard.
///
/// Opens from the local SQLite index (< 200 ms), displays freshness + Sync Now,
/// live Drive quota summary, CustomPaint category breakdown bars, monthly
/// creation growth chart (noting deleted files are invisible to past history),
/// and daily snapshot trend chart.
class AnalyticsView extends StatefulWidget {
  const AnalyticsView({
    super.key,
    required this.data,
    this.isLoading = false,
    this.loadFailed = false,
    this.isRefreshing = false,
    this.onSyncNow,
    this.onRefresh,
    this.onOpenFolder,
    this.topInset = GlassToolbar.height + GlassSpace.xl,
  });

  final StorageAnalyticsData? data;
  final bool isLoading;

  /// The last load failed: say so and offer a retry.
  final bool loadFailed;
  final bool isRefreshing;
  final VoidCallback? onSyncNow;
  final VoidCallback? onRefresh;
  final ValueChanged<String>? onOpenFolder;
  final double topInset;

  @override
  State<AnalyticsView> createState() => _AnalyticsViewState();
}

class _AnalyticsViewState extends State<AnalyticsView> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final data = widget.data;
    final showRefresh = widget.isRefreshing && data != null;
    final retry = widget.isRefreshing ? null : widget.onRefresh;

    return GlassOverlayScrollbar(
      controller: _scrollController,
      padding: EdgeInsets.only(
        top: widget.topInset,
        bottom: GlassSpace.lg,
        right: GlassSpace.xs,
      ),
      child: CustomScrollView(
        key: const Key('analytics_scroll_view'),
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
                      top: showRefresh ? GlassSpace.md : 0,
                    ),
                    child: GlassProgressStrip(
                      key: const Key('analytics_refresh_strip'),
                      visible: showRefresh,
                      label: 'Refreshing storage analytics…',
                    ),
                  ),
                  const SizedBox(height: GlassSpace.lg),
                  if (widget.isLoading && data == null)
                    _buildLoadingSkeleton(
                      palette,
                      GlassEnvironment.hairlineOf(context),
                    )
                  else if (data == null && widget.loadFailed)
                    GlassLoadFailure(
                      message: 'Could not load storage analytics',
                      onRetry: retry,
                    )
                  else if (data == null)
                    _buildEmpty(palette)
                  else ...<Widget>[
                    if (widget.loadFailed) ...<Widget>[
                      GlassLoadFailure(
                        compact: true,
                        message:
                            'Could not refresh. These are earlier figures.',
                        onRetry: retry,
                      ),
                      const SizedBox(height: GlassSpace.md),
                    ],
                    _buildQuotaSummaryCard(palette, data),
                    const SizedBox(height: GlassSpace.md),
                    _buildCategoryBreakdownCard(palette, data, reduced),
                    const SizedBox(height: GlassSpace.md),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final wide = constraints.maxWidth >= 620;
                        final monthly = _buildMonthlyGrowthCard(
                          palette,
                          data,
                          textScaler,
                        );
                        final trend = _buildSnapshotTrendCard(
                          palette,
                          data,
                          textScaler,
                        );
                        if (wide) {
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Expanded(child: monthly),
                              const SizedBox(width: GlassSpace.md),
                              Expanded(child: trend),
                            ],
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            monthly,
                            const SizedBox(height: GlassSpace.md),
                            trend,
                          ],
                        );
                      },
                    ),
                    if (data.resolutionTiers.isNotEmpty ||
                        data.topFolders.isNotEmpty) ...<Widget>[
                      const SizedBox(height: GlassSpace.md),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final wide =
                              constraints.maxWidth >= 620 &&
                              data.resolutionTiers.isNotEmpty &&
                              data.topFolders.isNotEmpty;
                          final resCard = data.resolutionTiers.isEmpty
                              ? null
                              : _buildResolutionCard(palette, data);
                          final foldersCard = data.topFolders.isEmpty
                              ? null
                              : _buildTopFoldersCard(palette, data);
                          if (wide) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Expanded(child: resCard!),
                                const SizedBox(width: GlassSpace.md),
                                Expanded(child: foldersCard!),
                              ],
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              ?resCard,
                              if (resCard != null && foldersCard != null)
                                const SizedBox(height: GlassSpace.md),
                              ?foldersCard,
                            ],
                          );
                        },
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingSkeleton(DriveGlassPalette palette, double hairline) {
    Widget cardSkeleton({required double height}) => Container(
      height: height,
      padding: const EdgeInsets.all(GlassSpace.lg),
      decoration: ShapeDecoration(
        color: palette.cardSurface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(GlassRadii.card),
          side: BorderSide(color: palette.hairlineBorder, width: hairline),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          GlassShimmerBox(
            width: 140,
            height: 12,
            borderRadius: BorderRadius.circular(GlassRadii.badge),
          ),
          const SizedBox(height: GlassSpace.md),
          GlassShimmerBox(
            width: 220,
            height: 20,
            borderRadius: BorderRadius.circular(GlassRadii.badge),
          ),
          const SizedBox(height: GlassSpace.md),
          Expanded(
            child: GlassShimmerBox(
              borderRadius: BorderRadius.circular(GlassRadii.small),
            ),
          ),
        ],
      ),
    );

    return Semantics(
      key: const Key('analytics_loading'),
      label: 'Loading storage analytics',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            cardSkeleton(height: 132),
            const SizedBox(height: GlassSpace.md),
            cardSkeleton(height: 176),
            const SizedBox(height: GlassSpace.md),
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 620;
                if (wide) {
                  return Row(
                    children: <Widget>[
                      Expanded(child: cardSkeleton(height: 210)),
                      const SizedBox(width: GlassSpace.md),
                      Expanded(child: cardSkeleton(height: 210)),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    cardSkeleton(height: 210),
                    const SizedBox(height: GlassSpace.md),
                    cardSkeleton(height: 210),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(DriveGlassPalette palette, StorageAnalyticsData? data) {
    final lastSynced = data?.lastSynced;
    final freshness = lastSynced != null && lastSynced.isNotEmpty
        ? 'Last synced ${formatIsoDateTime(lastSynced)}'
        : 'Last synced Never · Local index';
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
                'Storage Analytics',
                key: const Key('analytics_title'),
                style: GlassText.display(color: palette.textPrimary),
              ),
            ),
            const SizedBox(height: GlassSpace.xxs),
            Text(
              '$freshness${data?.loadElapsedMs != null ? ' · Loaded in ${data!.loadElapsedMs}ms' : ''}',
              key: const Key('analytics_freshness'),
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
                key: const Key('analytics_refresh'),
                busy: widget.isRefreshing,
                label: widget.isRefreshing ? 'Refreshing…' : 'Refresh',
                onTap: widget.isRefreshing ? null : widget.onRefresh,
              ),
            if (widget.onSyncNow != null)
              GlassSpinRefreshPill(
                key: const Key('analytics_sync_now'),
                icon: Icons.sync_rounded,
                label: 'Sync Now',
                onTap: widget.onSyncNow,
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildQuotaSummaryCard(
    DriveGlassPalette palette,
    StorageAnalyticsData data,
  ) {
    final quota = data.quota;
    final used = quota?.usedBytes ?? data.totalIndexedBytes;
    final limit = quota?.limitBytes ?? 0;
    final pct = limit > 0 ? ((used / limit) * 100).clamp(0, 100) : null;
    final barColor = pct != null && pct >= 90
        ? palette.statusRed
        : (pct != null && pct >= 75 ? palette.statusAmber : palette.accent);
    final pctColor = pct != null && pct >= 90
        ? palette.statusRed
        : (pct != null && pct >= 75 ? palette.statusAmber : palette.accentText);
    final showQuotaCue =
        GlassEnvironment.differentiateWithoutColorOf(context) &&
        pct != null &&
        pct >= 75;
    final quotaStatusLabel = pct != null && pct >= 90
        ? 'Critical'
        : (pct != null && pct >= 75 ? 'Warning' : null);
    final quotaStatusIcon = pct != null && pct >= 90
        ? Icons.error_outline_rounded
        : Icons.warning_amber_rounded;

    return Semantics(
      label: limit > 0
          ? 'Google Drive quota: ${formatBytes(used)} of ${formatBytes(limit)} used (${pct!.toStringAsFixed(1)} percent${quotaStatusLabel != null ? ', $quotaStatusLabel' : ''})'
          : 'Indexed storage: ${formatBytes(data.totalIndexedBytes)} across ${data.totalFiles} files',
      child: _AnalyticsCard(
        key: const Key('analytics_quota_card'),
        palette: palette,
        title: 'DRIVE STORAGE QUOTA',
        trailing: quota?.fetchedAt != null && quota!.fetchedAt!.isNotEmpty
            ? Text(
                'Quota cached ${formatIsoDateTime(quota.fetchedAt)}',
                style: GlassText.caption(
                  color: palette.textTertiary,
                  tabular: true,
                ),
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Wrap(
              spacing: GlassSpace.xl,
              runSpacing: GlassSpace.sm,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.end,
              children: <Widget>[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      limit > 0
                          ? '${formatBytes(used)} of ${formatBytes(limit)}'
                          : formatBytes(used),
                      key: const Key('analytics_quota_headline'),
                      style: GlassText.headline(
                        weight: FontWeight.w700,
                        color: palette.textPrimary,
                        tabular: true,
                      ),
                    ),
                    const SizedBox(height: GlassSpace.xxs),
                    Text(
                      '${formatIntWithCommas(data.totalFiles)} indexed files · '
                      '${formatIntWithCommas(data.totalFolders)} folders'
                      '${quota != null && quota.trashBytes > 0 ? ' · ${formatBytes(quota.trashBytes)} in Trash' : ''}',
                      style: GlassText.callout(
                        color: palette.textSecondary,
                        tabular: true,
                      ),
                    ),
                  ],
                ),
                if (pct != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (showQuotaCue) ...<Widget>[
                        ExcludeSemantics(
                          child: Icon(
                            quotaStatusIcon,
                            size: GlassControl.iconBody,
                            color: pctColor,
                          ),
                        ),
                        const SizedBox(width: GlassSpace.xs),
                      ],
                      Flexible(
                        child: Text(
                          showQuotaCue && quotaStatusLabel != null
                              ? '${pct.toStringAsFixed(1)}% used · $quotaStatusLabel'
                              : '${pct.toStringAsFixed(1)}% used',
                          softWrap: true,
                          overflow: TextOverflow.ellipsis,
                          style: GlassText.title(
                            weight: FontWeight.w700,
                            color: pctColor,
                            tabular: true,
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            if (limit > 0) ...<Widget>[
              const SizedBox(height: GlassSpace.md),
              GlassMeterBar(
                value: quota!.usedFraction,
                color: barColor,
                trackColor: palette.controlSurface,
                height: 10,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryBreakdownCard(
    DriveGlassPalette palette,
    StorageAnalyticsData data,
    bool reduced,
  ) {
    final colors = palette.chartSeries;
    final total = data.categories.fold<int>(0, (s, c) => s + c.bytes);
    return Semantics(
      label:
          'Category breakdown: ${data.categories.map((c) => '${c.name} ${formatBytes(c.bytes)}').join(', ')}',
      child: _AnalyticsCard(
        key: const Key('analytics_category_card'),
        palette: palette,
        title: 'STORAGE BY CATEGORY',
        trailing: Text(
          formatBytes(total),
          style: GlassText.calloutStrong(
            color: palette.textSecondary,
            tabular: true,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              key: const Key('analytics_category_chart'),
              height: 16,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: reduced ? 1.0 : 0.0, end: 1.0),
                duration: GlassEnvironment.motionOf(context).slow,
                curve: GlassMotion.standard,
                builder: (_, reveal, _) => CustomPaint(
                  painter: _CategoryStackedBarPainter(
                    slices: data.categories,
                    colors: colors,
                    trackColor: palette.controlSurface,
                    reveal: reveal,
                  ),
                ),
              ),
            ),
            const SizedBox(height: GlassSpace.md),
            for (final (i, cat) in data.categories.indexed) ...<Widget>[
              if (i > 0) const SizedBox(height: GlassSpace.sm),
              _CategoryRow(
                color: colors[i % colors.length],
                category: cat,
                totalBytes: total,
                palette: palette,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMonthlyGrowthCard(
    DriveGlassPalette palette,
    StorageAnalyticsData data,
    TextScaler textScaler,
  ) {
    final points = data.monthlyGrowth;
    return Semantics(
      label:
          'Monthly creation growth across ${points.length} months. Note: deleted files are invisible to past creation history.',
      child: _AnalyticsCard(
        key: const Key('analytics_monthly_card'),
        palette: palette,
        title: 'MONTHLY CREATION GROWTH',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              key: const Key('analytics_monthly_chart'),
              height: 150,
              child: points.isEmpty
                  ? Center(
                      child: Text(
                        'No creation history indexed yet',
                        style: GlassText.callout(color: palette.textTertiary),
                      ),
                    )
                  : _ChartValueAxis(
                      topPad: _MonthlyBarChartPainter.topPad,
                      // The bars stand on zero, not on the smallest month.
                      min: 0,
                      max: points.fold(0, (m, p) => math.max(m, p.bytes)),
                      painter: _MonthlyBarChartPainter(
                        points: points,
                        hairline: GlassEnvironment.hairlineOf(context),
                        barColor: palette.accent,
                        gridColor: palette.hairlineBorder,
                        labelColor: palette.textTertiary,
                        textScaler: textScaler,
                      ),
                    ),
            ),
            const SizedBox(height: GlassSpace.sm),
            Text(
              'Based on current indexed creation dates — deleted files are invisible to past creation history.',
              key: const Key('analytics_monthly_caveat'),
              style: GlassText.caption(color: palette.textTertiary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSnapshotTrendCard(
    DriveGlassPalette palette,
    StorageAnalyticsData data,
    TextScaler textScaler,
  ) {
    final points = data.dailySnapshots;
    return Semantics(
      label: 'Daily storage snapshot trend across ${points.length} snapshots',
      child: _AnalyticsCard(
        key: const Key('analytics_snapshot_card'),
        palette: palette,
        title: 'DAILY SNAPSHOT TREND',
        trailing: points.isNotEmpty
            ? Text(
                '${points.length} ${points.length == 1 ? 'day' : 'days'}',
                style: GlassText.caption(
                  color: palette.textTertiary,
                  tabular: true,
                ),
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              key: const Key('analytics_snapshot_chart'),
              height: 150,
              child: points.isEmpty
                  ? Center(
                      child: Text(
                        'Daily snapshots are recorded automatically in Task Centre.',
                        textAlign: TextAlign.center,
                        style: GlassText.callout(color: palette.textTertiary),
                      ),
                    )
                  : _ChartValueAxis(
                      topPad: _SnapshotTrendPainter.topPad,
                      min: points.fold(
                        points.first.totalBytes,
                        (m, p) => math.min(m, p.totalBytes),
                      ),
                      max: points.fold(
                        points.first.totalBytes,
                        (m, p) => math.max(m, p.totalBytes),
                      ),
                      painter: _SnapshotTrendPainter(
                        points: points,
                        hairline: GlassEnvironment.hairlineOf(context),
                        lineColor: palette.statusGreen,
                        gridColor: palette.hairlineBorder,
                        labelColor: palette.textTertiary,
                        textScaler: textScaler,
                      ),
                    ),
            ),
            const SizedBox(height: GlassSpace.sm),
            Text(
              points.isNotEmpty
                  ? 'Latest (${points.last.date}): ${formatBytes(points.last.totalBytes)} · ${formatIntWithCommas(points.last.fileCount)} files'
                  : 'Snapshots track total indexed bytes over time.',
              style: GlassText.caption(
                color: palette.textTertiary,
                tabular: true,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResolutionCard(
    DriveGlassPalette palette,
    StorageAnalyticsData data,
  ) {
    final total = data.resolutionTiers.fold<int>(0, (s, t) => s + t.bytes);
    return _AnalyticsCard(
      key: const Key('analytics_resolution_card'),
      palette: palette,
      title: 'VIDEO RESOLUTION TIERS',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final (i, tier) in data.resolutionTiers.indexed) ...<Widget>[
            if (i > 0) const SizedBox(height: GlassSpace.sm),
            Row(
              children: <Widget>[
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 58),
                  child: Text(
                    tier.label,
                    style: GlassText.calloutStrong(
                      color: tier.label == '4K'
                          ? palette.badge4kGoldText
                          : palette.textPrimary,
                      tabular: true,
                    ),
                  ),
                ),
                const SizedBox(width: GlassSpace.xs),
                Expanded(
                  child: GlassMeterBar(
                    value: total <= 0
                        ? 0.0
                        : (tier.bytes / total).clamp(0.0, 1.0),
                    color: tier.label == '4K'
                        ? palette.badge4kGold
                        : palette.accent,
                    trackColor: palette.controlSurface,
                    height: 6,
                  ),
                ),
                const SizedBox(width: GlassSpace.smPlus),
                Text(
                  '${formatBytes(tier.bytes)} (${formatIntWithCommas(tier.fileCount)})',
                  style: GlassText.caption(
                    color: palette.textSecondary,
                    tabular: true,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTopFoldersCard(
    DriveGlassPalette palette,
    StorageAnalyticsData data,
  ) {
    return _AnalyticsCard(
      key: const Key('analytics_top_folders_card'),
      palette: palette,
      title: 'LARGEST FOLDERS',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final (i, folder) in data.topFolders.indexed) ...<Widget>[
            if (i > 0) const SizedBox(height: GlassSpace.xsPlus),
            GlassPressable(
              onTap: widget.onOpenFolder == null
                  ? null
                  : () => widget.onOpenFolder!(folder.folderId),
              borderRadius: GlassRadii.small,
              builder: (_, hovered, _) => Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: GlassSpace.sm,
                  vertical: GlassSpace.xsPlus,
                ),
                decoration: BoxDecoration(
                  color: hovered ? palette.controlSurface : Colors.transparent,
                  borderRadius: BorderRadius.circular(GlassRadii.small),
                ),
                child: Row(
                  children: <Widget>[
                    ExcludeSemantics(
                      child: Icon(
                        Icons.folder_outlined,
                        size: GlassControl.iconBody,
                        color: palette.accentText,
                      ),
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    Expanded(
                      child: Text(
                        folder.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.callout(
                          weight: FontWeight.w500,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    Text(
                      '${formatBytes(folder.bytes)} · ${formatIntWithCommas(folder.fileCount)}',
                      style: GlassText.caption(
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
    );
  }

  Widget _buildEmpty(DriveGlassPalette palette) {
    return Padding(
      padding: const EdgeInsets.all(GlassSpace.xxl),
      child: Center(
        child: Semantics(
          liveRegion: true,
          child: Text(
            'No analytics data available yet. Run Sync Now to index your Drive.',
            style: GlassText.body(color: palette.textSecondary),
          ),
        ),
      ),
    );
  }
}

class _AnalyticsCard extends StatelessWidget {
  const _AnalyticsCard({
    super.key,
    required this.palette,
    required this.title,
    required this.child,
    this.trailing,
  });

  final DriveGlassPalette palette;
  final String title;
  final Widget child;
  final Widget? trailing;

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
            children: <Widget>[
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: GlassText.overline(color: palette.textTertiary),
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: GlassSpace.md),
          child,
        ],
      ),
    );
  }
}

class _CategoryRow extends StatelessWidget {
  const _CategoryRow({
    required this.color,
    required this.category,
    required this.totalBytes,
    required this.palette,
  });

  final Color color;
  final StorageCategorySlice category;
  final int totalBytes;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final fraction = totalBytes <= 0
        ? 0.0
        : (category.bytes / totalBytes).clamp(0.0, 1.0);
    final pct = (fraction * 100).toStringAsFixed(1);
    return Row(
      children: <Widget>[
        Container(
          width: GlassControl.dot,
          height: GlassControl.dot,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: GlassSpace.sm),
        Expanded(
          child: Text(
            category.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GlassText.callout(
              weight: FontWeight.w500,
              color: palette.textPrimary,
            ),
          ),
        ),
        Text(
          '${formatIntWithCommas(category.fileCount)} files',
          style: GlassText.caption(color: palette.textTertiary, tabular: true),
        ),
        const SizedBox(width: GlassSpace.md),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 74),
          child: Text(
            formatBytes(category.bytes),
            textAlign: TextAlign.right,
            style: GlassText.calloutStrong(
              color: palette.textPrimary,
              tabular: true,
            ),
          ),
        ),
        const SizedBox(width: GlassSpace.sm),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 42),
          child: Text(
            '$pct%',
            textAlign: TextAlign.right,
            style: GlassText.caption(
              color: palette.textSecondary,
              tabular: true,
            ),
          ),
        ),
      ],
    );
  }
}

class _CategoryStackedBarPainter extends CustomPainter {
  const _CategoryStackedBarPainter({
    required this.slices,
    required this.colors,
    required this.trackColor,
    this.reveal = 1.0,
  });

  final List<StorageCategorySlice> slices;
  final List<Color> colors;
  final Color trackColor;
  final double reveal;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final radius = Radius.circular(size.height / 2);
    final trackRect = RRect.fromRectAndRadius(Offset.zero & size, radius);
    canvas.drawRRect(trackRect, Paint()..color = trackColor);

    final total = slices.fold<int>(0, (s, c) => s + c.bytes);
    if (total <= 0 || reveal <= 0) return;

    canvas.save();
    canvas.clipRRect(trackRect);
    final activeWidth = size.width * reveal.clamp(0.0, 1.0);
    var x = 0.0;
    const gap = GlassSpace.xxs;
    for (var i = 0; i < slices.length; i++) {
      final slice = slices[i];
      if (slice.bytes <= 0) continue;
      final w = (slice.bytes / total) * activeWidth;
      final drawW = math.max(
        GlassSpace.xxs,
        w - (i == slices.length - 1 ? 0.0 : gap),
      );
      canvas.drawRect(
        Rect.fromLTWH(x, 0, drawW, size.height),
        Paint()..color = colors[i % colors.length],
      );
      x += w;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CategoryStackedBarPainter old) =>
      old.slices != slices ||
      old.trackColor != trackColor ||
      old.reveal != reveal;
}

/// Height under a chart's baseline, for the date labels.
double _chartBottomAxis(TextScaler textScaler) =>
    math.max(22.0, textScaler.scale(GlassType.micro) + GlassSpace.md);

/// A chart with the values of its top and bottom gridlines beside it; one
/// value, level with the line, when the two are equal.
class _ChartValueAxis extends StatelessWidget {
  const _ChartValueAxis({
    required this.painter,
    required this.topPad,
    required this.min,
    required this.max,
  });

  final CustomPainter painter;
  final double topPad;
  final int min;
  final int max;

  @override
  Widget build(BuildContext context) {
    final style = GlassText.micro(
      color: DriveGlassPalette.of(context).textTertiary,
      tabular: true,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(child: CustomPaint(painter: painter)),
        const SizedBox(width: GlassSpace.xsPlus),
        Padding(
          padding: EdgeInsets.only(
            top: topPad,
            bottom: _chartBottomAxis(MediaQuery.textScalerOf(context)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisAlignment: min == max
                ? MainAxisAlignment.center
                : MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(
                formatBytes(max),
                semanticsLabel: 'Maximum ${formatBytes(max)}',
                style: style,
              ),
              if (min != max)
                Text(
                  formatBytes(min),
                  semanticsLabel: 'Minimum ${formatBytes(min)}',
                  style: style,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MonthlyBarChartPainter extends CustomPainter {
  const _MonthlyBarChartPainter({
    required this.points,
    required this.hairline,
    required this.barColor,
    required this.gridColor,
    required this.labelColor,
    required this.textScaler,
  });

  static const double topPad = GlassSpace.sm;

  final List<AnalyticsMonthlyPoint> points;

  /// One physical pixel, from the environment.
  final double hairline;
  final Color barColor;
  final Color gridColor;
  final Color labelColor;
  final TextScaler textScaler;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || points.isEmpty) return;
    final bottomAxis = _chartBottomAxis(textScaler);
    final chartHeight = math.max(10.0, size.height - bottomAxis - topPad);
    final maxBytes = points.fold<int>(0, (m, p) => math.max(m, p.bytes));
    final safeMax = maxBytes > 0 ? maxBytes : 1;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = hairline;
    for (var i = 0; i <= 2; i++) {
      final y = topPad + (chartHeight * i / 2);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final count = points.length;
    final slotWidth = size.width / count;
    final barWidth = math.min(28.0, math.max(4.0, slotWidth * 0.62));
    final barPaint = Paint()..color = barColor;
    final labelStep = math.max(1, (count / 6).ceil());

    for (var i = 0; i < count; i++) {
      final p = points[i];
      final ratio = p.bytes / safeMax;
      final h = math.max(2.0, ratio * chartHeight);
      final left = (i * slotWidth) + (slotWidth - barWidth) / 2;
      final top = topPad + chartHeight - h;
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(left, top, barWidth, h),
          topLeft: const Radius.circular(GlassSpace.xs),
          topRight: const Radius.circular(GlassSpace.xs),
        ),
        barPaint,
      );

      if (i % labelStep == 0 || i == count - 1) {
        final label = p.month.length >= 7 ? p.month.substring(2) : p.month;
        final tp = TextPainter(
          text: TextSpan(
            text: label,
            style: GlassText.micro(color: labelColor, tabular: true),
          ),
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
        )..layout();
        final dx = (left + barWidth / 2 - tp.width / 2)
            .clamp(0.0, math.max(0.0, size.width - tp.width))
            .toDouble();
        tp
          ..paint(canvas, Offset(dx, topPad + chartHeight + GlassSpace.xs))
          ..dispose();
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MonthlyBarChartPainter old) =>
      old.points != points ||
      old.barColor != barColor ||
      old.gridColor != gridColor ||
      old.labelColor != labelColor ||
      old.textScaler != textScaler;
}

class _SnapshotTrendPainter extends CustomPainter {
  const _SnapshotTrendPainter({
    required this.points,
    required this.hairline,
    required this.lineColor,
    required this.gridColor,
    required this.labelColor,
    required this.textScaler,
  });

  static const double topPad = GlassSpace.smPlus;

  final List<DailySnapshotPoint> points;

  /// One physical pixel, from the environment.
  final double hairline;
  final Color lineColor;
  final Color gridColor;
  final Color labelColor;
  final TextScaler textScaler;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || points.isEmpty) return;
    final bottomAxis = _chartBottomAxis(textScaler);
    final chartHeight = math.max(10.0, size.height - bottomAxis - topPad);
    final minVal = points.fold<int>(
      points.first.totalBytes,
      (m, p) => math.min(m, p.totalBytes),
    );
    final maxVal = points.fold<int>(
      points.first.totalBytes,
      (m, p) => math.max(m, p.totalBytes),
    );
    final span = math.max(1, maxVal - minVal);

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = hairline;
    for (var i = 0; i <= 2; i++) {
      final y = topPad + (chartHeight * i / 2);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final offsets = <Offset>[];
    for (var i = 0; i < points.length; i++) {
      final x = points.length == 1
          ? size.width / 2
          : (i / (points.length - 1)) * size.width;
      final normalized = maxVal == minVal
          ? 0.5
          : (points[i].totalBytes - minVal) / span;
      final y = topPad + chartHeight - (normalized * chartHeight);
      offsets.add(Offset(x, y));
    }

    if (offsets.length >= 2) {
      final areaPath = Path()..moveTo(offsets.first.dx, topPad + chartHeight);
      for (final o in offsets) {
        areaPath.lineTo(o.dx, o.dy);
      }
      areaPath
        ..lineTo(offsets.last.dx, topPad + chartHeight)
        ..close();
      canvas.drawPath(
        areaPath,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              lineColor.withValues(alpha: 0.28),
              lineColor.withValues(alpha: 0.02),
            ],
          ).createShader(Rect.fromLTWH(0, topPad, size.width, chartHeight)),
      );

      final linePath = Path()..moveTo(offsets.first.dx, offsets.first.dy);
      for (var i = 1; i < offsets.length; i++) {
        linePath.lineTo(offsets[i].dx, offsets[i].dy);
      }
      canvas.drawPath(
        linePath,
        Paint()
          ..color = lineColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = GlassControl.focusRing
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    final dotPaint = Paint()..color = lineColor;
    for (final o in offsets) {
      canvas.drawCircle(o, 3.0, dotPaint);
    }

    // First and last date labels.
    void paintLabel(String text, double xAlign) {
      final short = text.length >= 10 ? text.substring(5) : text;
      final tp = TextPainter(
        text: TextSpan(
          text: short,
          style: GlassText.micro(color: labelColor, tabular: true),
        ),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout();
      final dx = (xAlign - tp.width / 2)
          .clamp(0.0, math.max(0.0, size.width - tp.width))
          .toDouble();
      tp
        ..paint(canvas, Offset(dx, topPad + chartHeight + GlassSpace.xs))
        ..dispose();
    }

    paintLabel(points.first.date, offsets.first.dx);
    if (points.length > 1) {
      paintLabel(points.last.date, offsets.last.dx);
    }
  }

  @override
  bool shouldRepaint(covariant _SnapshotTrendPainter old) =>
      old.points != points ||
      old.lineColor != lineColor ||
      old.gridColor != gridColor ||
      old.labelColor != labelColor ||
      old.textScaler != textScaler;
}
