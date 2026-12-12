import 'dart:async';

import 'package:flutter/gestures.dart' show kPrimaryMouseButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../state/tab_state.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';
import '../../core/platform/glass_environment.dart';

/// Liquid Glass browser-style tab strip rendered in the top chrome of
/// `DriveGlassShell`.
///
/// Supports new tab (`+` / `⌘T`), close (`×` / `⌘W`), native right-click
/// context menu (Duplicate / Close / Reopen Closed Tab), drag-and-drop tab
/// reordering, arrow-key tab navigation, keyboard focus, and VoiceOver semantics.
///
/// The strip is the top row of the toolbar card: [mergedIntoBar] drops its own
/// glass surface so the shell can host both rows in one material, and the
/// selected tab reads as part of the bar rather than as a separate control.
class TabStrip extends StatefulWidget {
  const TabStrip({
    super.key,
    required this.tabs,
    required this.activeTabIndex,
    required this.canReopenClosedTab,
    required this.hostBridge,
    required this.onSelectTab,
    required this.onNewTab,
    required this.onCloseTab,
    required this.onDuplicateTab,
    required this.onReorderTab,
    required this.onReopenClosedTab,
    this.mergedIntoBar = false,
    this.leadingInset = 0,
  });

  final List<BrowserTabState> tabs;
  final int activeTabIndex;
  final bool canReopenClosedTab;
  final HostPlatformBridge hostBridge;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onNewTab;
  final ValueChanged<int> onCloseTab;
  final ValueChanged<int> onDuplicateTab;
  final void Function(int oldIndex, int newIndex) onReorderTab;
  final VoidCallback onReopenClosedTab;

  /// Whether the caller already paints the glass surface this strip sits in.
  final bool mergedIntoBar;

  /// Extra space before the first tab, so the strip clears the window's
  /// traffic lights while the toolbar below it keeps the card's own inset.
  final double leadingInset;

  static const double height = GlassControl.tabStripHeight;

  @override
  State<TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<TabStrip> {
  final Map<String, FocusNode> _tabFocusNodes = <String, FocusNode>{};

  @override
  void didUpdateWidget(covariant TabStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ids = widget.tabs.map((tab) => tab.id).toSet();
    for (final id in _tabFocusNodes.keys.toList()) {
      if (!ids.contains(id)) _tabFocusNodes.remove(id)?.dispose();
    }
  }

  @override
  void dispose() {
    for (final node in _tabFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _selectAndFocus(int index) {
    _tabFocusNodes[widget.tabs[index].id]?.requestFocus();
    widget.onSelectTab(index);
  }

  List<BrowserTabState> get tabs => widget.tabs;
  int get activeTabIndex => widget.activeTabIndex;
  bool get canReopenClosedTab => widget.canReopenClosedTab;
  HostPlatformBridge get hostBridge => widget.hostBridge;
  ValueChanged<int> get onSelectTab => widget.onSelectTab;
  VoidCallback get onNewTab => widget.onNewTab;
  ValueChanged<int> get onCloseTab => widget.onCloseTab;
  ValueChanged<int> get onDuplicateTab => widget.onDuplicateTab;
  void Function(int, int) get onReorderTab => widget.onReorderTab;
  VoidCallback get onReopenClosedTab => widget.onReopenClosedTab;

  Future<void> _showTabContextMenu(Offset globalPosition, int index) async {
    final items = <NativeMenuEntry>[
      const NativeMenuEntry(id: 'duplicate', title: 'Duplicate Tab'),
      NativeMenuEntry(
        id: 'move_left',
        title: 'Move Tab Left',
        enabled: index > 0,
        shortcut: '⌃⇧←',
      ),
      NativeMenuEntry(
        id: 'move_right',
        title: 'Move Tab Right',
        enabled: index < tabs.length - 1,
        shortcut: '⌃⇧→',
      ),
      NativeMenuEntry(
        id: 'close',
        title: 'Close Tab',
        enabled: tabs.length > 1,
        shortcut: '⌘W',
      ),
      const NativeMenuEntry.separator(),
      NativeMenuEntry(
        id: 'reopen',
        title: 'Reopen Closed Tab',
        enabled: canReopenClosedTab,
        shortcut: '⇧⌘T',
      ),
    ];

    final action = await hostBridge.showNativeContextMenu(
      position: globalPosition,
      items: items,
    );
    switch (action) {
      case 'duplicate':
        onDuplicateTab(index);
      case 'move_left':
        onReorderTab(index, index - 1);
        onSelectTab(index - 1);
      case 'move_right':
        onReorderTab(index, index + 1);
        onSelectTab(index + 1);
      case 'close':
        onCloseTab(index);
      case 'reopen':
        onReopenClosedTab();
    }
  }

  Widget _buildRow(BuildContext context, DriveGlassPalette palette) {
    return GestureDetector(
      key: const Key('tab_strip_drag_region'),
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => unawaited(hostBridge.performWindowDrag()),
      child: SizedBox(
        height: TabStrip.height,
        child: AnimatedPadding(
          duration: GlassEnvironment.motionOf(context).fast,
          curve: GlassMotion.standard,
          padding: EdgeInsets.only(
            left: GlassSpace.md + widget.leadingInset,
            right: GlassSpace.md,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // One width for every tab: the strip is a row of equals, and a
              // tab never resizes under the pointer when its close button
              // appears.
              final forTabs =
                  (constraints.maxWidth -
                          GlassControl.minIconTarget -
                          GlassSpace.sm)
                      .clamp(0.0, double.infinity);
              final perTab = tabs.isEmpty
                  ? GlassControl.tabMinWidth
                  : forTabs / tabs.length;
              final tabWidth = perTab
                  .clamp(GlassControl.tabMinWidth, GlassControl.tabMaxWidth)
                  .toDouble();
              return Row(
                children: <Widget>[
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          for (var i = 0; i < tabs.length; i++) ...<Widget>[
                            if (i > 0)
                              _TabSeparator(
                                palette: palette,
                                visible:
                                    i != activeTabIndex &&
                                    i - 1 != activeTabIndex,
                              ),
                            _DraggableTabPill(
                              key: Key('tab_item_${tabs[i].id}'),
                              focusNode: _tabFocusNodes.putIfAbsent(
                                tabs[i].id,
                                FocusNode.new,
                              ),
                              tab: tabs[i],
                              index: i,
                              totalTabs: tabs.length,
                              width: tabWidth,
                              isActive: i == activeTabIndex,
                              canClose: tabs.length > 1,
                              palette: palette,
                              onSelect: () => onSelectTab(i),
                              onSelectAdjacent: (delta) {
                                if (tabs.isEmpty) return;
                                final next =
                                    (i + delta + tabs.length) % tabs.length;
                                _selectAndFocus(next);
                              },
                              onSelectBoundary: (end) {
                                if (tabs.isEmpty) return;
                                _selectAndFocus(end ? tabs.length - 1 : 0);
                              },
                              onClose: () => onCloseTab(i),
                              onReorderFrom: (fromIndex) {
                                if (fromIndex != i) {
                                  onReorderTab(fromIndex, i);
                                }
                              },
                              onSecondaryTap: (pos) =>
                                  unawaited(_showTabContextMenu(pos, i)),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: GlassSpace.sm),
                  _NewTabButton(palette: palette, onTap: onNewTab),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final row = _buildRow(context, palette);

    return Semantics(
      container: true,
      label: 'Browser tabs',
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: widget.mergedIntoBar
            ? row
            : GlassSurface(
                key: const Key('tab_strip_surface'),
                hostBridge: hostBridge,
                variant: GlassVariant.toolbar,
                child: row,
              ),
      ),
    );
  }
}

/// Hairline between two unselected tabs. The selected tab is part of the bar,
/// so the line stops at its edges rather than crossing them.
class _TabSeparator extends StatelessWidget {
  const _TabSeparator({required this.palette, required this.visible});

  final DriveGlassPalette palette;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: GlassEnvironment.hairlineOf(context),
      height: GlassControl.tabStripSeparatorHeight,
      child: ColoredBox(
        color: visible ? palette.hairlineBorder : Colors.transparent,
      ),
    );
  }
}

/// Ghost `+` at the strip's baseline: it sits in the bar like the tabs do, with
/// no frame of its own until it is hovered.
class _NewTabButton extends StatelessWidget {
  const _NewTabButton({required this.palette, required this.onTap});

  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GlassPressable(
      key: const Key('tab_strip_new_tab_button'),
      tooltip: 'New Tab (⌘T)',
      semanticLabel: 'New tab',
      semanticHint: 'Shortcut Command T',
      excludeChildSemantics: true,
      borderRadius: GlassRadii.small,
      pressScale: GlassMotion.pressScaleIcon,
      onTap: onTap,
      builder: (context, hovered, _) => AnimatedContainer(
        duration: GlassEnvironment.motionOf(context).fast,
        width: GlassControl.minIconTarget,
        height: GlassControl.minIconTarget,
        decoration: BoxDecoration(
          color: hovered ? palette.controlHoverSurface : Colors.transparent,
          borderRadius: BorderRadius.circular(GlassRadii.small),
        ),
        child: Icon(
          Icons.add_rounded,
          size: GlassControl.iconBody,
          color: hovered ? palette.textPrimary : palette.textSecondary,
        ),
      ),
    );
  }
}

class _DraggableTabPill extends StatefulWidget {
  const _DraggableTabPill({
    super.key,
    required this.tab,
    required this.focusNode,
    required this.index,
    required this.totalTabs,
    required this.width,
    required this.isActive,
    required this.canClose,
    required this.palette,
    required this.onSelect,
    required this.onSelectAdjacent,
    required this.onSelectBoundary,
    required this.onClose,
    required this.onReorderFrom,
    required this.onSecondaryTap,
  });

  final BrowserTabState tab;
  final FocusNode focusNode;
  final int index;
  final int totalTabs;
  final double width;
  final bool isActive;
  final bool canClose;
  final DriveGlassPalette palette;
  final VoidCallback onSelect;
  final ValueChanged<int> onSelectAdjacent;
  final ValueChanged<bool> onSelectBoundary;
  final VoidCallback onClose;
  final ValueChanged<int> onReorderFrom;
  final ValueChanged<Offset> onSecondaryTap;

  @override
  State<_DraggableTabPill> createState() => _DraggableTabPillState();
}

class _DraggableTabPillState extends State<_DraggableTabPill> {
  bool _closePressed = false;
  bool _hovered = false;
  bool _focused = false;
  bool _dragOver = false;

  @override
  void initState() {
    super.initState();
    if (widget.isActive) _revealSoon();
  }

  @override
  void didUpdateWidget(covariant _DraggableTabPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) _revealSoon();
  }

  /// Scrolls the strip only when the active tab's edges extend past the
  /// viewport, keeping already-visible tabs stationary under the pointer.
  void _revealSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActive) return;
      final renderObject = context.findRenderObject();
      final scrollable = Scrollable.maybeOf(context);
      if (renderObject is! RenderBox ||
          !renderObject.hasSize ||
          scrollable == null) {
        return;
      }
      final viewportRender = scrollable.context.findRenderObject();
      if (viewportRender is! RenderBox || !viewportRender.hasSize) return;

      final topLeft = renderObject.localToGlobal(
        Offset.zero,
        ancestor: viewportRender,
      );
      final left = topLeft.dx;
      final right = left + renderObject.size.width;
      final viewportWidth = viewportRender.size.width;

      if (left >= 0 && right <= viewportWidth) {
        return;
      }
      final alignment = left < 0 ? 0.0 : 1.0;
      unawaited(
        Scrollable.ensureVisible(
          context,
          alignment: alignment,
          duration: GlassEnvironment.motionOf(context).reduced
              ? Duration.zero
              : GlassEnvironment.motionOf(context).base,
          curve: GlassMotion.standard,
        ),
      );
    });
  }

  IconData _tabIcon() {
    if (widget.tab.query.smartFolderId != null) {
      return Icons.auto_awesome_rounded;
    }
    return scopeIcon(widget.tab.query.scope);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.space) {
      widget.onSelect();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.onSelectAdjacent(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.onSelectAdjacent(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.home) {
      widget.onSelectBoundary(false);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.end) {
      widget.onSelectBoundary(true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _buildPillBody(
    BuildContext context, {
    bool isFeedback = false,
    double alphaScale = 1.0,
  }) {
    final palette = widget.palette;
    final active = widget.isActive;
    // Reserved on every tab so a width never depends on hover: the close
    // button appears in place instead of pushing the title aside.
    final showClose = !isFeedback && widget.canClose;
    final closeRevealed = active || _hovered || _focused;

    // The selected tab is part of the bar: it takes the bar's own top corners
    // and opens into it below, so no rim crosses the selected surface.
    final fill = isFeedback
        ? palette.tabSelectedFill
        : (_dragOver
              ? palette.accentSelectedFill
              : (active
                    ? palette.tabSelectedFill
                    : (_hovered
                          ? palette.controlHoverSurface
                          : Colors.transparent)));
    final borderColor = _dragOver || _focused
        ? palette.accent
        : (active ? palette.tabSelectedEdge : Colors.transparent);

    return Container(
      width: widget.width,
      height: TabStrip.height,
      padding: const EdgeInsets.only(left: GlassSpace.sm, right: GlassSpace.xs),
      decoration: ShapeDecoration(
        color: fill.withValues(alpha: fill.a * alphaScale),
        shape: RoundedSuperellipseBorder(
          borderRadius: active || isFeedback
              ? const BorderRadius.vertical(
                  top: Radius.circular(GlassRadii.toolbar),
                )
              : BorderRadius.zero,
          side: BorderSide(
            color: borderColor.withValues(alpha: borderColor.a * alphaScale),
            width: _dragOver || _focused
                ? GlassControl.focusRing
                : GlassEnvironment.hairlineOf(context),
          ),
        ),
        shadows: isFeedback ? GlassElevation.floating : null,
      ),
      child: Row(
        children: <Widget>[
          ExcludeSemantics(
            child: Icon(
              _tabIcon(),
              size: GlassControl.iconCaption,
              color: (active ? palette.textPrimary : palette.textSecondary)
                  .withValues(alpha: alphaScale),
            ),
          ),
          const SizedBox(width: GlassSpace.sm),
          Expanded(
            child: Text(
              widget.tab.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GlassText.callout(
                weight: active ? FontWeight.w600 : FontWeight.w500,
                color: (active ? palette.textPrimary : palette.textSecondary)
                    .withValues(alpha: alphaScale),
              ),
            ),
          ),
          if (showClose)
            // Fires before the pill's own Listener: a press on the close
            // button must not switch to the tab first.
            Listener(
              onPointerDown: (_) => _closePressed = true,
              child: AnimatedOpacity(
                opacity: closeRevealed ? 1.0 : 0.0,
                duration: GlassEnvironment.motionOf(context).fast,
                child: GlassPressable(
                  key: Key('tab_close_${widget.tab.id}'),
                  tooltip: 'Close Tab (⌘W)',
                  semanticLabel: 'Close tab ${widget.tab.title}',
                  excludeChildSemantics: true,
                  focusable: closeRevealed,
                  borderRadius: GlassRadii.pill,
                  minHitTarget: GlassControl.minHitTarget,
                  onTap: widget.onClose,
                  builder: (context, closeHovered, _) => AnimatedContainer(
                    duration: GlassEnvironment.motionOf(context).fast,
                    width: GlassControl.swatch,
                    height: GlassControl.swatch,
                    decoration: BoxDecoration(
                      color: closeHovered
                          ? palette.controlHoverSurface
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(GlassRadii.pill),
                    ),
                    child: Icon(
                      Icons.close_rounded,
                      size: GlassControl.chipIcon,
                      color: closeHovered
                          ? palette.textPrimary
                          : palette.textTertiary,
                    ),
                  ),
                ),
              ),
            )
          else
            const SizedBox(width: GlassControl.swatch),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pill = Semantics(
      button: true,
      selected: widget.isActive,
      focused: _focused,
      label:
          'Tab ${widget.index + 1} of ${widget.totalTabs}: ${widget.tab.title}',
      hint: 'Click to switch tab, right-click for tab options, drag to reorder',
      onTap: widget.onSelect,
      child: Focus(
        focusNode: widget.focusNode,
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          // Switch on the press, as macOS tabs do: a mouse moves a pixel
          // during most clicks, and that pixel starts the reorder drag or
          // the window drag and cancels a tap.
          child: Listener(
            onPointerDown: (event) {
              final onClose = _closePressed;
              _closePressed = false;
              if (!onClose &&
                  event.buttons == kPrimaryMouseButton &&
                  !widget.isActive) {
                widget.onSelect();
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.isActive ? null : widget.onSelect,
              onSecondaryTapDown: (details) =>
                  widget.onSecondaryTap(details.globalPosition),
              child: _buildPillBody(context),
            ),
          ),
        ),
      ),
    );

    return DragTarget<int>(
      onWillAcceptWithDetails: (details) {
        final accept = details.data != widget.index;
        if (accept && !_dragOver) {
          setState(() => _dragOver = true);
        }
        return accept;
      },
      onLeave: (_) {
        if (_dragOver) setState(() => _dragOver = false);
      },
      onAcceptWithDetails: (details) {
        if (_dragOver) setState(() => _dragOver = false);
        widget.onReorderFrom(details.data);
      },
      builder: (context, candidateData, rejectedData) {
        return Draggable<int>(
          data: widget.index,
          axis: Axis.horizontal,
          maxSimultaneousDrags: widget.totalTabs > 1 ? 1 : 0,
          feedback: Material(
            color: Colors.transparent,
            child: _buildPillBody(context, isFeedback: true),
          ),
          childWhenDragging: _buildPillBody(context, alphaScale: 0.45),
          child: pill,
        );
      },
    );
  }
}
