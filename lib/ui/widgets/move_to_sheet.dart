import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';
import '../../core/platform/glass_environment.dart';

class FolderNode {
  const FolderNode({
    required this.id,
    required this.name,
    this.children = const <FolderNode>[],
  });

  final String id;
  final String name;
  final List<FolderNode> children;
}

/// Folder-tree destination picker. Folders being moved (and everything under
/// them) and the folder every moved item already sits in cannot be chosen.
class MoveToSheet extends StatefulWidget {
  const MoveToSheet({
    super.key,
    required this.hostBridge,
    required this.root,
    required this.onMove,
    required this.onCancel,
    this.title = 'Move to…',
    this.parentFolderIds = const <String?>{},
    this.movingFolderIds = const <String>{},
  });

  final HostPlatformBridge hostBridge;
  final FolderNode root;
  final String title;

  /// Where the moved items sit now; null stands for a parent not known.
  final Set<String?> parentFolderIds;
  final Set<String> movingFolderIds;
  final ValueChanged<String> onMove;
  final VoidCallback onCancel;

  @override
  State<MoveToSheet> createState() => _MoveToSheetState();
}

class _MoveToSheetState extends State<MoveToSheet> {
  late final Set<String> _open = <String>{widget.root.id};
  final Map<String, FocusNode> _focusNodes = <String, FocusNode>{};
  String? _picked;
  String? _focusedId;

  @override
  void initState() {
    super.initState();
    // Return is the sheet's default button. A focused row consumes it as its
    // own activation, so the handler runs before the focus tree sees the key.
    FocusManager.instance.addEarlyKeyEventHandler(_handleEnter);
    // The arrows and Return belong to the tree from the first frame, so the
    // sheet opens with a row focused instead of waiting for a click.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final start = _sharedParentId ?? widget.root.id;
      final visible = _visibleEntries();
      if (visible.any((e) => e.node.id == start)) {
        _focusEntry(start, towardStart: true);
      } else if (visible.isNotEmpty) {
        _focusEntry(visible.first.node.id, towardStart: true);
      }
    });
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_handleEnter);
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// The default button: move into the picked folder.
  KeyEventResult _handleEnter(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final picked = _picked;
    if (picked == null) return KeyEventResult.ignored;
    widget.onMove(picked);
    return KeyEventResult.handled;
  }

  String? get _sharedParentId =>
      widget.parentFolderIds.length == 1 ? widget.parentFolderIds.single : null;

  FocusNode _focusNodeFor(String id) =>
      _focusNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'move_to_$id'));

  List<({FolderNode node, int depth, bool disabled, String? parentId})>
  _visibleEntries() {
    final result =
        <({FolderNode node, int depth, bool disabled, String? parentId})>[];
    void visit(FolderNode n, int depth, bool blocked, String? parentId) {
      final disabled =
          blocked ||
          widget.movingFolderIds.contains(n.id) ||
          n.id == _sharedParentId;
      final subtreeBlocked = blocked || widget.movingFolderIds.contains(n.id);
      result.add((
        node: n,
        depth: depth,
        disabled: disabled,
        parentId: parentId,
      ));
      if (_open.contains(n.id)) {
        for (final c in n.children) {
          visit(c, depth + 1, subtreeBlocked, n.id);
        }
      }
    }

    visit(widget.root, 0, false, null);
    return result;
  }

  /// Focuses [id]; a selectable row becomes the choice, as in Finder, so
  /// Return acts on whatever the arrows reached.
  void _focusEntry(String id, {bool towardStart = false}) {
    final selectable = _visibleEntries().any(
      (e) => e.node.id == id && !e.disabled,
    );
    setState(() {
      _focusedId = id;
      if (selectable) _picked = id;
    });
    final fn = _focusNodeFor(id);
    if (fn.canRequestFocus) {
      fn.requestFocus();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _focusedId != id) return;
      final ctx = fn.context;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignmentPolicy: towardStart
              ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
              : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      }
    });
  }

  void _moveFocusBy(int delta) {
    final entries = _visibleEntries();
    if (entries.isEmpty) return;
    final currentIdx = entries.indexWhere((e) => e.node.id == _focusedId);
    final nextIdx = currentIdx < 0
        ? (delta > 0 ? 0 : entries.length - 1)
        : (currentIdx + delta).clamp(0, entries.length - 1);
    _focusEntry(entries[nextIdx].node.id, towardStart: delta < 0);
  }

  void _handleArrowRight() {
    final entries = _visibleEntries();
    if (entries.isEmpty) return;
    final currentIdx = entries.indexWhere((e) => e.node.id == _focusedId);
    if (currentIdx < 0) {
      _focusEntry(entries.first.node.id, towardStart: true);
      return;
    }
    final entry = entries[currentIdx];
    if (entry.node.children.isEmpty) return;
    if (!_open.contains(entry.node.id)) {
      setState(() => _open.add(entry.node.id));
    } else {
      _focusEntry(entry.node.children.first.id);
    }
  }

  void _handleArrowLeft() {
    final entries = _visibleEntries();
    if (entries.isEmpty) return;
    final currentIdx = entries.indexWhere((e) => e.node.id == _focusedId);
    if (currentIdx < 0) {
      _focusEntry(entries.first.node.id, towardStart: true);
      return;
    }
    final entry = entries[currentIdx];
    if (_open.contains(entry.node.id) && entry.node.children.isNotEmpty) {
      setState(() => _open.remove(entry.node.id));
    } else if (entry.parentId != null) {
      _focusEntry(entry.parentId!, towardStart: true);
    }
  }

  Widget _node(
    DriveGlassPalette palette,
    FolderNode n,
    int depth,
    bool blocked,
    bool reduced,
  ) {
    final disabled =
        blocked ||
        widget.movingFolderIds.contains(n.id) ||
        n.id == _sharedParentId;
    // A moving folder blocks its whole subtree.
    final subtreeBlocked = blocked || widget.movingFolderIds.contains(n.id);
    final open = _open.contains(n.id);
    final selected = _picked == n.id;
    final focusNode = _focusNodeFor(n.id);
    final isFocused = _focusedId == n.id && focusNode.hasFocus;
    final color = disabled ? palette.textTertiary : palette.textPrimary;

    Widget row = GlassPressable(
      key: Key('move_to_node_${n.id}'),
      focusNode: disabled ? null : focusNode,
      focusable: !disabled,
      disabled: disabled,
      selected: selected,
      borderRadius: GlassRadii.small,
      onTap: disabled
          ? null
          : () {
              focusNode.requestFocus();
              setState(() {
                _focusedId = n.id;
                _picked = n.id;
              });
            },
      // Inside the pressable, so the flag merges into the row's own node;
      // a wrapper outside it would sit on a separate, unlabelled node.
      builder: (_, hovered, _) => Semantics(
        expanded: n.children.isEmpty ? null : open,
        child: AnimatedContainer(
          duration: GlassEnvironment.motionOf(context).fast,
          curve: GlassMotion.standard,
          padding: EdgeInsets.only(
            left: GlassSpace.sm + depth * GlassSpace.lg,
            top: GlassSpace.xs,
            bottom: GlassSpace.xs,
            right: GlassSpace.sm,
          ),
          decoration: BoxDecoration(
            color: selected
                ? palette.accentSoft
                : (hovered && !disabled
                      ? palette.controlSurface
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(GlassRadii.small),
            border: disabled && isFocused
                ? Border.all(
                    color: palette.accent,
                    width: GlassControl.focusRing,
                  )
                : null,
          ),
          child: Row(
            children: <Widget>[
              SizedBox.square(
                dimension: GlassControl.minIconTarget,
                child: n.children.isEmpty
                    ? null
                    : GlassPill(
                        key: Key('move_to_toggle_${n.id}'),
                        chip: true,
                        borderless: true,
                        action: true,
                        tooltip: open
                            ? 'Collapse ${n.name}'
                            : 'Expand ${n.name}',
                        icon: open
                            ? Icons.expand_more_rounded
                            : Icons.chevron_right_rounded,
                        onTap: () => setState(
                          () => open ? _open.remove(n.id) : _open.add(n.id),
                        ),
                      ),
              ),
              const SizedBox(width: GlassSpace.xs),
              ExcludeSemantics(
                child: Icon(
                  Icons.folder_rounded,
                  size: GlassControl.iconRow,
                  color: color,
                ),
              ),
              const SizedBox(width: GlassSpace.sm),
              Expanded(
                child: Text(
                  n.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.body(color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (disabled) {
      row = Focus(
        focusNode: focusNode,
        onFocusChange: (hasFocus) {
          if (hasFocus) setState(() => _focusedId = n.id);
        },
        child: row,
      );
    } else {
      row = Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (hasFocus) {
          if (hasFocus) setState(() => _focusedId = n.id);
        },
        child: row,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        row,
        AnimatedSize(
          duration: GlassEnvironment.motionOf(context).base,
          curve: GlassMotion.standard,
          alignment: Alignment.topCenter,
          child: open && n.children.isNotEmpty
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (final c in n.children)
                      _node(palette, c, depth + 1, subtreeBlocked, reduced),
                  ],
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel,
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveFocusBy(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveFocusBy(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): _handleArrowRight,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): _handleArrowLeft,
        const SingleActivator(LogicalKeyboardKey.home): () {
          final entries = _visibleEntries();
          if (entries.isNotEmpty) {
            _focusEntry(entries.first.node.id, towardStart: true);
          }
        },
        const SingleActivator(LogicalKeyboardKey.end): () {
          final entries = _visibleEntries();
          if (entries.isNotEmpty) _focusEntry(entries.last.node.id);
        },
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: GlassSheet.prompt.width,
          maxHeight: GlassSheet.prompt.height,
        ),
        child: GlassSurface(
          key: const Key('move_to_sheet'),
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
                    widget.title,
                    style: GlassText.title(color: palette.textPrimary),
                  ),
                ),
                const SizedBox(height: GlassSpace.md),
                Flexible(
                  child: SingleChildScrollView(
                    child: _node(palette, widget.root, 0, false, reduced),
                  ),
                ),
                const SizedBox(height: GlassSpace.lg),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    GlassPill(
                      key: const Key('move_to_cancel'),
                      label: 'Cancel',
                      borderless: true,
                      action: true,
                      onTap: widget.onCancel,
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    GlassPill(
                      key: const Key('move_to_confirm'),
                      label: 'Move',
                      prominent: true,
                      onTap: _picked == null
                          ? null
                          : () => widget.onMove(_picked!),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
