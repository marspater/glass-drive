import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../core/tasks/task_models.dart';
import 'library_database.dart';

const _terminal = "('done', 'failed', 'cancelled')";

/// Persists persistent tasks in the schema-v2 `tasks` table. Writes happen
/// only on state changes and resume saves; progress stays in memory.
class TaskStore {
  TaskStore(this._db);

  final Database _db;

  /// Inserts [t] and returns its new row id.
  int insert(TaskRecord t) => withSqliteBusyRetry(() {
    _db.execute(
      'INSERT INTO tasks(kind, state, progress, payload, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        t.kind,
        t.state.name,
        t.progress,
        _payload(t),
        t.createdAt.millisecondsSinceEpoch,
        t.updatedAt?.millisecondsSinceEpoch,
      ],
    );
    return _db.lastInsertRowId;
  });

  void update(TaskRecord t) => withSqliteBusyRetry(
    () => _db.execute(
      'UPDATE tasks SET state = ?, progress = ?, payload = ?, updated_at = ? '
      'WHERE id = ?',
      [
        t.state.name,
        t.progress,
        _payload(t),
        t.updatedAt?.millisecondsSinceEpoch,
        t.id,
      ],
    ),
  );

  /// Updates [t] only if the stored row is still in [t.state] (a terminal
  /// state) and no newer than [t.updatedAt]. Prevents a delayed settled-task
  /// cleanup from overwriting a newer retry or state update.
  bool updateIfSettledNotNewer(TaskRecord t) => updateSettledSnapshot(
    id: t.id,
    state: t.state,
    progress: t.progress,
    payload: _payload(t),
    updatedAtMs: t.updatedAt?.millisecondsSinceEpoch,
  );

  /// Updates a terminal task snapshot only if the stored row is still in a
  /// terminal state matching [state] and no newer than [updatedAtMs].
  bool updateSettledSnapshot({
    required int id,
    required TaskState state,
    required double? progress,
    required String payload,
    required int? updatedAtMs,
  }) {
    if (!state.isTerminal) return false;
    return withSqliteBusyRetry(() {
      _db.execute(
        'UPDATE tasks SET state = ?, progress = ?, payload = ?, updated_at = ? '
        'WHERE id = ? AND state IN $_terminal AND state = ? '
        'AND (updated_at IS NULL OR (? IS NOT NULL AND updated_at <= ?))',
        [
          state.name,
          progress,
          payload,
          updatedAtMs,
          id,
          state.name,
          updatedAtMs,
          updatedAtMs,
        ],
      );
      return _db.updatedRows > 0;
    });
  }

  /// Encodes the JSON payload stored in `tasks.payload` for [t].
  static String encodePayload(TaskRecord t) => _payload(t);

  /// Non-terminal rows, oldest first.
  List<TaskRecord> loadLive() => _load(
    'SELECT * FROM tasks WHERE state NOT IN $_terminal ORDER BY id',
    const [],
  );

  /// Failed rows of [kind] (all kinds when null), newest first.
  List<TaskRecord> loadFailed({String? kind, int limit = 200}) => _load(
    "SELECT * FROM tasks WHERE state = 'failed'"
    "${kind == null ? '' : ' AND kind = ?'} "
    'ORDER BY COALESCE(updated_at, created_at) DESC, id DESC LIMIT ?',
    [?kind, limit],
  );

  /// Terminal rows, newest first.
  List<TaskRecord> history({int limit = 100}) => _load(
    'SELECT * FROM tasks WHERE state IN $_terminal '
    'ORDER BY COALESCE(updated_at, created_at) DESC, id DESC LIMIT ?',
    [limit],
  );

  /// Drops terminal rows older than [maxAge] and all but the newest [keep].
  void prune(
    DateTime now, {
    Duration maxAge = const Duration(days: 30),
    int keep = 1000,
  }) => withSqliteBusyRetry(() {
    _db.execute(
      'DELETE FROM tasks WHERE state IN $_terminal '
      'AND COALESCE(updated_at, created_at) < ?',
      [now.subtract(maxAge).millisecondsSinceEpoch],
    );
    _db.execute(
      'DELETE FROM tasks WHERE state IN $_terminal AND id NOT IN ('
      'SELECT id FROM tasks WHERE state IN $_terminal '
      'ORDER BY COALESCE(updated_at, created_at) DESC, id DESC LIMIT ?)',
      [keep],
    );
  });

  /// Deletes terminal rows of [kind] (all kinds when null) except ids in [keep].
  void clearHistory({String? kind, Iterable<int> keep = const []}) {
    final ids = keep.toList();
    withSqliteBusyRetry(
      () => _db.execute(
        'DELETE FROM tasks WHERE state IN $_terminal'
        '${kind == null ? '' : ' AND kind = ?'}'
        '${ids.isEmpty ? '' : ' AND id NOT IN (${List.filled(ids.length, '?').join(',')})'}',
        [?kind, ...ids],
      ),
    );
  }

  void clearFinished() => withSqliteBusyRetry(
    () => _db.execute('DELETE FROM tasks WHERE state IN $_terminal'),
  );

  static String _payload(TaskRecord t) => jsonEncode({
    'cls': t.cls.name,
    'priority': t.priority,
    'key': t.key,
    'attempts': t.attempts,
    'notBefore': t.notBefore?.millisecondsSinceEpoch,
    'error': t.error,
    if (!t.canRetry) 'canRetry': false,
    'args': t.args,
    'rc': t.resume,
  });

  List<TaskRecord> _load(String sql, List<Object?> params) => [
    for (final r in withSqliteBusyRetry(() => _db.select(sql, params)))
      ?_decode(r),
  ];

  /// Null for a row this app version cannot read; it is skipped, not fatal.
  static TaskRecord? _decode(Row r) {
    final state = TaskState.values.asNameMap()[r['state']];
    final Object? decoded;
    try {
      decoded = jsonDecode(r['payload'] as String? ?? '{}');
    } on FormatException {
      return null;
    }
    final id = r['id'];
    final kind = r['kind'];
    final createdAt = r['created_at'];
    if (state == null ||
        decoded is! Map<String, Object?> ||
        id is! int ||
        kind is! String ||
        createdAt is! int) {
      return null;
    }
    final p = decoded;
    final cls = TaskClass.values.asNameMap()[p['cls']];
    final key = p['key'];
    if (cls == null || key is! String) return null;
    final notBefore = p['notBefore'];
    final updated = r['updated_at'];
    return TaskRecord(
        kind: kind,
        key: key,
        cls: cls,
        createdAt: DateTime.fromMillisecondsSinceEpoch(createdAt),
        updatedAt: updated is int
            ? DateTime.fromMillisecondsSinceEpoch(updated)
            : null,
        priority: p['priority'] is int ? p['priority'] as int : 0,
        args:
            (p['args'] is Map ? p['args'] as Map : null)
                ?.cast<String, Object?>() ??
            const {},
        state: state,
        attempts: p['attempts'] is int ? p['attempts'] as int : 0,
        notBefore: notBefore is int
            ? DateTime.fromMillisecondsSinceEpoch(notBefore)
            : null,
        error: p['error'] is String ? p['error'] as String : null,
        resume:
            (p['rc'] is Map ? p['rc'] as Map : null)?.cast<String, Object?>() ??
            const {},
        progress: (r['progress'] is num
            ? (r['progress'] as num).toDouble()
            : null),
      )
      ..id = id
      ..canRetry = p['canRetry'] is bool ? p['canRetry'] as bool : true;
  }
}
