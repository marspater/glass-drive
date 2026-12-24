import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/drive_glass_theme.dart';

/// Marks a built item so a [RubberBandArea] above it can hit-test its box.
class RubberBandItem extends StatefulWidget {
  const RubberBandItem({super.key, required this.id, required this.child});

  final String id;
  final Widget child;

  @override
  State<RubberBandItem> createState() => _RubberBandItemState();
}

class _RubberBandItemState extends State<RubberBandItem> {
  _Registry? _registry;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = context.getInheritedWidgetOfExactType<_RegistryScope>();
    if (next?.registry != _registry) {
      _registry?.items.remove(this);
      _registry = next?.registry;
      _registry?.items.add(this);
    }
  }

  @override
  void dispose() {
    _registry?.items.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _Registry {
  final Set<_RubberBandItemState> items = <_RubberBandItemState>{};
}

class _RegistryScope extends InheritedWidget {
  const _RegistryScope({required this.registry, required super.child});
  final _Registry registry;
  @override
  bool updateShouldNotify(_RegistryScope old) => old.registry != registry;
}

/// Drag on empty space to draw a box; reports the ids of the built
/// [RubberBandItem]s it touches. Does not auto-scroll.
class RubberBandArea extends StatefulWidget {
  const RubberBandArea({
    super.key,
    required this.child,
    required this.onHits,
    this.onEnd,
    this.onSecondaryDown,
  });

  final Widget child;

  /// A secondary press on empty space, at its global position. Not a tap
  /// handler: held for 100 ms, a press reaches every tap handler under the
  /// pointer, so an item's menu and this one would both open.
  final ValueChanged<Offset>? onSecondaryDown;

  /// [additive] is true when Cmd or Shift was held at the start. Ctrl is not
  /// a modifier here: Ctrl+click is a secondary click on macOS.
  final void Function(Set<String> hits, {required bool additive}) onHits;
  final VoidCallback? onEnd;

  @override
  State<RubberBandArea> createState() => _RubberBandAreaState();
}

class _RubberBandAreaState extends State<RubberBandArea> {
  static const double _slop = 4;
  final _registry = _Registry();
  Offset? _start;
  Rect? _band;
  bool _additive = false;

  RenderBox get _box => context.findRenderObject()! as RenderBox;

  Iterable<({String id, Rect rect})> _itemRects() sync* {
    final area = _box;
    for (final s in _registry.items) {
      final o = s.context.findRenderObject();
      if (o is! RenderBox || !o.attached || !o.hasSize) continue;
      yield (
        id: s.widget.id,
        rect: Rect.fromPoints(
          area.globalToLocal(o.localToGlobal(Offset.zero)),
          area.globalToLocal(o.localToGlobal(o.size.bottomRight(Offset.zero))),
        ),
      );
    }
  }

  void _down(PointerDownEvent e) {
    final secondary = e.buttons == kSecondaryButton;
    if (!secondary &&
        (e.kind != PointerDeviceKind.mouse || e.buttons != kPrimaryButton)) {
      return;
    }
    final p = _box.globalToLocal(e.position);
    if (_itemRects().any((i) => i.rect.contains(p))) return;
    if (secondary) {
      widget.onSecondaryDown?.call(e.position);
      return;
    }
    _start = p;
    final keys = HardwareKeyboard.instance;
    _additive = keys.isMetaPressed || keys.isShiftPressed;
  }

  void _move(PointerMoveEvent e) {
    final start = _start;
    if (start == null) return;
    final box = _box;
    final raw = box.globalToLocal(e.position);
    if (_band == null && (raw - start).distance < _slop) return;
    // Clamp to the pane so cards in the off-screen cache extent can't be hit.
    final p = Offset(
      raw.dx.clamp(0, box.size.width),
      raw.dy.clamp(0, box.size.height),
    );
    final band = Rect.fromPoints(start, p);
    final hits = <String>{
      for (final i in _itemRects())
        if (i.rect.overlaps(band)) i.id,
    };
    setState(() => _band = band);
    widget.onHits(hits, additive: _additive);
  }

  void _end(PointerEvent _) {
    if (_start == null) return;
    final dragged = _band != null;
    _start = null;
    if (dragged) setState(() => _band = null);
    widget.onEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final band = _band;
    return _RegistryScope(
      registry: _registry,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _end,
        onPointerCancel: _end,
        child: Stack(
          children: <Widget>[
            Positioned.fill(child: widget.child),
            if (band != null)
              Positioned.fromRect(
                rect: band,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const Key('rubber_band_box'),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      border: Border.all(color: palette.accentBorder),
                      borderRadius: BorderRadius.circular(GlassRadii.badge),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
