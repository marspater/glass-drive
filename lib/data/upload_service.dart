import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/tasks/task_models.dart';
import 'index_writer.dart';
import 'library_database.dart' show withSqliteBusyRetry;
import '../core/platform/rclone_rc_client.dart';
import 'task_centre.dart';
import 'transfer_runner.dart';

// Upload-prefixed so they never clash with file_operations_service.dart's
// conflict types; the controller maps one onto the other.
enum UploadConflictAction { keepBoth, replace, skip }

typedef UploadConflictChoice = ({UploadConflictAction action, bool applyToAll});

/// What `trashExisting` throws when the trash certainly never reached Drive,
/// so a replace may drop that id from its recovery record. Any other error
/// may follow a trash that landed, and keeps the id restorable.
class ReplaceTrashNotStarted implements Exception {
  const ReplaceTrashNotStarted(this.cause);
  final Object cause;

  @override
  String toString() => 'Move to Trash not started: $cause';
}

class UploadConflict {
  const UploadConflict({
    required this.name,
    required this.existingId,
    required this.existingIsFolder,
    required this.incomingIsFolder,
    required this.remaining,
  });

  final String name;
  final String existingId;
  final bool existingIsFolder;
  final bool incomingIsFolder;

  /// Items after this one that may still conflict.
  final int remaining;
}

/// null cancels the whole upload.
typedef UploadConflictResolver = Future<UploadConflictChoice?> Function(
  UploadConflict c,
);

/// An upload shown in its destination folder before the synced row exists
/// (rclone returns no file id).
class UploadPlaceholder {
  UploadPlaceholder._(TaskRecord t)
    : taskId = t.id,
      name = t.args['name']! as String,
      destFolderId = t.args['destFolderId']! as String,
      isFolder = t.args['op'] == 'uploadFolder',
      size = (t.args['size'] as int?) ?? 0,
      state = t.state,
      progress = t.progress;

  final int taskId;
  final String name;
  final String destFolderId;
  final bool isFolder;
  final int size;
  final TaskState state;
  final double? progress;
}

/// Plans uploads into a Drive folder (conflicts, refusals), queues them on
/// the `upload` runner, queues folder downloads, and refreshes the mount and
/// the index when an upload ends.
class UploadService {
  UploadService({
    required this._db,
    required this._tasks,
    required this._settings,
    required this._trashExisting,
    required this._kickSync,
    this._restoreExisting,
    this._onMessage,
    this._rc,
    DateTime Function()? now,
    TimerFactory? timer,
  }) : _now = now ?? DateTime.now,
       _timer = timer ?? Timer.new {
    _retainLegacyReplacements();
    _tasks.addListener(_onTasks);
    _onTasks();
  }

  static const _pendingMetaKey = 'upload_replace_pending';

  final Database _db;
  final TaskCentre _tasks;
  final RcloneBackendSettings Function() _settings;
  final Future<void> Function(String existingId) _trashExisting;
  final Future<void> Function(List<String> ids)? _restoreExisting;
  final void Function(String message)? _onMessage;
  final Future<bool> Function() _kickSync;
  final RcloneRcClient? _rc;
  final DateTime Function() _now;
  final TimerFactory _timer;

  // done and cancelled tasks leave `live` at once: hold the records.
  final _watched = <int, TaskRecord>{};
  // Finished uploads whose synced row has not landed yet.
  final _landing = <int, (TaskRecord, DateTime)>{};
  Future<void>? _restoring;
  Timer? _restoreRetryTimer;
  var _restoreRetryStep = 0;
  var _txSeq = 0;
  final _planningTxIds = <String>{};
  bool _planLocked = false;
  final Queue<Completer<void>> _planWaiters = Queue<Completer<void>>();
  var _disposed = false;

  Future<T> _serializePlan<T>(
    T disposedValue,
    Future<T> Function() action,
  ) async {
    while (_planLocked && !_disposed) {
      final waiter = Completer<void>();
      _planWaiters.addLast(waiter);
      await waiter.future;
    }
    if (_disposed) return disposedValue;
    _planLocked = true;
    try {
      return await action();
    } finally {
      _planLocked = false;
      if (_planWaiters.isNotEmpty) {
        _planWaiters.removeFirst().complete();
      }
    }
  }

  // Older releases kept the originals only in task args. Retain recovery
  // state before restore() can settle a job that finished while closed.
  void _retainLegacyReplacements() {
    final pending = _loadPending();
    var changed = false;
    final rows = withSqliteBusyRetry(
      () => _db.select(
        "SELECT id, payload FROM tasks WHERE kind = ? "
        "AND state NOT IN ('done', 'failed', 'cancelled')",
        [TransferRunner.uploadKind],
      ),
    );
    for (final row in rows) {
      final Object? payload;
      try {
        payload = jsonDecode(row['payload'] as String? ?? '{}');
      } on FormatException {
        continue;
      }
      if (payload is! Map) continue;
      final args = payload['args'];
      if (args is! Map || args['replacementTxId'] != null) continue;
      final ids = args['replaced'];
      if (ids is! List || ids.isEmpty) continue;
      final taskKey = payload['key'];
      final existing = pending
          .where(
            (e) =>
                e['taskId'] == row['id'] ||
                // A missing key matches nothing: null == null merged records.
                (taskKey != null && e['taskKey'] == taskKey),
          )
          .firstOrNull;
      if (existing != null) {
        existing['taskId'] = row['id'];
      } else {
        pending.add({
          'txId': 'legacy_upload_${row['id']}',
          'taskId': row['id'],
          'taskKey': taskKey,
          'destFolderId': args['destFolderId'],
          'name': args['name'],
          'ids': ids,
          'phase': 'uploading',
        });
      }
      changed = true;
    }
    if (changed) _savePending(pending);
  }

  /// Ids awaiting restoration from Trash after a crashed or failed replace.
  List<String> get pendingRestorationIds => [
    for (final entry in _loadPending())
      if (entry['phase'] == 'restore_needed')
        for (final id in (entry['ids'] as List<Object?>? ?? const []))
          if (id is String) id,
  ];

  String get _rootId =>
      _db
              .select("SELECT value FROM meta WHERE key = 'root_id'")
              .firstOrNull?['value']
          as String? ??
      'root';

  /// Why uploads into [destFolderId] are refused, or null when allowed.
  String? refusal(String destFolderId) {
    if (_settings().readOnly) return 'The drive is mounted read-only';
    if (destFolderId == _rootId) return null;
    final row = _db.select(
      'SELECT in_my_drive, trashed FROM folders WHERE id = ?',
      [destFolderId],
    ).firstOrNull;
    if (row == null) return 'The folder is not in the library';
    if (row['in_my_drive'] != 1) return 'Uploads go to folders in My Drive';
    if (row['trashed'] == 1) return 'The folder is in the Trash';
    return null;
  }

  /// Resolves name conflicts in [destFolderId] (case-insensitive, against the
  /// index, in-flight uploads and earlier items of this batch), trashes what
  /// "replace" answers name, and queues one upload task per kept item.
  /// Returns [] when the resolver cancels; throws [StateError] when uploads
  /// into the folder are refused. With [moveSources], each source goes to the
  /// Trash once its upload is verified.
  Future<List<TaskRecord>> plan(
    List<String> localPaths,
    String destFolderId,
    UploadConflictResolver resolver, {
    bool moveSources = false,
  }) => _serializePlan<List<TaskRecord>>(const <TaskRecord>[], () async {
    final refused = refusal(destFolderId);
    if (refused != null) throw StateError(refused);
    final destRel = destFolderId == _rootId
        ? ''
        : (_db.select('SELECT rel_path FROM folders WHERE id = ?', [
                    destFolderId,
                  ]).first['rel_path']
                  as String? ??
              '');
    final existing = <String, (String id, bool isFolder)>{
      for (final r in _db.select(
        'SELECT id, name, 0 AS d FROM files WHERE parent_id = ? AND trashed = 0 '
        'UNION ALL '
        'SELECT id, name, 1 FROM folders WHERE parent_id = ? AND trashed = 0',
        [destFolderId, destFolderId],
      ))
        (r['name'] as String).toLowerCase(): (r['id'] as String, r['d'] == 1),
    };
    // Drive allows several items of one name: Replace must clear them all.
    final idsByName = <String, List<String>>{};
    for (final r in _db.select(
      'SELECT id, name FROM files WHERE parent_id = ? AND trashed = 0 '
      'UNION ALL '
      'SELECT id, name FROM folders WHERE parent_id = ? AND trashed = 0',
      [destFolderId, destFolderId],
    )) {
      (idsByName[(r['name'] as String).toLowerCase()] ??= []).add(
        r['id'] as String,
      );
    }
    final claimed = {
      for (final u in placeholders(destFolderId)) u.name.toLowerCase(),
    };
    bool taken(String c) =>
        existing.containsKey(c.toLowerCase()) ||
        claimed.contains(c.toLowerCase());

    final planned = <(String src, String name, FileStat st)>[];
    // Upload name (lowercased) -> ids Replace moves to Trash for it.
    final toTrash = <String, List<String>>{};
    UploadConflictChoice? forAll;
    for (var i = 0; i < localPaths.length; i++) {
      final src = localPaths[i];
      final st = FileStat.statSync(src);
      if (st.type == FileSystemEntityType.notFound) {
        _onMessage?.call(
          'Skipped “${p.basename(src)}” because the file was not found.',
        );
        continue;
      }
      final isFolder = st.type == FileSystemEntityType.directory;
      var name = p.basename(src);
      final hit = existing[name.toLowerCase()];
      if (hit != null && !claimed.contains(name.toLowerCase())) {
        final choice =
            forAll ??
            await resolver(
              UploadConflict(
                name: name,
                existingId: hit.$1,
                existingIsFolder: hit.$2,
                incomingIsFolder: isFolder,
                remaining: localPaths.length - i - 1,
              ),
            );
        if (_disposed || choice == null) return const [];
        if (choice.applyToAll) forAll = choice;
        switch (choice.action) {
          case UploadConflictAction.skip:
            continue;
          case UploadConflictAction.replace:
            toTrash[name.toLowerCase()] =
                idsByName[name.toLowerCase()] ?? [hit.$1];
            existing.remove(name.toLowerCase());
          case UploadConflictAction.keepBoth:
            name = freeName(name, taken);
        }
      } else if (taken(name)) {
        // Same name as an upload in flight or earlier in this batch.
        name = freeName(name, taken);
      }
      claimed.add(name.toLowerCase());
      planned.add((src, name, st));
    }
    if (planned.isEmpty || _disposed) return const [];

    // Persist every replacement transaction before trashing anything so a crash
    // between _trashExisting and _tasks.enqueue can still restore originals.
    final txIds = <String, String>{};
    if (toTrash.isNotEmpty) {
      final pending = _loadPending();
      final ts = _now().microsecondsSinceEpoch;
      for (final MapEntry(:key, :value) in toTrash.entries) {
        final txId = 'tx_${ts}_${_txSeq++}';
        txIds[key] = txId;
        pending.add(<String, Object?>{
          'txId': txId,
          'destFolderId': destFolderId,
          'name': key,
          'taskKey': 'upload:$destFolderId/$key',
          'ids': value,
          'originalIds': value,
          'phase': 'trashing',
        });
      }
      _savePending(pending);
      _planningTxIds.addAll(txIds.values);
    }

    try {
      final replaced = <String, List<String>>{};
      for (final MapEntry(:key, :value) in toTrash.entries) {
        for (final id in value) {
          try {
            await _trashExisting(id);
            (replaced[key] ??= []).add(id);
          } on ReplaceTrashNotStarted {
            // Nothing reached Drive. The upload's stat check then fails it
            // with "already exists", so it never leaves two items of one name.
          } catch (_) {
            // The trash may have landed (lost reply, failed settle): keep
            // the id so a failed upload restores it. Restoring an item that
            // is not in the Trash is a no-op.
            (replaced[key] ??= []).add(id);
          }
        }
      }

      // Remove any replacement tx whose items were never trashed, and narrow
      // partially trashed entries to IDs that may need restoration. Keep the
      // complete original set separately for identifying a landed upload.
      if (txIds.isNotEmpty) {
        final pending = _loadPending();
        var pendingChanged = false;
        final untrashedKeys = <String>[];
        for (final MapEntry(:key, value: txId) in txIds.entries) {
          final trashedIds = replaced[key];
          if (trashedIds == null || trashedIds.isEmpty) {
            pending.removeWhere((e) => e['txId'] == txId);
            untrashedKeys.add(key);
            pendingChanged = true;
          } else {
            for (final entry in pending) {
              if (entry['txId'] == txId) {
                entry['ids'] = trashedIds;
                pendingChanged = true;
              }
            }
          }
        }
        for (final k in untrashedKeys) {
          txIds.remove(k);
        }
        if (pendingChanged) _savePending(pending);
      }

      final s = _settings();
      final out = <TaskRecord>[];
      try {
        _tasks.batch(() {
          for (final (src, name, st) in planned) {
            final isFolder = st.type == FileSystemEntityType.directory;
            out.add(
              _tasks.enqueue(
                TransferRunner.uploadKind,
                key: 'upload:$destFolderId/${name.toLowerCase()}',
                cls: TaskClass.transfer,
                args: {
                  ...uploadArgs(
                    src: src,
                    name: name,
                    isFolder: isFolder,
                    destFolderId: destFolderId,
                    destRelPath: destRel,
                    settings: s,
                    size: isFolder || st.size < 0 ? 0 : st.size,
                    moveSource: moveSources,
                  ),
                  // In the args so a restart still knows what to put back.
                  'replaced': ?replaced[name.toLowerCase()],
                  'replacementTxId': ?txIds[name.toLowerCase()],
                },
              ),
            );
          }
        });
      } catch (_) {
        // Enqueue failed after trashing: convert the transactions to
        // restore_needed and schedule restoration so originals are not stranded.
        if (txIds.isNotEmpty) {
          final pending = _loadPending();
          for (final entry in pending) {
            if (txIds.containsValue(entry['txId'])) {
              entry['phase'] = 'restore_needed';
            }
          }
          _savePending(pending);
          unawaited(retryPendingRestorations());
        }
        rethrow;
      }

      if (txIds.isNotEmpty) {
        final pending = _loadPending();
        for (final entry in pending) {
          if (!txIds.containsValue(entry['txId'])) continue;
          final task = out
              .where((t) => t.args['replacementTxId'] == entry['txId'])
              .firstOrNull;
          if (task != null && entry['phase'] == 'trashing') {
            entry['phase'] = 'uploading';
            entry['taskId'] = task.id;
          }
        }
        _savePending(pending);
      }
      return out;
    } finally {
      _planningTxIds.removeAll(txIds.values);
    }
  });

  /// Queues a download of [folder] into the downloads folder.
  TaskRecord downloadFolder(SubfolderCard folder) => _tasks.enqueue(
    TransferRunner.kindName,
    key: 'download:${folder.id}',
    cls: TaskClass.transfer,
    args: downloadFolderArgs(folder, _settings()),
  );

  /// Uploads into [destFolderId] that are in flight, or finished but not yet
  /// in the index (dropped after 5 minutes if the sync never shows them).
  List<UploadPlaceholder> placeholders(String destFolderId) {
    final now = _now();
    _landing.removeWhere(
      (_, e) =>
          now.difference(e.$2) > const Duration(minutes: 5) ||
          _indexed(e.$1.args),
    );
    return [
      for (final t in [..._tasks.live, for (final e in _landing.values) e.$1])
        if (t.kind == TransferRunner.uploadKind &&
            t.args['destFolderId'] == destFolderId &&
            (!t.state.isTerminal || _landing.containsKey(t.id)))
          UploadPlaceholder._(t),
    ];
  }

  bool _indexed(Map<String, Object?> a) => _db.select(
    'SELECT 1 FROM files WHERE parent_id = ? AND lower(name) = lower(?) '
    'AND trashed = 0 UNION ALL '
    'SELECT 1 FROM folders WHERE parent_id = ? AND lower(name) = lower(?) '
    'AND trashed = 0 LIMIT 1',
    [a['destFolderId'], a['name'], a['destFolderId'], a['name']],
  ).isNotEmpty;

  void _onTasks() {
    for (final t in _tasks.live) {
      if (t.kind == TransferRunner.uploadKind && !t.state.isTerminal) {
        _watched[t.id] = t;
      }
    }
    final ended = [
      for (final t in _watched.values)
        if (t.state.isTerminal) t,
    ];
    if (ended.isEmpty) return;
    for (final t in ended) {
      _watched.remove(t.id);
      if (t.state == TaskState.failed) {
        AppLogger.instance.warn(
          'UploadService',
          'Upload of "${t.args['name']}" failed: ${t.error}',
        );
      }
      if (t.state == TaskState.done) {
        _landing[t.id] = (t, _now());
        final txId = t.args['replacementTxId'];
        _savePending([
          for (final e in _loadPending())
            if (e['taskId'] != t.id && (txId == null || e['txId'] != txId)) e,
        ]);
      } else if (t.args['replaced'] case final List<Object?> ids
          when ids.isNotEmpty) {
        // The replacement never arrived: persist the rollback before calling
        // restore so failures or crashes retain it for retry.
        final idList = ids.cast<String>();
        final pending = _loadPending();
        final txId =
            t.args['replacementTxId'] ??
            pending.where((e) => e['taskId'] == t.id).firstOrNull?['txId'];
        pending.removeWhere((e) => txId != null && e['txId'] == txId);
        pending.add(<String, Object?>{
          'txId':
              txId ??
              'restore_${t.id}_${_now().microsecondsSinceEpoch}_${_txSeq++}',
          'destFolderId': t.args['destFolderId'],
          'name': t.args['name'],
          'taskKey': t.key,
          'ids': idList,
          'phase': 'restore_needed',
        });
        _savePending(pending);
        unawaited(retryPendingRestorations());
      } else {
        final txId = t.args['replacementTxId'];
        final before = _loadPending();
        final cleaned = [
          for (final e in before)
            if (e['taskId'] != t.id && (txId == null || e['txId'] != txId)) e,
        ];
        if (cleaned.length != before.length) _savePending(cleaned);
      }
    }
    // A failed or stopped folder upload may still have landed some files.
    unawaited(
      _refresh({for (final t in ended) t.args['destRelPath']! as String}),
    );
  }

  /// Reconciles replacement transactions left incomplete by a crash and
  /// retries any retained restorations. Call at startup after `tasks.restore()`.
  Future<void> reconcilePendingReplacements() async {
    if (_disposed) return;
    final pending = _loadPending();
    if (pending.isEmpty) return;

    final updated = <Map<String, Object?>>[];
    var changed = false;
    var recoveredFailure = false;
    for (final entry in pending) {
      final phase = entry['phase'];
      if (_planningTxIds.contains(entry['txId']) ||
          (phase != 'trashing' && phase != 'uploading')) {
        updated.add(entry);
        continue;
      }
      final taskId = entry['taskId'];
      final taskKey = entry['taskKey'];
      final hasLiveTask = _tasks.live.any(
        (t) =>
            t.kind == TransferRunner.uploadKind &&
            !t.state.isTerminal &&
            (taskId != null ? t.id == taskId : t.key == taskKey),
      );
      if (hasLiveTask) {
        updated.add(entry);
        continue;
      }
      final state = withSqliteBusyRetry(() {
        if (taskId is int) {
          return _db.select('SELECT state FROM tasks WHERE id = ?', [
            taskId,
          ]).firstOrNull?['state'];
        }
        // A crash can happen after enqueue persists the task but before its
        // id is written back to the replacement transaction.
        return _db.select(
          "SELECT state FROM tasks WHERE kind = ? AND "
          "json_extract(payload, '\$.args.replacementTxId') = ? "
          'ORDER BY id DESC LIMIT 1',
          [TransferRunner.uploadKind, entry['txId']],
        ).firstOrNull?['state'];
      });
      if (state == 'done') {
        changed = true;
        continue;
      }
      if (state != null && state != 'failed' && state != 'cancelled') {
        updated.add(entry);
        continue;
      }
      // A same-name original still visible in the index is not proof that
      // the replacement landed. Only accept a different Drive item.
      // Older records may have had ids narrowed before a crash, so they cannot
      // safely distinguish an untouched original from a new upload.
      final originalIds = entry['originalIds'];
      final originals = originalIds is List ? originalIds.toSet() : null;
      final alreadyIndexed = _db
          .select(
            'SELECT id FROM files WHERE parent_id = ? AND lower(name) = lower(?) '
            'AND trashed = 0 UNION ALL '
            'SELECT id FROM folders WHERE parent_id = ? AND lower(name) = lower(?) '
            'AND trashed = 0',
            [
              entry['destFolderId'],
              entry['name'],
              entry['destFolderId'],
              entry['name'],
            ],
          )
          .any((row) => originals != null && !originals.contains(row['id']));
      if (state == null && alreadyIndexed) {
        changed = true;
        continue;
      }
      updated.add({...entry, 'phase': 'restore_needed'});
      recoveredFailure = true;
      changed = true;
    }
    if (changed) _savePending(updated);
    if (recoveredFailure) {
      _onMessage?.call(
        'An interrupted replacement upload did not complete. Restoring the '
        'original items from Trash.',
      );
    }
    await retryPendingRestorations();
  }

  /// Attempts to restore every retained `restore_needed` entry. Entries whose
  /// restoration fails stay persisted for a later retry and trigger [_onMessage].
  Future<void> retryPendingRestorations() =>
      _restoring ??= _runPendingRestorations().whenComplete(() {
        _restoring = null;
      });

  Future<void> _runPendingRestorations() async {
    final restore = _restoreExisting;
    if (_disposed || restore == null) return;
    _restoreRetryTimer?.cancel();
    _restoreRetryTimer = null;

    final attempted = <Object?>{};
    var anyFailed = false;
    while (!_disposed) {
      final entries = [
        for (final e in _loadPending())
          if (e['phase'] == 'restore_needed' && !attempted.contains(e['txId']))
            e,
      ];
      if (entries.isEmpty) break;
      for (final entry in entries) {
        if (_disposed) return;
        final txId = entry['txId'];
        attempted.add(txId);
        final ids = [
          for (final id in (entry['ids'] as List<Object?>? ?? const []))
            if (id is String) id,
        ];
        if (ids.isEmpty) {
          _removePendingTx(txId);
          continue;
        }
        try {
          await restore(ids);
          if (!_disposed) _removePendingTx(txId);
        } catch (_) {
          anyFailed = true;
        }
      }
    }

    if (_disposed) return;
    final remaining = _loadPending()
        .where((e) => e['phase'] == 'restore_needed')
        .isNotEmpty;
    if (anyFailed || remaining) {
      final delay = Duration(
        seconds: math.min(900, 30 * (1 << math.min(_restoreRetryStep++, 5))),
      );
      _restoreRetryTimer = _timer(delay, () {
        _restoreRetryTimer = null;
        unawaited(retryPendingRestorations());
      });
      if (anyFailed) {
        _onMessage?.call(
          'Could not restore replaced items from Trash. Glass Drive will retry '
          'automatically, or you can check the Trash.',
        );
      }
    } else {
      _restoreRetryStep = 0;
    }
  }

  List<Map<String, Object?>> _loadPending() {
    if (_disposed) return [];
    final raw = withSqliteBusyRetry(
      () => _db.select('SELECT value FROM meta WHERE key = ?', [
        _pendingMetaKey,
      ]).firstOrNull?['value'],
    );
    if (raw is! String || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return [
        for (final item in decoded)
          if (item is Map) item.cast<String, Object?>(),
      ];
    } on FormatException {
      return [];
    }
  }

  void _savePending(List<Map<String, Object?>> entries) {
    if (_disposed) return;
    withSqliteBusyRetry(() {
      if (entries.isEmpty) {
        _db.execute('DELETE FROM meta WHERE key = ?', [_pendingMetaKey]);
      } else {
        upsertMeta(_db, {_pendingMetaKey: jsonEncode(entries)});
      }
    });
  }

  void _removePendingTx(Object? txId) {
    _savePending([
      for (final e in _loadPending())
        if (e['txId'] != txId) e,
    ]);
  }

  Future<void> _refresh(Set<String> dirs) async {
    final rc = _rc;
    // One call per folder: with any `dir` key, rclone skips the root.
    for (final d in rc == null ? const <String>{} : dirs) {
      try {
        await rc!.call('vfs/refresh', {
          if (d.isNotEmpty) 'dir': d,
          'recursive': 'false', // rclone rc wants a string here
        });
      } on RcException {
        // A stale path only delays what the mount shows until its next poll.
      }
    }
    try {
      await _kickSync();
    } catch (_) {
      // Best effort: the next scheduled sync picks the upload up.
    }
  }

  void dispose() {
    _disposed = true;
    while (_planWaiters.isNotEmpty) {
      _planWaiters.removeFirst().complete();
    }
    _restoreRetryTimer?.cancel();
    _restoreRetryTimer = null;
    _tasks.removeListener(_onTasks);
  }
}
