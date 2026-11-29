import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';

enum ConflictDialogAction { keepBoth, replace, skip }

/// Name-collision prompt. Replace never deletes: it moves the existing item
/// to Trash. "Apply to all" shows only when more conflicts are queued.
class ConflictDialog extends StatefulWidget {
  const ConflictDialog({
    super.key,
    required this.hostBridge,
    required this.name,
    required this.onChoose,
    required this.onCancel,
    this.existingIsFolder = false,
    this.remaining = 0,
  });

  final HostPlatformBridge hostBridge;
  final String name;
  final bool existingIsFolder;

  /// Further conflicts after this one.
  final int remaining;
  final void Function(ConflictDialogAction action, bool applyToAll) onChoose;
  final VoidCallback onCancel;

  @override
  State<ConflictDialog> createState() => _ConflictDialogState();
}

class _ConflictDialogState extends State<ConflictDialog> {
  bool _all = false;

  void _keepBoth() => widget.onChoose(ConflictDialogAction.keepBoth, _all);

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final kind = widget.existingIsFolder ? 'folder' : 'file';
    Text line(String text, Color color) => Text(
      text,
      style: TextStyle(fontSize: GlassType.callout, color: color),
    );
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel,
        const SingleActivator(LogicalKeyboardKey.enter): _keepBoth,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _keepBoth,
      },
      child: Focus(
        autofocus: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: GlassSurface(
            key: const Key('conflict_dialog'),
            hostBridge: widget.hostBridge,
            variant: GlassVariant.popover,
            elevated: true,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(GlassSpace.lgPlus),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '"${widget.name}" already exists',
                    style: TextStyle(
                      fontFamily: DriveGlassTheme.displayFont,
                      fontSize: GlassType.title,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: GlassSpace.sm),
                  line(
                    'A $kind with this name is already in the destination.',
                    palette.textSecondary,
                  ),
                  const SizedBox(height: GlassSpace.md),
                  line(
                    'Keep both: the new item gets a free name.',
                    palette.textTertiary,
                  ),
                  line(
                    'Replace: moves the existing item to Trash.',
                    palette.textTertiary,
                  ),
                  line(
                    'Skip: leaves this item where it is.',
                    palette.textTertiary,
                  ),
                  if (widget.remaining > 0) ...<Widget>[
                    const SizedBox(height: GlassSpace.md),
                    Semantics(
                      checked: _all,
                      child: GlassPressable(
                        key: const Key('conflict_apply_all'),
                        onTap: () => setState(() => _all = !_all),
                        builder: (_, _, _) => Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              _all
                                  ? Icons.check_box_rounded
                                  : Icons.check_box_outline_blank_rounded,
                              size: 18,
                              color: _all
                                  ? palette.accent
                                  : palette.textTertiary,
                            ),
                            const SizedBox(width: GlassSpace.sm),
                            Flexible(
                              child: line(
                                'Apply to all (${widget.remaining} more)',
                                palette.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: GlassSpace.lg),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: GlassSpace.sm,
                    runSpacing: GlassSpace.sm,
                    children: <Widget>[
                      GlassPill(
                        key: const Key('conflict_cancel'),
                        label: 'Cancel',
                        borderless: true,
                        onTap: widget.onCancel,
                      ),
                      GlassPill(
                        key: const Key('conflict_skip'),
                        label: 'Skip',
                        onTap: () =>
                            widget.onChoose(ConflictDialogAction.skip, _all),
                      ),
                      GlassPill(
                        key: const Key('conflict_replace'),
                        label: 'Replace',
                        tint: palette.statusRed,
                        onTap: () =>
                            widget.onChoose(ConflictDialogAction.replace, _all),
                      ),
                      GlassPill(
                        key: const Key('conflict_keep_both'),
                        label: 'Keep both',
                        prominent: true,
                        onTap: _keepBoth,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
