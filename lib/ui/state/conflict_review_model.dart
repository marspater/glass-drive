import 'package:flutter/foundation.dart';

import '../../data/file_operations_service.dart';

/// A visible row of the review and its current answer.
class const ConflictReviewRow({
  required final NameConflict conflict,
  required final int depth,
  required final ConflictAction action,
});

/// The answers of a conflict review, starting from the safe default of each.
class ConflictReviewModel(final List<NameConflict> _roots)
    extends ChangeNotifier {
  this {
    _rows = _visible();
  }

  final _choices = <String, ConflictAction>{};

  late List<ConflictReviewRow> _rows;
  List<ConflictReviewRow> get rows => _rows;

  /// Answers for the visible rows, by [NameConflict.id].
  Map<String, ConflictAction> get answers => {
    for (final row in _rows) row.conflict.id: row.action,
  };

  static List<ConflictAction> choicesFor(NameConflict c) => [
    if (c.canMerge) ConflictAction.merge,
    if (c.canResumePartial) ConflictAction.resume,
    ConflictAction.keepBoth,
    if (!c.isReadOnlyDestination) ConflictAction.replace,
    ConflictAction.skip,
  ];

  static ConflictAction _defaultFor(NameConflict c) => switch (c) {
    NameConflict(isIdentical: true) => ConflictAction.skip,
    NameConflict(canResumePartial: true) => ConflictAction.resume,
    NameConflict(canMerge: true) => ConflictAction.merge,
    _ => ConflictAction.keepBoth,
  };

  void choose(NameConflict c, ConflictAction action) {
    _choices[c.id] = action;
    _refresh();
  }

  /// Answers every file [rule] can decide, at any depth. Folders and
  /// undecided files keep their answer.
  void applyRule(ConflictBulkRule rule) {
    void visit(List<NameConflict> conflicts) {
      for (final c in conflicts) {
        final action = resolveConflictWithBulkRule(rule, c)?.action;
        if (action != null && choicesFor(c).contains(action)) {
          _choices[c.id] = action;
        }
        visit(c.children);
      }
    }

    visit(_roots);
    _refresh();
  }

  void _refresh() {
    _rows = _visible();
    notifyListeners();
  }

  /// What is inside a folder that will not merge has no conflict to answer, so
  /// it leaves the list. Its choices return if Merge is picked again.
  List<ConflictReviewRow> _visible() {
    final rows = <ConflictReviewRow>[];
    void visit(List<NameConflict> conflicts, int depth) {
      for (final c in conflicts) {
        final action = _choices[c.id] ?? _defaultFor(c);
        rows.add(ConflictReviewRow(conflict: c, depth: depth, action: action));
        if (action == ConflictAction.merge) visit(c.children, depth + 1);
      }
    }

    visit(_roots, 0);
    return List.unmodifiable(rows);
  }
}
