import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../data/bulk_rename_engine.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import '../../core/platform/glass_environment.dart';

/// Liquid Glass Bulk Rename dialog with live `old -> new` preview table,
/// validation error highlights blocking execution, Execute, and 1-step Undo.
class BulkRenameDialog extends StatefulWidget {
  const BulkRenameDialog({
    super.key,
    required this.files,
    required this.hostBridge,
    required this.onLoadSiblingNames,
    required this.onPreview,
    required this.onExecute,
    required this.onUndo,
    required this.canUndo,
    required this.onClose,
    this.libraryRevision,
  });

  final List<DriveFile> files;
  final HostPlatformBridge hostBridge;
  final Future<Map<String, Set<String>>> Function(List<DriveFile> files)
  onLoadSiblingNames;
  final List<BulkRenamePreviewItem> Function(
    List<DriveFile> files,
    BulkRenameRule rule,
    Map<String, Set<String>> siblingNames,
  )
  onPreview;
  final Future<bool> Function(List<({String fileId, String newName})> renames)
  onExecute;

  /// Resolves to whether the last batch was actually reverted.
  final Future<bool> Function() onUndo;
  final bool canUndo;
  final VoidCallback onClose;

  /// A new object means the library changed, so sibling names are reread.
  final Object? libraryRevision;

  @override
  State<BulkRenameDialog> createState() => _BulkRenameDialogState();
}

class _BulkRenameDialogState extends State<BulkRenameDialog> {
  final TextEditingController _findCtrl = TextEditingController();
  final TextEditingController _replaceCtrl = TextEditingController();
  final TextEditingController _prefixCtrl = TextEditingController();
  final TextEditingController _suffixCtrl = TextEditingController();
  final TextEditingController _startCtrl = TextEditingController(text: '1');
  final TextEditingController _paddingCtrl = TextEditingController(text: '2');
  final TextEditingController _separatorCtrl = TextEditingController(text: '_');

  bool _useRegex = false;
  bool _caseSensitive = false;
  bool _preserveExtension = true;
  BulkRenameNumberPlacement _numberPlacement = BulkRenameNumberPlacement.none;
  BulkRenameCaseTransform _caseTransform = BulkRenameCaseTransform.none;

  bool _executing = false;
  bool _undoing = false;
  bool _completedOnce = false;
  String? _statusMessage;
  bool _statusIsError = false;
  List<BulkRenamePreviewItem> _previewItems = const <BulkRenamePreviewItem>[];
  Timer? _previewDebounce;

  /// Null while loading or after a failed load: no preview, so no rename.
  Map<String, Set<String>>? _siblingNames;
  bool _siblingLoadFailed = false;

  /// True while the names on show may be out of date: no rename meanwhile.
  bool _siblingsStale = false;
  int _siblingLoad = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSiblingNames());
    for (final ctrl in <TextEditingController>[
      _findCtrl,
      _replaceCtrl,
      _prefixCtrl,
      _suffixCtrl,
      _startCtrl,
      _paddingCtrl,
      _separatorCtrl,
    ]) {
      ctrl.addListener(_onRuleInputChanged);
    }
  }

  @override
  void didUpdateWidget(covariant BulkRenameDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Refreshed names keep the loaded siblings; other files or folders do not.
    Set<(String, String?)> places(List<DriveFile> files) => {
      for (final f in files) (f.id, f.parentId),
    };
    if (!setEquals(places(oldWidget.files), places(widget.files))) {
      unawaited(_loadSiblingNames());
      return;
    }
    if (!listEquals(oldWidget.files, widget.files)) _recomputePreview();
    if (!identical(oldWidget.libraryRevision, widget.libraryRevision)) {
      unawaited(_loadSiblingNames(keepCurrent: true));
    }
  }

  /// [keepCurrent] leaves the loaded names in use until the new ones arrive.
  Future<void> _loadSiblingNames({bool keepCurrent = false}) async {
    final load = ++_siblingLoad;
    _siblingLoadFailed = false;
    _siblingsStale = true;
    if (!keepCurrent) {
      _siblingNames = null;
      _recomputePreview();
    }
    try {
      final names = await widget.onLoadSiblingNames(widget.files);
      if (!mounted || load != _siblingLoad) return;
      setState(() {
        _siblingNames = names;
        _siblingsStale = false;
        _recomputePreview();
      });
    } catch (e, st) {
      AppLogger.instance.error(
        'BulkRenameDialog',
        'Loading sibling names failed',
        e,
        st,
      );
      if (!mounted || load != _siblingLoad) return;
      setState(() {
        _siblingNames = null;
        _siblingLoadFailed = true;
        _recomputePreview();
      });
    }
  }

  @override
  void dispose() {
    _previewDebounce?.cancel();
    for (final ctrl in <TextEditingController>[
      _findCtrl,
      _replaceCtrl,
      _prefixCtrl,
      _suffixCtrl,
      _startCtrl,
      _paddingCtrl,
      _separatorCtrl,
    ]) {
      ctrl.removeListener(_onRuleInputChanged);
      ctrl.dispose();
    }
    super.dispose();
  }

  void _onRuleInputChanged() {
    if (mounted) {
      setState(() {
        _statusMessage = null;
      });
      _schedulePreview();
    }
  }

  /// Applies a rule option change and refreshes the preview after a pause.
  void _setRule(VoidCallback change) {
    setState(change);
    _schedulePreview();
  }

  // The preview runs the user's regex per file, so it is kept out of build()
  // and coalesced while typing.
  void _schedulePreview() {
    _previewDebounce?.cancel();
    _previewDebounce = Timer(GlassAmbientMotion.debounce, () {
      if (mounted) setState(_recomputePreview);
    });
  }

  void _recomputePreview() {
    _previewDebounce?.cancel();
    _previewDebounce = null;
    final names = _siblingNames;
    _previewItems = names == null
        ? const <BulkRenamePreviewItem>[]
        : widget.onPreview(widget.files, _currentRule(), names);
  }

  BulkRenameRule _currentRule() {
    return BulkRenameRule(
      find: _findCtrl.text,
      replace: _replaceCtrl.text,
      useRegex: _useRegex,
      caseSensitive: _caseSensitive,
      prefix: _prefixCtrl.text,
      suffix: _suffixCtrl.text,
      numberPlacement: _numberPlacement,
      numberStart: int.tryParse(_startCtrl.text.trim()) ?? 1,
      numberPadding: (int.tryParse(_paddingCtrl.text.trim()) ?? 2).clamp(1, 8),
      numberSeparator: _separatorCtrl.text,
      caseTransform: _caseTransform,
      preserveExtension: _preserveExtension,
    );
  }

  Future<void> _handleExecute() async {
    if (_previewDebounce != null) setState(_recomputePreview);
    final previewItems = _previewItems;
    final hasErrors = previewItems.any((item) => !item.isValid);
    final changed = previewItems
        .where((item) => item.isValid && item.hasChanged)
        .toList(growable: false);
    if (hasErrors || changed.isEmpty) return;

    setState(() {
      _executing = true;
      _statusMessage = null;
    });
    final pairs = <({String fileId, String newName})>[
      for (final item in changed) (fileId: item.file.id, newName: item.newName),
    ];
    final ok = await widget.onExecute(pairs);
    if (!mounted) return;
    setState(() {
      _executing = false;
      if (ok) {
        _completedOnce = true;
        _statusIsError = false;
        _statusMessage =
            'Renamed ${pairs.length} ${pairs.length == 1 ? 'file' : 'files'}. You can undo this batch below.';
      }
    });
  }

  Future<void> _handleUndo() async {
    setState(() {
      _undoing = true;
      _statusMessage = null;
    });
    final ok = await widget.onUndo();
    if (!mounted) return;
    // The undone batch may be other files, whose names are siblings here.
    if (ok) unawaited(_loadSiblingNames());
    setState(() {
      _undoing = false;
      _statusIsError = !ok;
      if (ok) {
        _completedOnce = false;
        _statusMessage = 'Reverted last bulk rename.';
      } else {
        _statusMessage = 'Could not undo the last bulk rename.';
      }
    });
  }

  Widget _buildPreviewRow(
    BulkRenamePreviewItem item,
    DriveGlassPalette palette,
  ) {
    final hasErr = !item.isValid;
    return Container(
      key: Key('bulk_rename_preview_row_${item.file.id}'),
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.sm,
        vertical: GlassSpace.xsPlus,
      ),
      decoration: BoxDecoration(
        color: hasErr
            ? palette.statusRed.withValues(alpha: 0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(GlassRadii.small),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  item.oldName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.callout(
                    color: palette.textSecondary,
                    tabular: true,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: GlassSpace.sm),
                child: ExcludeSemantics(
                  child: Icon(
                    Icons.arrow_forward_rounded,
                    size: GlassControl.iconCaption,
                    color: hasErr
                        ? palette.statusRed
                        : (item.hasChanged
                              ? palette.accentText
                              : palette.textTertiary),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  item.newName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.callout(
                    weight: item.hasChanged || hasErr
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: hasErr
                        ? palette.statusRed
                        : (item.hasChanged
                              ? palette.textPrimary
                              : palette.textTertiary),
                    tabular: true,
                  ),
                ),
              ),
            ],
          ),
          if (hasErr) ...<Widget>[
            const SizedBox(height: GlassSpace.xxs),
            Text(
              item.error!,
              style: GlassText.caption(color: palette.statusRed),
            ),
          ],
        ],
      ),
    );
  }

  /// Return sends the dialog's default action: rename, when the preview
  /// holds valid changes and nothing else is running.
  void _submit(String _) {
    if (_executing || _undoing || _siblingsStale) return;
    final items = _previewItems;
    if (items.any((i) => !i.isValid)) return;
    if (!items.any((i) => i.isValid && i.hasChanged)) return;
    unawaited(_handleExecute());
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final previewItems = _previewItems;
    final invalidCount = previewItems.where((i) => !i.isValid).length;
    final changedCount = previewItems
        .where((i) => i.isValid && i.hasChanged)
        .length;
    final canExecute =
        !_executing &&
        !_undoing &&
        !_siblingsStale &&
        invalidCount == 0 &&
        changedCount > 0;
    final showUndo = widget.canUndo || _completedOnce;

    return Semantics(
      container: true,
      label: 'Bulk Rename dialog',
      child: Focus(
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            widget.onClose();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: GlassSheet.bulkRename.width,
            maxHeight: GlassSheet.bulkRename.height,
          ),
          child: GlassSurface(
            key: const Key('bulk_rename_dialog_surface'),
            hostBridge: widget.hostBridge,
            variant: GlassVariant.sheet,
            elevated: true,
            child: Padding(
              padding: const EdgeInsets.all(GlassSpace.lgPlus),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      ExcludeSemantics(
                        child: Icon(
                          Icons.drive_file_rename_outline_rounded,
                          size: GlassControl.iconRow,
                          color: palette.accentText,
                        ),
                      ),
                      const SizedBox(width: GlassSpace.sm),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Bulk Rename (${widget.files.length} ${widget.files.length == 1 ? 'item' : 'items'})',
                            style: GlassText.headline(
                              color: palette.textPrimary,
                              tabular: true,
                            ),
                          ),
                        ),
                      ),
                      GlassPill(
                        key: const Key('bulk_rename_close_button'),
                        icon: Icons.close_rounded,
                        chip: true,
                        borderless: true,
                        action: true,
                        tooltip: 'Close (Esc)',
                        semanticLabel: 'Close Bulk Rename dialog',
                        onTap: widget.onClose,
                      ),
                    ],
                  ),
                  const SizedBox(height: GlassSpace.md),
                  // Find & Replace row (stacks vertically on narrow widths).
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final findInput = _LabeledInput(
                        label: 'Find',
                        fieldKey: const Key('bulk_rename_find_field'),
                        controller: _findCtrl,
                        hint: 'Text or regex pattern…',
                        autofocus: true,
                        palette: palette,
                        onSubmitted: _submit,
                      );
                      final replaceInput = _LabeledInput(
                        label: 'Replace',
                        fieldKey: const Key('bulk_rename_replace_field'),
                        controller: _replaceCtrl,
                        hint: 'Replacement text…',
                        palette: palette,
                        onSubmitted: _submit,
                      );
                      if (constraints.maxWidth < 400) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            findInput,
                            const SizedBox(height: GlassSpace.sm),
                            replaceInput,
                          ],
                        );
                      }
                      return Row(
                        children: <Widget>[
                          Expanded(child: findInput),
                          const SizedBox(width: GlassSpace.smPlus),
                          Expanded(child: replaceInput),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: GlassSpace.sm),
                  Wrap(
                    spacing: GlassSpace.sm,
                    runSpacing: GlassSpace.xsPlus,
                    children: <Widget>[
                      GlassPill(
                        key: const Key('bulk_rename_regex_toggle'),
                        chip: true,
                        action: true,
                        icon: Icons.code_rounded,
                        label: 'Regex',
                        active: _useRegex,
                        toggled: _useRegex,
                        onTap: () => _setRule(() => _useRegex = !_useRegex),
                      ),
                      GlassPill(
                        key: const Key('bulk_rename_case_sensitive_toggle'),
                        chip: true,
                        action: true,
                        icon: Icons.text_fields_rounded,
                        label: 'Match Case',
                        active: _caseSensitive,
                        toggled: _caseSensitive,
                        onTap: () =>
                            _setRule(() => _caseSensitive = !_caseSensitive),
                      ),
                      GlassPill(
                        key: const Key('bulk_rename_preserve_ext_toggle'),
                        chip: true,
                        action: true,
                        icon: Icons.extension_outlined,
                        label: 'Preserve Extension',
                        active: _preserveExtension,
                        toggled: _preserveExtension,
                        onTap: () => _setRule(
                          () => _preserveExtension = !_preserveExtension,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: GlassSpace.md),
                  // Prefix, Suffix, Case row (collapses cleanly on narrow widths).
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final prefixInput = _LabeledInput(
                        label: 'Prefix',
                        fieldKey: const Key('bulk_rename_prefix_field'),
                        controller: _prefixCtrl,
                        hint: 'Added before name',
                        palette: palette,
                        onSubmitted: _submit,
                      );
                      final suffixInput = _LabeledInput(
                        label: 'Suffix',
                        fieldKey: const Key('bulk_rename_suffix_field'),
                        controller: _suffixCtrl,
                        hint: 'Added after name',
                        palette: palette,
                        onSubmitted: _submit,
                      );
                      final caseField = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Case Transform',
                            style: GlassText.caption(
                              color: palette.textSecondary,
                              weight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: GlassSpace.xs),
                          _DropdownBox<BulkRenameCaseTransform>(
                            hostBridge: widget.hostBridge,
                            dropdownKey: const Key('bulk_rename_case_dropdown'),
                            semanticLabel: 'Case Transform',
                            value: _caseTransform,
                            values: BulkRenameCaseTransform.values,
                            labelOf: (v) => v.label,
                            onChanged: (v) {
                              if (v != null) {
                                _setRule(() => _caseTransform = v);
                              }
                            },
                          ),
                        ],
                      );
                      if (constraints.maxWidth < 460) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Expanded(child: prefixInput),
                                const SizedBox(width: GlassSpace.sm),
                                Expanded(child: suffixInput),
                              ],
                            ),
                            const SizedBox(height: GlassSpace.sm),
                            caseField,
                          ],
                        );
                      }
                      return Row(
                        children: <Widget>[
                          Expanded(child: prefixInput),
                          const SizedBox(width: GlassSpace.smPlus),
                          Expanded(child: suffixInput),
                          const SizedBox(width: GlassSpace.smPlus),
                          Expanded(child: caseField),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: GlassSpace.md),
                  // Numbering row (stacks inputs below dropdown on narrow widths).
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final numberingField = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Numbering',
                            style: GlassText.caption(
                              color: palette.textSecondary,
                              weight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: GlassSpace.xs),
                          _DropdownBox<BulkRenameNumberPlacement>(
                            hostBridge: widget.hostBridge,
                            dropdownKey: const Key(
                              'bulk_rename_numbering_dropdown',
                            ),
                            semanticLabel: 'Numbering',
                            value: _numberPlacement,
                            values: BulkRenameNumberPlacement.values,
                            labelOf: (v) => v.label,
                            onChanged: (v) {
                              if (v != null) {
                                _setRule(() => _numberPlacement = v);
                              }
                            },
                          ),
                        ],
                      );
                      final hasNumbering =
                          _numberPlacement != BulkRenameNumberPlacement.none;
                      final startInput = _LabeledInput(
                        label: 'Start At',
                        fieldKey: const Key('bulk_rename_start_field'),
                        controller: _startCtrl,
                        hint: '1',
                        palette: palette,
                        onSubmitted: _submit,
                      );
                      final paddingInput = _LabeledInput(
                        label: 'Digits',
                        fieldKey: const Key('bulk_rename_padding_field'),
                        controller: _paddingCtrl,
                        hint: '2',
                        palette: palette,
                        onSubmitted: _submit,
                      );
                      final sepInput = _LabeledInput(
                        label: 'Separator',
                        fieldKey: const Key('bulk_rename_separator_field'),
                        controller: _separatorCtrl,
                        hint: '_',
                        palette: palette,
                        onSubmitted: _submit,
                      );
                      if (constraints.maxWidth < 460 && hasNumbering) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            numberingField,
                            const SizedBox(height: GlassSpace.sm),
                            Row(
                              children: <Widget>[
                                Expanded(child: startInput),
                                const SizedBox(width: GlassSpace.sm),
                                Expanded(child: paddingInput),
                                const SizedBox(width: GlassSpace.sm),
                                Expanded(child: sepInput),
                              ],
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: <Widget>[
                          Expanded(flex: 2, child: numberingField),
                          if (hasNumbering) ...<Widget>[
                            const SizedBox(width: GlassSpace.sm),
                            SizedBox(
                              width: GlassControl.numberFieldWidth,
                              child: startInput,
                            ),
                            const SizedBox(width: GlassSpace.sm),
                            SizedBox(
                              width: GlassControl.numberFieldWidth,
                              child: paddingInput,
                            ),
                            const SizedBox(width: GlassSpace.sm),
                            SizedBox(
                              width: GlassControl.numberFieldWidth,
                              child: sepInput,
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: GlassSpace.md),
                  // Preview table header + summary pill.
                  Wrap(
                    spacing: GlassSpace.sm,
                    runSpacing: GlassSpace.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        'LIVE PREVIEW',
                        style: GlassText.overline(color: palette.textTertiary),
                      ),
                      Text(
                        '$changedCount ${changedCount == 1 ? 'change' : 'changes'}',
                        style: GlassText.caption(
                          color: palette.textSecondary,
                          tabular: true,
                        ),
                      ),
                      if (invalidCount > 0)
                        Semantics(
                          liveRegion: true,
                          child: Container(
                            key: const Key('bulk_rename_error_badge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: GlassSpace.sm,
                              vertical: GlassSpace.xxs,
                            ),
                            decoration: BoxDecoration(
                              color: palette.statusRed.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(
                                GlassRadii.pill,
                              ),
                              border: Border.all(
                                color: palette.statusRed.withValues(alpha: 0.5),
                                width: GlassEnvironment.hairlineOf(context),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                ExcludeSemantics(
                                  child: Icon(
                                    Icons.error_outline_rounded,
                                    size: GlassControl.iconMicro,
                                    color: palette.statusRed,
                                  ),
                                ),
                                const SizedBox(width: GlassSpace.xs),
                                Text(
                                  '$invalidCount validation ${invalidCount == 1 ? 'error' : 'errors'}',
                                  style: GlassText.captionStrong(
                                    color: palette.statusRed,
                                    tabular: true,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: GlassSpace.sm),
                  Flexible(
                    child: Container(
                      key: const Key('bulk_rename_preview_table'),
                      decoration: BoxDecoration(
                        color: palette.wellSurface,
                        borderRadius: BorderRadius.circular(GlassRadii.menu),
                        border: Border.all(
                          color: invalidCount > 0
                              ? palette.statusRed.withValues(alpha: 0.55)
                              : palette.hairlineBorder,
                          width: GlassEnvironment.hairlineOf(context),
                        ),
                      ),
                      child: previewItems.length <= 5
                          ? SingleChildScrollView(
                              padding: const EdgeInsets.all(GlassSpace.sm),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  for (
                                    var i = 0;
                                    i < previewItems.length;
                                    i++
                                  ) ...<Widget>[
                                    if (i > 0) const GlassDivider(),
                                    _buildPreviewRow(previewItems[i], palette),
                                  ],
                                ],
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.all(GlassSpace.sm),
                              itemCount: previewItems.length,
                              separatorBuilder: (_, _) => const GlassDivider(),
                              itemBuilder: (context, index) => _buildPreviewRow(
                                previewItems[index],
                                palette,
                              ),
                            ),
                    ),
                  ),
                  if (_siblingNames == null) ...<Widget>[
                    const SizedBox(height: GlassSpace.sm),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              _siblingLoadFailed
                                  ? 'Could not check existing names.'
                                  : 'Checking existing names…',
                              style: GlassText.callout(
                                color: _siblingLoadFailed
                                    ? palette.statusRed
                                    : palette.textSecondary,
                              ),
                            ),
                          ),
                        ),
                        if (_siblingLoadFailed)
                          GlassPill(
                            key: const Key('bulk_rename_retry_button'),
                            label: 'Retry',
                            action: true,
                            onTap: () => setState(() {
                              unawaited(_loadSiblingNames());
                            }),
                          ),
                      ],
                    ),
                  ],
                  if (_statusMessage != null) ...<Widget>[
                    const SizedBox(height: GlassSpace.sm),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _statusMessage!,
                        style: GlassText.callout(
                          color: _statusIsError
                              ? palette.statusRed
                              : palette.statusGreen,
                          tabular: true,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: GlassSpace.lg),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final undoButton = showUndo
                          ? GlassPill(
                              key: const Key('bulk_rename_undo_button'),
                              icon: Icons.undo_rounded,
                              label: _undoing ? 'Undoing…' : 'Undo Last Rename',
                              action: true,
                              onTap: (_executing || _undoing)
                                  ? null
                                  : () => unawaited(_handleUndo()),
                            )
                          : null;
                      final closeButton = GlassPill(
                        key: const Key('bulk_rename_cancel_button'),
                        label: 'Close',
                        borderless: true,
                        action: true,
                        onTap: (_executing || _undoing) ? null : widget.onClose,
                      );
                      final renameButton = GlassPill(
                        key: const Key('bulk_rename_execute_button'),
                        prominent: true,
                        icon: Icons.check_rounded,
                        label: _executing
                            ? 'Renaming…'
                            : 'Rename $changedCount ${changedCount == 1 ? 'File' : 'Files'}',
                        onTap: canExecute
                            ? () => unawaited(_handleExecute())
                            : null,
                      );
                      if (constraints.maxWidth < 420 && undoButton != null) {
                        return Wrap(
                          alignment: WrapAlignment.end,
                          spacing: GlassSpace.sm,
                          runSpacing: GlassSpace.sm,
                          children: <Widget>[
                            undoButton,
                            closeButton,
                            renameButton,
                          ],
                        );
                      }
                      return Row(
                        children: <Widget>[
                          ?undoButton,
                          const Spacer(),
                          closeButton,
                          const SizedBox(width: GlassSpace.sm),
                          renameButton,
                        ],
                      );
                    },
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

class _LabeledInput extends StatelessWidget {
  const _LabeledInput({
    required this.label,
    required this.fieldKey,
    required this.controller,
    required this.hint,
    required this.palette,
    this.onSubmitted,
    this.autofocus = false,
  });

  final String label;
  final Key fieldKey;
  final TextEditingController controller;
  final String hint;
  final DriveGlassPalette palette;

  /// Return in any field renames, the macOS default-button convention.
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: GlassText.caption(
            color: palette.textSecondary,
            weight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: GlassSpace.xs),
        GlassFieldBox(
          child: Semantics(
            textField: true,
            label: label,
            child: TextField(
              key: fieldKey,
              controller: controller,
              autofocus: autofocus,
              onSubmitted: onSubmitted,
              style: GlassText.body(color: palette.textPrimary),
              cursorColor: palette.accent,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: hint,
                hintStyle: GlassText.callout(color: palette.textTertiary),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DropdownBox<T> extends StatelessWidget {
  const _DropdownBox({
    required this.hostBridge,
    required this.dropdownKey,
    required this.semanticLabel,
    required this.value,
    required this.values,
    required this.labelOf,
    required this.onChanged,
  });

  final HostPlatformBridge hostBridge;
  final Key dropdownKey;
  final String semanticLabel;
  final T value;
  final List<T> values;
  final String Function(T) labelOf;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    return GlassDropdown<T>(
      key: dropdownKey,
      hostBridge: hostBridge,
      semanticLabel: semanticLabel,
      value: value,
      items: values
          .map(
            (v) => DropdownMenuItem<T>(
              value: v,
              child: Text(
                labelOf(v),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          )
          .toList(growable: false),
      onChanged: onChanged,
    );
  }
}
