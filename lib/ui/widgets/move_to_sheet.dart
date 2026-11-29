import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';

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
/// them) and the folder the items already sit in cannot be chosen.
class MoveToSheet extends StatefulWidget {
  const MoveToSheet({
    super.key,
    required this.hostBridge,
    required this.root,
    required this.onMove,
    required this.onCancel,
    this.title = 'Move to…',
    this.currentFolderId,
    this.movingFolderIds = const <String>{},
  });

  final HostPlatformBridge hostBridge;
  final FolderNode root;
  final String title;
  final String? currentFolderId;
  final Set<String> movingFolderIds;
  final ValueChanged<String> onMove;
  final VoidCallback onCancel;

  @override
  State<MoveToSheet> createState() => _MoveToSheetState();
}

class _MoveToSheetState extends State<MoveToSheet> {
  late final Set<String> _open = <String>{widget.root.id};
  String? _picked;

  Widget _node(
    DriveGlassPalette palette,
    FolderNode n,
    int depth,
    bool blocked,
  ) {
    final disabled =
        blocked ||
        widget.movingFolderIds.contains(n.id) ||
        n.id == widget.currentFolderId;
    // A moving folder blocks its whole subtree.
    final subtreeBlocked = blocked || widget.movingFolderIds.contains(n.id);
    final open = _open.contains(n.id);
    final selected = _picked == n.id;
    final color = disabled ? palette.textTertiary : palette.textPrimary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        GlassPressable(
          key: Key('move_to_node_${n.id}'),
          pressScale: 1,
          onTap: disabled ? null : () => setState(() => _picked = n.id),
          builder: (_, hovered, _) => Container(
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
            ),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 20,
                  child: n.children.isEmpty
                      ? null
                      : GlassPressable(
                          key: Key('move_to_toggle_${n.id}'),
                          tooltip: open ? 'Collapse' : 'Expand',
                          onTap: () => setState(
                            () => open ? _open.remove(n.id) : _open.add(n.id),
                          ),
                          builder: (_, _, _) => Icon(
                            open
                                ? Icons.expand_more_rounded
                                : Icons.chevron_right_rounded,
                            size: 18,
                            color: palette.textTertiary,
                          ),
                        ),
                ),
                Icon(Icons.folder_rounded, size: 18, color: color),
                const SizedBox(width: GlassSpace.sm),
                Expanded(
                  child: Text(
                    n.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: GlassType.body, color: color),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (open)
          for (final c in n.children)
            _node(palette, c, depth + 1, subtreeBlocked),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420, maxHeight: 520),
      child: GlassSurface(
        key: const Key('move_to_sheet'),
        hostBridge: widget.hostBridge,
        variant: GlassVariant.popover,
        elevated: true,
        child: Padding(
          padding: const EdgeInsets.all(GlassSpace.lgPlus),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                widget.title,
                style: TextStyle(
                  fontFamily: DriveGlassTheme.displayFont,
                  fontSize: GlassType.title,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: GlassSpace.md),
              Flexible(
                child: SingleChildScrollView(
                  child: _node(palette, widget.root, 0, false),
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
    );
  }
}
