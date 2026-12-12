import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show DurationFilter, QualityFilter;
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';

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
  }) => PopupTriggerFocusRing(
    child: PopupMenuButton<T>(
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
                    width: GlassControl.menuCheckColumn,
                    child: value == current
                        ? Icon(
                            Icons.check_rounded,
                            size: GlassControl.iconSmall,
                            color: palette.accentText,
                          )
                        : null,
                  ),
                  Text(text, style: GlassText.body(color: palette.textPrimary)),
                ],
              ),
            ),
        ];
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
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.xs,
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
            duration: reduced ? Duration.zero : GlassMotion.base,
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

/// Opaque accent ring around a pill popup trigger (filter chips, Open With)
/// while the popup button holds keyboard focus (A11Y-18); the pill itself is
/// not a focus stop.
class PopupTriggerFocusRing extends StatefulWidget {
  const PopupTriggerFocusRing({super.key, required this.child});

  final Widget child;

  @override
  State<PopupTriggerFocusRing> createState() => _PopupTriggerFocusRingState();
}

class _PopupTriggerFocusRingState extends State<PopupTriggerFocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final keyboard =
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: DecoratedBox(
        key: const Key('menu_chip_focus_ring'),
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: StadiumBorder(
            side: _focused && keyboard
                ? BorderSide(
                    color: DriveGlassPalette.of(context).accent,
                    width: GlassControl.focusRing,
                  )
                : BorderSide.none,
          ),
        ),
        child: widget.child,
      ),
    );
  }
}
