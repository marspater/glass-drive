import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/tasks/task_models.dart';
import 'drive_api_client.dart';
import 'index_writer.dart';
import 'library_database.dart' as shared show siblingNamesIn;
import 'library_database.dart' show withSqliteBusyRetry;
import 'operation_journal.dart';
import '../core/platform/rclone_rc_client.dart';
import 'task_centre.dart';
import 'transfer_runner.dart' show freeName;

enum ConflictAction { keepBoth, replace, skip }

typedef ConflictChoice = ({ConflictAction action, bool applyToAll});

/// An item arriving in [destFolderId] whose name is already used there
/// (case-insensitive), by an indexed item or one placed earlier in the batch.
class NameConflict {
  const NameConflict({
    required this.name,
    required this.destFolderId,
    required this.existingId,
    required this.existingIsFolder,
    required this.incomingIsFolder,
    required this.remaining,
  });

  final String name;
  final String destFolderId;
  final String existingId;
  final bool existingIsFolder;
  final bool incomingIsFolder;

  /// Conflicts after this one, for an "Apply to all" label.
  final int remaining;
}

/// Answers one conflict; null cancels the whole operation.
typedef ConflictResolver = Future<ConflictChoice?> Function(NameConflict c);

class OpResult {
  const OpResult({
    required this.settled,
    this.batchId,
    this.applied = 0,
    this.skipped = 0,
    this.newIds = const [],
  });

  /// Null when nothing was recorded (all skipped, or cancelled).
  final String? batchId;

  /// Items changed locally now.
  final int applied;

  /// Items left alone: skipped in a conflict, already in place, or cancelled.
  final int skipped;

  /// Ids of the new copies or folder, in input order.
  final List<String> newIds;

  /// Completes once Drive has the change: false if any op was reverted.
  final Future<bool> settled;
}

/// A change refused before anything was recorded, such as a rename into a
/// taken name. Shown inline, not as a dialog.
class FileOpException implements Exception {
  const FileOpException(this.message);
  final String message;
  @override
  String toString() => 'FileOpException: $message';
}

/// The `op` task runner. It exists before the service so it can be handed to
/// [TaskCentre]'s constructor; the service binds itself to it.
class FileOpRunner implements TaskRunner {
  FileOperationsService? _service;

  @override
  String get kind => FileOperationsService.taskKind;

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) => _service!._run(t, ctx);

  /// The run stops after the Drive call in flight (30 s timeout at most).
  @override
  Future<void> cancel(TaskRecord t) async {}

  /// Op tasks are never persisted; the journal is the durable record.
  @override
  Future<TaskState> reattach(TaskRecord t) async => TaskState.cancelled;
}

typedef _Item = ({
  String id,
  String name,
  String? parentId,
  bool isFolder,
  bool trashed,
  bool starred,
});

typedef _Intent = ({OpKind kind, String id, Map<String, Object?> after});

typedef _Entry = ({String batchId, String label, Set<String> ids});

class _Batch {
  _Batch(this.id, this.ids, this.label);
  final String id;

  /// Files and folders the batch changes (the ordering rule's keys).
  final Set<String> ids;
  final String label;
  final done = Completer<bool>();
  List<int> opIds = const [];

  /// Mount paths captured before the change: folders to forget, and parent
  /// folders to refresh once Drive has it.
  final forget = <String>{};
  final refresh = <String>{};
  TaskRecord? task;
}

const _fieldOf = {
  OpKind.rename: 'name',
  OpKind.move: 'parent_id',
  OpKind.trash: 'trashed',
  OpKind.restore: 'trashed',
  OpKind.star: 'starred',
};

/// Rename, move, copy, trash, restore, star and new folder, applied to the
/// index at once and sent to Drive as one `op` task per batch.
///
/// No file ever has two unfinished batches: a batch touching an id with an
/// unsettled batch waits for it to settle before recording. Nothing is ever
/// deleted on Drive; replace trashes the existing item.
class FileOperationsService extends ChangeNotifier {
  FileOperationsService({
    required this._db,
    required this._journal,
    required this._drive,
    required this._tasks,
    required this._runner,
    required this._onIndexChanged,
    required this._kickSync,
    this._rc,
    this._resolver,
    this._onMessage,
    TimerFactory? timer,
  }) : _timer = timer ?? Timer.new {
    _upTo = _journal.maxId();
    _runner._service = this;
    _holdUnfinished();
    _tasks.addListener(_onTasks);
  }

  static const taskKind = 'op';
  static const undoLimit = 50;

  final Database _db;
  final OperationJournal _journal;
  final DriveApiClient _drive;
  final TaskCentre _tasks;
  final FileOpRunner _runner;
  final VoidCallback _onIndexChanged;
  final Future<bool> Function() _kickSync;
  final RcloneRcClient? _rc;
  final ConflictResolver? _resolver;

  /// Failure and recovery notices, for a toast.
  final void Function(String message)? _onMessage;
  final TimerFactory _timer;

  /// Recovery leaves ops recorded after launch alone.
  late final int _upTo;

  /// Id -> the newest unsettled batch touching it.
  final _latest = <String, _Batch>{};

  /// Batch id -> batch whose op task has not finished.
  final _queued = <String, _Batch>{};
  final _finishing = <String>{};

  /// Ops whose Drive call failed in a retried way (no answer, or throttled): it
  /// may have landed, so a revert here does not prove Drive is unchanged.
  final _maybeSent = <int>{};

  /// Unfinished batches from before launch, until [recoverAtLaunch] runs.
  final _held = <String, _Batch>{};

  // shortcut: undo history lives in memory and is lost on relaunch; persist
  // the stacks (batch ids are in the journal) if users ask for it.
  final _undo = <_Entry>[];
  final _redo = <_Entry>[];

  var _seq = 0;

  /// Tail of the chain that runs name checks through the local commit one
  /// at a time, so two overlapping operations never pick the same name.
  Future<void> _namesLock = Future<void>.value();
  Future<void>? _recovering;
  var _recovered = false;
  var _recoveryRetries = 0;
  Timer? _recoveryTimer;

  TaskRunner get runner => _runner;
  bool get canUndo => _undo.isNotEmpty;
  String? get latestUndoBatchId => _undo.lastOrNull?.batchId;

  /// All live siblings, excluding the selected file IDs, even when filtered out.
  Map<String, Set<String>> siblingNamesExcluding(Set<String> ids) =>
      shared.siblingNamesIn(_db, ids);

  bool get canRedo => _redo.isNotEmpty;

  /// Action names, such as "Rename" or "Move to Trash"; the UI adds "Undo".
  String? get undoLabel => _undo.lastOrNull?.label;
  String? get redoLabel => _redo.lastOrNull?.label;

  /// Ids with unsettled ops ("Saving…").
  Set<String> get pendingIds => Set.unmodifiable(_latest.keys);

  @override
  void dispose() {
    _tasks.removeListener(_onTasks);
    _recoveryTimer?.cancel();
    super.dispose();
  }

  // ---- actions ----

  Future<OpResult> rename(String id, String name) => renameAll({id: name});

  /// One batch, so a bulk rename undoes in one step. Throws
  /// [FileOpException] if a name is empty or taken in its folder.
  Future<OpResult> renameAll(Map<String, String> names) =>
      _naming(names.keys, () => _renameAll(names));

  Future<OpResult> _renameAll(Map<String, String> names) async {
    final changes = <(_Item, String)>[];
    for (final MapEntry(key: id, value: raw) in names.entries) {
      final name = raw.trim();
      if (name.isEmpty) throw const FileOpException('A name can’t be empty.');
      final item = _item(id);
      if (item.name != name) changes.add((item, name));
    }
    // Names the batch renames away are free; names it gives are claimed.
    final renamed = {for (final (i, _) in changes) i.id};
    final claimed = <String?, Set<String>>{};
    for (final (item, name) in changes) {
      final taken = claimed.putIfAbsent(
        item.parentId,
        () => {
          for (final row in _db.select(
            'SELECT id, name FROM files WHERE parent_id IS ?1 AND trashed = 0 '
            'UNION ALL SELECT id, name FROM folders WHERE parent_id IS ?1 AND trashed = 0',
            [item.parentId],
          ))
            if (!renamed.contains(row['id']))
              (row['name'] as String).toLowerCase(),
        },
      );
      if (!taken.add(name.toLowerCase())) {
        throw FileOpException(
          'The name “$name” is already taken. Please choose a different name.',
        );
      }
    }
    return _commit(
      'Rename',
      [
        for (final (i, n) in changes)
          (kind: OpKind.rename, id: i.id, after: {'name': n}),
      ],
      applied: changes.length,
      skipped: names.length - changes.length,
    );
  }

  Future<OpResult> move(
    List<String> ids,
    String destFolderId, {
    ConflictResolver? onConflict,
  }) => _naming(ids, () => _move(ids, destFolderId, onConflict));

  Future<OpResult> _move(
    List<String> ids,
    String destFolderId,
    ConflictResolver? onConflict,
  ) async {
    _checkFolder(destFolderId);
    final items = [
      for (final id in {...ids}) _item(id),
    ];
    for (final i in items) {
      if (i.isFolder && _within(destFolderId, i.id)) {
        throw const FileOpException('A folder can’t be moved into itself.');
      }
    }
    final moving = [
      for (final i in items)
        if (i.parentId != destFolderId) (item: i, incomingId: i.id),
    ];
    final placed = await _place(
      moving,
      destFolderId,
      _names(destFolderId),
      onConflict,
      (i, name) => [
        if (name != i.name)
          (kind: OpKind.rename, id: i.id, after: {'name': name}),
        (kind: OpKind.move, id: i.id, after: {'parent_id': destFolderId}),
      ],
    );
    if (placed == null) return _cancelled(items.length);
    return _commit(
      'Move',
      placed.intents,
      applied: placed.applied,
      skipped: items.length - placed.applied,
    );
  }

  /// Copies files (Drive cannot copy folders). Without [destFolderId], or
  /// into the file's own folder, the copy is named "Copy of X" as Drive does.
  Future<OpResult> copy(
    List<String> fileIds, {
    String? destFolderId,
    ConflictResolver? onConflict,
  }) async {
    final unique = {...fileIds};
    // Ids first: the names lock is never held through a network call.
    final newIds = unique.isEmpty
        ? const <String>[]
        : await _drive.takeIds(unique.length);
    return _naming(
      unique,
      () => _copy(unique, destFolderId, onConflict, newIds),
    );
  }

  Future<OpResult> _copy(
    Set<String> fileIds,
    String? destFolderId,
    ConflictResolver? onConflict,
    List<String> newIds,
  ) async {
    final items = [for (final id in fileIds) _item(id)];
    if (items.any((i) => i.isFolder)) {
      throw const FileOpException('Folders can’t be copied.');
    }
    if (destFolderId != null) _checkFolder(destFolderId);
    if (items.isEmpty) return _cancelled(0);
    final newIdOf = {
      for (var k = 0; k < items.length; k++) items[k].id: newIds[k],
    };
    final names = <String?, Map<String, String>>{};
    Map<String, String> namesIn(String? f) =>
        names.putIfAbsent(f, () => _names(f));
    _Intent copyOf(_Item i, String? folder, String name) => (
      kind: OpKind.copy,
      id: i.id,
      after: {'newId': newIdOf[i.id], 'name': name, 'parent_id': folder},
    );

    final intents = <_Intent>[];
    final elsewhere = <({_Item item, String incomingId})>[];
    for (final i in items) {
      if (destFolderId == null || destFolderId == i.parentId) {
        final taken = namesIn(i.parentId);
        final name = freeName(
          'Copy of ${i.name}',
          (c) => taken.containsKey(c.toLowerCase()),
        );
        taken[name.toLowerCase()] = newIdOf[i.id]!;
        intents.add(copyOf(i, i.parentId, name));
      } else {
        elsewhere.add((item: i, incomingId: newIdOf[i.id]!));
      }
    }
    var applied = intents.length;
    if (elsewhere.isNotEmpty) {
      final placed = await _place(
        elsewhere,
        destFolderId!,
        namesIn(destFolderId),
        onConflict,
        (i, name) => [copyOf(i, destFolderId, name)],
      );
      if (placed == null) return _cancelled(items.length);
      intents.addAll(placed.intents);
      applied += placed.applied;
    }
    return _commit(
      'Copy',
      intents,
      applied: applied,
      skipped: items.length - applied,
      newIds: [
        for (final i in intents)
          if (i.kind == OpKind.copy) i.after['newId']! as String,
      ],
    );
  }

  /// [undoable] false is for internal moves (upload Replace) that must not
  /// take over the Undo of the user's last change.
  Future<OpResult> trash(List<String> ids, {bool undoable = true}) => _flag(
    ids,
    'Move to Trash',
    OpKind.trash,
    'trashed',
    1,
    (i) => i.trashed,
    undoable: undoable,
  );

  /// Cleanup-only trash: the journal carries the empty-folder guard through
  /// retries, recovery, undo and redo. Ordinary intentional trash is unchanged.
  Future<OpResult> trashEmptyFolders(List<String> ids) async {
    final items = [
      for (final id in {...ids}) _item(id),
    ];
    if (items.any((i) => !i.isFolder)) {
      throw const FileOpException('Cleanup accepts only folders.');
    }
    final intents = [
      for (final i in items)
        if (!i.trashed)
          (
            kind: OpKind.trash,
            id: i.id,
            after: <String, Object?>{'trashed': 1, 'requireEmptyFolder': true},
          ),
    ];
    return _commit(
      'Move empty folders to Trash',
      intents,
      applied: intents.length,
      skipped: items.length - intents.length,
    );
  }

  /// [evenIfLive] sends the restore to Drive for items the index shows as
  /// live: a trash that reached Drive but failed to settle here leaves them
  /// so (upload Replace rollback).
  Future<OpResult> restore(
    List<String> ids, {
    bool undoable = true,
    bool evenIfLive = false,
  }) => _flag(
    ids,
    'Restore',
    OpKind.restore,
    'trashed',
    0,
    (i) => !evenIfLive && !i.trashed,
    undoable: undoable,
  );

  /// Folders keep no star in the index, so they are always sent.
  Future<OpResult> star(List<String> ids, bool starred) => _flag(
    ids,
    starred ? 'Star' : 'Unstar',
    OpKind.star,
    'starred',
    starred ? 1 : 0,
    (i) => !i.isFolder && i.starred == starred,
  );

  /// Creates a folder in [parentId], named with a free "(2)" suffix if
  /// [name] is taken. Its id is in [OpResult.newIds].
  Future<OpResult> newFolder(
    String parentId, {
    String name = 'untitled folder',
  }) async {
    _checkFolder(parentId);
    final [id] = await _drive.takeIds(1); // before the lock, as in copy
    return _naming(const [], () => _newFolder(parentId, name, id));
  }

  Future<OpResult> _newFolder(String parentId, String name, String id) async {
    _checkFolder(parentId);
    final taken = _names(parentId);
    final free = freeName(
      name.trim().isEmpty ? 'untitled folder' : name.trim(),
      (c) => taken.containsKey(c.toLowerCase()),
    );
    return _commit(
      'New Folder',
      [
        (
          kind: OpKind.createFolder,
          id: parentId,
          after: {'newId': id, 'name': free},
        ),
      ],
      applied: 1,
      newIds: [id],
    );
  }

  Future<OpResult> _flag(
    List<String> ids,
    String label,
    OpKind kind,
    String field,
    int value,
    bool Function(_Item i) already, {
    bool undoable = true,
  }) async {
    final items = [
      for (final id in {...ids}) _item(id),
    ];
    final intents = [
      for (final i in items)
        if (!already(i)) (kind: kind, id: i.id, after: {field: value}),
    ];
    return _commit(
      label,
      intents,
      applied: intents.length,
      skipped: items.length - intents.length,
      undoable: undoable,
    );
  }

  // ---- undo / redo ----

  /// Undoes the newest batch once it has settled. Undo of a copy or a new
  /// folder trashes it.
  Future<void> undo() async {
    await _unwind(_undo, _redo);
  }

  Future<bool> undoBatchIfLatest(String batchId) async {
    if (latestUndoBatchId != batchId) return false;
    return await _unwind(_undo, _redo, waitForSettlement: true);
  }

  Future<void> redo() async {
    await _unwind(_redo, _undo);
  }

  Future<bool> _unwind(
    List<_Entry> from,
    List<_Entry> to, {
    bool waitForSettlement = false,
  }) async {
    if (from.isEmpty) return false;
    final e = from.removeLast();
    notifyListeners();
    final b = _Batch('undo:${e.batchId}', e.ids, e.label);
    await _claim(b); // waits for e's own batch and any later one
    final List<int> opIds;
    try {
      opIds = _journal.undoBatch(e.batchId);
    } catch (_) {
      _settle(b, false);
      from.add(e); // keep the entry so the user can retry
      notifyListeners();
      rethrow;
    }
    if (opIds.isEmpty) {
      _settle(b, true);
      return true;
    }
    b.opIds = opIds;
    for (final id in opIds) {
      final op = _journal.get(id);
      _capture(b, op.kind, op.fileId, op.after);
    }
    _applyAndEnqueue(
      b,
      () => _push(to, (batchId: b.id, label: e.label, ids: e.ids)),
    );
    return waitForSettlement ? await b.done.future : true;
  }

  void _push(List<_Entry> stack, _Entry e) {
    stack.add(e);
    if (stack.length > undoLimit) stack.removeAt(0);
  }

  // ---- launch recovery ----

  /// Reconciles ops left unfinished by the last run with Drive and re-runs
  /// those Drive has not seen, grouped by batch. Call after migrations and
  /// before the first sync. When the probe fails (offline, signed out) it
  /// returns and retries after 30 s, 1, 2 … 15 min; it is safe to call
  /// again, for instance when a sync finishes.
  Future<void> recoverAtLaunch() =>
      _recovering ??= _recover().whenComplete(() => _recovering = null);

  /// Blocks the ids of unfinished ops until recovery settles them, while
  /// loading complete journal batches (including already-settled ops) so
  /// Replace rollbacks retain completed trash ops across restarts.
  void _holdUnfinished() {
    final open = _journal.unfinished(upTo: _upTo);
    final seenBatches = <String>{};
    for (final op in open) {
      final batchId = op.batchId;
      final id = batchId ?? 'op${op.id}';
      final b = _held.putIfAbsent(id, () => _Batch(id, {}, 'Saving changes'));
      b.ids.addAll(_touched(op.kind, op.fileId, op.newId));
      if (batchId == null) {
        b.opIds = [...b.opIds, op.id];
        _capture(
          b,
          op.kind,
          op.fileId,
          op.after,
          oldParent: op.before['parent_id'] as String?,
        );
      } else if (seenBatches.add(batchId)) {
        final fullBatch = _journal.batchOps(batchId, upTo: _upTo);
        b.opIds = [for (final member in fullBatch) member.id];
        for (final member in fullBatch) {
          _capture(
            b,
            member.kind,
            member.fileId,
            member.after,
            oldParent: member.before['parent_id'] as String?,
          );
        }
      }
    }
    for (final b in _held.values) {
      for (final id in b.ids) {
        _latest[id] = b;
      }
    }
  }

  Future<void> _recover() async {
    if (_recovered) return;
    _recoveryTimer?.cancel();
    final RecoveryReport report;
    try {
      report = await _journal.recover(_drive, upTo: _upTo);
    } catch (_) {
      final delay = Duration(
        seconds: math.min(900, 30 * (1 << math.min(_recoveryRetries++, 5))),
      );
      _recoveryTimer = _timer(delay, () => unawaited(recoverAtLaunch()));
      return;
    }
    _recovered = true;
    for (final id in report.completed) {
      _flagFolder(_journal.get(id));
    }
    final rerun = <String, List<int>>{};
    for (final id in [...report.requeued, ...report.replay]..sort()) {
      final op = _journal.get(id);
      rerun.putIfAbsent(op.batchId ?? 'op$id', () => []).add(id);
    }
    for (final b in _held.values) {
      final ids = rerun[b.id];
      if (ids == null) {
        // Drive already had it (or failed/reverted it): settle, run any
        // Replace rollbacks on the complete batch, and refresh mount/UI.
        unawaited(_finish(b, b.opIds));
      } else {
        // Pass the full batch so _run skips settled ops, propagates any
        // earlier failures to replaced items, and _finish sees the whole batch.
        _enqueue(b, b.opIds);
      }
    }
    _held.clear();
    _onIndexChanged(); // conflicts and expired ops rewrote local rows
    final lost =
        report.conflicts.length + report.gone.length + report.reverted.length;
    if (lost > 0) {
      _onMessage?.call(
        lost == 1
            ? '1 change from last time could not be saved to Google Drive.'
            : '$lost changes from last time could not be saved to Google Drive.',
      );
    }
  }

  // ---- batch plumbing ----

  /// Asks about each name conflict in [dest] and returns the intents, or null
  /// if the resolver cancelled. [names] (lowercased name -> id) gains the
  /// names placed, so later items conflict with earlier ones.
  Future<({List<_Intent> intents, int applied})?> _place(
    List<({_Item item, String incomingId})> incoming,
    String dest,
    Map<String, String> names,
    ConflictResolver? onConflict,
    List<_Intent> Function(_Item item, String name) placeAs,
  ) async {
    final resolve = onConflict ?? _resolver;
    ConflictChoice? forAll;
    final intents = <_Intent>[];
    var applied = 0;
    for (var k = 0; k < incoming.length; k++) {
      final (:item, :incomingId) = incoming[k];
      var name = item.name;
      final existing = names[name.toLowerCase()];
      if (existing != null) {
        // No resolver: keep both, which never trashes anything.
        final choice =
            forAll ??
            (resolve == null
                ? (action: ConflictAction.keepBoth, applyToAll: true)
                : await resolve(
                    NameConflict(
                      name: name,
                      destFolderId: dest,
                      existingId: existing,
                      existingIsFolder: _find(existing)?.isFolder ?? false,
                      incomingIsFolder: item.isFolder,
                      remaining: incoming
                          .skip(k + 1)
                          .where(
                            (e) => names.containsKey(e.item.name.toLowerCase()),
                          )
                          .length,
                    ),
                  ));
        if (choice == null) return null;
        if (choice.applyToAll) forAll = choice;
        switch (choice.action) {
          case ConflictAction.skip:
            continue;
          case ConflictAction.replace:
            intents.add((
              kind: OpKind.trash,
              id: existing,
              // Ties the trash to the item that takes its place: neither
              // half of a Replace lands without the other.
              after: {'trashed': 1, 'replacedBy': item.id},
            ));
          case ConflictAction.keepBoth:
            name = freeName(name, (c) => names.containsKey(c.toLowerCase()));
        }
      }
      names[name.toLowerCase()] = incomingId;
      intents.addAll(placeAs(item, name));
      applied++;
    }
    return (intents: intents, applied: applied);
  }

  /// Runs [body] after every earlier one has finished, failed or not. Waits
  /// for [ids]' unsettled batches first, so the lock is not held through them.
  Future<T> _naming<T>(Iterable<String> ids, Future<T> Function() body) async {
    final wanted = {...ids};
    for (var p = _unsettled(wanted); p.isNotEmpty; p = _unsettled(wanted)) {
      await Future.wait(p);
    }
    final prior = _namesLock;
    final done = Completer<void>();
    _namesLock = done.future;
    try {
      await prior;
      return await body();
    } finally {
      done.complete();
    }
  }

  OpResult _cancelled(int n) =>
      OpResult(skipped: n, settled: Future.value(true));

  /// The ordering rule, then record, apply locally, refresh the UI, enqueue.
  Future<OpResult> _commit(
    String label,
    List<_Intent> intents, {
    required int applied,
    int skipped = 0,
    List<String> newIds = const [],
    bool undoable = true,
  }) async {
    if (intents.isEmpty) return _cancelled(skipped);
    final b = _Batch(_newBatchId(), {
      for (final i in intents)
        ..._touched(i.kind, i.id, i.after['newId'] as String?),
    }, label);
    await _claim(b);
    // From here to the enqueue nothing awaits, so `before` is current.
    for (final i in intents) {
      _capture(b, i.kind, i.id, i.after);
    }
    try {
      b.opIds = _journal.recordBatch(b.id, [
        for (final i in intents)
          (kind: i.kind, fileId: i.id, before: _before(i), after: i.after),
      ]);
    } catch (_) {
      _settle(b, false);
      rethrow;
    }
    _applyAndEnqueue(b, () {
      if (!undoable) return;
      _push(_undo, (batchId: b.id, label: label, ids: b.ids));
      _redo.clear();
    });
    return OpResult(
      batchId: b.id,
      applied: applied,
      skipped: skipped,
      newIds: newIds,
      settled: b.done.future,
    );
  }

  void _applyAndEnqueue(_Batch b, void Function() stacks) {
    try {
      for (final id in b.opIds) {
        _journal.applyLocal(id);
      }
    } finally {
      // An op left pending is applied by the runner's journal.execute.
      _onIndexChanged();
      stacks();
      _enqueue(b, b.opIds);
      notifyListeners();
    }
  }

  void _enqueue(_Batch b, List<int> opIds) {
    _queued[b.id] = b;
    b.task = _tasks.enqueue(
      taskKind,
      key: 'op:${b.id}',
      cls: TaskClass.metadata,
      persistent: false,
      args: {'batchId': b.id, 'ids': opIds, 'name': b.label},
    );
  }

  /// Waits until no id of [b] has an unsettled batch, then claims them all.
  /// The claim happens in the same synchronous stretch as the last check.
  Future<void> _claim(_Batch b) async {
    for (var p = _unsettled(b.ids, b); p.isNotEmpty; p = _unsettled(b.ids, b)) {
      await Future.wait(p);
    }
    for (final id in b.ids) {
      _latest[id] = b;
    }
    notifyListeners();
  }

  /// Settlement of the unsettled batches on [ids], other than [self].
  Set<Future<bool>> _unsettled(Set<String> ids, [_Batch? self]) => {
    for (final id in ids)
      if (_latest[id] case final p? when p != self) p.done.future,
  };

  void _settle(_Batch b, bool ok) {
    if (b.done.isCompleted) return;
    b.done.complete(ok);
    _latest.removeWhere((_, v) => v == b);
    notifyListeners();
  }

  String _newBatchId() =>
      // Unique across launches: undoBatch and recovery group by batch id.
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${_seq++}';

  static Set<String> _touched(OpKind kind, String fileId, String? newId) =>
      switch (kind) {
        OpKind.createFolder => {newId!}, // not the parent
        OpKind.copy => {fileId, newId!},
        _ => {fileId},
      };

  /// The current value of the op's field; for a folder's star (not indexed)
  /// or a copy made earlier in the batch (no row yet), the obvious opposite.
  Map<String, Object?> _before(_Intent i) {
    final field = _fieldOf[i.kind];
    if (field == null) return const {};
    final row = _db.select(
      'SELECT name, parent_id, trashed, starred FROM files WHERE id = ?1 '
      'UNION ALL SELECT name, parent_id, trashed, NULL FROM folders WHERE id = ?1',
      [i.id],
    ).firstOrNull;
    return {
      field:
          row?[field] ??
          switch (field) {
            'starred' => 1 - (i.after['starred']! as int),
            'trashed' => 0,
            _ => null,
          },
    };
  }

  /// Records which mount folders [kind] on [id] makes stale.
  void _capture(
    _Batch b,
    OpKind kind,
    String id,
    Map<String, Object?> after, {
    String? oldParent,
  }) {
    void add(Set<String> s, String? path) {
      if (path != null) s.add(path);
    }

    final item = _find(id);
    final parent = oldParent ?? item?.parentId;
    switch (kind) {
      case OpKind.rename || OpKind.move:
        if (item != null && item.isFolder) add(b.forget, _mountPath(id));
        add(b.refresh, _mountPath(parent));
        if (kind == OpKind.move) {
          add(b.refresh, _mountPath(after['parent_id'] as String?));
        }
      case OpKind.trash || OpKind.restore:
        add(b.refresh, _mountPath(parent));
      case OpKind.copy:
        add(b.refresh, _mountPath(after['parent_id'] as String? ?? parent));
      case OpKind.createFolder:
        add(b.refresh, _mountPath(id));
      case OpKind.star:
        break;
    }
  }

  // ---- runner ----

  Future<void> _run(TaskRecord t, TaskContext ctx) async {
    final b = _queued[t.args['batchId']];
    final opIds = (t.args['ids']! as List).cast<int>();
    final failedFiles = <String>{};
    for (var k = 0; k < opIds.length; k++) {
      // Stop requested: a cancel reverts in _onTasks once the centre marks
      // the task cancelled; a pause keeps the ops for resume.
      if (ctx.isCancelled) throw const TaskError('Stopped', retryable: true);
      final id = opIds[k];
      final op = _journal.get(id);
      if (op.state == OpState.done) continue;
      if (op.state == OpState.failed || op.state == OpState.reverted) {
        failedFiles.add(op.fileId);
        if (op.after['replacedBy'] case final String by) failedFiles.add(by);
        continue;
      }
      if (failedFiles.contains(op.fileId)) {
        _journal.revert(id, 'an earlier change to it failed');
        continue;
      }
      DriveWriteError? last;
      Object? other;
      OpState s;
      try {
        s = await _journal.execute(id, (o) async {
          try {
            await _drive.execute(o);
          } on DriveWriteError catch (e) {
            last = e;
            rethrow;
          }
        });
      } catch (e) {
        other = e; // unknown failure: left applied, retried like a blip
        s = OpState.appliedLocal;
      }
      if (s == OpState.done) _flagFolder(op);
      if (s == OpState.reverted) {
        failedFiles.add(op.fileId);
        // The old item is still there: its replacement must not land.
        if (op.after['replacedBy'] case final String by) failedFiles.add(by);
        _failed(op, _journal.get(id).error ?? 'refused');
        continue;
      }
      if (s == OpState.appliedLocal) {
        _maybeSent.add(id);
        final msg = last?.message ?? '$other';
        if (ctx.isCancelled || t.attempts < maxTaskAttempts) {
          throw TaskError(
            msg,
            retryable: true,
            rateLimited: last?.rateLimited ?? false,
          );
        }
        _revert(opIds.sublist(k).reversed, msg);
        _failed(op, msg);
        await _finish(b, opIds);
        throw TaskError(msg);
      }
    }
    await _finish(b, opIds);
  }

  /// Reverts the unfinished ops among [ids] (pass them newest first).
  void _revert(Iterable<int> ids, String reason) {
    for (final id in ids) {
      final s = _journal.get(id).state;
      if (s == OpState.pending || s == OpState.appliedLocal) {
        _journal.revert(id, reason);
      }
    }
  }

  bool _allDone(List<int> ids) =>
      ids.every((id) => _journal.get(id).state == OpState.done);

  /// A folder trash or restore that reached Drive makes the next sync a full
  /// listing: only that updates the files inside the folder.
  void _flagFolder(OpRow op) {
    if ((op.kind == OpKind.trash || op.kind == OpKind.restore) &&
        _db.select('SELECT 1 FROM folders WHERE id = ?', [
          op.fileId,
        ]).isNotEmpty) {
      withSqliteBusyRetry(() => upsertMeta(_db, {'last_full_sync': '0'}));
    }
  }

  /// Op tasks cancelled while queued or backing off never reach the runner,
  /// and a failure outside it skips its revert: settle those here.
  void _onTasks() {
    for (final b in _queued.values.toList()) {
      final t = b.task;
      if (t == null || !t.state.isTerminal) continue;
      final ids = (t.args['ids']! as List).cast<int>();
      final cancelled = t.state == TaskState.cancelled;
      _revert(ids.reversed, cancelled ? 'cancelled' : t.error ?? 'failed');
      if (!cancelled) {
        _onMessage?.call('Some changes could not be saved to Google Drive.');
      }
      // The next task event must not settle this batch (and put back its
      // Replace) a second time while _finish awaits. The batch stays queued,
      // so a _finish that threw is tried again.
      if (!_finishing.add(b.id)) continue;
      unawaited(
        _finish(
          b,
          ids,
        ).catchError((Object _) {}).whenComplete(() => _finishing.remove(b.id)),
      );
    }
  }

  /// Ends a batch: settle, refresh the UI and the mount, kick a quiet sync.
  Future<void> _finish(_Batch? b, List<int> opIds) async {
    final fullOpIds = b != null && b.opIds.isNotEmpty ? b.opIds : opIds;
    await _putBackReplaced(fullOpIds);
    if (b != null) {
      _queued.remove(b.id);
      var ok = false;
      try {
        ok = _allDone(b.opIds);
      } finally {
        _settle(b, ok); // never strand the batch's ids
      }
    }
    _onIndexChanged();
    final rc = _rc;
    if (rc != null && b != null) {
      // rc errors are ignored: the next sync catches the mount up anyway.
      if (b.forget.isNotEmpty) {
        try {
          await rc.forget(dirs: [...b.forget]);
        } catch (_) {}
      }
      if (b.refresh.isNotEmpty) {
        final dirs = [...b.refresh];
        try {
          await rc.call('vfs/refresh', {
            for (var k = 0; k < dirs.length; k++)
              'dir${k == 0 ? '' : k + 1}': dirs[k],
            'recursive': 'false', // rclone rc wants a string here
          });
        } catch (_) {}
      }
    }
    unawaited(_kickSync().then((_) {}, onError: (Object _) {}));
  }

  /// Restores items a Replace moved to Trash whose replacement never landed.
  Future<void> _putBackReplaced(List<int> opIds) async {
    final ops = [for (final id in opIds) _journal.get(id)];
    for (final t in ops) {
      final by = t.after['replacedBy'];
      // A trash whose reply was lost may have reached Drive before the revert.
      final trashed =
          t.state == OpState.done ||
          (t.state == OpState.reverted && _maybeSent.contains(t.id));
      if (t.kind != OpKind.trash || !trashed || by is! String) continue;
      // The placement ops only: a later Replace may trash this very item.
      // Require at least one matching placement op so a missing op never
      // masquerades as a landed replacement.
      final placementOps = ops
          .where((o) => o.fileId == by && o.after['replacedBy'] == null)
          .toList();
      final landed =
          placementOps.isNotEmpty &&
          placementOps.every((o) => o.state == OpState.done);
      if (landed) continue;
      // Idempotency: skip if a restore for this trash op is already active/done.
      final alreadyRestored = _db.select(
        "SELECT 1 FROM operations WHERE kind = ? "
        "AND json_extract(payload, '\$.after.restoreOf') = ? "
        "AND state NOT IN (?, ?) LIMIT 1",
        [OpKind.restore.name, t.id, OpState.failed.db, OpState.reverted.db],
      ).isNotEmpty;
      if (alreadyRestored) continue;
      try {
        final id = _journal.recordBatch(_newBatchId(), [
          (
            kind: OpKind.restore,
            fileId: t.fileId,
            before: const {'trashed': 1},
            after: {'trashed': 0, 'restoreOf': t.id},
          ),
        ]).single;
        _journal.applyLocal(id);
        // Left applied on a blip: launch recovery replays it.
        // A refusal comes back as reverted, not thrown: surface it too.
        if (await _journal.execute(id, _drive.execute) == OpState.reverted) {
          throw StateError('restore refused');
        }
      } catch (_) {
        _onMessage?.call(
          'An item moved to Trash for a replace could not be restored. '
          'Check the Trash.',
        );
      }
    }
  }

  void _failed(OpRow op, String reason) {
    final name = op.kind.makesItem
        ? op.after['name'] as String? ?? 'the item'
        : _find(op.fileId)?.name ?? 'the item';
    _onMessage?.call(
      '“$name” could not be changed on Google Drive ($reason). '
      'The change was undone.',
    );
  }

  // ---- index reads ----

  _Item? _find(String id) {
    final f = _db.select(
      'SELECT name, parent_id, trashed, starred, 0 AS folder FROM files WHERE id = ?1 '
      'UNION ALL SELECT name, parent_id, trashed, 0, 1 FROM folders WHERE id = ?1',
      [id],
    ).firstOrNull;
    if (f == null) return null;
    return (
      id: id,
      name: f['name'] as String,
      parentId: f['parent_id'] as String?,
      isFolder: f['folder'] == 1,
      trashed: f['trashed'] == 1,
      starred: f['starred'] == 1,
    );
  }

  _Item _item(String id) =>
      _find(id) ??
      (throw const FileOpException('This item is no longer in the library.'));

  String? _rootId() =>
      _db
              .select("SELECT value FROM meta WHERE key = 'root_id'")
              .firstOrNull?['value']
          as String?;

  /// Throws unless [id] is My Drive's root or an untrashed indexed folder.
  void _checkFolder(String id) {
    if (id == _rootId()) return;
    final r = _db.select('SELECT trashed FROM folders WHERE id = ?', [id]);
    if (r.isEmpty || r.single['trashed'] == 1) {
      throw const FileOpException('That folder is no longer available.');
    }
  }

  /// Whether [folderId] is [ancestorId] or inside it.
  bool _within(String folderId, String ancestorId) {
    final seen = <String>{};
    String? cur = folderId;
    while (cur != null && seen.add(cur)) {
      if (cur == ancestorId) return true;
      cur =
          _db.select('SELECT parent_id FROM folders WHERE id = ?', [
                cur,
              ]).firstOrNull?['parent_id']
              as String?;
    }
    return false;
  }

  /// Lowercased names of the untrashed items in [folderId] -> their ids.
  /// Lowercased in Dart: SQLite NOCASE folds ASCII only.
  Map<String, String> _names(String? folderId) => {
    for (final r in _db.select(
      'SELECT id, name FROM files WHERE parent_id = ?1 AND trashed = 0 '
      'UNION ALL SELECT id, name FROM folders WHERE parent_id = ?1 AND trashed = 0',
      [folderId],
    ))
      (r['name'] as String).toLowerCase(): r['id'] as String,
  };

  /// [folderId]'s path on the mount; null outside My Drive.
  String? _mountPath(String? folderId) {
    if (folderId == null) return null;
    if (folderId == _rootId()) return '';
    final r = _db.select(
      'SELECT rel_path, in_my_drive FROM folders WHERE id = ?',
      [folderId],
    ).firstOrNull;
    return r != null && r['in_my_drive'] == 1 ? r['rel_path'] as String? : null;
  }
}
