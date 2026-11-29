import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show formatBytes;
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';
import 'glass_overlay_scrollbar.dart';
import 'glass_toolbar.dart';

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
    this.isRefreshing = false,
    this.onSyncNow,
    this.onRefresh,
    this.onOpenFolder,
    this.topInset = GlassToolbar.height + GlassSpace.xl,
  });

  final StorageAnalyticsData? data;
  final bool isLoading;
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

  List<Color> _categoryColors(DriveGlassPalette palette) => <Color>[
    palette.accent,
    palette.statusGreen,
    palette.statusAmber,
    p3Color(0.68, 0.36, 0.98),
    p3Color(0.18, 0.78, 0.86),
    palette.textTertiary,
  ];

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final data = widget.data;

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
                  if (widget.isRefreshing && data != null) ...<Widget>[
                    const SizedBox(height: GlassSpace.md),
                    _buildRefreshStrip(palette),
                  ],
                  const SizedBox(height: GlassSpace.lg),
                  if (widget.isLoading && data == null)
                    const Padding(
                      padding: EdgeInsets.all(GlassSpace.xxl),
                      child: Center(
                        child: CircularProgressIndicator(
                          key: Key('analytics_loading'),
                        ),
                      ),
                    )
                  else if (data == null)
                    _buildEmpty(palette)
                  else ...<Widget>[
                    _buildQuotaSummaryCard(palette, data),
                    const SizedBox(height: GlassSpace.md),
                    _buildCategoryBreakdownCard(palette, data),
                    const SizedBox(height: GlassSpace.md),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final wide = constraints.maxWidth >= 620;
                        final monthly = _buildMonthlyGrowthCard(palette, data);
                        final trend = _buildSnapshotTrendCard(palette, data);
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

  Widget _buildHeader(DriveGlassPalette palette, StorageAnalyticsData? data) {
    final lastSynced = data?.lastSynced;
    final freshness = lastSynced != null && lastSynced.isNotEmpty
        ? 'Last synced ${formatIsoDateTime(lastSynced)}'
        : 'Last synced Never · Local index';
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
                'Storage Analytics',
                key: const Key('analytics_title'),
                style: TextStyle(
                  fontFamily: DriveGlassTheme.displayFont,
                  fontSize: GlassType.display,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: GlassSpace.xxs),
              Text(
                '$freshness${data?.loadElapsedMs != null ? ' · Loaded in ${data!.loadElapsedMs}ms' : ''}',
                key: const Key('analytics_freshness'),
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
              if (widget.onRefresh != null)
                GlassPill(
                  key: const Key('analytics_refresh'),
                  icon: Icons.refresh_rounded,
                  label: widget.isRefreshing ? 'Refreshing…' : 'Refresh',
                  active: widget.isRefreshing,
                  action: true,
                  onTap: widget.isRefreshing ? null : widget.onRefresh,
                ),
              if (widget.onSyncNow != null)
                GlassPill(
                  key: const Key('analytics_sync_now'),
                  prominent: true,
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

  Widget _buildRefreshStrip(DriveGlassPalette palette) {
    return Container(
      key: const Key('analytics_refresh_strip'),
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.md,
        vertical: GlassSpace.smPlus,
      ),
      decoration: ShapeDecoration(
        color: palette.cardSurface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(GlassRadii.control),
          side: BorderSide(
            color: palette.accentBorder,
            width: GlassControl.hairline,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.accent,
                ),
              ),
              const SizedBox(width: GlassSpace.sm),
              Expanded(
                child: Text(
                  'Refreshing storage analytics…',
                  style: TextStyle(
                    fontSize: GlassType.callout,
                    fontWeight: FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: GlassSpace.sm),
          ClipRRect(
            borderRadius: BorderRadius.circular(GlassRadii.pill),
            child: LinearProgressIndicator(
              minHeight: 3,
              backgroundColor: palette.accentSoft,
              valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
            ),
          ),
        ],
      ),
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

    return Semantics(
      label: limit > 0
          ? 'Google Drive quota: ${formatBytes(used)} of ${formatBytes(limit)} used (${pct!.toStringAsFixed(1)} percent)'
          : 'Indexed storage: ${formatBytes(data.totalIndexedBytes)} across ${data.totalFiles} files',
      child: _AnalyticsCard(
        key: const Key('analytics_quota_card'),
        palette: palette,
        title: 'DRIVE STORAGE QUOTA',
        trailing: quota?.fetchedAt != null && quota!.fetchedAt!.isNotEmpty
            ? Text(
                'Quota cached ${formatIsoDateTime(quota.fetchedAt)}',
                style: TextStyle(
                  fontSize: GlassType.caption,
                  color: palette.textTertiary,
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
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontFamily: DriveGlassTheme.displayFont,
                        fontSize: GlassType.headline,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: GlassSpace.xxs),
                    Text(
                      '${formatIntWithCommas(data.totalFiles)} indexed files · '
                      '${formatIntWithCommas(data.totalFolders)} folders'
                      '${quota != null && quota.trashBytes > 0 ? ' · ${formatBytes(quota.trashBytes)} in Trash' : ''}',
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontSize: GlassType.callout,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
                if (pct != null)
                  Text(
                    '${pct.toStringAsFixed(1)}% used',
                    style: DriveGlassTheme.tabularStyle.copyWith(
                      fontSize: GlassType.title,
                      fontWeight: FontWeight.w700,
                      color: barColor,
                    ),
                  ),
              ],
            ),
            if (limit > 0) ...<Widget>[
              const SizedBox(height: GlassSpace.md),
              ClipRRect(
                borderRadius: BorderRadius.circular(GlassRadii.pill),
                child: SizedBox(
                  height: 10,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      ColoredBox(color: palette.controlSurface),
                      FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: quota!.usedFraction,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: barColor,
                            borderRadius: BorderRadius.circular(
                              GlassRadii.pill,
                            ),
                          ),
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

  Widget _buildCategoryBreakdownCard(
    DriveGlassPalette palette,
    StorageAnalyticsData data,
  ) {
    final colors = _categoryColors(palette);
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
          style: DriveGlassTheme.tabularStyle.copyWith(
            fontSize: GlassType.callout,
            fontWeight: FontWeight.w600,
            color: palette.textSecondary,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              key: const Key('analytics_category_chart'),
              height: 16,
              child: CustomPaint(
                painter: _CategoryStackedBarPainter(
                  slices: data.categories,
                  colors: colors,
                  trackColor: palette.controlSurface,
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
                        style: TextStyle(
                          fontSize: GlassType.callout,
                          color: palette.textTertiary,
                        ),
                      ),
                    )
                  : CustomPaint(
                      painter: _MonthlyBarChartPainter(
                        points: points,
                        barColor: palette.accent,
                        gridColor: palette.hairlineBorder,
                        labelColor: palette.textTertiary,
                      ),
                    ),
            ),
            const SizedBox(height: GlassSpace.sm),
            Text(
              'Based on current indexed creation dates — deleted files are invisible to past creation history.',
              key: const Key('analytics_monthly_caveat'),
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

  Widget _buildSnapshotTrendCard(
    DriveGlassPalette palette,
    StorageAnalyticsData data,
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
                style: TextStyle(
                  fontSize: GlassType.caption,
                  color: palette.textTertiary,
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
                        style: TextStyle(
                          fontSize: GlassType.callout,
                          color: palette.textTertiary,
                        ),
                      ),
                    )
                  : CustomPaint(
                      painter: _SnapshotTrendPainter(
                        points: points,
                        lineColor: palette.statusGreen,
                        gridColor: palette.hairlineBorder,
                        labelColor: palette.textTertiary,
                      ),
                    ),
            ),
            const SizedBox(height: GlassSpace.sm),
            Text(
              points.isNotEmpty
                  ? 'Latest (${points.last.date}): ${formatBytes(points.last.totalBytes)} · ${formatIntWithCommas(points.last.fileCount)} files'
                  : 'Snapshots track total indexed bytes over time.',
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontSize: GlassType.caption,
                color: palette.textTertiary,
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
                SizedBox(
                  width: 58,
                  child: Text(
                    tier.label,
                    style: TextStyle(
                      fontSize: GlassType.callout,
                      fontWeight: FontWeight.w600,
                      color: tier.label == '4K'
                          ? palette.badge4kGold
                          : palette.textPrimary,
                    ),
                  ),
                ),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                    child: SizedBox(
                      height: 6,
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          ColoredBox(color: palette.controlSurface),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: total <= 0
                                ? 0
                                : (tier.bytes / total).clamp(0.0, 1.0),
                            child: ColoredBox(
                              color: tier.label == '4K'
                                  ? palette.badge4kGold
                                  : palette.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: GlassSpace.smPlus),
                Text(
                  '${formatBytes(tier.bytes)} (${formatIntWithCommas(tier.fileCount)})',
                  style: DriveGlassTheme.tabularStyle.copyWith(
                    fontSize: GlassType.caption,
                    color: palette.textSecondary,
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
                    Icon(
                      Icons.folder_outlined,
                      size: 15,
                      color: palette.accent,
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    Expanded(
                      child: Text(
                        folder.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: GlassType.callout,
                          fontWeight: FontWeight.w500,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    Text(
                      '${formatBytes(folder.bytes)} · ${formatIntWithCommas(folder.fileCount)}',
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontSize: GlassType.caption,
                        color: palette.textSecondary,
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
        child: Text(
          'No analytics data available yet. Run Sync Now to index your Drive.',
          style: TextStyle(
            fontSize: GlassType.body,
            color: palette.textSecondary,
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
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: GlassType.caption,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.7,
                    color: palette.textTertiary,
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
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: GlassSpace.sm),
        Expanded(
          child: Text(
            category.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: GlassType.callout,
              fontWeight: FontWeight.w500,
              color: palette.textPrimary,
            ),
          ),
        ),
        Text(
          '${formatIntWithCommas(category.fileCount)} files',
          style: DriveGlassTheme.tabularStyle.copyWith(
            fontSize: GlassType.caption,
            color: palette.textTertiary,
          ),
        ),
        const SizedBox(width: GlassSpace.md),
        SizedBox(
          width: 82,
          child: Text(
            formatBytes(category.bytes),
            textAlign: TextAlign.right,
            style: DriveGlassTheme.tabularStyle.copyWith(
              fontSize: GlassType.callout,
              fontWeight: FontWeight.w600,
              color: palette.textPrimary,
            ),
          ),
        ),
        const SizedBox(width: GlassSpace.sm),
        SizedBox(
          width: 44,
          child: Text(
            '$pct%',
            textAlign: TextAlign.right,
            style: DriveGlassTheme.tabularStyle.copyWith(
              fontSize: GlassType.caption,
              color: palette.textSecondary,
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
  });

  final List<StorageCategorySlice> slices;
  final List<Color> colors;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final radius = Radius.circular(size.height / 2);
    final trackRect = RRect.fromRectAndRadius(Offset.zero & size, radius);
    canvas.drawRRect(trackRect, Paint()..color = trackColor);

    final total = slices.fold<int>(0, (s, c) => s + c.bytes);
    if (total <= 0) return;

    canvas.save();
    canvas.clipRRect(trackRect);
    var x = 0.0;
    const gap = 2.0;
    for (var i = 0; i < slices.length; i++) {
      final slice = slices[i];
      if (slice.bytes <= 0) continue;
      final w = (slice.bytes / total) * size.width;
      final drawW = math.max(2.0, w - (i == slices.length - 1 ? 0.0 : gap));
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
      old.slices != slices || old.trackColor != trackColor;
}

class _MonthlyBarChartPainter extends CustomPainter {
  const _MonthlyBarChartPainter({
    required this.points,
    required this.barColor,
    required this.gridColor,
    required this.labelColor,
  });

  final List<AnalyticsMonthlyPoint> points;
  final Color barColor;
  final Color gridColor;
  final Color labelColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || points.isEmpty) return;
    const bottomAxis = 22.0;
    const topPad = 8.0;
    final chartHeight = math.max(10.0, size.height - bottomAxis - topPad);
    final maxBytes = points.fold<int>(0, (m, p) => math.max(m, p.bytes));
    final safeMax = maxBytes > 0 ? maxBytes : 1;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 0.75;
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
          topLeft: const Radius.circular(4),
          topRight: const Radius.circular(4),
        ),
        barPaint,
      );

      if (i % labelStep == 0 || i == count - 1) {
        final label = p.month.length >= 7 ? p.month.substring(2) : p.month;
        final tp = TextPainter(
          text: TextSpan(
            text: label,
            style: TextStyle(fontSize: GlassType.micro, color: labelColor),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final dx = (left + barWidth / 2 - tp.width / 2)
            .clamp(0.0, math.max(0.0, size.width - tp.width))
            .toDouble();
        tp
          ..paint(canvas, Offset(dx, topPad + chartHeight + 5))
          ..dispose();
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MonthlyBarChartPainter old) =>
      old.points != points ||
      old.barColor != barColor ||
      old.gridColor != gridColor ||
      old.labelColor != labelColor;
}

class _SnapshotTrendPainter extends CustomPainter {
  const _SnapshotTrendPainter({
    required this.points,
    required this.lineColor,
    required this.gridColor,
    required this.labelColor,
  });

  final List<DailySnapshotPoint> points;
  final Color lineColor;
  final Color gridColor;
  final Color labelColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || points.isEmpty) return;
    const bottomAxis = 22.0;
    const topPad = 10.0;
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
      ..strokeWidth = 0.75;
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
          ..strokeWidth = 2.0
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
          style: TextStyle(fontSize: GlassType.micro, color: labelColor),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final dx = (xAlign - tp.width / 2)
          .clamp(0.0, math.max(0.0, size.width - tp.width))
          .toDouble();
      tp
        ..paint(canvas, Offset(dx, topPad + chartHeight + 5))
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
      old.labelColor != labelColor;
}
