import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// Fails with the reason when this run is not on a Flutter that carries the
/// framework fix for the OverlayPortal graft (flutter/flutter#193372, 3.50.3),
/// because the commits below then fail one by one for the same reason.
///
/// A stale `.dart_tool/package_config.json` is enough to run this suite against
/// the previous SDK, so the version is checked instead of assumed. An
/// unreadable version (no FLUTTER_ROOT) is not treated as a failure.
void requireFrameworkWithAccessibilityFix() {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return;
  final manifest = File('$root/bin/cache/flutter.version.json');
  if (!manifest.existsSync()) return;
  final Object? decoded = jsonDecode(manifest.readAsStringSync());
  if (decoded case {'frameworkVersion': final String raw}) {
    final parts = raw.split('.').map(int.tryParse).toList();
    if (parts.length < 2 || parts.any((part) => part == null)) return;
    final atLeast =
        parts[0]! > 3 ||
        (parts[0] == 3 && (parts.length > 1 ? parts[1]! > 50 : false)) ||
        (parts[0] == 3 &&
            parts.length > 1 &&
            parts[1] == 50 &&
            (parts.length > 2 ? parts[2]! >= 3 : false));
    if (!atLeast) {
      fail(
        'This suite requires Flutter 3.50.3 or newer: the pinned framework fix '
        'for the OverlayPortal semantics graft (flutter/flutter#193372) landed '
        'there. This run used $raw from $root, so every commit below would fail '
        'for that one reason. Run flutter pub get and flutter test with a '
        '3.50.3 SDK on PATH.',
      );
    }
  }
}

/// Test binding that records every semantics commit the framework sends and
/// checks it against the rules the desktop accessibility bridge enforces.
///
/// The macOS/Windows engine applies each commit to a `ui::AXTree`. A commit
/// that leaves a node unclaimed, lists a child that is neither sent nor
/// already in the tree, or moves a child without resending it is rejected,
/// and a rejected commit leaves the bridge holding freed nodes until the next
/// accessibility query crashes the app (flutter/flutter#196872). The macOS
/// bridge also aborts when a read-only or disabled text field's value changes
/// (flutter/flutter#196761). Neither engine crash can run under
/// `flutter test`; these checks pin the commit shapes that cause them.
class SemanticsCommitCheckBinding extends AutomatedTestWidgetsFlutterBinding {
  SemanticsCommitCheckBinding._();

  /// Initializes the binding; call first in `main()`.
  static SemanticsCommitCheckBinding ensureInitialized() {
    return _instance ??= SemanticsCommitCheckBinding._();
  }

  static SemanticsCommitCheckBinding? _instance;

  final SemanticsCommitLedger ledger = SemanticsCommitLedger();

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      _RecordingSemanticsUpdateBuilder(ledger);
}

/// One node as the framework serialized it.
typedef SemanticsCommitNode = ({
  String label,
  List<int> children,
  int traversalParent,
  String value,
  bool lockedTextField,
});

/// Mirror of the engine-side tree, replaying each semantics commit.
class SemanticsCommitLedger {
  final Map<int, List<int>> _children = <int, List<int>>{};
  final Map<int, String> _labels = <int, String>{};
  final Map<int, String> _values = <int, String>{};
  final List<String> _violations = <String>[];
  int _commits = 0;

  /// Rule breaks found since the last [reset], one line per break.
  List<String> get violations => List<String>.unmodifiable(_violations);

  /// Commits replayed since the last [reset].
  int get commits => _commits;

  /// Forgets the mirrored tree, like the fresh bridge the engine builds when
  /// semantics turn on: call right after \`ensureSemantics\`.
  void startSession() {
    _children.clear();
    _labels.clear();
    _values.clear();
    clearViolations();
  }

  /// Keeps the mirrored tree and drops the recorded violations.
  void clearViolations() {
    _violations.clear();
    _commits = 0;
  }

  /// Applies one commit as the engine would, recording any rule it breaks.
  void replay(Map<int, SemanticsCommitNode> update) {
    if (update.isEmpty) return;
    _commits++;
    final where = 'commit $_commits';
    final oldParent = <int, int>{
      for (final MapEntry(key: parent, value: kids) in _children.entries)
        for (final kid in kids) kid: parent,
    };
    // The bridge first detaches every moved child from its old parent, which
    // destroys the child's whole subtree, then rebuilds it from this commit.
    final base = Map<int, List<int>>.of(_children);
    void destroy(int id) {
      for (final kid in base.remove(id) ?? const <int>[]) {
        destroy(kid);
      }
    }

    for (final MapEntry(key: id, value: node) in update.entries) {
      for (final kid in node.children) {
        if (oldParent[kid] case final previous? when previous != id) {
          destroy(kid);
        }
      }
    }
    for (final MapEntry(key: id, value: node) in update.entries) {
      for (final kid in node.children) {
        if (kid == 0) {
          _violations.add('$where: ${_name(id, update)} claims the root');
        }
        final previous = oldParent[kid];
        if (previous != null && previous != id && !update.containsKey(kid)) {
          _violations.add(
            '$where: ${_name(kid, update)} moved from '
            '${_name(previous, update)} to ${_name(id, update)} '
            'without being sent',
          );
          continue;
        }
        if (!base.containsKey(kid) && !update.containsKey(kid)) {
          _violations.add(
            '$where: ${_name(id, update)} claims $kid, '
            'which is neither sent nor in the tree',
          );
        }
      }
    }
    for (final MapEntry(key: id, value: node) in update.entries) {
      final previous = _values[id];
      if (node.lockedTextField && previous != null && previous != node.value) {
        _violations.add(
          '$where: ${_name(id, update)} is a read-only or disabled text '
          'field whose value changed',
        );
      }
    }
    final next = <int, List<int>>{
      ...base,
      for (final MapEntry(key: id, value: node) in update.entries)
        id: node.children,
    };
    final claimedBy = <int, int>{};
    final reachable = <int>{};
    final pending = <int>[if (next.containsKey(0)) 0];
    while (pending.isNotEmpty) {
      final id = pending.removeLast();
      if (!reachable.add(id)) continue;
      for (final kid in next[id] ?? const <int>[]) {
        final other = claimedBy[kid];
        if (other != null && other != id) {
          _violations.add(
            '$where: ${_name(kid, update)} claimed by both '
            '${_name(other, update)} and ${_name(id, update)}',
          );
        }
        claimedBy[kid] = id;
        if (next.containsKey(kid)) pending.add(kid);
      }
    }
    for (final id in update.keys) {
      if (!reachable.contains(id)) {
        final graft = update[id]?.traversalParent ?? -1;
        _violations.add(
          '$where: ${_name(id, update)} is sent but unclaimed'
          '${graft >= 0 ? ' (traversal parent $graft)' : ''}',
        );
      }
    }
    _children
      ..clear()
      ..addAll(<int, List<int>>{
        for (final id in reachable) id: next[id] ?? const <int>[],
      });
    for (final MapEntry(key: id, value: node) in update.entries) {
      _labels[id] = node.label;
      _values[id] = node.value;
    }
    _labels.removeWhere((id, _) => !reachable.contains(id));
    _values.removeWhere((id, _) => !reachable.contains(id));
  }

  String _name(int id, Map<int, SemanticsCommitNode> update) {
    final label = update[id]?.label ?? _labels[id] ?? '';
    return label.isEmpty ? 'node $id' : 'node $id "$label"';
  }
}

class _RecordingSemanticsUpdateBuilder extends Fake
    implements ui.SemanticsUpdateBuilder {
  _RecordingSemanticsUpdateBuilder(this._ledger);

  final SemanticsCommitLedger _ledger;
  final ui.SemanticsUpdateBuilder _delegate = ui.SemanticsUpdateBuilder();
  final Map<int, SemanticsCommitNode> _nodes = <int, SemanticsCommitNode>{};

  @override
  void updateNode({
    required int id,
    required ui.SemanticsFlags flags,
    required int actions,
    required int maxValueLength,
    required int currentValueLength,
    required int textSelectionBase,
    required int textSelectionExtent,
    required int platformViewId,
    required int scrollChildren,
    required int scrollIndex,
    required int traversalParent,
    required double scrollPosition,
    required double scrollExtentMax,
    required double scrollExtentMin,
    required ui.Rect rect,
    required String identifier,
    required String label,
    required List<ui.StringAttribute> labelAttributes,
    required String value,
    required List<ui.StringAttribute> valueAttributes,
    required String increasedValue,
    required List<ui.StringAttribute> increasedValueAttributes,
    required String decreasedValue,
    required List<ui.StringAttribute> decreasedValueAttributes,
    required String hint,
    required List<ui.StringAttribute> hintAttributes,
    required String tooltip,
    required ui.TextDirection? textDirection,
    required Float64List transform,
    required Float64List hitTestTransform,
    required Int32List childrenInTraversalOrder,
    required Int32List childrenInHitTestOrder,
    required Int32List additionalActions,
    int headingLevel = 0,
    String linkUrl = '',
    ui.SemanticsRole role = ui.SemanticsRole.none,
    required List<String>? controlsNodes,
    ui.SemanticsValidationResult validationResult =
        ui.SemanticsValidationResult.none,
    ui.SemanticsHitTestBehavior hitTestBehavior =
        ui.SemanticsHitTestBehavior.defer,
    required ui.SemanticsInputType inputType,
    required ui.Locale? locale,
    required String minValue,
    required String maxValue,
  }) {
    _nodes[id] = (
      label: label,
      children: List<int>.of(childrenInTraversalOrder),
      traversalParent: traversalParent,
      value: value,
      lockedTextField:
          flags.isTextField &&
          (flags.isReadOnly || flags.isEnabled == ui.Tristate.isFalse),
    );
  }

  @override
  void updateCustomAction({
    required int id,
    String? label,
    String? hint,
    int overrideId = -1,
  }) {
    _delegate.updateCustomAction(
      id: id,
      label: label,
      hint: hint,
      overrideId: overrideId,
    );
  }

  @override
  ui.SemanticsUpdate build() {
    _ledger.replay(Map<int, SemanticsCommitNode>.of(_nodes));
    return _delegate.build();
  }
}
