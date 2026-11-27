import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../data/smart_folder_rules.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';

/// Standard macOS Finder-style color label names shared across UI widgets.
const List<String> kColorLabelNames = <String>[
  'red',
  'orange',
  'yellow',
  'green',
  'blue',
  'purple',
  'gray',
];

/// Resolves a Display P3 swatch [Color] for a color label name.
Color colorLabelSwatch(String? label, DriveGlassPalette palette) {
  return switch (label?.trim().toLowerCase()) {
    'red' => p3Color(1.0, 0.27, 0.23),
    'orange' => p3Color(1.0, 0.58, 0.0),
    'yellow' => p3Color(1.0, 0.84, 0.04),
    'green' => p3Color(0.20, 0.84, 0.35),
    'blue' => p3Color(0.06, 0.52, 1.0),
    'purple' => p3Color(0.75, 0.35, 0.95),
    'gray' || 'grey' => p3Color(0.56, 0.58, 0.63),
    _ => palette.textTertiary,
  };
}

/// Human-friendly display name for a color label.
String colorLabelDisplayName(String label) {
  if (label.isEmpty) return '';
  return label[0].toUpperCase() + label.substring(1).toLowerCase();
}

/// Liquid Glass dialog for creating or editing a [SmartFolder] with AND/OR
/// rule groups (supporting up to 1 level of nested sub-groups).
class SmartFolderDialog extends StatefulWidget {
  const SmartFolderDialog({
    super.key,
    required this.hostBridge,
    required this.onSave,
    required this.onClose,
    this.existingFolder,
    this.onDelete,
    this.availableTags = const <String>[],
  });

  final HostPlatformBridge hostBridge;
  final Future<void> Function(SmartFolder folder) onSave;
  final VoidCallback onClose;
  final SmartFolder? existingFolder;
  final Future<void> Function(int id)? onDelete;
  final List<String> availableTags;

  @override
  State<SmartFolderDialog> createState() => _SmartFolderDialogState();
}

class _SmartFolderDialogState extends State<SmartFolderDialog> {
  late final TextEditingController _nameController;
  late SmartRuleCombinator _rootCombinator;
  late List<SmartFolderRule> _rootRules;
  late List<SmartFolderGroup> _subGroups;
  late VideoSort _sort;
  bool _saving = false;
  bool _confirmingDelete = false;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingFolder;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _rootCombinator = existing?.rules.combinator ?? SmartRuleCombinator.and;
    _rootRules = existing != null && existing.rules.rules.isNotEmpty
        ? List<SmartFolderRule>.of(existing.rules.rules)
        : <SmartFolderRule>[
            const SmartFolderRule(
              field: SmartRuleField.name,
              operator: SmartRuleOperator.contains,
            ),
          ];
    _subGroups = existing != null
        ? List<SmartFolderGroup>.of(existing.rules.groups)
        : <SmartFolderGroup>[];
    _sort = existing?.sort ?? VideoSort.modifiedDesc;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  static List<SmartRuleOperator> operatorsForField(SmartRuleField field) {
    return switch (field) {
      SmartRuleField.name || SmartRuleField.path => const <SmartRuleOperator>[
        SmartRuleOperator.contains,
        SmartRuleOperator.notContains,
        SmartRuleOperator.equals,
        SmartRuleOperator.notEquals,
        SmartRuleOperator.startsWith,
        SmartRuleOperator.endsWith,
      ],
      SmartRuleField.mimeType ||
      SmartRuleField.extension => const <SmartRuleOperator>[
        SmartRuleOperator.equals,
        SmartRuleOperator.notEquals,
        SmartRuleOperator.contains,
        SmartRuleOperator.notContains,
      ],
      SmartRuleField.sizeBytes ||
      SmartRuleField.durationMs ||
      SmartRuleField.rating => const <SmartRuleOperator>[
        SmartRuleOperator.greaterOrEqual,
        SmartRuleOperator.greaterThan,
        SmartRuleOperator.equals,
        SmartRuleOperator.lessOrEqual,
        SmartRuleOperator.lessThan,
      ],
      SmartRuleField.resolution => const <SmartRuleOperator>[
        SmartRuleOperator.equals,
        SmartRuleOperator.notEquals,
        SmartRuleOperator.greaterOrEqual,
      ],
      SmartRuleField.starred ||
      SmartRuleField.watched ||
      SmartRuleField.inMyDrive => const <SmartRuleOperator>[
        SmartRuleOperator.isTrue,
        SmartRuleOperator.isFalse,
      ],
      SmartRuleField.colorLabel => const <SmartRuleOperator>[
        SmartRuleOperator.equals,
        SmartRuleOperator.notEquals,
        SmartRuleOperator.isNotEmpty,
        SmartRuleOperator.isEmpty,
      ],
      SmartRuleField.tag => const <SmartRuleOperator>[
        SmartRuleOperator.equals,
        SmartRuleOperator.notEquals,
        SmartRuleOperator.contains,
        SmartRuleOperator.isNotEmpty,
        SmartRuleOperator.isEmpty,
      ],
      SmartRuleField.modifiedTime ||
      SmartRuleField.createdTime => const <SmartRuleOperator>[
        SmartRuleOperator.inLastDays,
        SmartRuleOperator.greaterOrEqual,
        SmartRuleOperator.lessOrEqual,
      ],
    };
  }

  static bool operatorNeedsValue(SmartRuleOperator op) {
    return op != SmartRuleOperator.isTrue &&
        op != SmartRuleOperator.isFalse &&
        op != SmartRuleOperator.isEmpty &&
        op != SmartRuleOperator.isNotEmpty;
  }

  static String valueHintForField(SmartRuleField field, SmartRuleOperator op) {
    if (op == SmartRuleOperator.inLastDays) return 'e.g. 7, 30';
    return switch (field) {
      SmartRuleField.name => 'e.g. Kyoto',
      SmartRuleField.path => 'e.g. Trips/2026',
      SmartRuleField.mimeType => 'video, image, pdf, audio',
      SmartRuleField.extension => 'e.g. mov, mp4, pdf',
      SmartRuleField.sizeBytes => 'e.g. 500mb, 2gb',
      SmartRuleField.durationMs => 'e.g. 10m, 90s',
      SmartRuleField.resolution => '4k, 1080p, 720p, portrait',
      SmartRuleField.rating => '1 to 5',
      SmartRuleField.colorLabel => 'red, orange, blue…',
      SmartRuleField.tag => 'Tag name',
      SmartRuleField.modifiedTime ||
      SmartRuleField.createdTime => 'YYYY-MM-DD',
      SmartRuleField.starred ||
      SmartRuleField.watched ||
      SmartRuleField.inMyDrive => '',
    };
  }

  static SmartFolderRule _normalizeRuleForField(
    SmartFolderRule rule,
    SmartRuleField nextField,
  ) {
    final ops = operatorsForField(nextField);
    final nextOp = ops.contains(rule.operator) ? rule.operator : ops.first;
    final nextValue = operatorNeedsValue(nextOp)
        ? defaultValueForField(nextField)
        : '';
    return SmartFolderRule(field: nextField, operator: nextOp, value: nextValue);
  }

  /// The value a fresh rule stores, matching what its value editor shows.
  static String defaultValueForField(SmartRuleField field) {
    return switch (field) {
      SmartRuleField.colorLabel => kColorLabelNames.first,
      SmartRuleField.rating => '4',
      _ => '',
    };
  }

  SmartFolderGroup _buildGroup() {
    return SmartFolderGroup(
      combinator: _rootCombinator,
      rules: List<SmartFolderRule>.of(_rootRules),
      groups: List<SmartFolderGroup>.of(_subGroups),
    );
  }

  void _addRootRule() {
    setState(() {
      _validationError = null;
      _rootRules.add(
        const SmartFolderRule(
          field: SmartRuleField.name,
          operator: SmartRuleOperator.contains,
        ),
      );
    });
  }

  void _addSubGroup() {
    setState(() {
      _validationError = null;
      _subGroups.add(
        SmartFolderGroup(
          combinator: _rootCombinator == SmartRuleCombinator.and
              ? SmartRuleCombinator.or
              : SmartRuleCombinator.and,
          rules: const <SmartFolderRule>[
            SmartFolderRule(
              field: SmartRuleField.tag,
              operator: SmartRuleOperator.equals,
            ),
          ],
        ),
      );
    });
  }

  Future<void> _handleSave() async {
    final trimmedName = _nameController.text.trim();
    if (trimmedName.isEmpty) {
      setState(() => _validationError = 'Enter a name for this Smart Folder.');
      return;
    }
    final group = _buildGroup();
    if (group.isEmpty) {
      setState(
        () => _validationError = 'Add at least one rule to match files.',
      );
      return;
    }
    if (!group.isValidDepth) {
      setState(
        () => _validationError = 'Smart Folders support at most 1 nested group level.',
      );
      return;
    }
    final ruleError = _firstRuleError(group);
    if (ruleError != null) {
      setState(() => _validationError = ruleError);
      return;
    }

    setState(() {
      _saving = true;
      _validationError = null;
    });
    try {
      final folder = SmartFolder(
        id: widget.existingFolder?.id,
        name: trimmedName,
        rules: group,
        sort: _sort,
        createdAt: widget.existingFolder?.createdAt ?? 0,
      );
      await widget.onSave(folder);
      if (mounted) {
        widget.onClose();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _validationError = e.toString();
        });
      }
    }
  }

  static String? _firstRuleError(SmartFolderGroup group) {
    for (final rule in group.rules) {
      final error = SmartFolderSqlCompiler.validateRule(rule);
      if (error != null) return error;
    }
    for (final child in group.groups) {
      final error = _firstRuleError(child);
      if (error != null) return error;
    }
    return null;
  }

  Future<void> _handleDelete() async {
    final id = widget.existingFolder?.id;
    if (id == null || widget.onDelete == null) return;
    setState(() => _saving = true);
    try {
      await widget.onDelete!(id);
      if (mounted) {
        widget.onClose();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _validationError = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final isEditing = widget.existingFolder != null;

    return Semantics(
      container: true,
      label: isEditing ? 'Edit Smart Folder' : 'New Smart Folder',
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
          constraints: const BoxConstraints(
            maxWidth: 680,
            minWidth: 460,
            maxHeight: 640,
          ),
          child: GlassSurface(
            key: const Key('smart_folder_dialog_surface'),
            hostBridge: widget.hostBridge,
            variant: GlassVariant.popover,
            elevated: true,
            child: Padding(
              padding: const EdgeInsets.all(GlassSpace.lgPlus),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.auto_awesome_rounded,
                        size: 18,
                        color: palette.accent,
                      ),
                      const SizedBox(width: GlassSpace.sm),
                      Expanded(
                        child: Text(
                          isEditing ? 'Edit Smart Folder' : 'New Smart Folder',
                          style: TextStyle(
                            fontFamily: DriveGlassTheme.displayFont,
                            fontSize: GlassType.headline,
                            fontWeight: FontWeight.w600,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        label: 'Close Smart Folder dialog',
                        child: IconButton(
                          key: const Key('smart_folder_close_button'),
                          onPressed: widget.onClose,
                          icon: Icon(
                            Icons.cancel_rounded,
                            size: 19,
                            color: palette.textTertiary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: GlassSpace.md),
                  Row(
                    children: <Widget>[
                      Expanded(
                        flex: 3,
                        child: _GlassFieldBox(
                          palette: palette,
                          child: Semantics(
                            textField: true,
                            label: 'Smart Folder name',
                            child: TextField(
                              key: const Key('smart_folder_name_field'),
                              controller: _nameController,
                              autofocus: !isEditing,
                              style: TextStyle(
                                fontSize: GlassType.body,
                                color: palette.textPrimary,
                              ),
                              cursorColor: palette.accent,
                              decoration: InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                                hintText: 'Smart Folder Name (e.g. 4K Favorites)',
                                hintStyle: TextStyle(
                                  fontSize: GlassType.body,
                                  color: palette.textTertiary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: GlassSpace.smPlus),
                      Expanded(
                        flex: 2,
                        child: _CompactDropdown<VideoSort>(
                          key: const Key('smart_folder_sort_dropdown'),
                          value: _sort,
                          palette: palette,
                          labelOf: (s) => 'Sort: ${s.label}',
                          values: VideoSort.values,
                          onChanged: (next) {
                            if (next != null) setState(() => _sort = next);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: GlassSpace.md),
                  Row(
                    children: <Widget>[
                      Text(
                        'Match',
                        style: TextStyle(
                          fontSize: GlassType.callout,
                          fontWeight: FontWeight.w500,
                          color: palette.textSecondary,
                        ),
                      ),
                      const SizedBox(width: GlassSpace.sm),
                      _CombinatorSegmented(
                        key: const Key('smart_folder_root_combinator'),
                        value: _rootCombinator,
                        palette: palette,
                        onChanged: (c) => setState(() => _rootCombinator = c),
                      ),
                      const SizedBox(width: GlassSpace.sm),
                      Text(
                        'of the following rules:',
                        style: TextStyle(
                          fontSize: GlassType.callout,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: GlassSpace.md),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (var i = 0; i < _rootRules.length; i++) ...<Widget>[
                            _RuleRowEditor(
                              key: Key('smart_folder_rule_$i'),
                              rule: _rootRules[i],
                              palette: palette,
                              availableTags: widget.availableTags,
                              canRemove:
                                  _rootRules.length > 1 || _subGroups.isNotEmpty,
                              onChanged: (next) {
                                setState(() {
                                  _rootRules[i] = next;
                                });
                              },
                              onRemove: () {
                                setState(() {
                                  _rootRules.removeAt(i);
                                });
                              },
                            ),
                            const SizedBox(height: GlassSpace.sm),
                          ],
                          for (var g = 0; g < _subGroups.length; g++) ...<Widget>[
                            _NestedGroupCard(
                              key: Key('smart_folder_group_$g'),
                              groupIndex: g,
                              group: _subGroups[g],
                              palette: palette,
                              availableTags: widget.availableTags,
                              onChanged: (next) {
                                setState(() {
                                  _subGroups[g] = next;
                                });
                              },
                              onRemoveGroup: () {
                                setState(() {
                                  _subGroups.removeAt(g);
                                });
                              },
                            ),
                            const SizedBox(height: GlassSpace.sm),
                          ],
                          Row(
                            children: <Widget>[
                              GlassPill(
                                key: const Key('smart_folder_add_rule_button'),
                                chip: true,
                                icon: Icons.add_rounded,
                                label: 'Add Rule',
                                onTap: _addRootRule,
                              ),
                              const SizedBox(width: GlassSpace.sm),
                              GlassPill(
                                key: const Key('smart_folder_add_group_button'),
                                chip: true,
                                icon: Icons.account_tree_outlined,
                                label: 'Add Nested Group',
                                onTap: _addSubGroup,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_validationError != null) ...<Widget>[
                    const SizedBox(height: GlassSpace.md),
                    Container(
                      key: const Key('smart_folder_validation_error'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: GlassSpace.md,
                        vertical: GlassSpace.sm,
                      ),
                      decoration: BoxDecoration(
                        color: palette.statusRed.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(GlassRadii.control),
                        border: Border.all(
                          color: palette.statusRed.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Text(
                        _validationError!,
                        style: TextStyle(
                          fontSize: GlassType.callout,
                          color: palette.statusRed,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: GlassSpace.lg),
                  Row(
                    children: <Widget>[
                      if (isEditing && widget.onDelete != null)
                        _confirmingDelete
                            ? GlassPill(
                                key: const Key(
                                  'smart_folder_confirm_delete_button',
                                ),
                                icon: Icons.delete_forever_rounded,
                                label: 'Delete This Smart Folder?',
                                tint: palette.statusRed,
                                prominent: true,
                                onTap: _saving
                                    ? null
                                    : () => unawaited(_handleDelete()),
                              )
                            : GlassPill(
                                key: const Key('smart_folder_delete_button'),
                                icon: Icons.delete_outline_rounded,
                                label: 'Delete',
                                tint: palette.statusRed,
                                onTap: _saving
                                    ? null
                                    : () => setState(
                                        () => _confirmingDelete = true,
                                      ),
                              ),
                      const Spacer(),
                      GlassPill(
                        key: const Key('smart_folder_cancel_button'),
                        label: 'Cancel',
                        onTap: _saving ? null : widget.onClose,
                      ),
                      const SizedBox(width: GlassSpace.sm),
                      GlassPill(
                        key: const Key('smart_folder_save_button'),
                        prominent: true,
                        icon: Icons.check_rounded,
                        label: _saving
                            ? 'Saving…'
                            : (isEditing ? 'Save Changes' : 'Create Smart Folder'),
                        onTap: _saving ? null : () => unawaited(_handleSave()),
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

class _NestedGroupCard extends StatelessWidget {
  const _NestedGroupCard({
    super.key,
    required this.groupIndex,
    required this.group,
    required this.palette,
    required this.availableTags,
    required this.onChanged,
    required this.onRemoveGroup,
  });

  final int groupIndex;
  final SmartFolderGroup group;
  final DriveGlassPalette palette;
  final List<String> availableTags;
  final ValueChanged<SmartFolderGroup> onChanged;
  final VoidCallback onRemoveGroup;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(GlassSpace.md),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.menu),
        border: Border.all(
          color: palette.strongHairline,
          width: GlassControl.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            spacing: GlassSpace.sm,
            runSpacing: GlassSpace.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: <Widget>[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    'Nested Group',
                    style: TextStyle(
                      fontSize: GlassType.caption,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                      color: palette.textTertiary,
                    ),
                  ),
                  const SizedBox(width: GlassSpace.sm),
                  _CombinatorSegmented(
                    key: Key('smart_folder_group_combinator_$groupIndex'),
                    value: group.combinator,
                    palette: palette,
                    onChanged: (c) => onChanged(group.copyWith(combinator: c)),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  GlassPill(
                    key: Key('smart_folder_group_add_rule_$groupIndex'),
                    chip: true,
                    icon: Icons.add_rounded,
                    label: 'Rule',
                    onTap: () {
                      onChanged(
                        group.copyWith(
                          rules: <SmartFolderRule>[
                            ...group.rules,
                            const SmartFolderRule(
                              field: SmartRuleField.name,
                              operator: SmartRuleOperator.contains,
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(width: GlassSpace.xsPlus),
                  Semantics(
                    button: true,
                    label: 'Remove nested group',
                    child: GlassPressable(
                      key: Key('smart_folder_group_remove_$groupIndex'),
                      tooltip: 'Remove nested group',
                      onTap: onRemoveGroup,
                      builder: (context, hovered, _) => Padding(
                        padding: const EdgeInsets.all(GlassSpace.xs),
                        child: Icon(
                          Icons.close_rounded,
                          size: 15,
                          color: hovered
                              ? palette.statusRed
                              : palette.textTertiary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: GlassSpace.sm),
          for (var i = 0; i < group.rules.length; i++) ...<Widget>[
            _RuleRowEditor(
              key: Key('smart_folder_group_${groupIndex}_rule_$i'),
              rule: group.rules[i],
              palette: palette,
              availableTags: availableTags,
              canRemove: group.rules.length > 1,
              onChanged: (next) {
                final updated = List<SmartFolderRule>.of(group.rules);
                updated[i] = next;
                onChanged(group.copyWith(rules: updated));
              },
              onRemove: () {
                final updated = List<SmartFolderRule>.of(group.rules)
                  ..removeAt(i);
                onChanged(group.copyWith(rules: updated));
              },
            ),
            if (i < group.rules.length - 1) const SizedBox(height: GlassSpace.xsPlus),
          ],
        ],
      ),
    );
  }
}

class _RuleRowEditor extends StatefulWidget {
  const _RuleRowEditor({
    super.key,
    required this.rule,
    required this.palette,
    required this.availableTags,
    required this.canRemove,
    required this.onChanged,
    required this.onRemove,
  });

  final SmartFolderRule rule;
  final DriveGlassPalette palette;
  final List<String> availableTags;
  final bool canRemove;
  final ValueChanged<SmartFolderRule> onChanged;
  final VoidCallback onRemove;

  @override
  State<_RuleRowEditor> createState() => _RuleRowEditorState();
}

class _RuleRowEditorState extends State<_RuleRowEditor> {
  late final TextEditingController _valueController;

  @override
  void initState() {
    super.initState();
    _valueController = TextEditingController(text: widget.rule.value);
  }

  @override
  void didUpdateWidget(covariant _RuleRowEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.rule.value != _valueController.text) {
      _valueController.value = TextEditingValue(
        text: widget.rule.value,
        selection: TextSelection.collapsed(offset: widget.rule.value.length),
      );
    }
  }

  @override
  void dispose() {
    _valueController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final rule = widget.rule;
    final operators = _SmartFolderDialogState.operatorsForField(rule.field);
    final activeOp = operators.contains(rule.operator)
        ? rule.operator
        : operators.first;
    final needsValue = _SmartFolderDialogState.operatorNeedsValue(activeOp);

    final fieldDropdown = _CompactDropdown<SmartRuleField>(
      value: rule.field,
      palette: palette,
      values: SmartRuleField.values,
      labelOf: (f) => f.label,
      onChanged: (nextField) {
        if (nextField == null) return;
        widget.onChanged(
          _SmartFolderDialogState._normalizeRuleForField(rule, nextField),
        );
      },
    );
    final operatorDropdown = _CompactDropdown<SmartRuleOperator>(
      value: activeOp,
      palette: palette,
      values: operators,
      labelOf: (o) => o.label,
      onChanged: (nextOp) {
        if (nextOp == null) return;
        widget.onChanged(
          rule.copyWith(
            operator: nextOp,
            value: !_SmartFolderDialogState.operatorNeedsValue(nextOp)
                ? ''
                : rule.value.isEmpty
                ? _SmartFolderDialogState.defaultValueForField(rule.field)
                : rule.value,
          ),
        );
      },
    );
    final valueEditor = needsValue
        ? _buildValueEditor(rule, activeOp, palette)
        : const SizedBox.shrink();
    final removeButton = widget.canRemove
        ? Semantics(
            button: true,
            label: 'Remove rule',
            child: GlassPressable(
              onTap: widget.onRemove,
              tooltip: 'Remove rule',
              builder: (context, hovered, _) => Padding(
                padding: const EdgeInsets.all(GlassSpace.xs),
                child: Icon(
                  Icons.remove_circle_outline_rounded,
                  size: 16,
                  color: hovered ? palette.statusRed : palette.textTertiary,
                ),
              ),
            ),
          )
        : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 440) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(child: fieldDropdown),
                  const SizedBox(width: GlassSpace.xsPlus),
                  Expanded(child: operatorDropdown),
                  if (removeButton != null) ...<Widget>[
                    const SizedBox(width: GlassSpace.xs),
                    removeButton,
                  ],
                ],
              ),
              if (needsValue) ...<Widget>[
                const SizedBox(height: GlassSpace.xs),
                valueEditor,
              ],
            ],
          );
        }
        return Row(
          children: <Widget>[
            SizedBox(width: 142, child: fieldDropdown),
            const SizedBox(width: GlassSpace.xsPlus),
            SizedBox(width: 152, child: operatorDropdown),
            const SizedBox(width: GlassSpace.xsPlus),
            Expanded(child: valueEditor),
            if (removeButton != null) ...<Widget>[
              const SizedBox(width: GlassSpace.xs),
              removeButton,
            ],
          ],
        );
      },
    );
  }

  Widget _buildValueEditor(
    SmartFolderRule rule,
    SmartRuleOperator activeOp,
    DriveGlassPalette palette,
  ) {
    if (rule.field == SmartRuleField.colorLabel) {
      final current = kColorLabelNames.contains(rule.value.toLowerCase())
          ? rule.value.toLowerCase()
          : kColorLabelNames.first;
      return _CompactDropdown<String>(
        value: current,
        palette: palette,
        values: kColorLabelNames,
        labelOf: colorLabelDisplayName,
        onChanged: (val) {
          if (val != null) {
            widget.onChanged(rule.copyWith(value: val));
          }
        },
      );
    }

    if (rule.field == SmartRuleField.rating) {
      const ratingChoices = <String>['1', '2', '3', '4', '5'];
      final current = ratingChoices.contains(rule.value) ? rule.value : '4';
      return _CompactDropdown<String>(
        value: current,
        palette: palette,
        values: ratingChoices,
        labelOf: (v) => '$v ★',
        onChanged: (val) {
          if (val != null) {
            widget.onChanged(rule.copyWith(value: val));
          }
        },
      );
    }

    return _GlassFieldBox(
      palette: palette,
      child: TextField(
        controller: _valueController,
        onChanged: (val) => widget.onChanged(rule.copyWith(value: val)),
        style: TextStyle(fontSize: GlassType.body, color: palette.textPrimary),
        cursorColor: palette.accent,
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: _SmartFolderDialogState.valueHintForField(
            rule.field,
            activeOp,
          ),
          hintStyle: TextStyle(
            fontSize: GlassType.callout,
            color: palette.textTertiary,
          ),
        ),
      ),
    );
  }
}

class _CombinatorSegmented extends StatelessWidget {
  const _CombinatorSegmented({
    super.key,
    required this.value,
    required this.palette,
    required this.onChanged,
  });

  final SmartRuleCombinator value;
  final DriveGlassPalette palette;
  final ValueChanged<SmartRuleCombinator> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(
          color: palette.hairlineBorder,
          width: GlassControl.hairline,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final item in SmartRuleCombinator.values)
            GlassPressable(
              onTap: () => onChanged(item),
              builder: (context, hovered, _) {
                final selected = item == value;
                return AnimatedContainer(
                  duration: GlassMotion.fast,
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.smPlus,
                    vertical: GlassSpace.xs,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? palette.accentSoft
                        : (hovered
                              ? palette.controlHoverSurface
                              : Colors.transparent),
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                  ),
                  child: Text(
                    item.label,
                    style: TextStyle(
                      fontSize: GlassType.caption,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? palette.accent : palette.textSecondary,
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

class _CompactDropdown<T> extends StatelessWidget {
  const _CompactDropdown({
    super.key,
    required this.value,
    required this.values,
    required this.labelOf,
    required this.palette,
    required this.onChanged,
  });

  final T value;
  final List<T> values;
  final String Function(T) labelOf;
  final DriveGlassPalette palette;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: GlassControl.height,
      padding: const EdgeInsets.symmetric(horizontal: GlassSpace.smPlus),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.control),
        border: Border.all(
          color: palette.hairlineBorder,
          width: GlassControl.hairline,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          isDense: true,
          icon: Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 16,
            color: palette.textTertiary,
          ),
          dropdownColor: palette.isDark
              ? p3Color(0.12, 0.135, 0.175, 0.98)
              : p3Color(0.99, 0.995, 1.0, 0.98),
          style: TextStyle(
            fontSize: GlassType.callout,
            color: palette.textPrimary,
          ),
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
        ),
      ),
    );
  }
}

class _GlassFieldBox extends StatelessWidget {
  const _GlassFieldBox({required this.palette, required this.child});

  final DriveGlassPalette palette;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: GlassControl.height,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: GlassSpace.smPlus),
      decoration: BoxDecoration(
        color: palette.isDark
            ? p3Color(0.045, 0.055, 0.08, 0.72)
            : p3Color(1.0, 1.0, 1.0, 0.85),
        borderRadius: BorderRadius.circular(GlassRadii.control),
        border: Border.all(
          color: palette.strongHairline,
          width: GlassControl.hairline,
        ),
      ),
      child: child,
    );
  }
}
