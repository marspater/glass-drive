import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart' show GlassFocusRingPainter;

/// A pill that opens the host's native `NSMenu` — the same menu every context
/// menu uses, with real checkmarks — instead of a Material pop-up menu.
///
/// Taps open the menu at the pointer; Return, Space and Down Arrow open it
/// under the pill, so the trigger stays keyboard reachable.
class NativeMenuTrigger extends StatefulWidget {
  const NativeMenuTrigger({
    super.key,
    required this.hostBridge,
    required this.items,
    required this.onSelected,
    required this.child,
    this.openWithApps = const <OpenWithApp>[],
    this.semanticLabel,
    this.semanticHint,
    this.tooltip,
  });

  final HostPlatformBridge hostBridge;
  final List<NativeMenuEntry> items;
  final ValueChanged<String> onSelected;
  final List<OpenWithApp> openWithApps;

  /// The pill itself; it must not be a focus stop of its own.
  final Widget child;
  final String? semanticLabel;
  final String? semanticHint;
  final String? tooltip;

  @override
  State<NativeMenuTrigger> createState() => _NativeMenuTriggerState();
}

class _NativeMenuTriggerState extends State<NativeMenuTrigger> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'native_menu_trigger');
  bool _focused = false;
  bool _showing = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  Offset? _boxCentre() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(box.size.center(Offset.zero));
  }

  Future<void> _show(Offset position) async {
    if (_showing) return;
    _showing = true;
    try {
      final id = await widget.hostBridge.showNativeContextMenu(
        position: position,
        items: widget.items,
        openWithApps: widget.openWithApps,
      );
      if (!mounted) return;
      if (id != null) widget.onSelected(id);
    } finally {
      _showing = false;
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter &&
        key != LogicalKeyboardKey.space &&
        key != LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.ignored;
    }
    final centre = _boxCentre();
    if (centre != null) unawaited(_show(centre));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final keyboard =
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final child = widget.tooltip == null
        ? widget.child
        : Tooltip(
            message: widget.tooltip!,
            excludeFromSemantics: widget.semanticLabel != null,
            child: widget.child,
          );
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      hint: widget.semanticHint,
      onTap: () {
        final centre = _boxCentre();
        if (centre != null) unawaited(_show(centre));
      },
      child: Focus(
        focusNode: _focusNode,
        onFocusChange: (focused) => setState(() => _focused = focused),
        onKeyEvent: _onKeyEvent,
        child: MouseRegion(
          cursor: SystemMouseCursors.basic,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (details) => unawaited(_show(details.globalPosition)),
            child: CustomPaint(
              key: const Key('menu_chip_focus_ring'),
              foregroundPainter: _focused && keyboard
                  ? GlassFocusRingPainter(
                      accent: palette.accent,
                      contrastHalo: palette.focusHalo(
                        highContrast:
                            MediaQuery.maybeHighContrastOf(context) ?? false,
                      ),
                      borderRadius: GlassRadii.pill,
                    )
                  : null,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
