import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'index_writer.dart';
import 'library_database.dart';

/// User actions the journal records. There is no delete: Trash and Restore
/// are the only removal paths, by design.
enum OpKind { rename, move, trash, restore, star, copy }

enum OpState {
  pending('pending'),
  appliedLocal('applied_local'),
  done('done'),
  failed('failed'),
  reverted('reverted');

  const OpState(this.db);

  /// The value stored in `operations.state`.
  final String db;

  static OpState parse(String s) => values.firstWhere((v) => v.db == s);
}

/// One op to record. `before`/`after` hold `files` columns for the kind:
/// rename `{name}`, move `{parent_id}`, trash/restore `{trashed}`,
/// star `{starred}`, copy after `{newId, name?, parent_id?}` (before unused).
typedef OpSpec = ({
  OpKind kind,
  String fileId,
  Map<String, Object?> before,
  Map<String, Object?> after,
});

class OpRow {
  OpRow._(Row r)
    : id = r['id'] as int,
      kind = OpKind.values.byName(r['kind'] as String),
      fileId = r['file_id'] as String,
      state = OpState.parse(r['state'] as String),
      error = r['error'] as String?,
      createdAt = r['created_at'] as int,
      _payload = jsonDecode(r['payload'] as String) as Map<String, dynamic>;

  final int id;
  final OpKind kind;
  final String fileId;
  final OpState state;
  final String? error;

  /// Epoch seconds.
  final int createdAt;
  final Map<String, dynamic> _payload;

  Map<String, Object?> get before => (_payload['before'] as Map).cast();
  Map<String, Object?> get after => (_payload['after'] as Map).cast();
  String? get batchId => _payload['batchId'] as String?;
  int? get undoOf => _payload['undoOf'] as int?;

  /// The id the copy will get on Drive (pre-generated, so replay is idempotent).
  String? get newId => after['newId'] as String?;
}

/// What Drive says about a file now. Phase 4 supplies the real probe.
class DriveItemState {
  const DriveItemState({
    required this.name,
    required this.parents,
    required this.trashed,
    required this.starred,
  });

  final String name;
  final List<String> parents;
  final bool trashed;
  final bool starred;
}

abstract interface class DriveItemProbe {
  /// Null means 404.
  Future<DriveItemState?> get(String fileId);
}

/// Performs the Drive call for [op]; Phase 4 supplies the real client.
typedef DriveOpExecutor = Future<void> Function(OpRow op);

/// Thrown by a [DriveOpExecutor]. Retryable leaves the op `applied_local`.
class OpExecutionError implements Exception {
  OpExecutionError(this.message, {required this.retryable});
  final String message;
  final bool retryable;
  @override
  String toString() => 'OpExecutionError($message, retryable: $retryable)';
}

class RecoveryReport {
  /// Drive already matched `after`; marked done.
  final List<int> completed = [];

  /// Pending ops Drive has not seen; run them again.
  final List<int> requeued = [];

  /// Applied ops inside the replay window; run the Drive call again.
  final List<int> replay = [];

  /// Applied ops outside the window; local row restored to `before`.
  final List<int> reverted = [];

  /// Failed with 'conflict' (local row refreshed from Drive) or 'gone' (404).
  final List<int> conflicts = [];
  final List<int> gone = [];
}

const _fieldOf = {
  OpKind.rename: 'name',
  OpKind.move: 'parent_id',
  OpKind.trash: 'trashed',
  OpKind.restore: 'trashed',
  OpKind.star: 'starred',
};

/// Journal of user file operations in the `operations` table. Local changes
/// go to `files`; the Drive call runs elsewhere (see [execute]).
class OperationJournal {
  OperationJournal(this.db);

  final Database db;

  int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  T _tx<T>(T Function() body) => withSqliteBusyRetry(() {
    db.execute('BEGIN IMMEDIATE;');
    try {
      final r = body();
      db.execute('COMMIT;');
      return r;
    } catch (_) {
      db.execute('ROLLBACK;');
      rethrow;
    }
  });

  /// Records one pending op and its inverse.
  int record(
    OpKind kind,
    String fileId, {
    required Map<String, Object?> before,
    required Map<String, Object?> after,
    String? batchId,
    int? undoOf,
  }) => _tx(
    () => _insert(
      (kind: kind, fileId: fileId, before: before, after: after),
      batchId,
      undoOf,
    ),
  );

  /// Records all [ops] in one transaction; all or none are written.
  List<int> recordBatch(String batchId, List<OpSpec> ops) =>
      _tx(() => [for (final o in ops) _insert(o, batchId, null)]);

  int _insert(OpSpec o, String? batchId, int? undoOf) {
    final field = _fieldOf[o.kind];
    if (o.kind == OpKind.copy) {
      if (o.after['newId'] is! String) {
        throw ArgumentError('copy needs after.newId');
      }
    } else if (!o.before.containsKey(field) || !o.after.containsKey(field)) {
      throw ArgumentError('${o.kind.name} needs before/after.$field');
    }
    db.execute(
      'INSERT INTO operations(created_at, kind, file_id, payload, undo_payload, state) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        _now(),
        o.kind.name,
        o.fileId,
        jsonEncode({
          'before': o.before,
          'after': o.after,
          'batchId': ?batchId,
          'undoOf': ?undoOf,
        }),
        jsonEncode(_inverse(o)),
        OpState.pending.db,
      ],
    );
    return db.lastInsertRowId;
  }

  static Map<String, Object?> _inverse(OpSpec o) => switch (o.kind) {
    OpKind.copy => {
      'kind': OpKind.trash.name,
      'fileId': o.after['newId'],
      'before': {'trashed': 0},
      'after': {'trashed': 1},
    },
    OpKind.trash || OpKind.restore => {
      'kind': (o.kind == OpKind.trash ? OpKind.restore : OpKind.trash).name,
      'fileId': o.fileId,
      'before': o.after,
      'after': o.before,
    },
    _ => {
      'kind': o.kind.name,
      'fileId': o.fileId,
      'before': o.after,
      'after': o.before,
    },
  };

  OpRow get(int id) =>
      OpRow._(db.select('SELECT * FROM operations WHERE id = ?', [id]).single);

  /// Pending and applied ops, oldest first.
  List<OpRow> unfinished() => [
    for (final r in db.select(
      'SELECT * FROM operations WHERE state IN (?, ?) ORDER BY id',
      [OpState.pending.db, OpState.appliedLocal.db],
    ))
      OpRow._(r),
  ];

  /// Moves [id] from one of [from] to [to] and runs [local] in the same
  /// transaction. Throws [StateError] on an illegal transition.
  void _transition(
    int id,
    Set<OpState> from,
    OpState to, {
    String? error,
    void Function(OpRow op)? local,
  }) => _tx(() {
    final op = get(id);
    if (!from.contains(op.state)) {
      throw StateError('op $id is ${op.state.name}, cannot become ${to.name}');
    }
    local?.call(op);
    final terminal = to != OpState.appliedLocal;
    db.execute(
      'UPDATE operations SET state = ?, error = ?, finished_at = ? WHERE id = ?',
      [to.db, error, terminal ? _now() : null, id],
    );
  });

  void applyLocal(int id) => _transition(
    id,
    {OpState.pending},
    OpState.appliedLocal,
    local: _applyAfter,
  );

  /// Marks done and re-applies `after`, undoing any sync clobber meanwhile.
  void complete(int id) => _transition(
    id,
    {OpState.pending, OpState.appliedLocal},
    OpState.done,
    local: _applyAfter,
  );

  /// Restores `before` locally (for copy, drops the local copy row).
  void revert(int id, String err) => _transition(
    id,
    {OpState.pending, OpState.appliedLocal},
    OpState.reverted,
    error: err,
    local: (op) {
      if (op.kind == OpKind.copy) {
        db.execute('DELETE FROM files WHERE id = ?', [op.newId]);
      } else {
        _setColumns(op.fileId, op.before);
      }
    },
  );

  /// Marks failed without touching the local row.
  void fail(int id, String err) => _transition(
    id,
    {OpState.pending, OpState.appliedLocal},
    OpState.failed,
    error: err,
  );

  void _applyAfter(OpRow op) {
    if (op.kind != OpKind.copy) {
      _setColumns(op.fileId, op.after);
      return;
    }
    // A fresh copy is neither starred nor trashed, whatever the source is.
    final a = {'starred': 0, 'trashed': 0, ...op.after};
    final cols = fileColumnDefaults.keys.toList();
    final overridden = [
      for (final c in cols)
        if (a.containsKey(c)) c,
    ];
    db.execute(
      'INSERT OR IGNORE INTO files(id, ${cols.join(', ')}) '
      'SELECT ?, ${[for (final c in cols) a.containsKey(c) ? '?' : c].join(', ')} '
      'FROM files WHERE id = ?',
      [op.newId, for (final c in overridden) _sql(a[c]), op.fileId],
    );
  }

  static Object? _sql(Object? v) => v is bool ? (v ? 1 : 0) : v;

  static const _writable = {'name', 'parent_id', 'trashed', 'starred'};

  void _setColumns(String fileId, Map<String, Object?> values) {
    final cols = [
      for (final k in values.keys)
        if (_writable.contains(k)) k,
    ];
    if (cols.isEmpty) return;
    db.execute(
      'UPDATE files SET ${cols.map((c) => '$c = ?').join(', ')} WHERE id = ?',
      [for (final c in cols) _sql(values[c]), fileId],
    );
  }

  /// Records the inverses of [batchId]'s applied or done ops, newest first,
  /// in one transaction, under batch `undo:<batchId>`. Ops already undone are
  /// skipped. Returns the new op ids.
  List<int> undoBatch(String batchId) => _tx(() {
    final rows = db.select(
      "SELECT o.id, o.undo_payload FROM operations o "
      "WHERE json_extract(o.payload, '\$.batchId') = ? AND o.state IN (?, ?) "
      "AND NOT EXISTS (SELECT 1 FROM operations u "
      "  WHERE json_extract(u.payload, '\$.undoOf') = o.id "
      "  AND u.state NOT IN ('failed', 'reverted')) "
      'ORDER BY o.id DESC',
      [batchId, OpState.appliedLocal.db, OpState.done.db],
    );
    return [
      for (final r in rows)
        if (jsonDecode(r['undo_payload'] as String) as Map<String, dynamic>
            case final u)
          _insert(
            (
              kind: OpKind.values.byName(u['kind'] as String),
              fileId: u['fileId'] as String,
              before: (u['before'] as Map).cast(),
              after: (u['after'] as Map).cast(),
            ),
            'undo:$batchId',
            r['id'] as int,
          ),
    ];
  });

  /// Runs [op]: applies locally if pending, calls Drive, then completes, or
  /// reverts on a non-retryable [OpExecutionError]. A retryable error (or any
  /// other exception, rethrown) leaves it `applied_local` for [recover].
  Future<OpState> execute(int id, DriveOpExecutor call) async {
    final state = get(id).state;
    if (state != OpState.pending && state != OpState.appliedLocal) return state;
    if (state == OpState.pending) applyLocal(id);
    try {
      await call(get(id));
    } on OpExecutionError catch (e) {
      if (e.retryable) return OpState.appliedLocal;
      revert(id, e.message);
      return OpState.reverted;
    }
    complete(id);
    return OpState.done;
  }

  /// Reconciles unfinished ops with Drive after a launch or crash. Compares
  /// only the kind's field. Does not call Drive's write side: ids in
  /// `requeued` and `replay` are for the caller to run again.
  Future<RecoveryReport> recover(
    DriveItemProbe probe, {
    Duration replayWindow = const Duration(hours: 24),
  }) async {
    final report = RecoveryReport();
    for (final op in unfinished()) {
      void beforeCase() {
        if (op.state == OpState.pending) {
          report.requeued.add(op.id);
        } else if (_now() - op.createdAt <= replayWindow.inSeconds) {
          report.replay.add(op.id);
        } else {
          revert(op.id, 'expired');
          report.reverted.add(op.id);
        }
      }

      if (op.kind == OpKind.copy) {
        if (await probe.get(op.newId!) != null) {
          complete(op.id);
          report.completed.add(op.id);
        } else if (await probe.get(op.fileId) == null) {
          fail(op.id, 'gone');
          report.gone.add(op.id);
        } else {
          beforeCase(); // copy not made yet: replay with the same newId
        }
        continue;
      }

      final remote = await probe.get(op.fileId);
      if (remote == null) {
        fail(op.id, 'gone');
        report.gone.add(op.id);
      } else if (_matches(op, remote, op.after, op.before)) {
        complete(op.id);
        report.completed.add(op.id);
      } else if (_matches(op, remote, op.before, op.after)) {
        beforeCase();
      } else {
        _transition(
          op.id,
          {OpState.pending, OpState.appliedLocal},
          OpState.failed,
          error: 'conflict',
          local: (_) => _setColumns(op.fileId, {
            'name': remote.name,
            if (remote.parents.isNotEmpty) 'parent_id': remote.parents.first,
            'trashed': remote.trashed,
            'starred': remote.starred,
          }),
        );
        report.conflicts.add(op.id);
      }
    }
    return report;
  }

  /// Whether [remote] shows [want] (and, for move, not [other]'s parent).
  static bool _matches(
    OpRow op,
    DriveItemState remote,
    Map<String, Object?> want,
    Map<String, Object?> other,
  ) {
    final field = _fieldOf[op.kind]!;
    final v = _sql(want[field]);
    return switch (field) {
      'name' => remote.name == v,
      'parent_id' =>
        remote.parents.contains(v) &&
            !remote.parents.contains(other['parent_id']),
      'trashed' => (remote.trashed ? 1 : 0) == v,
      _ => (remote.starred ? 1 : 0) == v,
    };
  }
}
