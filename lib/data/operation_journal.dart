import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';

import 'index_writer.dart';
import 'library_database.dart';
import '../core/platform/path_utils.dart';

/// User actions the journal records. There is no delete: Trash and Restore
/// are the only removal paths, by design.
enum OpKind {
  rename,
  move,
  trash,
  restore,
  star,
  copy,

  /// `fileId` is the parent folder; after is `{newId, name}`.
  createFolder;

  /// Kinds that make a new item under a pre-generated `newId`.
  bool get makesItem => this == copy || this == createFolder;
}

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
/// star `{starred}`, copy after `{newId, name?, parent_id?}`, createFolder
/// after `{newId, name}` with `fileId` the parent (before unused for both).
/// Rename, move and trash also update a `folders` row with that id.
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

  /// Null for a row this build cannot read: a kind or state from a newer
  /// build, or a damaged payload. Launch skips it instead of failing on it
  /// every time.
  static OpRow? tryRead(Row r) {
    final Object? payload;
    try {
      payload = jsonDecode(r['payload'] as String? ?? '');
    } on FormatException {
      return null;
    }
    if ((r['id'], r['created_at'], r['kind'], r['state'], r['file_id'], payload)
        case (
          int _,
          int _,
          final String kind,
          final String state,
          String _,
          {'before': Map<String, dynamic> _, 'after': Map<String, dynamic> _},
        )
        when OpKind.values.asNameMap().containsKey(kind) &&
            OpState.values.any((v) => v.db == state)) {
      return OpRow._(r);
    }
    return null;
  }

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

  /// The id the copy or new folder gets on Drive (pre-generated, so replay is
  /// idempotent).
  String? get newId => after['newId'] as String?;

  /// Descendants a folder trash or restore flipped with it, fixed on first
  /// apply; null until then.
  List<String>? get cascade => (_payload['cascade'] as List?)?.cast<String>();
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

  T _tx<T>(T Function() body) =>
      withSqliteBusyRetry(() => inImmediateTransaction(db, body));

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
    if (o.kind.makesItem) {
      if (o.after['newId'] is! String) {
        throw ArgumentError('${o.kind.name} needs after.newId');
      }
      if (o.kind == OpKind.createFolder && o.after['name'] is! String) {
        throw ArgumentError('createFolder needs after.name');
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
    OpKind.copy || OpKind.createFolder => {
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

  /// [get], or null for an id this journal does not hold.
  OpRow? getOrNull(int id) {
    final rows = db.select('SELECT * FROM operations WHERE id = ?', [id]);
    return rows.isEmpty ? null : OpRow._(rows.single);
  }

  /// Pending and applied ops, oldest first; only ids up to [upTo] if given.
  List<OpRow> unfinished({int? upTo}) => [
    for (final r in db.select(
      'SELECT * FROM operations WHERE state IN (?, ?) AND id <= COALESCE(?, id) ORDER BY id',
      [OpState.pending.db, OpState.appliedLocal.db, upTo],
    ))
      ?_readable(r),
  ];

  /// Every op belonging to [batchId], settled or not, oldest first.
  List<OpRow> batchOps(String batchId, {int? upTo}) => [
    for (final r in db.select(
      "SELECT * FROM operations WHERE json_extract(payload, '\$.batchId') = ? "
      'AND id <= COALESCE(?, id) ORDER BY id',
      [batchId, upTo],
    ))
      ?_readable(r),
  ];

  OpRow? _readable(Row r) {
    final op = OpRow.tryRead(r);
    if (op == null) {
      AppLogger.instance.warn(
        'OperationJournal',
        'Skipped unreadable operation ${r['id']} (kind ${r['kind']})',
      );
    }
    return op;
  }

  /// The newest op id, or 0 when there is none.
  int maxId() =>
      db
              .select('SELECT COALESCE(MAX(id), 0) FROM operations')
              .single
              .columnAt(0)
          as int;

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

  /// Restores `before` locally (for copy or createFolder, drops the new row
  /// from the index only, never from Drive).
  void revert(int id, String err) => _transition(
    id,
    {OpState.pending, OpState.appliedLocal},
    OpState.reverted,
    error: err,
    local: (op) {
      if (op.kind == OpKind.copy) {
        db.execute('DELETE FROM files WHERE id = ?', [op.newId]);
      } else if (op.kind == OpKind.createFolder) {
        db.execute('DELETE FROM folders WHERE id = ?', [op.newId]);
      } else {
        _setColumns(op.fileId, op.before);
        _setTrashed(op.cascade ?? const [], op.before['trashed']);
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
    if (op.kind == OpKind.createFolder) return _insertFolder(op);
    if (op.kind != OpKind.copy) {
      _setColumns(op.fileId, op.after);
      if (op.kind == OpKind.trash || op.kind == OpKind.restore) {
        _cascadeTrash(op);
      }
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

  /// Adds the new folder under its parent, placed the way sync places it.
  /// OR IGNORE: [complete] re-applies, and sync may have written it already.
  void _insertFolder(OpRow op) {
    final name = op.after['name'] as String;
    final parent = db.select(
      'SELECT rel_path, in_my_drive FROM folders WHERE id = ?',
      [op.fileId],
    );
    final (inMd, parentPath) = parent.isNotEmpty
        ? (
            parent.single['in_my_drive'] as int,
            (parent.single['rel_path'] as String?) ?? '',
          )
        : db.select("SELECT 1 FROM meta WHERE key = 'root_id' AND value = ?", [
            op.fileId,
          ]).isNotEmpty
        ? (1, '') // the root is never a folders row
        : (0, '');
    final seg = rcloneSanitizeName(name);
    final relPath = inMd == 0
        ? ''
        : parentPath.isEmpty
        ? seg
        : p.posix.join(parentPath, seg);
    db.execute(
      'INSERT OR IGNORE INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) '
      'VALUES (?, ?, ?, ?, ?, 0)',
      [op.newId, name, op.fileId, relPath, inMd],
    );
  }

  /// Live (or, for restore, trashed-with-it) items under a folder, walked by
  /// parent id: rel_path is not unique, as Drive allows same-named siblings.
  void _cascadeTrash(OpRow op) {
    var ids = op.cascade;
    if (ids == null) {
      ids = op.kind == OpKind.trash
          ? [
              for (final r in db.select(
                'WITH RECURSIVE sub(id) AS (SELECT ?1 UNION '
                'SELECT f.id FROM folders f JOIN sub ON f.parent_id = sub.id) '
                'SELECT id FROM folders '
                'WHERE id IN sub AND id <> ?1 AND trashed = 0 '
                'UNION ALL SELECT id FROM files '
                'WHERE parent_id IN sub AND trashed = 0',
                [op.fileId],
              ))
                r['id'] as String,
            ]
          // A restore brings back what the trash took (the undone op's, or
          // for a plain Restore the folder's latest trash); items trashed on
          // their own before it stay in the trash, as on Drive.
          : (op.undoOf != null
                    ? get(op.undoOf!).cascade
                    : _lastTrashCascade(op.fileId)) ??
                const [];
      db.execute(
        "UPDATE operations SET payload = json_set(payload, '\$.cascade', "
        'json(?)) WHERE id = ?',
        [jsonEncode(ids), op.id],
      );
    }
    _setTrashed(ids, op.after['trashed']);
  }

  List<String>? _lastTrashCascade(String fileId) {
    final v = db.select(
      "SELECT json_extract(payload, '\$.cascade') AS c FROM operations "
      'WHERE file_id = ? AND kind = ? AND state = ? ORDER BY id DESC LIMIT 1',
      [fileId, OpKind.trash.name, OpState.done.db],
    ).firstOrNull?['c'];
    return v is String ? (jsonDecode(v) as List).cast<String>() : null;
  }

  void _setTrashed(List<String> ids, Object? trashed) {
    if (ids.isEmpty) return;
    for (final table in ['files', 'folders', 'transient_artifacts']) {
      db.execute(
        'UPDATE $table SET trashed = ? '
        'WHERE id IN (SELECT value FROM json_each(?))',
        [_sql(trashed), jsonEncode(ids)],
      );
    }
  }

  static Object? _sql(Object? v) => v is bool ? (v ? 1 : 0) : v;

  static const _writable = {'name', 'parent_id', 'trashed', 'starred'};

  /// `folders` has no `starred`.
  static const _folderWritable = {'name', 'parent_id', 'trashed'};

  /// Writes [values] to the `files` or `folders` row with [fileId]; Drive ids
  /// are unique across both, so at most one row changes.
  void _setColumns(String fileId, Map<String, Object?> values) {
    for (final (table, writable) in [
      ('files', _writable),
      ('folders', _folderWritable),
    ]) {
      final cols = [
        for (final k in values.keys)
          if (writable.contains(k)) k,
      ];
      if (cols.isEmpty) continue;
      db.execute(
        'UPDATE $table SET ${cols.map((c) => '$c = ?').join(', ')} WHERE id = ?',
        [for (final c in cols) _sql(values[c]), fileId],
      );
    }
  }

  /// Whether a forward op newer than [opId] on [fileId] is still owed an undo.
  /// An inverse of [opId] must not jump ahead of it: the newer change would
  /// then be undone later, on top of an item the inverse has moved on.
  bool owesNewer(String fileId, int opId) => db.select(
    'SELECT 1 FROM operations o WHERE o.file_id = ? AND o.id > ? '
    "AND json_extract(o.payload, '\$.undoOf') IS NULL "
    'AND o.state IN (?, ?) '
    'AND NOT EXISTS (SELECT 1 FROM operations u '
    "  WHERE json_extract(u.payload, '\$.undoOf') = o.id "
    "  AND u.state NOT IN ('failed', 'reverted')) LIMIT 1",
    [fileId, opId, OpState.appliedLocal.db, OpState.done.db],
  ).isNotEmpty;

  /// Records the inverses of [batchId]'s applied or done ops, newest first,
  /// in one transaction, under batch `undo:<batchId>`. Ops already undone are
  /// skipped, and so is any op [keep] refuses. [earlier] batches of the same
  /// user action are undone with it. Returns the new op ids.
  List<int> undoBatch(
    String batchId, {
    List<String> earlier = const [],
    bool Function(int opId)? keep,
  }) => _tx(() {
    final ids = <int>[];
    for (final r in _undoable([...earlier, batchId])) {
      final opId = r['id'];
      final rawUndo = r['undo_payload'];
      if (opId is! int || rawUndo is! String) continue;
      if (keep != null && !keep(opId)) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(rawUndo);
      } on FormatException catch (e) {
        AppLogger.instance.warn(
          'OperationJournal',
          'Skipping malformed undo_payload for op $opId',
          e,
        );
        continue;
      }
      if (decoded case {
        'kind': final String kind,
        'fileId': final String fileId,
        'before': final Map<Object?, Object?> before,
        'after': final Map<Object?, Object?> after,
      }) {
        final opKind = OpKind.values.asNameMap()[kind];
        if (opKind == null) continue;
        ids.add(
          _insert(
            (
              kind: opKind,
              fileId: fileId,
              before: before.cast<String, Object?>(),
              after: after.cast<String, Object?>(),
            ),
            'undo:$batchId',
            opId,
          ),
        );
      }
    }
    return ids;
  });

  /// Whether [undoBatch] of [batchId] would record anything.
  bool canUndoBatch(String batchId) => _undoable([batchId]).isNotEmpty;

  /// Applied or done ops of [batchIds] with no live inverse, newest first.
  ResultSet _undoable(List<String> batchIds) => db.select(
    "SELECT o.id, o.undo_payload FROM operations o "
    "WHERE json_extract(o.payload, '\$.batchId') "
    'IN (SELECT value FROM json_each(?)) AND o.state IN (?, ?) '
    "AND NOT EXISTS (SELECT 1 FROM operations u "
    "  WHERE json_extract(u.payload, '\$.undoOf') = o.id "
    "  AND u.state NOT IN ('failed', 'reverted')) "
    'ORDER BY o.id DESC',
    [jsonEncode(batchIds), OpState.appliedLocal.db, OpState.done.db],
  );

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
  /// `requeued` and `replay` are for the caller to run again. [upTo] (taken
  /// from [maxId] at startup) leaves ops recorded since then alone. Then
  /// deletes settled ops finished more than 30 days ago.
  Future<RecoveryReport> recover(
    DriveItemProbe probe, {
    int? upTo,
    Duration replayWindow = const Duration(hours: 24),
  }) async {
    final report = RecoveryReport();
    for (final op in unfinished(upTo: upTo)) {
      void beforeCase() {
        if (op.state == OpState.pending) {
          report.requeued.add(op.id);
        } else if (_now() - op.createdAt <= replayWindow.inSeconds ||
            // A Replace's put-back: expiring it leaves the item in the Trash.
            op.after['restoreOf'] != null) {
          report.replay.add(op.id);
        } else {
          revert(op.id, 'expired');
          report.reverted.add(op.id);
        }
      }

      if (op.kind.makesItem) {
        if (await probe.get(op.newId!) != null) {
          complete(op.id);
          report.completed.add(op.id);
        } else if (await probe.get(op.fileId) == null) {
          fail(op.id, 'gone');
          report.gone.add(op.id);
        } else {
          beforeCase(); // not made yet: replay with the same newId
        }
        continue;
      }

      final remote = await probe.get(op.fileId);
      if (remote == null) {
        fail(op.id, 'gone');
        report.gone.add(op.id);
      } else if (matches(op, remote)) {
        // An empty-folder cleanup left unfinished while trashed on Drive may
        // have crashed before post-trash verification or compensating restore:
        // replay it through DriveApiClient instead of completing blindly.
        if (op.kind == OpKind.trash &&
            op.after['requireEmptyFolder'] == true &&
            remote.trashed) {
          if (op.state == OpState.pending) {
            report.requeued.add(op.id);
          } else {
            report.replay.add(op.id);
          }
        } else {
          complete(op.id);
          report.completed.add(op.id);
        }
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
    // Undo works on this session's batches only, so old settled ops are dead.
    withSqliteBusyRetry(
      () => db.execute(
        'DELETE FROM operations WHERE state IN (?, ?, ?) '
        'AND COALESCE(finished_at, created_at) < ? '
        // An unfinished undo still reads its original's cascade.
        "AND id NOT IN (SELECT json_extract(u.payload, '\$.undoOf') "
        'FROM operations u WHERE u.state NOT IN (?1, ?2, ?3) '
        "AND json_extract(u.payload, '\$.undoOf') IS NOT NULL) "
        // Keep settled ops that share a batch with an unfinished or recent op
        // (e.g. Replace rollback): recovery may have just settled it, and the
        // caller still finishes that batch.
        "AND (json_extract(payload, '\$.batchId') IS NULL "
        "OR json_extract(payload, '\$.batchId') NOT IN ("
        "SELECT json_extract(u.payload, '\$.batchId') FROM operations u "
        'WHERE (u.state NOT IN (?1, ?2, ?3) '
        'OR COALESCE(u.finished_at, u.created_at) >= ?4) '
        "AND json_extract(u.payload, '\$.batchId') IS NOT NULL))",
        [
          OpState.done.db,
          OpState.failed.db,
          OpState.reverted.db,
          _now() - const Duration(days: 30).inSeconds,
        ],
      ),
    );
    return report;
  }

  /// Whether Drive already shows [op]'s `after`. [state] is the probe of the
  /// op's target: `newId` for copy and createFolder (any state matches, it
  /// exists), `fileId` otherwise.
  static bool matches(OpRow op, DriveItemState state) =>
      op.kind.makesItem || _matches(op, state, op.after, op.before);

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
