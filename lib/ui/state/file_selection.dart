import 'package:flutter/foundation.dart';

/// Selection over the displayed items (folders first, then files), by id.
/// The controller sets [order] on every query result.
class FileSelection extends ChangeNotifier {
  final Set<String> _ids = <String>{};
  List<String> _order = const <String>[];
  String? _anchor;
  String? _focus;
  Set<String>? _bandBase;

  Set<String> get ids => Set<String>.unmodifiable(_ids);
  String? get anchor => _anchor;
  String? get focus => _focus;
  int get length => _ids.length;
  bool get isEmpty => _ids.isEmpty;
  bool contains(String id) => _ids.contains(id);

  List<String> get order => _order;

  /// Does not notify: a new order alone changes nothing the user sees.
  set order(List<String> value) => _order = List<String>.of(value);

  void click(String id) {
    _ids
      ..clear()
      ..add(id);
    _anchor = _focus = id;
    notifyListeners();
  }

  /// Aligns keyboard focus with an item while preserving an existing selection.
  void focusItem(String id) {
    if (!_ids.contains(id)) {
      click(id);
    } else if (_focus != id) {
      _focus = id;
      notifyListeners();
    }
  }

  void toggle(String id) {
    if (!_ids.remove(id)) _ids.add(id);
    _anchor = _focus = id;
    notifyListeners();
  }

  /// Selects the range from the anchor to [id]; [additive] keeps the rest.
  void extendTo(String id, {bool additive = false}) {
    final from = _anchor ?? id;
    final range = _range(from, id);
    if (!additive) _ids.clear();
    _ids.addAll(range);
    _anchor = from;
    _focus = id;
    notifyListeners();
  }

  void selectAll() {
    _ids
      ..clear()
      ..addAll(_order);
    if (_order.isNotEmpty) {
      _anchor ??= _order.first;
      _focus ??= _order.last;
    }
    notifyListeners();
  }

  /// Restores a cloned selection without firing listeners (used on tab duplicate).
  void restore(Iterable<String> ids, {String? focus}) {
    _ids
      ..clear()
      ..addAll(ids);
    _focus = focus ?? (_ids.isNotEmpty ? _ids.last : null);
    _anchor = _ids.isNotEmpty ? _ids.first : null;
  }

  void clear() {
    if (_ids.isEmpty && _anchor == null && _focus == null) return;
    _ids.clear();
    _anchor = _focus = null;
    _bandBase = null;
    notifyListeners();
  }

  /// Called repeatedly while dragging; call [endRubberBand] on release so an
  /// additive band is measured against the selection at the start.
  void rubberBand(Iterable<String> hits, {bool additive = false}) {
    final base = additive ? (_bandBase ??= Set<String>.of(_ids)) : null;
    final next = <String>{...?base, ...hits};
    // An empty band clears the selection and, like clear(), the anchor and focus.
    final dropMarkers = next.isEmpty && (_anchor != null || _focus != null);
    if (setEquals(next, _ids) && !dropMarkers) return;
    _ids
      ..clear()
      ..addAll(next);
    final list = hits.toList();
    if (list.isNotEmpty) {
      _anchor = list.first;
      _focus = list.last;
    } else if (next.isEmpty) {
      _anchor = _focus = null;
    }
    notifyListeners();
  }

  void endRubberBand() => _bandBase = null;

  /// Arrow keys: [delta] 1 in a list, the column count in a grid.
  void move(int delta, {bool extend = false}) {
    if (_order.isEmpty) return;
    final cur = _focus == null ? -1 : _order.indexOf(_focus!);
    final int target = cur < 0
        ? (delta > 0 ? 0 : _order.length - 1)
        : (cur + delta).clamp(0, _order.length - 1);
    if (extend) {
      extendTo(_order[target]);
    } else {
      click(_order[target]);
    }
  }

  /// Drops ids that are no longer shown after a requery.
  void retain(Iterable<String> visible) {
    final keep = visible.toSet();
    final before = _ids.length;
    _ids.removeWhere((id) => !keep.contains(id));
    var changed = _ids.length != before;
    if (_anchor != null && !keep.contains(_anchor)) {
      _anchor = null;
      changed = true;
    }
    if (_focus != null && !keep.contains(_focus)) {
      _focus = null;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  List<String> _range(String a, String b) {
    final i = _order.indexOf(a);
    final j = _order.indexOf(b);
    if (i < 0 || j < 0) return <String>[b];
    return _order.sublist(i < j ? i : j, (i < j ? j : i) + 1);
  }
}
