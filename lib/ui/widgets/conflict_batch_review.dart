import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show formatBytes;
import '../theme/drive_glass_theme.dart';
import 'conflict_comparison_card.dart';
import 'glass_controls.dart';

/// User-selectable resolution for a file or folder name conflict.
enum ConflictDialogAction {
  keepBoth,
  replace,
  skip,
  stop,
  rename,
  merge,
  resume,
}

/// One-click bulk resolution rule for multi-item conflict batches.
enum ConflictBulkRule { keepNewer, keepLarger, skipIdentical }

/// One row in the expandable 5+ conflict review table.
@immutable
class ConflictBatchItem {
  const ConflictBatchItem({
    required this.id,
    required this.name,
    this.isFolder = false,
    this.existingIsNonEmptyFolder = false,
    this.isIdentical = false,
    this.canResumePartial = false,
    this.isReadOnlyDestination = false,
    this.incoming,
    this.existing,
    this.defaultAction,
  });

  final String id;
  final String name;
  final bool isFolder;
  final bool existingIsNonEmptyFolder;
  final bool isIdentical;
  final bool canResumePartial;
  final bool isReadOnlyDestination;
  final ConflictSideMetadata? incoming;
  final ConflictSideMetadata? existing;
  final ConflictDialogAction? defaultAction;

  ConflictDialogAction get resolvedDefaultAction {
    if (defaultAction != null) return defaultAction!;
    if (isIdentical) return ConflictDialogAction.skip;
    if (canResumePartial) return ConflictDialogAction.resume;
    if (isFolder) return ConflictDialogAction.merge;
    return ConflictDialogAction.keepBoth;
  }
}

/// Bulk rule pills (Keep Newer, Keep Larger, Skip Identical) and an expandable
/// per-row review table when 5+ items clash.
class ConflictBatchReviewSection extends StatefulWidget {
  const ConflictBatchReviewSection({
    super.key,
    required this.items,
    this.onBulkRule,
    this.onResolveBatch,
  });

  final List<ConflictBatchItem> items;
  final ValueChanged<ConflictBulkRule>? onBulkRule;
  final ValueChanged<Map<String, ConflictDialogAction>>? onResolveBatch;

  @override
  State<ConflictBatchReviewSection> createState() =>
      _ConflictBatchReviewSectionState();
}

class _ConflictBatchReviewSectionState
    extends State<ConflictBatchReviewSection> {
  bool _expanded = false;
  late Map<String, ConflictDialogAction> _decisions;

  @override
  void initState() {
    super.initState();
    _decisions = <String, ConflictDialogAction>{
      for (final item in widget.items) item.id: item.resolvedDefaultAction,
    };
  }

  @override
  void didUpdateWidget(ConflictBatchReviewSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items != widget.items) {
      final next = <String, ConflictDialogAction>{};
      for (final item in widget.items) {
        next[item.id] = _decisions[item.id] ?? item.resolvedDefaultAction;
      }
      _decisions = next;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final hairline = GlassControl.hairlineOf(context);
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final hasReviewTable = widget.items.length >= 5;
    if (widget.onBulkRule == null && !hasReviewTable) {
      return const SizedBox.shrink();
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.onBulkRule != null) ...<Widget>[
          Text(
            'Bulk rules',
            style: GlassText.caption(color: palette.textSecondary),
          ),
          const SizedBox(height: GlassSpace.xs),
          Wrap(
            spacing: GlassSpace.xsPlus,
            runSpacing: GlassSpace.xsPlus,
            children: <Widget>[
              GlassPill(
                key: const Key('conflict_bulk_keep_newer'),
                label: 'Keep Newer',
                chip: true,
                onTap: () => widget.onBulkRule!(ConflictBulkRule.keepNewer),
              ),
              GlassPill(
                key: const Key('conflict_bulk_keep_larger'),
                label: 'Keep Larger',
                chip: true,
                onTap: () => widget.onBulkRule!(ConflictBulkRule.keepLarger),
              ),
              GlassPill(
                key: const Key('conflict_bulk_skip_identical'),
                label: 'Skip Identical',
                chip: true,
                onTap: () => widget.onBulkRule!(ConflictBulkRule.skipIdentical),
              ),
            ],
          ),
        ],
        if (hasReviewTable) ...<Widget>[
          const SizedBox(height: GlassSpace.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: GlassPill(
              key: const Key('conflict_review_table_toggle'),
              icon: _expanded
                  ? Icons.expand_less_rounded
                  : Icons.table_rows_rounded,
              label: _expanded
                  ? 'Hide review table'
                  : 'Review all ${widget.items.length} conflicts',
              chip: true,
              onTap: () => setState(() => _expanded = !_expanded),
            ),
          ),
          if (_expanded) ...<Widget>[
            const SizedBox(height: GlassSpace.sm),
            Container(
              key: const Key('conflict_review_table'),
              constraints: const BoxConstraints(maxHeight: 210),
              decoration: BoxDecoration(
                color: palette.fieldSurface,
                borderRadius: BorderRadius.circular(GlassRadii.control),
                border: Border.all(
                  color: highContrast
                      ? palette.textTertiary
                      : palette.strongHairline,
                  width: hairline,
                ),
              ),
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.all(GlassSpace.xsPlus),
                itemCount: widget.items.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  thickness: hairline,
                  color: palette.hairlineBorder,
                ),
                itemBuilder: (context, index) {
                  final item = widget.items[index];
                  final selected =
                      _decisions[item.id] ?? item.resolvedDefaultAction;
                  return _ConflictBatchRow(
                    item: item,
                    selected: selected,
                    onSelect: (action) {
                      setState(() => _decisions[item.id] = action);
                    },
                  );
                },
              ),
            ),
            if (widget.onResolveBatch != null) ...<Widget>[
              const SizedBox(height: GlassSpace.sm),
              Align(
                alignment: Alignment.centerRight,
                child: GlassPill(
                  key: const Key('conflict_resolve_batch'),
                  label: 'Resolve All (${widget.items.length})',
                  prominent: true,
                  onTap: () => widget.onResolveBatch!(
                    Map<String, ConflictDialogAction>.unmodifiable(_decisions),
                  ),
                ),
              ),
            ],
          ],
        ],
      ],
    );
  }
}

class _ConflictBatchRow extends StatelessWidget {
  const _ConflictBatchRow({
    required this.item,
    required this.selected,
    required this.onSelect,
  });

  final ConflictBatchItem item;
  final ConflictDialogAction selected;
  final ValueChanged<ConflictDialogAction> onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final inSize = item.incoming?.sizeBytes;
    final exSize = item.existing?.sizeBytes;
    final subtitleParts = <String>[
      if (item.isIdentical) 'Identical',
      if (inSize != null && exSize != null)
        '${formatBytes(inSize)} vs ${formatBytes(exSize)}',
    ];

    final choices = <ConflictDialogAction>[
      if (item.isFolder) ConflictDialogAction.merge,
      if (item.canResumePartial) ConflictDialogAction.resume,
      ConflictDialogAction.keepBoth,
      if (!item.isReadOnlyDestination) ConflictDialogAction.replace,
      ConflictDialogAction.skip,
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.xs,
        vertical: GlassSpace.xs,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final infoRow = Row(
            children: <Widget>[
              Icon(
                item.isFolder
                    ? Icons.folder_rounded
                    : Icons.insert_drive_file_rounded,
                size: GlassControl.iconLarge,
                color: palette.textSecondary,
              ),
              const SizedBox(width: GlassSpace.xsPlus),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GlassText.caption(color: palette.textPrimary),
                    ),
                    if (subtitleParts.isNotEmpty)
                      Text(
                        subtitleParts.join(' • '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.caption(
                          color: item.isIdentical
                              ? palette.statusGreen
                              : palette.textTertiary,
                          tabular: true,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );

          final pills = Wrap(
            spacing: GlassSpace.xs,
            runSpacing: GlassSpace.xs,
            children: <Widget>[
              for (final action in choices)
                GlassPill(
                  key: Key('conflict_row_${item.id}_${action.name}'),
                  label: _actionLabel(action),
                  chip: true,
                  active: selected == action,
                  tint: action == ConflictDialogAction.replace
                      ? palette.statusRed
                      : null,
                  onTap: () => onSelect(action),
                ),
            ],
          );

          if (constraints.maxWidth < 440) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                infoRow,
                const SizedBox(height: GlassSpace.xs),
                Padding(
                  padding: const EdgeInsets.only(
                    left: GlassControl.iconLarge + GlassSpace.xsPlus,
                  ),
                  child: pills,
                ),
              ],
            );
          }

          return Row(
            children: <Widget>[
              Expanded(flex: 3, child: infoRow),
              const SizedBox(width: GlassSpace.sm),
              Flexible(
                flex: 4,
                child: Align(alignment: Alignment.centerRight, child: pills),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _actionLabel(ConflictDialogAction action) => switch (action) {
    ConflictDialogAction.keepBoth => 'Keep both',
    ConflictDialogAction.replace => 'Replace',
    ConflictDialogAction.skip => 'Skip',
    ConflictDialogAction.merge => 'Merge',
    ConflictDialogAction.resume => 'Resume',
    ConflictDialogAction.rename => 'Rename',
    ConflictDialogAction.stop => 'Stop',
  };
}
