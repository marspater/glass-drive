import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../commands/command_registry.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';

/// Liquid Glass Command Palette overlay (`⌘K`) powered by [CommandRegistry].
///
/// Searches all registered menu commands, library scopes, smart folders,
/// sorting options, tab commands, and view toggles with instant filtering,
/// full keyboard navigation (`↑`/`↓`, `Enter`, `Esc`), and VoiceOver semantics.
class CommandPalette extends StatefulWidget {
  const CommandPalette({
    super.key,
    required this.registry,
    required this.hostBridge,
    required this.onClose,
  });

  final CommandRegistry registry;
  final HostPlatformBridge hostBridge;
  final VoidCallback onClose;

  @override
  State<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<CommandPalette> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'command_palette');
  final ScrollController _scrollController = ScrollController();

  /// The highlighted row. A notifier rather than state: hovering a row moves
  /// the highlight and nothing else, so the palette must not rebuild its
  /// whole list (and re-run the command search) on every pointer move.
  final ValueNotifier<int> _selected = ValueNotifier<int>(0);
  String _lastQuery = '';

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onQueryChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _searchController.removeListener(_onQueryChanged);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose();
    _selected.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    // Moving the caret also notifies; only a text change resets the highlight.
    final text = _searchController.text;
    if (text == _lastQuery) return;
    _lastQuery = text;
    _selected.value = 0;
    setState(() {});
  }

  List<AppCommand> _filteredCommands() {
    final matches = widget.registry
        .searchCommands(_searchController.text)
        .where((cmd) => cmd.id != 'app.commandPalette');
    // Keep enabled commands first when searching so Enter executes immediately.
    final enabled = <AppCommand>[];
    final disabled = <AppCommand>[];
    for (final cmd in matches) {
      if (cmd.enabled) {
        enabled.add(cmd);
      } else {
        disabled.add(cmd);
      }
    }
    return <AppCommand>[...enabled, ...disabled];
  }

  void _executeCommand(AppCommand cmd) {
    if (!cmd.enabled || cmd.execute == null) return;
    final execute = cmd.execute!;
    widget.onClose();
    // After the palette field gives up focus, so Copy and Paste see the grid.
    WidgetsBinding.instance.addPostFrameCallback((_) => execute());
  }

  void _moveSelection(int delta, List<AppCommand> items) {
    if (items.isEmpty) return;
    const rowHeight = GlassControl.paletteRowHeight;
    _selected.value = (_selected.value + delta).clamp(0, items.length - 1);
    if (_scrollController.hasClients) {
      // The list paints rows at this extent, so the highlight travels by the
      // same height it painted: no drift between the key and the row it lands
      // on.
      final targetOffset = (_selected.value * rowHeight - rowHeight * 2).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(targetOffset);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final items = _filteredCommands();
    if (key == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1, items);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1, items);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (items.isNotEmpty) {
        final idx = _selected.value.clamp(0, items.length - 1);
        final cmd = items[idx];
        if (cmd.enabled && cmd.execute != null) {
          _executeCommand(cmd);
          return KeyEventResult.handled;
        }
      }
    }
    return KeyEventResult.ignored;
  }

  Widget _buildCommandRow(
    AppCommand cmd, {
    required int index,
    required String query,
    required DriveGlassPalette palette,
  }) {
    return _SelectedRow(
      index: index,
      selection: _selected,
      builder: (selected) => _CommandPaletteRow(
        key: Key('command_palette_item_${cmd.id}'),
        command: cmd,
        query: query,
        selected: selected,
        palette: palette,
        onHover: () {
          if (_selected.value != index) _selected.value = index;
        },
        onTap: () => _executeCommand(cmd),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final items = _filteredCommands();
    final query = _searchController.text.trim();

    return Semantics(
      container: true,
      label: 'Command Palette',
      child: Focus(
        onKeyEvent: _handleKeyEvent,
        child: Align(
          alignment: const Alignment(0, -0.35),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: 580,
              minWidth: 320,
              maxHeight: 460,
            ),
            child: GlassSurface(
              key: const Key('command_palette_surface'),
              hostBridge: widget.hostBridge,
              variant: GlassVariant.popover,
              elevated: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      GlassSpace.mdPlus,
                      GlassSpace.md,
                      GlassSpace.mdPlus,
                      GlassSpace.md,
                    ),
                    child: Row(
                      children: <Widget>[
                        ExcludeSemantics(
                          child: Icon(
                            Icons.terminal_rounded,
                            size: 18,
                            color: palette.accentText,
                          ),
                        ),
                        const SizedBox(width: GlassSpace.smPlus),
                        Expanded(
                          child: Semantics(
                            textField: true,
                            label: 'Search commands',
                            hint: 'Type to filter commands, scopes, or smart folders',
                            child: TextField(
                              key: const Key('command_palette_search_field'),
                              controller: _searchController,
                              focusNode: _searchFocusNode,
                              autofocus: true,
                              style: GlassText.title(
                                color: palette.textPrimary,
                                weight: FontWeight.w500,
                              ),
                              cursorColor: palette.accent,
                              decoration: InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                                hintText:
                                    'Type a command, scope, or smart folder…',
                                hintStyle: GlassText.title(
                                  color: palette.textTertiary,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (query.isNotEmpty)
                          GlassPill(
                            key: const Key('command_palette_clear_button'),
                            icon: Icons.cancel_rounded,
                            chip: true,
                            borderless: true,
                            action: true,
                            tooltip: 'Clear search',
                            semanticLabel: 'Clear command search',
                            onTap: _searchController.clear,
                          )
                        else
                          ExcludeSemantics(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: GlassSpace.xsPlus,
                                vertical: GlassSpace.xxs,
                              ),
                              decoration: BoxDecoration(
                                color: palette.controlSurface,
                                borderRadius: BorderRadius.circular(
                                  GlassRadii.badge,
                                ),
                                border: Border.all(
                                  color: palette.hairlineBorder,
                                  width: GlassControl.hairlineOf(context),
                                ),
                              ),
                              child: Text(
                                '⌘K',
                                style: GlassText.micro(
                                  color: palette.textTertiary,
                                  tabular: true,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    thickness: GlassControl.hairlineOf(context),
                    color: palette.hairlineBorder,
                  ),
                  Flexible(
                    child: items.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: GlassSpace.lg,
                              vertical: GlassSpace.xl,
                            ),
                            child: Center(
                              child: Semantics(
                                liveRegion: true,
                                child: Text(
                                  query.isEmpty
                                      ? 'No commands available'
                                      : 'No commands match "$query"',
                                  style: GlassText.body(
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          )
                        : items.length <= 6
                        ? SingleChildScrollView(
                            key: const Key('command_palette_list'),
                            controller: _scrollController,
                            padding: const EdgeInsets.symmetric(
                              horizontal: GlassSpace.sm,
                              vertical: GlassSpace.sm,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                for (var i = 0; i < items.length; i++)
                                  _buildCommandRow(
                                    items[i],
                                    index: i,
                                    query: query,
                                    palette: palette,
                                  ),
                              ],
                            ),
                          )
                        : ListView.builder(
                            key: const Key('command_palette_list'),
                            controller: _scrollController,
                            padding: const EdgeInsets.symmetric(
                              horizontal: GlassSpace.sm,
                              vertical: GlassSpace.sm,
                            ),
                            itemCount: items.length,
                            itemExtent: GlassControl.paletteRowHeight,
                            itemBuilder: (context, index) => _buildCommandRow(
                              items[index],
                              index: index,
                              query: query,
                              palette: palette,
                            ),
                          ),
                  ),
                  Divider(
                    height: 1,
                    thickness: GlassControl.hairlineOf(context),
                    color: palette.hairlineBorder,
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: GlassSpace.mdPlus,
                      vertical: GlassSpace.sm,
                    ),
                    child: Row(
                      children: <Widget>[
                        _FooterHint(
                          keyLabel: '↑↓',
                          actionLabel: 'Navigate',
                          palette: palette,
                        ),
                        const SizedBox(width: GlassSpace.md),
                        _FooterHint(
                          keyLabel: '↵',
                          actionLabel: 'Run',
                          palette: palette,
                        ),
                        const SizedBox(width: GlassSpace.md),
                        _FooterHint(
                          keyLabel: 'Esc',
                          actionLabel: 'Close',
                          palette: palette,
                        ),
                        const Spacer(),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            '${items.length} ${items.length == 1 ? 'command' : 'commands'}',
                            style: GlassText.caption(
                              color: palette.textTertiary,
                              tabular: true,
                            ),
                          ),
                        ),
                      ],
                    ),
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

/// Rebuilds its row only when the highlight enters or leaves it: hovering one
/// row repaints two rows, not the whole list.
class _SelectedRow extends StatefulWidget {
  const _SelectedRow({
    required this.index,
    required this.selection,
    required this.builder,
  });

  final int index;
  final ValueListenable<int> selection;
  final Widget Function(bool selected) builder;

  @override
  State<_SelectedRow> createState() => _SelectedRowState();
}

class _SelectedRowState extends State<_SelectedRow> {
  late bool _selected = widget.selection.value == widget.index;

  @override
  void initState() {
    super.initState();
    widget.selection.addListener(_onSelectionChanged);
  }

  @override
  void didUpdateWidget(_SelectedRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selection != widget.selection) {
      oldWidget.selection.removeListener(_onSelectionChanged);
      widget.selection.addListener(_onSelectionChanged);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.selection.removeListener(_onSelectionChanged);
    super.dispose();
  }

  void _onSelectionChanged() => _sync();

  void _sync() {
    final selected = widget.selection.value == widget.index;
    if (selected != _selected && mounted) setState(() => _selected = selected);
  }

  @override
  Widget build(BuildContext context) => widget.builder(_selected);
}

class _CommandPaletteRow extends StatelessWidget {
  const _CommandPaletteRow({
    super.key,
    required this.command,
    required this.query,
    required this.selected,
    required this.palette,
    required this.onHover,
    required this.onTap,
  });

  final AppCommand command;
  final String query;
  final bool selected;
  final DriveGlassPalette palette;
  final VoidCallback onHover;
  final VoidCallback onTap;

  IconData _categoryIcon(CommandCategory category) {
    return switch (category) {
      CommandCategory.app => Icons.tune_rounded,
      CommandCategory.file => Icons.insert_drive_file_outlined,
      CommandCategory.edit => Icons.edit_outlined,
      CommandCategory.view => Icons.visibility_outlined,
      CommandCategory.go => Icons.explore_outlined,
      CommandCategory.library => Icons.video_library_outlined,
      CommandCategory.window => Icons.tab_rounded,
    };
  }

  TextSpan _highlightedLabel(TextStyle baseStyle) {
    if (query.isEmpty) {
      return TextSpan(text: command.label, style: baseStyle);
    }
    final lowerText = command.label.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final start = lowerText.indexOf(lowerQuery);
    if (start < 0) {
      return TextSpan(text: command.label, style: baseStyle);
    }
    final end = start + lowerQuery.length;
    return TextSpan(
      style: baseStyle,
      children: <TextSpan>[
        if (start > 0) TextSpan(text: command.label.substring(0, start)),
        TextSpan(
          text: command.label.substring(start, end),
          style: baseStyle.copyWith(
            fontWeight: FontWeight.w700,
            color: palette.accentText,
          ),
        ),
        if (end < command.label.length)
          TextSpan(text: command.label.substring(end)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final enabled = command.enabled && command.execute != null;
    final labelStyle = GlassText.body(
      weight: selected ? FontWeight.w600 : FontWeight.w500,
      color: enabled
          ? palette.textPrimary
          : palette.textTertiary.withValues(alpha: 0.65),
    );

    final semanticParts = <String>[
      command.label,
      command.category.label,
      if (command.checked) 'checked',
      if (command.shortcutLabel != null) 'shortcut ${command.shortcutLabel}',
      if (!enabled) 'unavailable',
    ];

    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      label: semanticParts.join(', '),
      onTap: enabled ? onTap : null,
      child: MouseRegion(
        cursor: SystemMouseCursors.basic,
        onEnter: (_) => onHover(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          // One row is exactly [GlassControl.paletteRowHeight] tall, the
          // extent the list paints and the keyboard scrolls by.
          child: SizedBox(
            height: GlassControl.paletteRowHeight,
            child: AnimatedContainer(
              duration: reduced ? Duration.zero : GlassMotion.fast,
              curve: GlassMotion.standard,
              margin: const EdgeInsets.symmetric(vertical: GlassSpace.xxs),
              padding: const EdgeInsets.symmetric(
                horizontal: GlassSpace.smPlus,
                vertical: GlassSpace.xsPlus,
              ),
              decoration: BoxDecoration(
                color: selected ? palette.accentSoft : Colors.transparent,
                borderRadius: BorderRadius.circular(GlassRadii.control),
                border: Border.all(
                  color: selected
                      ? palette.accentBorder.withValues(alpha: 0.55)
                      : Colors.transparent,
                  width: GlassControl.hairlineOf(context),
                ),
              ),
              child: ExcludeSemantics(
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 20,
                      child: Icon(
                        command.checked
                            ? Icons.check_rounded
                            : _categoryIcon(command.category),
                        size: 15,
                        color: !enabled
                            ? palette.textTertiary.withValues(alpha: 0.5)
                            : (selected || command.checked
                                  ? palette.accentText
                                  : palette.textSecondary),
                      ),
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text.rich(
                            _highlightedLabel(labelStyle),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (command.subtitle != null &&
                              command.subtitle!.isNotEmpty)
                            Text(
                              command.subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GlassText.caption(
                                color: palette.textTertiary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: GlassSpace.xsPlus,
                        vertical: GlassSpace.xxs,
                      ),
                      decoration: BoxDecoration(
                        color: palette.controlSurface,
                        borderRadius: BorderRadius.circular(GlassRadii.badge),
                      ),
                      child: Text(
                        command.category.label,
                        style: GlassText.micro(
                          weight: FontWeight.w500,
                          color: palette.textTertiary,
                        ),
                      ),
                    ),
                    if (command.shortcutLabel != null &&
                        command.shortcutLabel!.isNotEmpty) ...<Widget>[
                      const SizedBox(width: GlassSpace.xsPlus),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: GlassSpace.xsPlus,
                          vertical: GlassSpace.xxs,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? palette.accent.withValues(alpha: 0.18)
                              : palette.controlSurface,
                          borderRadius: BorderRadius.circular(GlassRadii.badge),
                          border: Border.all(
                            color: selected
                                ? palette.accentBorder.withValues(alpha: 0.45)
                                : palette.hairlineBorder,
                            width: GlassControl.hairlineOf(context),
                          ),
                        ),
                        child: Text(
                          command.shortcutLabel!,
                          style: GlassText.micro(
                            color: selected
                                ? palette.accentText
                                : palette.textSecondary,
                            tabular: true,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FooterHint extends StatelessWidget {
  const _FooterHint({
    required this.keyLabel,
    required this.actionLabel,
    required this.palette,
  });

  final String keyLabel;
  final String actionLabel;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: GlassSpace.xsPlus,
            vertical: GlassSpace.xxs,
          ),
          decoration: BoxDecoration(
            color: palette.controlSurface,
            borderRadius: BorderRadius.circular(GlassRadii.badge),
            border: Border.all(
              color: palette.hairlineBorder,
              width: GlassControl.hairlineOf(context),
            ),
          ),
          child: Text(
            keyLabel,
            style: GlassText.micro(color: palette.textSecondary, tabular: true),
          ),
        ),
        const SizedBox(width: GlassSpace.xs),
        Text(
          actionLabel,
          style: GlassText.caption(color: palette.textTertiary),
        ),
      ],
    );
  }
}
