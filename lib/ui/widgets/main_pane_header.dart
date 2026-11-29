import 'package:material_ui/material_ui.dart';

import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';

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
    required this.breadcrumb,
    required this.title,
    required this.itemCount,
    required this.onTypeChanged,
    required this.onModifiedChanged,
    this.status = HeaderSyncStatus.synced,
    this.lastSynced,
    this.pendingChanges = 0,
    this.type = HeaderTypeFilter.all,
    this.modified = HeaderModifiedFilter.any,
    this.now,
  });

  final List<BreadcrumbSegment> breadcrumb;
  final String title;
  final int itemCount;
  final HeaderSyncStatus status;
  final DateTime? lastSynced;
  final int pendingChanges;
  final HeaderTypeFilter type;
  final HeaderModifiedFilter modified;
  final ValueChanged<HeaderTypeFilter> onTypeChanged;
  final ValueChanged<HeaderModifiedFilter> onModifiedChanged;

  /// Clock override for tests.
  final DateTime? now;

  String get statusLine {
    final parts = <String>[
      '$itemCount ${itemCount == 1 ? 'item' : 'items'}',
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

  Widget _menuChip<T>({
    required Key key,
    required String label,
    required bool active,
    required T current,
    required List<(T, String)> options,
    required ValueChanged<T> onSelected,
  }) => PopupMenuButton<T>(
    key: key,
    tooltip: label,
    borderRadius: BorderRadius.circular(GlassRadii.pill),
    onSelected: onSelected,
    itemBuilder: (context) {
      final palette = DriveGlassPalette.of(context);
      return <PopupMenuEntry<T>>[
        for (final (value, text) in options)
          PopupMenuItem<T>(
            value: value,
            height: GlassControl.height,
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 18,
                  child: value == current
                      ? Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: palette.accent,
                        )
                      : null,
                ),
                Text(text),
              ],
            ),
          ),
      ];
    },
    child: GlassPill(
      chip: true,
      active: active,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(label),
          const Icon(Icons.keyboard_arrow_down_rounded),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final filtered =
        type != HeaderTypeFilter.all || modified != HeaderModifiedFilter.any;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (var i = 0; i < breadcrumb.length; i++) ...<Widget>[
              if (i > 0)
                Icon(
                  Icons.chevron_right_rounded,
                  size: 16,
                  color: palette.textTertiary,
                ),
              GlassPressable(
                key: Key('breadcrumb_$i'),
                onTap: breadcrumb[i].onTap,
                cursor: breadcrumb[i].onTap == null
                    ? null
                    : SystemMouseCursors.click,
                builder: (_, hovered, _) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.xs,
                  ),
                  child: Text(
                    breadcrumb[i].label,
                    style: TextStyle(
                      fontSize: GlassType.callout,
                      color: breadcrumb[i].onTap == null
                          ? palette.textSecondary
                          : (hovered ? palette.accent : palette.textTertiary),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: GlassSpace.xs),
        Text(
          title,
          key: const Key('header_title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: DriveGlassTheme.displayFont,
            fontSize: GlassType.display,
            fontWeight: FontWeight.w700,
            color: palette.textPrimary,
          ),
        ),
        const SizedBox(height: GlassSpace.xs),
        Text(
          statusLine,
          key: const Key('header_status'),
          style: TextStyle(
            fontSize: GlassType.callout,
            color: palette.textTertiary,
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
              onTap: () {
                onTypeChanged(HeaderTypeFilter.all);
                onModifiedChanged(HeaderModifiedFilter.any);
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
          ],
        ),
      ],
    );
  }
}
