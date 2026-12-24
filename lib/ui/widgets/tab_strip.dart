import 'dart:async';

import 'package:flutter/gestures.dart' show kPrimaryMouseButton;
import 'package:flutter/semantics.dart';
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

  static const double height = 36.0;

  @override
  State<TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<TabStrip> {
  final Map<String, FocusNode> _tabFocusNodes = <String, FocusNode>{};

  /// Tab ids in the order live reorders have left them since the last build.
  /// Pointer events can outrun the rebuild, so a second reorder is worked out
  /// from this, not from positions the first one already changed.
  List<String>? _liveOrder;

  bool _overTabs = false;
  bool _windowMovable = true;

  /// The tabs lie in the title bar, where macOS drags the window along with
  /// the pointer: the pointer then never leaves the tab it holds. So the
  /// window stays put while the pointer is on tabs that can change places.
  void _syncWindowMovable({bool closing = false}) {
    final movable = closing || !_overTabs || tabs.length < 2;
    if (movable == _windowMovable) return;
    _windowMovable = movable;
    unawaited(hostBridge.setWindowMovable(movable));
  }

  void _setOverTabs(bool over) {
    _overTabs = over;
    _syncWindowMovable();
  }

  void _moveDraggedOver(String draggedId, String targetId) {
    final order = _liveOrder ??= <String>[for (final tab in tabs) tab.id];
    final from = order.indexOf(draggedId);
    final to = order.indexOf(targetId);
    if (from < 0 || to < 0 || from == to) return;
    order.insert(to, order.removeAt(from));
    onReorderTab(from, to);
  }

  @override
  void didUpdateWidget(covariant TabStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _liveOrder = null;
    _syncWindowMovable();
    final ids = widget.tabs.map((tab) => tab.id).toSet();
    for (final id in _tabFocusNodes.keys.toList()) {
      if (!ids.contains(id)) _tabFocusNodes.remove(id)?.dispose();
    }
  }

  @override
  void dispose() {
    _syncWindowMovable(closing: true);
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
    if (!mounted) return;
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

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);

    return Semantics(
      container: true,
      label: 'Browser tabs',
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: GlassSurface(
          key: const Key('tab_strip_surface'),
          hostBridge: hostBridge,
          variant: GlassVariant.toolbar,
          child: GestureDetector(
            key: const Key('tab_strip_drag_region'),
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) => unawaited(hostBridge.performWindowDrag()),
            child: TitlebarDoubleClickRegion(
              hostBridge: hostBridge,
              detectorKey: const Key('tab_strip_double_click_region'),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: TabStrip.height),
                child: Padding(
                  // A tab is a slice of the bar: full height, with a small
                  // horizontal inset so its corner nests into the bar's corner.
                  padding: const EdgeInsets.fromLTRB(
                    GlassControl.tabInset,
                    GlassControl.tabInsetVertical,
                    GlassControl.tabInset,
                    GlassControl.tabInsetVertical,
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        // Only as wide as the tabs, so the empty rest of the
                        // strip reaches the double-click region.
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          heightFactor: 1,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: MouseRegion(
                              onEnter: (_) => _setOverTabs(true),
                              onExit: (_) => _setOverTabs(false),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  for (
                                    var i = 0;
                                    i < tabs.length;
                                    i++
                                  ) ...<Widget>[
                                    _DraggableTabPill(
                                      key: Key('tab_item_${tabs[i].id}'),
                                      focusNode: _tabFocusNodes.putIfAbsent(
                                        tabs[i].id,
                                        FocusNode.new,
                                      ),
                                      tab: tabs[i],
                                      index: i,
                                      totalTabs: tabs.length,
                                      isActive: i == activeTabIndex,
                                      canClose: tabs.length > 1,
                                      canReopenClosedTab: canReopenClosedTab,
                                      palette: palette,
                                      onSelect: () => onSelectTab(i),
                                      onSelectAdjacent: (delta) {
                                        if (tabs.isEmpty) return;
                                        final next =
                                            (i + delta + tabs.length) %
                                            tabs.length;
                                        _selectAndFocus(next);
                                      },
                                      onSelectBoundary: (end) {
                                        if (tabs.isEmpty) return;
                                        _selectAndFocus(
                                          end ? tabs.length - 1 : 0,
                                        );
                                      },
                                      onDuplicate: () => onDuplicateTab(i),
                                      onMoveLeft: i > 0
                                          ? () {
                                              onReorderTab(i, i - 1);
                                              onSelectTab(i - 1);
                                            }
                                          : null,
                                      onMoveRight: i < tabs.length - 1
                                          ? () {
                                              onReorderTab(i, i + 1);
                                              onSelectTab(i + 1);
                                            }
                                          : null,
                                      onClose: () => onCloseTab(i),
                                      onReopenClosedTab: onReopenClosedTab,
                                      // Live, as browsers do it: the dragged tab
                                      // takes this tab's place the moment it is
                                      // dragged over it, so the strip shows where
                                      // it will land before the button is released.
                                      onDraggedOver: (draggedId) =>
                                          _moveDraggedOver(
                                            draggedId,
                                            tabs[i].id,
                                          ),
                                      onSecondaryTap: (pos) => unawaited(
                                        _showTabContextMenu(pos, i),
                                      ),
                                    ),
                                    if (i < tabs.length - 1)
                                      const SizedBox(
                                        width: GlassControl.tabInset,
                                      ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: GlassSpace.xsPlus),
                      GlassPressable(
                        key: const Key('tab_strip_new_tab_button'),
                        tooltip: 'New Tab (⌘T)',
                        semanticLabel: 'New tab',
                        semanticHint: 'Shortcut Command T',
                        excludeChildSemantics: true,
                        borderRadius: GlassRadii.pill,
                        pressScale: GlassMotion.pressScaleIcon,
                        hoverScale: 1.1,
                        onTap: onNewTab,
                        builder: (context, hovered, _) => AnimatedContainer(
                          duration: GlassEnvironment.motionOf(context).fast,
                          width: GlassControl.minIconTarget,
                          height: GlassControl.minIconTarget,
                          decoration: BoxDecoration(
                            color: hovered
                                ? palette.controlHoverSurface
                                : palette.controlSurface,
                            // Round like the strip it sits in.
                            borderRadius: BorderRadius.circular(
                              GlassRadii.pill,
                            ),
                            border: Border.all(
                              color: hovered
                                  ? palette.strongHairline
                                  : palette.hairlineBorder,
                              width: GlassControl.hairlineOf(context),
                            ),
                          ),
                          child: Icon(
                            Icons.add_rounded,
                            size: GlassControl.iconBody,
                            color: hovered
                                ? palette.textPrimary
                                : palette.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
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
    required this.isActive,
    required this.canClose,
    required this.canReopenClosedTab,
    required this.palette,
    required this.onSelect,
    required this.onSelectAdjacent,
    required this.onSelectBoundary,
    required this.onDuplicate,
    this.onMoveLeft,
    this.onMoveRight,
    required this.onClose,
    required this.onReopenClosedTab,
    required this.onDraggedOver,
    required this.onSecondaryTap,
  });

  final BrowserTabState tab;
  final FocusNode focusNode;
  final int index;
  final int totalTabs;
  final bool isActive;
  final bool canClose;
  final bool canReopenClosedTab;
  final DriveGlassPalette palette;
  final VoidCallback onSelect;
  final ValueChanged<int> onSelectAdjacent;
  final ValueChanged<bool> onSelectBoundary;
  final VoidCallback onDuplicate;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;
  final VoidCallback onClose;
  final VoidCallback onReopenClosedTab;
  final ValueChanged<String> onDraggedOver;
  final ValueChanged<Offset> onSecondaryTap;

  @override
  State<_DraggableTabPill> createState() => _DraggableTabPillState();
}

class _DraggableTabPillState extends State<_DraggableTabPill> {
  bool _closePressed = false;
  bool _hovered = false;
  bool _focused = false;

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
    final showClose = widget.canClose && (active || _hovered || _focused);
    final shortcutNumber = widget.index < 8
        ? '⌘${widget.index + 1}'
        : (widget.index == widget.totalTabs - 1 ? '⌘9' : null);
    final innerRadius = GlassRadii.inner(
      GlassRadii.toolbar,
      GlassControl.tabInset,
    );
    final baseFill = isFeedback
        ? palette.cardHoverSurface
        : (active
              ? palette.accentSoft
              : (_hovered
                    ? palette.controlHoverSurface
                    // No fill: the bar's own material shows through.
                    : Colors.transparent));
    final baseBorder = _focused
        ? palette.accent
        : (active
              ? palette.accentBorderActive
              : (_hovered ? palette.strongHairline : palette.hairlineBorder));
    final baseIconColor = active ? palette.accentText : palette.textSecondary;
    final baseTextColor = active ? palette.textPrimary : palette.textSecondary;

    final textScale = MediaQuery.textScalerOf(context)
        .scale(1.0)
        .clamp(1.0, 2.0);
    // One fixed size per text scale and no motion: hover, focus or the close
    // button never resize a tab.
    return Container(
      width: GlassControl.tabWidth,
      height: (TabStrip.height - 2 * GlassControl.tabInsetVertical) * textScale,
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.sm,
        vertical: GlassSpace.xxs,
      ),
      decoration: ShapeDecoration(
        color: baseFill.withValues(alpha: baseFill.a * alphaScale),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(innerRadius),
          side: BorderSide(
            color: baseBorder.withValues(alpha: baseBorder.a * alphaScale),
            width: _focused
                ? GlassControl.focusRing
                : GlassEnvironment.hairlineOf(context),
          ),
        ),
        shadows: isFeedback ? GlassElevation.floating : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        // Title hugs the left, close button the right, at any pill width.
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Flexible(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ExcludeSemantics(
                  child: Icon(
                    _tabIcon(),
                    size: GlassControl.iconCaption,
                    color: baseIconColor.withValues(
                      alpha: baseIconColor.a * alphaScale,
                    ),
                  ),
                ),
                const SizedBox(width: GlassSpace.xsPlus),
                Flexible(
                  child: Text(
                    widget.tab.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GlassText.callout(
                      weight: active ? FontWeight.w600 : FontWeight.w500,
                      color: baseTextColor.withValues(
                        alpha: baseTextColor.a * alphaScale,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (!isFeedback && showClose) ...<Widget>[
            const SizedBox(width: GlassSpace.xs),
            // Fires before the pill's own Listener: a press on the
            // close button must not switch to the tab first.
            Listener(
              onPointerDown: (_) => _closePressed = true,
              child: GlassPressable(
                key: Key('tab_close_${widget.tab.id}'),
                tooltip: 'Close tab',
                semanticLabel: 'Close tab ${widget.tab.title}',
                excludeChildSemantics: true,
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
                    color: closeHovered || active
                        ? palette.textPrimary
                        : palette.textTertiary,
                  ),
                ),
              ),
            ),
          ] else if (!isFeedback &&
              shortcutNumber != null &&
              active) ...<Widget>[
            const SizedBox(width: GlassSpace.xsPlus),
            ExcludeSemantics(
              child: Text(
                shortcutNumber,
                style: GlassText.micro(
                  color: palette.textTertiary,
                  tabular: true,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final customActions = <CustomSemanticsAction, VoidCallback>{
      const CustomSemanticsAction(label: 'Duplicate Tab'): widget.onDuplicate,
      if (widget.onMoveLeft != null)
        const CustomSemanticsAction(label: 'Move Tab Left'): widget.onMoveLeft!,
      if (widget.onMoveRight != null)
        const CustomSemanticsAction(label: 'Move Tab Right'):
            widget.onMoveRight!,
      if (widget.canClose)
        const CustomSemanticsAction(label: 'Close Tab'): widget.onClose,
      if (widget.canReopenClosedTab)
        const CustomSemanticsAction(label: 'Reopen Closed Tab'):
            widget.onReopenClosedTab,
    };
    final pill = Semantics(
      button: true,
      selected: widget.isActive,
      focused: _focused,
      label:
          'Tab ${widget.index + 1} of ${widget.totalTabs}: ${widget.tab.title}',
      hint: 'Click to switch tab, right-click for tab options, drag to reorder',
      onTap: widget.onSelect,
      customSemanticsActions: customActions,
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
              excludeFromSemantics: true,
              onTap: widget.isActive ? null : widget.onSelect,
              onSecondaryTapDown: (details) =>
                  widget.onSecondaryTap(details.globalPosition),
              child: _buildPillBody(context),
            ),
          ),
        ),
      ),
    );

    return DragTarget<String>(
      onWillAcceptWithDetails: (details) {
        if (details.data != widget.tab.id) widget.onDraggedOver(details.data);
        // Nothing is left to do on release: the order already changed.
        return false;
      },
      builder: (context, candidateData, rejectedData) {
        return Draggable<String>(
          data: widget.tab.id,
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
