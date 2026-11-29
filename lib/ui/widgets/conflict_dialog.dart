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
  final FocusNode _keepBothFocus = FocusNode(debugLabel: 'conflict_keep_both');
  bool _all = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _keepBothFocus.canRequestFocus) {
        _keepBothFocus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _keepBothFocus.dispose();
    super.dispose();
  }

  void _keepBoth() => widget.onChoose(ConflictDialogAction.keepBoth, _all);

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final kind = widget.existingIsFolder ? 'folder' : 'file';
    Text line(String text, Color color, {bool tabular = false}) => Text(
      text,
      style: GlassText.callout(color: color, tabular: tabular),
    );
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel,
      },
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
                Semantics(
                  header: true,
                  child: Text(
                    '"${widget.name}" already exists',
                    style: GlassText.title(color: palette.textPrimary),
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
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Semantics(
                      checked: _all,
                      child: GlassPill(
                        key: const Key('conflict_apply_all'),
                        chip: true,
                        borderless: true,
                        action: true,
                        onTap: () => setState(() => _all = !_all),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IgnorePointer(
                              child: ExcludeSemantics(
                                child: GlassCheckbox(
                                  value: _all,
                                  onChanged: (_) {},
                                  focusable: false,
                                ),
                              ),
                            ),
                            const SizedBox(width: GlassSpace.sm),
                            Flexible(
                              child: line(
                                'Apply to all (${widget.remaining} more)',
                                palette.textPrimary,
                                tabular: true,
                              ),
                            ),
                          ],
                        ),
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
                      action: true,
                      onTap: widget.onCancel,
                    ),
                    GlassPill(
                      key: const Key('conflict_skip'),
                      label: 'Skip',
                      action: true,
                      onTap: () =>
                          widget.onChoose(ConflictDialogAction.skip, _all),
                    ),
                    GlassPill(
                      key: const Key('conflict_replace'),
                      label: 'Replace',
                      tint: palette.statusRed,
                      action: true,
                      onTap: () =>
                          widget.onChoose(ConflictDialogAction.replace, _all),
                    ),
                    GlassPill(
                      key: const Key('conflict_keep_both'),
                      label: 'Keep both',
                      prominent: true,
                      focusNode: _keepBothFocus,
                      onTap: _keepBoth,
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
