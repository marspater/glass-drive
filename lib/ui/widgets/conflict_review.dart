import 'dart:math' as math;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show formatBytes;
import '../../core/platform/host_platform_bridge.dart';
import '../../data/file_operations_service.dart';
import '../state/conflict_review_model.dart';
import '../theme/drive_glass_theme.dart';
import 'conflict_comparison_card.dart' show formatTimeDiffBadge;
import 'glass_controls.dart';
import 'motion_scope.dart';
import '../../core/platform/glass_environment.dart';

String conflictActionLabel(ConflictAction action) => switch (action) {
  ConflictAction.keepBoth => 'Keep both',
  ConflictAction.replace => 'Replace',
  ConflictAction.skip => 'Skip',
  ConflictAction.merge => 'Merge',
  ConflictAction.resume => 'Resume',
  ConflictAction.rename => 'Rename',
  ConflictAction.stop => 'Stop',
};

/// "2 replace · 3 skip", in the order of [ConflictAction].
String summarizeConflictActions(Iterable<ConflictAction> actions) {
  final counts = <ConflictAction, int>{};
  for (final a in actions) {
    counts[a] = (counts[a] ?? 0) + 1;
  }
  return [
    for (final a in ConflictAction.values)
      if (counts[a] case final n?) '$n ${conflictActionLabel(a).toLowerCase()}',
  ].join(' · ');
}

/// Every name conflict of one move, copy or upload, answered in one pass.
class const ConflictReview({
  super.key,
  required final HostPlatformBridge hostBridge,
  required final List<NameConflict> conflicts,
  required final VoidCallback onCancel,
  required final ValueChanged<Map<String, ConflictAction>> onResolve,

  /// Opens the incoming file, or the one already there.
  required final void Function(NameConflict c, {required bool existing}) onOpen,
}) extends StatefulWidget {
  @override
  State<ConflictReview> createState() => _ConflictReviewState();
}

class _ConflictReviewState extends State<ConflictReview>
    with SingleTickerProviderStateMixin {
  static const _rowHeight = 48.0;
  static const _narrowRowHeight = 80.0;
  static const _narrowWidth = 560.0;

  /// Rows of a folder that slide; the rest of a long one is below the fold.
  static const _maxSliding = 20;

  late final _model = ConflictReviewModel(widget.conflicts);
  late final _slide = AnimationController(vsync: this, value: 1);
  final _primaryFocus = FocusNode(debugLabel: 'conflict_review_resolve');
  final _scroll = ScrollController();

  /// Folders start merged, so this is the longest the list gets. The dialog
  /// keeps that height: no button moves away from under the pointer.
  late final int _maxRows = _model.rows.length;

  late List<ConflictReviewRow> _shown = _model.rows;

  /// While [_slide] runs, `_shown[from, to)` opens or closes.
  ({int from, int to, bool opening})? _sliding;

  @override
  void initState() {
    super.initState();
    _model.addListener(_onModel);
    _slide.addStatusListener((status) {
      if (status.isCompleted) _settle();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _primaryFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _model.dispose();
    _slide.dispose();
    _primaryFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _settle() {
    if (!mounted) return;
    setState(() {
      _sliding = null;
      _shown = _model.rows;
    });
  }

  void _onModel() {
    if (!mounted) return;
    final before = _sliding == null ? _shown : null;
    final after = _model.rows;
    final added = before == null ? 0 : after.length - before.length;
    if (before == null || added == 0 || MotionScope.isReduced(context)) {
      // A second change mid-slide lands at once instead of queueing.
      _slide.value = 1;
      _settle();
      return;
    }
    // One folder opened or closed, so the lists differ by one block.
    var from = 0;
    while (from < before.length &&
        from < after.length &&
        before[from].conflict.id == after[from].conflict.id) {
      from++;
    }
    final longer = added > 0 ? after : before;
    final end = from + added.abs();
    final to = math.min(end, from + _maxSliding);
    setState(() {
      // Rows outside the block already show their new answers.
      _shown = [
        ...after.take(from),
        ...longer.getRange(from, to),
        ...after.skip(added > 0 ? end : from),
      ];
      _sliding = (from: from, to: to, opening: added > 0);
    });
    _slide
      ..duration = GlassEnvironment.motionOf(context).base
      ..forward(from: 0);
  }

  double _extent(int index, double rowHeight) {
    final s = _sliding;
    if (s == null || index < s.from || index >= s.to) return rowHeight;
    final t = GlassMotion.standard.transform(_slide.value);
    return rowHeight * (s.opening ? t : 1 - t);
  }

  Widget _list(double rowHeight) => AnimatedBuilder(
    animation: _slide,
    builder: (context, _) => ListView.builder(
      key: const Key('conflict_review_list'),
      controller: _scroll,
      padding: const EdgeInsets.all(GlassSpace.xsPlus),
      itemCount: _shown.length,
      itemExtent: _sliding == null ? rowHeight : null,
      itemExtentBuilder: _sliding == null
          ? null
          : (i, _) => i < _shown.length ? _extent(i, rowHeight) : null,
      itemBuilder: (_, i) => ClipRect(
        child: OverflowBox(
          minHeight: rowHeight,
          maxHeight: rowHeight,
          alignment: Alignment.bottomCenter,
          child: _Row(
            key: ValueKey(_shown[i].conflict.id),
            row: _shown[i],
            narrow: rowHeight == _narrowRowHeight,
            onChoose: _model.choose,
            onOpen: widget.onOpen,
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final hairline = GlassEnvironment.hairlineOf(context);
    final rows = _model.rows;
    final inside = rows.where((r) => r.depth > 0).length;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: GlassSheet.conflictReview.width,
        maxHeight: GlassSheet.conflictReview.height,
      ),
      child: GlassSurface(
        key: const Key('conflict_review'),
        hostBridge: widget.hostBridge,
        variant: GlassVariant.sheet,
        elevated: true,
        child: Padding(
          padding: const EdgeInsets.all(GlassSpace.lgPlus),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Semantics(
                header: true,
                child: Text(
                  'Review ${rows.length} '
                  '${rows.length == 1 ? 'conflict' : 'conflicts'}',
                  style: GlassText.title(
                    color: palette.textPrimary,
                    tabular: true,
                  ),
                ),
              ),
              const SizedBox(height: GlassSpace.xs),
              Text(
                '${inside > 0 ? '$inside inside merged folders. ' : ''}'
                'Replace moves the existing item to Trash.\n'
                'Double-click a file to open it, or ⌥ double-click for the '
                'existing one.',
                style: GlassText.caption(color: palette.textSecondary),
              ),
              const SizedBox(height: GlassSpace.md),
              Wrap(
                spacing: GlassSpace.xsPlus,
                runSpacing: GlassSpace.xsPlus,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    'All files:',
                    style: GlassText.caption(color: palette.textSecondary),
                  ),
                  for (final (rule, label) in const [
                    (ConflictBulkRule.keepNewer, 'Keep Newer'),
                    (ConflictBulkRule.keepLarger, 'Keep Larger'),
                    (ConflictBulkRule.skipIdentical, 'Skip Identical'),
                  ])
                    GlassPill(
                      key: Key('conflict_rule_${rule.name}'),
                      label: label,
                      chip: true,
                      onTap: () => _model.applyRule(rule),
                    ),
                ],
              ),
              const SizedBox(height: GlassSpace.sm),
              Flexible(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final rowHeight = constraints.maxWidth < _narrowWidth
                        ? _narrowRowHeight
                        : _rowHeight;
                    return Container(
                      height:
                          _maxRows * rowHeight +
                          2 * GlassSpace.xsPlus +
                          2 * hairline,
                      clipBehavior: Clip.hardEdge,
                      decoration: BoxDecoration(
                        color: palette.fieldSurface,
                        borderRadius: BorderRadius.circular(GlassRadii.control),
                        border: Border.all(
                          color: palette.strongHairline,
                          width: hairline,
                        ),
                      ),
                      child: ScrollMotionScope(child: _list(rowHeight)),
                    );
                  },
                ),
              ),
              const SizedBox(height: GlassSpace.lg),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      summarizeConflictActions(rows.map((r) => r.action)),
                      style: GlassText.caption(
                        color: palette.textSecondary,
                        tabular: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: GlassSpace.sm),
                  GlassPill(
                    key: const Key('conflict_review_cancel'),
                    label: 'Cancel',
                    borderless: true,
                    action: true,
                    onTap: widget.onCancel,
                  ),
                  const SizedBox(width: GlassSpace.sm),
                  GlassPill(
                    key: const Key('conflict_review_resolve'),
                    label: 'Resolve All',
                    prominent: true,
                    action: true,
                    focusNode: _primaryFocus,
                    onTap: () => widget.onResolve(_model.answers),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class const _Row({
  super.key,
  required final ConflictReviewRow row,
  required final bool narrow,
  required final void Function(NameConflict c, ConflictAction action) onChoose,
  required final void Function(NameConflict c, {required bool existing}) onOpen,
}) extends StatelessWidget {
  /// Deeper levels share an indent, so a name always has room.
  static const _maxIndent = 5;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final ConflictReviewRow(conflict: c, :depth, :action) = row;
    final pills = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: GlassSpace.xs,
      children: <Widget>[
        for (final choice in ConflictReviewModel.choicesFor(c))
          GlassPill(
            key: ValueKey('${c.id}_${choice.name}'),
            label: conflictActionLabel(choice),
            semanticLabel: '${conflictActionLabel(choice)}, ${c.name}',
            chip: true,
            active: action == choice,
            tint: choice == ConflictAction.replace ? palette.statusRed : null,
            onTap: () => onChoose(c, choice),
          ),
      ],
    );
    // The buttons stay outside: a double-click recognizer around them would
    // hold back each of their clicks until it times out.
    final name = _Openable(
      conflict: c,
      onOpen: c.incomingIsFolder && c.existingIsFolder ? null : onOpen,
      child: _name(palette),
    );
    return Container(
      padding: EdgeInsets.only(
        left: GlassSpace.xs + math.min(depth, _maxIndent) * GlassSpace.lgPlus,
        right: GlassSpace.xs,
      ),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: palette.hairlineBorder,
            width: GlassEnvironment.hairlineOf(context),
          ),
        ),
      ),
      child: narrow
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: name),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: pills,
                ),
                const SizedBox(height: GlassSpace.xs),
              ],
            )
          : Row(
              children: <Widget>[
                Expanded(child: name),
                const SizedBox(width: GlassSpace.sm),
                pills,
              ],
            ),
    );
  }

  Widget _name(DriveGlassPalette palette) {
    final ConflictReviewRow(conflict: c, :action) = row;
    final detail = c.canMerge
        ? (action == ConflictAction.merge
              ? 'Merges with the existing folder'
              : 'Contents stay together')
        : [
            if (c.isDirectory)
              c.incomingIsFolder
                  ? 'Folder, but a file has this name'
                  : 'File, but a folder has this name',
            if (c.isIdentical) 'Identical',
            if ((c.incomingSize, c.existingSize) case (final a?, final b?))
              if (!c.isDirectory) '${formatBytes(a)} vs ${formatBytes(b)}',
            if (!c.isDirectory && !c.isIdentical)
              ?formatTimeDiffBadge(
                c.incomingModifiedTime,
                c.existingModifiedTime,
              ),
          ].join(' · ');
    return Row(
      children: <Widget>[
        Icon(
          c.incomingIsFolder
              ? Icons.folder_rounded
              : Icons.insert_drive_file_rounded,
          size: GlassControl.iconLarge,
          color: palette.textSecondary,
        ),
        const SizedBox(width: GlassSpace.xsPlus),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                c.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GlassText.caption(color: palette.textPrimary),
              ),
              if (detail.isNotEmpty)
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.caption(
                    color: c.isIdentical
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
  }
}

/// Opens a file on double-click or Return, and the existing one with ⌥.
class const _Openable({
  required final NameConflict conflict,
  required final void Function(NameConflict c, {required bool existing})?
  onOpen,
  required final Widget child,
}) extends StatefulWidget {
  @override
  State<_Openable> createState() => _OpenableState();
}

class _OpenableState extends State<_Openable> {
  bool _hovered = false;
  bool _focused = false;

  /// Only a file opens, so a folder on one side leaves the other.
  void _open({required bool existing}) {
    final c = widget.conflict;
    widget.onOpen!(
      c,
      existing: c.incomingIsFolder || (existing && !c.existingIsFolder),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onOpen == null) return widget.child;
    final palette = DriveGlassPalette.of(context);
    return Semantics(
      container: true,
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        const CustomSemanticsAction(label: 'Open'): () =>
            _open(existing: false),
        const CustomSemanticsAction(label: 'Open existing'): () =>
            _open(existing: true),
      },
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.enter): () =>
              _open(existing: false),
          const SingleActivator(LogicalKeyboardKey.enter, alt: true): () =>
              _open(existing: true),
        },
        child: Focus(
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: ScrollHoverRegion(
            onHoverChanged: (hovered) => setState(() => _hovered = hovered),
            child: GestureDetector(
              key: ValueKey('open_${widget.conflict.id}'),
              behavior: HitTestBehavior.opaque,
              onDoubleTap: () =>
                  _open(existing: HardwareKeyboard.instance.isAltPressed),
              child: CustomPaint(
                foregroundPainter:
                    _focused &&
                        FocusManager.instance.highlightMode ==
                            FocusHighlightMode.traditional
                    ? GlassFocusRingPainter(
                        accent: palette.accent,
                        contrastHalo: palette.focusHalo(
                          highContrast:
                              MediaQuery.maybeHighContrastOf(context) ?? false,
                        ),
                        borderRadius: GlassRadii.small,
                      )
                    : null,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: _hovered ? palette.controlSurface : null,
                    borderRadius: BorderRadius.circular(GlassRadii.small),
                  ),
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
