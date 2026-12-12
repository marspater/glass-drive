import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart' show formatBytes;
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'conflict_comparison_card.dart';
import 'glass_controls.dart';

export 'conflict_comparison_card.dart'
    show ConflictSideMetadata, stemSelectionForFilename;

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
    this.incomingIsFolder = false,
    this.existingIsNonEmptyFolder = false,
    this.remaining = 0,
    this.remainingFiles,
    this.remainingFolders,
    this.destPathBreadcrumb = const <String>[],
    this.incoming,
    this.existing,
    this.thumbsDirPath,
    this.isIdentical = false,
    this.canResumePartial = false,
    this.isReadOnlyDestination = false,
    this.isCaseOnlyCollision = false,
    this.remainingQuotaBytes,
    this.onRename,
    this.isNameTaken,
  });

  final HostPlatformBridge hostBridge;
  final String name;
  final bool existingIsFolder;
  final bool incomingIsFolder;
  final bool existingIsNonEmptyFolder;

  /// Further conflicts after this one.
  final int remaining;
  final int? remainingFiles;
  final int? remainingFolders;
  final List<String> destPathBreadcrumb;
  final ConflictSideMetadata? incoming;
  final ConflictSideMetadata? existing;
  final String? thumbsDirPath;
  final bool isIdentical;
  final bool canResumePartial;
  final bool isReadOnlyDestination;
  final bool isCaseOnlyCollision;
  final int? remainingQuotaBytes;

  final void Function(ConflictDialogAction action, bool applyToAll) onChoose;
  final VoidCallback onCancel;
  final void Function(String newName, bool applyToAll)? onRename;

  /// Whether the destination already holds [name], in any case.
  final bool Function(String name)? isNameTaken;

  @override
  State<ConflictDialog> createState() => _ConflictDialogState();
}

class _ConflictDialogState extends State<ConflictDialog> {
  final FocusNode _primaryFocus = FocusNode(debugLabel: 'conflict_primary');
  final FocusNode _renameFocus = FocusNode(debugLabel: 'conflict_rename_field');
  late final TextEditingController _renameController;
  bool _all = false;
  bool _renaming = false;
  String? _renameError;

  bool get _isFolderConflict =>
      widget.existingIsFolder && widget.incomingIsFolder;

  ConflictDialogAction get _safePrimaryAction {
    if (widget.isIdentical) return ConflictDialogAction.skip;
    if (widget.canResumePartial) return ConflictDialogAction.resume;
    if (_isFolderConflict) return ConflictDialogAction.merge;
    return ConflictDialogAction.keepBoth;
  }

  @override
  void initState() {
    super.initState();
    _renameController = TextEditingController(text: widget.name);
    FocusManager.instance.addEarlyKeyEventHandler(_handleSpace);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _primaryFocus.canRequestFocus) {
        _primaryFocus.requestFocus();
      }
    });
  }

  @override
  void didUpdateWidget(ConflictDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.name != widget.name && !_renaming) {
      _renameController.text = widget.name;
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_handleSpace);
    _primaryFocus.dispose();
    _renameFocus.dispose();
    _renameController.dispose();
    super.dispose();
  }

  /// Space previews. Runs before the focus tree, so the focused button does
  /// not also take the key (or its repeats) as a press.
  KeyEventResult _handleSpace(KeyEvent event) {
    if (!mounted || _renaming || _renameFocus.hasFocus) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey != LogicalKeyboardKey.space) {
      return KeyEventResult.ignored;
    }
    final path = widget.incoming?.localPath ?? widget.existing?.localPath;
    if (path == null || path.isEmpty) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      unawaited(widget.hostBridge.showQuickLook(path));
    }
    return KeyEventResult.handled;
  }

  void _startRename() {
    final isFolder = widget.incomingIsFolder || widget.existingIsFolder;
    setState(() {
      _renaming = true;
      _renameError = null;
      _renameController.text = widget.name;
      _renameController.selection = stemSelectionForFilename(
        widget.name,
        isFolder: isFolder,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _renameFocus.canRequestFocus) {
        _renameFocus.requestFocus();
        _renameController.selection = stemSelectionForFilename(
          _renameController.text,
          isFolder: isFolder,
        );
      }
    });
  }

  void _cancelRename() {
    setState(() {
      _renaming = false;
      _renameError = null;
      _renameController.text = widget.name;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _primaryFocus.canRequestFocus) {
        _primaryFocus.requestFocus();
      }
    });
  }

  void _submitRename() {
    final nextName = _renameController.text.trim();
    if (nextName.isEmpty || nextName == widget.name) return;
    if (nextName == '.' || nextName == '..' || nextName.contains('/')) {
      setState(
        () => _renameError = 'A name cannot contain "/" or be "." or "..".',
      );
      return;
    }
    if (widget.isNameTaken?.call(nextName) ?? false) {
      setState(() => _renameError = 'The name “$nextName” is already taken.');
      return;
    }
    if (widget.onRename != null) {
      widget.onRename!(nextName, _all);
    } else {
      widget.onChoose(ConflictDialogAction.rename, _all);
    }
  }

  void _handleEscape() {
    if (_renaming) {
      _cancelRename();
    } else {
      widget.onCancel();
    }
  }

  bool get _isFolder => widget.existingIsFolder || widget.incomingIsFolder;

  /// Later conflicts "Apply to all" would answer: files and folders are
  /// answered separately.
  int get _applyAllCount =>
      (_isFolder ? widget.remainingFolders : widget.remainingFiles) ??
      widget.remaining;

  String _applyAllLabel() {
    if (widget.remainingFiles != null || widget.remainingFolders != null) {
      final count = _applyAllCount;
      final noun = _isFolder ? 'folder' : 'file';
      final plural = count == 1 ? 'conflict' : 'conflicts';
      return 'Apply to all $count remaining $noun $plural';
    }
    return 'Apply to all (${widget.remaining} more)';
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final hairline = GlassControl.hairlineOf(context);
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final kind = widget.existingIsFolder ? 'folder' : 'file';
    final primaryAction = _safePrimaryAction;
    final hasComparison = widget.incoming != null || widget.existing != null;
    final quotaExceeded =
        widget.remainingQuotaBytes != null &&
        widget.incoming?.sizeBytes != null &&
        widget.incoming!.sizeBytes! > widget.remainingQuotaBytes!;

    Text line(String text, Color color, {bool tabular = false}) => Text(
      text,
      style: GlassText.callout(color: color, tabular: tabular),
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: hasComparison ? 580 : 440),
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
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          '"${widget.name}" already exists',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: GlassText.title(color: palette.textPrimary),
                        ),
                      ),
                    ),
                    if (widget.isIdentical) ...<Widget>[
                      const SizedBox(width: GlassSpace.sm),
                      Container(
                        key: const Key('conflict_identical_badge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: GlassSpace.sm,
                          vertical: GlassSpace.xxs,
                        ),
                        decoration: BoxDecoration(
                          color: palette.statusGreen.withValues(
                            alpha: highContrast
                                ? GlassAlpha.badgeFillHighContrast
                                : GlassAlpha.badgeFill,
                          ),
                          borderRadius: BorderRadius.circular(GlassRadii.pill),
                          border: Border.all(
                            color: palette.statusGreen.withValues(
                              alpha: highContrast
                                  ? GlassAlpha.badgeRimHighContrast
                                  : GlassAlpha.badgeRim,
                            ),
                            width: hairline,
                          ),
                        ),
                        child: Text(
                          'Identical file',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GlassText.captionStrong(
                            color: palette.statusGreen,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (widget.destPathBreadcrumb.isNotEmpty) ...<Widget>[
                  const SizedBox(height: GlassSpace.xs),
                  Row(
                    key: const Key('conflict_dest_breadcrumb'),
                    children: <Widget>[
                      Icon(
                        Icons.folder_open_rounded,
                        size: GlassControl.iconSmall,
                        color: palette.textTertiary,
                      ),
                      const SizedBox(width: GlassSpace.xs),
                      Expanded(
                        child: Text(
                          widget.destPathBreadcrumb.join(' › '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GlassText.caption(color: palette.textTertiary),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: GlassSpace.sm),
                if (hasComparison) ...<Widget>[
                  ConflictComparisonPanel(
                    hostBridge: widget.hostBridge,
                    fileName: widget.name,
                    incoming: widget.incoming ?? const ConflictSideMetadata(),
                    existing: widget.existing ?? const ConflictSideMetadata(),
                    thumbsDirPath: widget.thumbsDirPath,
                    isIdentical: widget.isIdentical,
                  ),
                  const SizedBox(height: GlassSpace.sm),
                  line(
                    'Replace moves the existing item to Trash.',
                    palette.textTertiary,
                  ),
                ] else ...<Widget>[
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
                ],
                if (widget.isReadOnlyDestination)
                  _WarningBanner(
                    key: const Key('conflict_readonly_warning'),
                    icon: Icons.lock_rounded,
                    message: 'Destination is read-only or locked. Replace is unavailable.',
                    color: palette.statusRed,
                  ),
                if (widget.isCaseOnlyCollision)
                  _WarningBanner(
                    key: const Key('conflict_case_collision_warning'),
                    icon: Icons.text_fields_rounded,
                    message: 'APFS case-only name collision: an item differing only in letter case already exists.',
                    color: palette.statusAmber,
                  ),
                if (quotaExceeded)
                  _WarningBanner(
                    key: const Key('conflict_quota_warning'),
                    icon: Icons.storage_rounded,
                    message:
                        'Insufficient storage quota (${formatBytes(widget.remainingQuotaBytes!)} remaining).',
                    color: palette.statusRed,
                  ),
                if (widget.existingIsNonEmptyFolder)
                  _WarningBanner(
                    key: const Key('conflict_non_empty_folder_warning'),
                    icon: Icons.folder_copy_rounded,
                    message: 'Existing folder is not empty. Merge combines contents; Replace moves it to Trash.',
                    color: palette.statusAmber,
                  ),
                if (_renaming) ...<Widget>[
                  const SizedBox(height: GlassSpace.md),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: GlassFieldBox(
                          child: TextField(
                            key: const Key('conflict_rename_field'),
                            controller: _renameController,
                            focusNode: _renameFocus,
                            style: GlassText.callout(
                              color: palette.textPrimary,
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              hintText: 'New name',
                            ),
                            onChanged: (_) {
                              if (_renameError != null) {
                                setState(() => _renameError = null);
                              }
                            },
                            onSubmitted: (_) => _submitRename(),
                          ),
                        ),
                      ),
                      const SizedBox(width: GlassSpace.xsPlus),
                      GlassPill(
                        key: const Key('conflict_rename_submit'),
                        label: 'Apply',
                        prominent: true,
                        onTap: _submitRename,
                      ),
                      const SizedBox(width: GlassSpace.xs),
                      GlassPill(
                        key: const Key('conflict_rename_cancel'),
                        label: 'Cancel',
                        borderless: true,
                        onTap: _cancelRename,
                      ),
                    ],
                  ),
                  if (_renameError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: GlassSpace.xxs),
                      child: Text(
                        _renameError!,
                        key: const Key('conflict_rename_error'),
                        style: GlassText.caption(color: palette.statusRed),
                      ),
                    ),
                ],
                if (_applyAllCount > 0) ...<Widget>[
                  const SizedBox(height: GlassSpace.md),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: GlassPill(
                      checked: _all,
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
                              _applyAllLabel(),
                              palette.textPrimary,
                              tabular: true,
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
                      label: 'Stop / Cancel',
                      borderless: true,
                      action: true,
                      onTap: widget.onCancel,
                    ),
                    if (!_renaming)
                      GlassPill(
                        key: const Key('conflict_rename_toggle'),
                        label: 'Rename',
                        action: true,
                        onTap: _startRename,
                      ),
                    GlassPill(
                      key: const Key('conflict_skip'),
                      label: 'Skip',
                      prominent: primaryAction == ConflictDialogAction.skip,
                      focusNode: primaryAction == ConflictDialogAction.skip
                          ? _primaryFocus
                          : null,
                      action: true,
                      onTap: () =>
                          widget.onChoose(ConflictDialogAction.skip, _all),
                    ),
                    GlassPill(
                      key: const Key('conflict_replace'),
                      label: 'Replace',
                      tint: palette.statusRed,
                      action: true,
                      onTap: widget.isReadOnlyDestination
                          ? null
                          : () => widget.onChoose(
                              ConflictDialogAction.replace,
                              _all,
                            ),
                    ),
                    if (_isFolderConflict)
                      GlassPill(
                        key: const Key('conflict_merge'),
                        label: 'Merge',
                        prominent: primaryAction == ConflictDialogAction.merge,
                        focusNode: primaryAction == ConflictDialogAction.merge
                            ? _primaryFocus
                            : null,
                        action: true,
                        onTap: () =>
                            widget.onChoose(ConflictDialogAction.merge, _all),
                      ),
                    if (widget.canResumePartial)
                      GlassPill(
                        key: const Key('conflict_resume'),
                        label: 'Resume',
                        prominent: primaryAction == ConflictDialogAction.resume,
                        focusNode: primaryAction == ConflictDialogAction.resume
                            ? _primaryFocus
                            : null,
                        action: true,
                        onTap: () =>
                            widget.onChoose(ConflictDialogAction.resume, _all),
                      ),
                    GlassPill(
                      key: const Key('conflict_keep_both'),
                      label: 'Keep both',
                      prominent: primaryAction == ConflictDialogAction.keepBoth,
                      focusNode: primaryAction == ConflictDialogAction.keepBoth
                          ? _primaryFocus
                          : null,
                      onTap: () =>
                          widget.onChoose(ConflictDialogAction.keepBoth, _all),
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

class _WarningBanner extends StatelessWidget {
  const _WarningBanner({
    super.key,
    required this.icon,
    required this.message,
    required this.color,
  });

  final IconData icon;
  final String message;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final hairline = GlassControl.hairlineOf(context);
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    return Padding(
      padding: const EdgeInsets.only(top: GlassSpace.sm),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: GlassSpace.smPlus,
          vertical: GlassSpace.xsPlus,
        ),
        decoration: BoxDecoration(
          color: color.withValues(
            alpha: highContrast
                ? GlassAlpha.statusFillHighContrast
                : GlassAlpha.statusFill,
          ),
          borderRadius: BorderRadius.circular(GlassRadii.small),
          border: Border.all(
            color: color.withValues(
              alpha: highContrast
                  ? GlassAlpha.statusRimHighContrast
                  : GlassAlpha.statusRim,
            ),
            width: hairline,
          ),
        ),
        child: Row(
          children: <Widget>[
            Icon(icon, size: GlassControl.iconBody, color: color),
            const SizedBox(width: GlassSpace.xsPlus),
            Expanded(
              child: Text(message, style: GlassText.caption(color: color)),
            ),
          ],
        ),
      ),
    );
  }
}
