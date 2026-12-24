import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart'
    show DurationFilter, NativeMenuEntry, QualityFilter;
import '../../core/platform/glass_environment.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'native_menu_trigger.dart';

class BreadcrumbSegment {
  const BreadcrumbSegment(this.label, {this.onTap});

  final String label;

  /// Null for the current (last) segment.
  final VoidCallback? onTap;
}

enum HeaderSyncStatus { synced, syncing, offline }

enum HeaderTypeFilter {
  all('All types'),
  videos('Videos'),
  images('Images'),
  audio('Audio'),
  documents('Documents'),
  pdfs('PDFs');

  const HeaderTypeFilter(this.label);
  final String label;
}

enum HeaderModifiedFilter {
  any('Any time'),
  today('Today'),
  last7('7 days'),
  last30('30 days'),
  thisYear('This year');

  const HeaderModifiedFilter(this.label);
  final String label;
}

/// Breadcrumb, large title, status line and filter chips for the main pane.
class MainPaneHeader extends StatelessWidget {
  const MainPaneHeader({
    super.key,
    required this.hostBridge,
    required this.breadcrumb,
    required this.title,
    required this.itemCount,
    this.totalCount,
    required this.onTypeChanged,
    required this.onModifiedChanged,
    this.onAddedChanged,
    this.onDurationChanged,
    this.onQualityChanged,
    this.status = HeaderSyncStatus.synced,
    this.lastSynced,
    this.pendingChanges = 0,
    this.type = HeaderTypeFilter.all,
    this.modified = HeaderModifiedFilter.any,
    this.added = HeaderModifiedFilter.any,
    this.duration = DurationFilter.any,
    this.quality = QualityFilter.any,
    this.now,
  });

  final HostPlatformBridge hostBridge;
  final List<BreadcrumbSegment> breadcrumb;
  final String title;

  /// Items the grid can show, or null while they are still loading.
  final int? itemCount;

  /// Items the query matched, when that is larger than [itemCount]: the grid
  /// pages what it can reach and the header says so instead of showing a
  /// number the grid does not back.
  final int? totalCount;

  final HeaderSyncStatus status;
  final DateTime? lastSynced;
  final int pendingChanges;
  final HeaderTypeFilter type;
  final HeaderModifiedFilter modified;
  final ValueChanged<HeaderTypeFilter> onTypeChanged;
  final ValueChanged<HeaderModifiedFilter> onModifiedChanged;

  /// When files reached Drive, their length and their resolution. A chip
  /// shows only with its callback.
  final HeaderModifiedFilter added;
  final DurationFilter duration;
  final QualityFilter quality;
  final ValueChanged<HeaderModifiedFilter>? onAddedChanged;
  final ValueChanged<DurationFilter>? onDurationChanged;
  final ValueChanged<QualityFilter>? onQualityChanged;

  /// Clock override for tests.
  final DateTime? now;

  /// `12 items`, or `5000 of 12345 items` when the grid shows a page of a
  /// larger result.
  static String itemCountLabel({required int itemCount, int? totalCount}) {
    final total = totalCount;
    if (total == null || total <= itemCount) {
      return '$itemCount ${itemCount == 1 ? 'item' : 'items'}';
    }
    return '$itemCount of $total items';
  }

  String get statusLine {
    final parts = <String>[
      if (itemCount case final count?)
        itemCountLabel(itemCount: count, totalCount: totalCount),
      switch (status) {
        HeaderSyncStatus.syncing => 'Syncing…',
        HeaderSyncStatus.offline => 'Offline',
        HeaderSyncStatus.synced => _syncedAgo(),
      },
      if (pendingChanges > 0)
        '$pendingChanges ${pendingChanges == 1 ? 'change' : 'changes'} pending',
    ];
    return parts.join(' · ');
  }

  String _syncedAgo() {
    final at = lastSynced;
    if (at == null) return 'Synced';
    final mins = (now ?? DateTime.now()).difference(at).inMinutes;
    if (mins < 1) return 'Synced just now';
    if (mins < 60) return 'Synced $mins min ago';
    if (mins < 1440) return 'Synced ${mins ~/ 60} h ago';
    return 'Synced ${mins ~/ 1440} d ago';
  }

  /// One filter chip: its options open as the native menu, checked in place.
  Widget _menuChip<T>({
    required Key key,
    required String label,
    required bool active,
    required T current,
    required List<(T, String)> options,
    required ValueChanged<T> onSelected,
  }) => NativeMenuTrigger(
    key: key,
    hostBridge: hostBridge,
    semanticLabel: label,
    semanticHint: 'Opens $label menu',
    tooltip: label,
    items: <NativeMenuEntry>[
      for (final (i, (value, text)) in options.indexed)
        NativeMenuEntry(id: '$i', title: text, checked: value == current),
    ],
    onSelected: (id) {
      final index = int.tryParse(id);
      if (index == null || index < 0 || index >= options.length) return;
      onSelected(options[index].$1);
    },
    child: GlassPill(
      chip: true,
      active: active,
      focusable: false,
      staticLabel: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(label),
          const ExcludeSemantics(
            child: Icon(Icons.keyboard_arrow_down_rounded),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final filtered =
        type != HeaderTypeFilter.all ||
        modified != HeaderModifiedFilter.any ||
        added != HeaderModifiedFilter.any ||
        duration != DurationFilter.any ||
        quality != QualityFilter.any;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (var i = 0; i < breadcrumb.length; i++) ...<Widget>[
              if (i > 0)
                ExcludeSemantics(
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: GlassControl.iconLarge,
                    color: palette.textTertiary,
                  ),
                ),
              GlassPressable(
                key: Key('breadcrumb_$i'),
                onTap: breadcrumb[i].onTap,
                isButton: breadcrumb[i].onTap != null,
                semanticLabel: breadcrumb[i].label,
                borderRadius: GlassRadii.small,
                cursor: breadcrumb[i].onTap == null
                    ? null
                    : SystemMouseCursors.click,
                builder: (_, hovered, _) => Padding(
                  // The first one starts where the title does.
                  padding: EdgeInsets.only(
                    left: i == 0 ? 0 : GlassSpace.xs,
                    right: GlassSpace.xs,
                  ),
                  child: Text(
                    breadcrumb[i].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GlassText.callout(
                      color: breadcrumb[i].onTap == null
                          ? palette.textSecondary
                          : (hovered
                                ? palette.accentText
                                : palette.textTertiary),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: GlassSpace.xs),
        Semantics(
          header: true,
          child: Text(
            title,
            key: const Key('header_title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GlassText.display(color: palette.textPrimary),
          ),
        ),
        const SizedBox(height: GlassSpace.xs),
        // One live node outside the cross-fade, so VoiceOver reads the new
        // line once instead of both lines while they fade.
        Semantics(
          liveRegion: true,
          label: statusLine,
          excludeSemantics: true,
          child: AnimatedSwitcher(
            duration: GlassEnvironment.motionOf(context).base,
            switchInCurve: GlassMotion.standard,
            switchOutCurve: GlassMotion.exit,
            child: Align(
              key: ValueKey<String>(statusLine),
              alignment: Alignment.centerLeft,
              child: Text(
                statusLine,
                key: const Key('header_status'),
                style: GlassText.callout(
                  color: palette.textTertiary,
                  tabular: true,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        Wrap(
          spacing: GlassSpace.sm,
          runSpacing: GlassSpace.sm,
          children: <Widget>[
            GlassPill(
              key: const Key('chip_all_files'),
              chip: true,
              label: 'All files',
              active: !filtered,
              action: true,
              onTap: () {
                onTypeChanged(HeaderTypeFilter.all);
                onModifiedChanged(HeaderModifiedFilter.any);
                onAddedChanged?.call(HeaderModifiedFilter.any);
                onDurationChanged?.call(DurationFilter.any);
                onQualityChanged?.call(QualityFilter.any);
              },
            ),
            _menuChip<HeaderTypeFilter>(
              key: const Key('chip_type'),
              label: type == HeaderTypeFilter.all ? 'Type' : type.label,
              active: type != HeaderTypeFilter.all,
              current: type,
              options: <(HeaderTypeFilter, String)>[
                for (final t in HeaderTypeFilter.values) (t, t.label),
              ],
              onSelected: onTypeChanged,
            ),
            _menuChip<HeaderModifiedFilter>(
              key: const Key('chip_modified'),
              label: modified == HeaderModifiedFilter.any
                  ? 'Modified'
                  : modified.label,
              active: modified != HeaderModifiedFilter.any,
              current: modified,
              options: <(HeaderModifiedFilter, String)>[
                for (final m in HeaderModifiedFilter.values) (m, m.label),
              ],
              onSelected: onModifiedChanged,
            ),
            if (onAddedChanged case final onAdded?)
              _menuChip<HeaderModifiedFilter>(
                key: const Key('chip_added'),
                label: added == HeaderModifiedFilter.any
                    ? 'Added'
                    : 'Added: ${added.label}',
                active: added != HeaderModifiedFilter.any,
                current: added,
                options: <(HeaderModifiedFilter, String)>[
                  for (final m in HeaderModifiedFilter.values) (m, m.label),
                ],
                onSelected: onAdded,
              ),
            if (onDurationChanged case final onDuration?)
              _menuChip<DurationFilter>(
                key: const Key('chip_length'),
                label: duration == DurationFilter.any
                    ? 'Length'
                    : duration.label,
                active: duration != DurationFilter.any,
                current: duration,
                options: <(DurationFilter, String)>[
                  for (final d in DurationFilter.values) (d, d.label),
                ],
                onSelected: onDuration,
              ),
            if (onQualityChanged case final onQuality?)
              _menuChip<QualityFilter>(
                key: const Key('chip_quality'),
                label: quality == QualityFilter.any ? 'Quality' : quality.label,
                active: quality != QualityFilter.any,
                current: quality,
                options: <(QualityFilter, String)>[
                  for (final q in QualityFilter.values) (q, q.label),
                ],
                onSelected: onQuality,
              ),
          ],
        ),
      ],
    );
  }
}
