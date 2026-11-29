import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/commands/command_registry.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';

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

  int _selectedIndex = 0;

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
    super.dispose();
  }

  void _onQueryChanged() {
    setState(() {
      _selectedIndex = 0;
    });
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
    setState(() {
      _selectedIndex = (_selectedIndex + delta).clamp(0, items.length - 1);
    });
    if (_scrollController.hasClients) {
      const itemExtent = 44.0;
      final targetOffset = (_selectedIndex * itemExtent - itemExtent * 2).clamp(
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
        final idx = _selectedIndex.clamp(0, items.length - 1);
        final cmd = items[idx];
        if (cmd.enabled && cmd.execute != null) {
          _executeCommand(cmd);
          return KeyEventResult.handled;
        }
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final items = _filteredCommands();
    final safeIndex = items.isEmpty
        ? 0
        : _selectedIndex.clamp(0, items.length - 1);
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
              minWidth: 360,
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
                            color: palette.accent,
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
                              style: TextStyle(
                                fontFamily: DriveGlassTheme.displayFont,
                                fontSize: GlassType.title,
                                fontWeight: FontWeight.w500,
                                color: palette.textPrimary,
                              ),
                              cursorColor: palette.accent,
                              decoration: InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                                hintText:
                                    'Type a command, scope, or smart folder…',
                                hintStyle: TextStyle(
                                  fontFamily: DriveGlassTheme.displayFont,
                                  fontSize: GlassType.title,
                                  color: palette.textTertiary,
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (query.isNotEmpty)
                          Semantics(
                            button: true,
                            label: 'Clear command search',
                            child: GlassPressable(
                              key: const Key('command_palette_clear_button'),
                              onTap: _searchController.clear,
                              builder: (context, hovered, _) => Padding(
                                padding: const EdgeInsets.all(GlassSpace.xs),
                                child: Icon(
                                  Icons.cancel_rounded,
                                  size: 16,
                                  color: hovered
                                      ? palette.textPrimary
                                      : palette.textSecondary,
                                ),
                              ),
                            ),
                          )
                        else
                          Container(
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
                                width: GlassControl.hairline,
                              ),
                            ),
                            child: Text(
                              '⌘K',
                              style: TextStyle(
                                fontSize: GlassType.micro,
                                fontWeight: FontWeight.w600,
                                color: palette.textTertiary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    thickness: GlassControl.hairline,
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
                              child: Text(
                                query.isEmpty
                                    ? 'No commands available'
                                    : 'No commands match "$query"',
                                style: TextStyle(
                                  fontSize: GlassType.body,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            key: const Key('command_palette_list'),
                            controller: _scrollController,
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(
                              horizontal: GlassSpace.sm,
                              vertical: GlassSpace.sm,
                            ),
                            itemCount: items.length,
                            itemBuilder: (context, index) {
                              final cmd = items[index];
                              final selected = index == safeIndex;
                              return _CommandPaletteRow(
                                key: Key('command_palette_item_${cmd.id}'),
                                command: cmd,
                                query: query,
                                selected: selected,
                                palette: palette,
                                onHover: () {
                                  if (_selectedIndex != index) {
                                    setState(() => _selectedIndex = index);
                                  }
                                },
                                onTap: () => _executeCommand(cmd),
                              );
                            },
                          ),
                  ),
                  Divider(
                    height: 1,
                    thickness: GlassControl.hairline,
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
                        Text(
                          '${items.length} ${items.length == 1 ? 'command' : 'commands'}',
                          style: DriveGlassTheme.tabularStyle.copyWith(
                            fontSize: GlassType.caption,
                            color: palette.textTertiary,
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
            color: palette.accent,
          ),
        ),
        if (end < command.label.length)
          TextSpan(text: command.label.substring(end)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = command.enabled && command.execute != null;
    final labelStyle = TextStyle(
      fontSize: GlassType.body,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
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
          child: AnimatedContainer(
            duration: GlassMotion.fast,
            curve: GlassMotion.standard,
            margin: const EdgeInsets.symmetric(vertical: GlassSpace.xxs),
            padding: const EdgeInsets.symmetric(
              horizontal: GlassSpace.smPlus,
              vertical: GlassSpace.sm,
            ),
            decoration: BoxDecoration(
              color: selected ? palette.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(GlassRadii.control),
              border: Border.all(
                color: selected
                    ? palette.accentBorder.withValues(alpha: 0.55)
                    : Colors.transparent,
                width: GlassControl.hairline,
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
                                ? palette.accent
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
                            style: TextStyle(
                              fontSize: GlassType.caption,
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
                      style: TextStyle(
                        fontSize: GlassType.micro,
                        fontWeight: FontWeight.w500,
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
                          width: GlassControl.hairline,
                        ),
                      ),
                      child: Text(
                        command.shortcutLabel!,
                        style: DriveGlassTheme.tabularStyle.copyWith(
                          fontSize: GlassType.micro,
                          fontWeight: FontWeight.w600,
                          color: selected
                              ? palette.accent
                              : palette.textSecondary,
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
            vertical: 1,
          ),
          decoration: BoxDecoration(
            color: palette.controlSurface,
            borderRadius: BorderRadius.circular(GlassRadii.badge),
            border: Border.all(
              color: palette.hairlineBorder,
              width: GlassControl.hairline,
            ),
          ),
          child: Text(
            keyLabel,
            style: TextStyle(
              fontSize: GlassType.micro,
              fontWeight: FontWeight.w600,
              color: palette.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: GlassSpace.xs),
        Text(
          actionLabel,
          style: TextStyle(
            fontSize: GlassType.caption,
            color: palette.textTertiary,
          ),
        ),
      ],
    );
  }
}
