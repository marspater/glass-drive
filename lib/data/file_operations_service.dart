import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/platform/path_utils.dart';
import '../core/platform/rclone_rc_client.dart';
import '../core/tasks/task_models.dart';
import 'drive_api_client.dart';
import 'index_writer.dart';
import 'library_database.dart' show withSqliteBusyRetry;
import 'operation_journal.dart';
import 'task_centre.dart';
import 'transfer_runner.dart' show DownloadSource, freeName;

const _notRestored =
    'An item moved to Trash for a replace could not be restored. '
    'Check the Trash.';

enum ConflictAction { keepBoth, replace, skip, stop, rename, merge, resume }

enum ConflictBulkRule { keepNewer, keepLarger, skipIdentical }

class ConflictResolution {
  const ConflictResolution({
    required this.action,
    this.applyToAll = false,
    this.customName,
  });

  final ConflictAction action;
  final bool applyToAll;
  final String? customName;
}

class ConflictBatchResolution {
  const ConflictBatchResolution({
    this.perConflict = const <String, ConflictResolution>{},
    this.bulkRule,
    this.fileDefault,
    this.folderDefault,
    this.cancelled = false,
  });

  /// Per-conflict explicit resolutions keyed by [NameConflict.id].
  final Map<String, ConflictResolution> perConflict;

  /// Optional bulk rule applied to any conflict not in [perConflict].
  final ConflictBulkRule? bulkRule;

  /// Default resolution for remaining file conflicts (separated from folders).
  final ConflictResolution? fileDefault;

  /// Default resolution for remaining folder conflicts (separated from files).
  final ConflictResolution? folderDefault;

  /// True when the user chose Stop / Cancel for the whole batch.
  final bool cancelled;

  /// The answer for [c], also inside merged folders; null when undecided.
  ConflictResolution? decide(NameConflict c) =>
      perConflict[c.id] ??
      (bulkRule == null ? null : resolveConflictWithBulkRule(bulkRule!, c)) ??
      (c.isDirectory ? folderDefault : fileDefault);
}

/// Evaluates [rule] for [conflict], returning null when the rule does not
/// decide (e.g. `skipIdentical` on a non-identical pair or missing metadata).
/// Rules compare files only: a newer date must not replace a whole folder.
ConflictResolution? resolveConflictWithBulkRule(
  ConflictBulkRule rule,
  NameConflict conflict,
) {
  if (conflict.isDirectory) return null;
  switch (rule) {
    case ConflictBulkRule.skipIdentical:
      return conflict.isIdentical
          ? const ConflictResolution(action: ConflictAction.skip)
          : null;
    case ConflictBulkRule.keepNewer:
      final inc = conflict.incomingModifiedTime;
      final ext = conflict.existingModifiedTime;
      if (inc == null || ext == null) return null;
      return ConflictResolution(
        action: inc.isAfter(ext) ? ConflictAction.replace : ConflictAction.skip,
      );
    case ConflictBulkRule.keepLarger:
      final inc = conflict.incomingSize;
      final ext = conflict.existingSize;
      if (inc == null || ext == null) return null;
      return ConflictResolution(
        action: inc > ext ? ConflictAction.replace : ConflictAction.skip,
      );
  }
}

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
    this.id = '',
    this.incomingId,
    this.children = const <NameConflict>[],
    String? existingName,
    this.destPathBreadcrumb = const <String>[],
    this.incomingSize,
    this.existingSize,
    this.incomingModifiedTime,
    this.existingModifiedTime,
    this.incomingWidth,
    this.incomingHeight,
    this.incomingDurationMs,
    this.existingWidth,
    this.existingHeight,
    this.existingDurationMs,
    this.incomingIsLocal = false,
    this.existingIsLocal = false,
    this.existingIsNonEmptyFolder = false,
    this.isCaseOnlyCollision = false,
    this.isReadOnlyDestination = false,
    this.canResumePartial = false,
    this.remainingQuotaBytes,
    this.isIdentical = false,
    this.incomingPath,
    this.existingPath,
    this.incomingMimeType,
    this.existingMimeType,
    this.remainingFiles = 0,
    this.remainingFolders = 0,
  }) : existingName = existingName ?? name;

  /// Stable identifier for batch/per-row resolution mapping.
  final String id;

  /// The moved or copied Drive item; null for an upload.
  final String? incomingId;

  /// Conflicts inside, if this folder merges. Only a batch review fills it.
  final List<NameConflict> children;

  /// Incoming item name.
  final String name;

  /// Existing item name (may differ in case for APFS case-only collisions).
  final String existingName;

  final String destFolderId;
  final List<String> destPathBreadcrumb;
  final String existingId;
  final bool existingIsFolder;
  final bool incomingIsFolder;

  bool get isDirectory => existingIsFolder || incomingIsFolder;
  bool get canMerge => existingIsFolder && incomingIsFolder;

  final int? incomingSize;
  final int? existingSize;
  final DateTime? incomingModifiedTime;
  final DateTime? existingModifiedTime;
  final int? incomingWidth;
  final int? incomingHeight;
  final int? incomingDurationMs;
  final int? existingWidth;
  final int? existingHeight;
  final int? existingDurationMs;
  final bool incomingIsLocal;
  final bool existingIsLocal;
  final bool existingIsNonEmptyFolder;
  final bool isCaseOnlyCollision;
  final bool isReadOnlyDestination;
  final bool canResumePartial;
  final int? remainingQuotaBytes;
  final bool isIdentical;
  final String? incomingPath;
  final String? existingPath;
  final String? incomingMimeType;
  final String? existingMimeType;

  /// Conflicts after this one, for an "Apply to all" label.
  final int remaining;

  /// Remaining file conflicts after this one (separated from folders).
  final int remainingFiles;

  /// Remaining folder conflicts after this one (separated from files).
  final int remainingFolders;
}

/// Answers one conflict; null cancels the whole operation.
typedef ConflictResolver = Future<ConflictResolution?> Function(NameConflict c);

/// Batch conflict resolver for 1-pass review tables and bulk rules.
typedef BatchConflictResolver = Future<ConflictBatchResolution?> Function(
  List<NameConflict> conflicts,
);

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
class FileOpRunner implements StopAwaited {
  FileOperationsService? _service;

  @override
  String get kind => FileOperationsService.taskKind;

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) => _service!._run(t, ctx);

  /// The run stops after the Drive call in flight. [StopAwaited]: settled any
  /// earlier, a trash still on its way would never be put back.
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

/// A dialog's plan: the intents, how many items it placed, the New Folders it
/// merged into that Drive did not have yet, every answer given and the up-front review, so a re-plan asks nothing twice.
typedef _Placed = ({
  List<_Intent> intents,
  int applied,
  Set<String> unmadeTargets,
  Map<String, ConflictResolution> answers,
  ConflictBatchResolution? batch,
  Map<String, ConflictResolution> reviewed,
});

/// Where a planned arrival will sit; `arrives` is the id new to the folder: the
/// item moved, or the new copy.
typedef _Place = ({String? folder, String name, Object? arrives});

/// `earlier` holds the batches of the same user action committed before
/// `batchId`; one Undo reverses them all.
typedef _Entry = ({
  String batchId,
  List<String> earlier,
  String label,
  Set<String> ids,
});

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
  var _redoEpoch = 0;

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

  bool get canRedo => _redo.isNotEmpty;

  /// Action names, such as "Rename" or "Move to Trash"; the UI adds "Undo".
  String? get undoLabel => _undo.lastOrNull?.label;
  String? get redoLabel => _redo.lastOrNull?.label;

  /// Ids with unsettled ops ("Saving…").
  Set<String> get pendingIds => Set.unmodifiable(_latest.keys);

  var _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _tasks.removeListener(_onTasks);
    _recoveryTimer?.cancel();
    super.dispose();
  }

  /// Refreshes the UI unless the service is gone: async continuations and the
  /// recovery timer can land after it.
  void _notify() {
    if (_disposed) return;
    notifyListeners();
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
      // Parent unknown (shared): `IS NULL` would match unrelated items.
      if (item.parentId == null) continue;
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

  /// Where file [id] is and whether another file shares that place: a
  /// download, which names its source by path, could then fetch either.
  /// Null if it is not in My Drive. Throws [TaskError] if Drive says it is
  /// gone, as a download by the indexed path could fetch another file.
  Future<DownloadSource?> placeOf(String id) async {
    final here = await _placeNow(id, forDownload: true);
    if (here == null) return null;
    final (:name, :relPath, :trashed, :folderId) = here;
    if (folderId != null && await _hasNamesake(id, folderId, name, trashed)) {
      return (
        name: name,
        relPath: relPath,
        trashed: trashed,
        folderId: folderId,
        shared: true,
      );
    }
    // Two folders can share a path too; only the index knows those. A folder
    // not synced yet leaves [relPath] a bare name, which is no path to match.
    var shared = false;
    for (final r in _db.select(
      'SELECT id FROM files WHERE rel_path = ? AND trashed = ? '
      'AND in_my_drive = 1 AND id != ?',
      [
        folderId != null && _mountPath(folderId) == null ? null : relPath,
        trashed ? 1 : 0,
        id,
      ],
    )) {
      final other = await _placeNow(r['id'] as String);
      if (other?.relPath == relPath && other?.trashed == trashed) {
        shared = true;
        break;
      }
    }
    return (
      name: name,
      relPath: relPath,
      trashed: trashed,
      folderId: folderId,
      shared: shared,
    );
  }

  /// Asks Drive, as a file that took this name since the last sync is not in
  /// the index under it. False when Drive cannot say.
  Future<bool> _hasNamesake(
    String id,
    String folderId,
    String name,
    bool trashed,
  ) async {
    try {
      return await _drive.hasNamesake(
        id,
        folderId: folderId,
        leaf: rcloneSanitizeName(name),
        trashed: trashed,
      );
    } on DriveWriteError catch (e) {
      AppLogger.instance.warn(
        'FileOperationsService',
        'Could not ask Drive who shares the name of $id; using the index',
        e,
      );
      return false;
    }
  }

  /// Asks Drive, so a change made elsewhere counts before the next sync. The
  /// index answers, without a folderId, when Drive cannot, or for a folder not
  /// synced yet. [forDownload] instead names such a folder by id, with the bare
  /// name as `relPath`, and throws if Drive says [id] is gone.
  Future<({String name, String relPath, bool trashed, String? folderId})?>
  _placeNow(String id, {bool forDownload = false}) async {
    await Future.wait(_unsettled({id})); // our own rename, on its way
    try {
      final live = await _drive.get(id);
      if (live == null) {
        if (!forDownload) return null;
        throw const TaskError('This item is no longer on Google Drive.');
      }
      final folderId = live.parents.firstOrNull;
      final folder = _mountPath(folderId);
      if (folder != null || (forDownload && folderId != null)) {
        final name = rcloneSanitizeName(live.name);
        return (
          name: live.name,
          relPath: folder == null || folder.isEmpty ? name : '$folder/$name',
          trashed: live.trashed,
          folderId: folderId,
        );
      }
    } on DriveWriteError catch (e) {
      AppLogger.instance.warn(
        'FileOperationsService',
        'Could not ask Drive where $id is; using the index',
        e,
      );
    }
    final r = _db.select(
      'SELECT name, rel_path, trashed FROM files '
      'WHERE id = ? AND in_my_drive = 1 AND rel_path IS NOT NULL',
      [id],
    ).firstOrNull;
    if (r == null) return null;
    return (
      name: r['name'] as String,
      relPath: r['rel_path'] as String,
      trashed: r['trashed'] == 1,
      folderId: null,
    );
  }

  Future<OpResult> move(
    List<String> ids,
    String destFolderId, {
    ConflictResolver? onConflict,
  }) => _move(ids, destFolderId, onConflict);

  Future<OpResult> moveBatch(
    List<String> ids,
    String destFolderId, {
    ConflictResolver? onConflict,
    BatchConflictResolver? onBatchConflict,
    bool nonBlocking = true,
    int? remainingQuotaBytes,
  }) => _move(
    ids,
    destFolderId,
    onConflict,
    onBatchConflict: onBatchConflict,
    nonBlocking: nonBlocking,
    remainingQuotaBytes: remainingQuotaBytes,
  );

  Future<OpResult> _move(
    List<String> ids,
    String destFolderId,
    ConflictResolver? onConflict, {
    BatchConflictResolver? onBatchConflict,
    bool nonBlocking = false,
    int? remainingQuotaBytes,
  }) async {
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
    List<_Intent> placeAs(_Item i, String name) => [
      if (name != i.name)
        (kind: OpKind.rename, id: i.id, after: {'name': name}),
      (kind: OpKind.move, id: i.id, after: {'parent_id': destFolderId}),
    ];
    final names = _names(destFolderId);
    if (nonBlocking) {
      return _commitNonBlocking(
        label: 'Move',
        totalCount: items.length,
        incoming: moving,
        dest: destFolderId,
        names: names,
        onConflict: onConflict,
        onBatchConflict: onBatchConflict,
        remainingQuotaBytes: remainingQuotaBytes,
        placeAs: placeAs,
      );
    }
    // The dialog runs before the names lock: it must not wait on a folder
    // creation, and it must not hold other changes behind a slow answer.
    final placed = await _place(
      moving,
      destFolderId,
      names,
      onConflict,
      placeAs,
      onBatchConflict: onBatchConflict,
      remainingQuotaBytes: remainingQuotaBytes,
    );
    if (placed == null) return _cancelled(items.length);
    return _commitPlaced(
      placed,
      dest: destFolderId,
      ids: [for (final i in items) i.id],
      replan: (previous) => _place(
        _reread(moving),
        destFolderId,
        // [names] gained the names the first pass placed: plan afresh.
        _names(destFolderId),
        onConflict,
        placeAs,
        onBatchConflict: onBatchConflict,
        remainingQuotaBytes: remainingQuotaBytes,
        previous: previous,
      ),
      cancelled: () => _cancelled(items.length),
      commit: (plan) => _commit(
        'Move',
        plan.intents,
        applied: plan.applied,
        skipped: items.length - plan.applied,
        requireCreated: plan.unmadeTargets,
        requireFolder: destFolderId,
      ),
    );
  }

  /// Copies files (Drive cannot copy folders). Without [destFolderId], or
  /// into the file's own folder, the copy is named "Copy of X" as Drive does.
  Future<OpResult> copy(
    List<String> fileIds, {
    String? destFolderId,
    ConflictResolver? onConflict,
  }) => copyBatch(
    fileIds,
    destFolderId: destFolderId,
    onConflict: onConflict,
    nonBlocking: false,
  );

  Future<OpResult> copyBatch(
    List<String> fileIds, {
    String? destFolderId,
    ConflictResolver? onConflict,
    BatchConflictResolver? onBatchConflict,
    bool nonBlocking = true,
    int? remainingQuotaBytes,
  }) async {
    final unique = {...fileIds};
    // Ids first: the names lock is never held through a network call.
    final newIds = unique.isEmpty
        ? const <String>[]
        : await _drive.takeIds(unique.length);
    return _copy(
      unique,
      destFolderId,
      onConflict,
      newIds,
      onBatchConflict: onBatchConflict,
      nonBlocking: nonBlocking,
      remainingQuotaBytes: remainingQuotaBytes,
    );
  }

  Future<OpResult> _copy(
    Set<String> fileIds,
    String? destFolderId,
    ConflictResolver? onConflict,
    List<String> newIds, {
    BatchConflictResolver? onBatchConflict,
    bool nonBlocking = false,
    int? remainingQuotaBytes,
  }) async {
    final waits = {
      ...fileIds,
      if (destFolderId != null && _unmade(destFolderId)) destFolderId,
    };
    // Waits for the sources; the prompt itself runs outside the names lock.
    await _naming(waits, () async {});
    final items = [for (final id in fileIds) _item(id)];
    if (items.any((i) => i.isFolder)) {
      throw const FileOpException('Folders can’t be copied.');
    }
    if (destFolderId != null) _checkFolder(destFolderId);
    if (items.isEmpty) return _cancelled(0);
    final newIdOf = {
      for (var k = 0; k < items.length; k++) items[k].id: newIds[k],
    };
    _Intent copyOf(_Item i, String? folder, String name) => (
      kind: OpKind.copy,
      id: i.id,
      after: {'newId': newIdOf[i.id], 'name': name, 'parent_id': folder},
    );

    /// [made] in the order of [fileIds], as [OpResult.newIds] promises.
    List<String> inOrder(Iterable<Object?> made) {
      final set = made.toSet();
      return [
        for (final i in items)
          if (set.contains(newIdOf[i.id])) newIdOf[i.id]!,
      ];
    }

    List<String> idsOf(List<_Intent> intents) => inOrder([
      for (final i in intents)
        if (i.kind == OpKind.copy) i.after['newId'],
    ]);
    bool isLocal(_Item i) => destFolderId == null || destFolderId == i.parentId;
    final elsewhere = <({_Item item, String incomingId})>[
      for (final i in items)
        if (!isLocal(i)) (item: i, incomingId: newIdOf[i.id]!),
    ];

    /// The "Copy of" copies, named against [namesIn].
    List<_Intent> localCopies(Map<String?, Map<String, String>> namesIn) => [
      for (final i in items.where(isLocal))
        () {
          final taken = namesIn[i.parentId] ??= _names(i.parentId);
          final name = freeName(
            'Copy of ${i.name}',
            (c) => taken.containsKey(c.toLowerCase()),
          );
          taken[name.toLowerCase()] = newIdOf[i.id]!;
          return copyOf(i, i.parentId, name);
        }(),
    ];

    Future<_Placed?> place(
      List<({_Item item, String incomingId})> incoming,
      Map<String, String> names, [
      _Placed? previous,
    ]) => _place(
      incoming,
      destFolderId!,
      names,
      onConflict,
      (i, name) => [copyOf(i, destFolderId, name)],
      onBatchConflict: onBatchConflict,
      remainingQuotaBytes: remainingQuotaBytes,
      previous: previous,
    );

    if (nonBlocking && elsewhere.isNotEmpty) {
      final conflicting = <({_Item item, String incomingId})>[];
      final firstResult = await _naming(waits, () async {
        _checkFolder(destFolderId!);
        final namesIn = <String?, Map<String, String>>{};
        final intents = localCopies(namesIn);
        final destNames = namesIn[destFolderId] ??= _names(destFolderId);
        for (final entry in elsewhere) {
          final lower = entry.item.name.toLowerCase();
          if (destNames.containsKey(lower)) {
            conflicting.add(entry);
          } else {
            destNames[lower] = entry.incomingId;
            intents.add(copyOf(entry.item, destFolderId, entry.item.name));
          }
        }
        return intents.isEmpty
            ? null
            : await _commit(
                'Copy',
                intents,
                applied: intents.length,
                newIds: idsOf(intents),
              );
      });
      if (conflicting.isEmpty) return _rest(firstResult, items.length);
      final placed = await place(conflicting, _names(destFolderId));
      if (placed == null) return _rest(firstResult, items.length);
      return _commitPlaced(
        placed,
        dest: destFolderId,
        ids: [for (final entry in conflicting) entry.item.id],
        replan: (previous) =>
            place(conflicting, _names(destFolderId), previous),
        cancelled: () => _rest(firstResult, items.length),
        commit: (plan) async {
          final secondResult = await _commit(
            'Copy',
            plan.intents,
            applied: plan.applied,
            joins: firstResult?.batchId,
            requireFolder: destFolderId,
            newIds: idsOf(plan.intents),
          );
          final applied = (firstResult?.applied ?? 0) + secondResult.applied;
          return OpResult(
            batchId: secondResult.batchId ?? firstResult?.batchId,
            applied: applied,
            skipped: items.length - applied,
            newIds: inOrder([...?firstResult?.newIds, ...secondResult.newIds]),
            settled: Future.wait([
              if (firstResult != null) firstResult.settled,
              secondResult.settled,
            ]).then((r) => r.every((ok) => ok)),
          );
        },
      );
    }

    Future<_Placed?> planAll([_Placed? previous]) async {
      final namesIn = <String?, Map<String, String>>{};
      final local = localCopies(namesIn);
      final placed = elsewhere.isEmpty
          ? null
          : await place(
              elsewhere,
              namesIn[destFolderId] ??= _names(destFolderId),
              previous,
            );
      if (elsewhere.isNotEmpty && placed == null) return null;
      return (
        intents: [...local, ...?placed?.intents],
        applied: local.length + (placed?.applied ?? 0),
        unmadeTargets: const <String>{},
        answers: placed?.answers ?? {},
        batch: placed?.batch,
        reviewed: placed?.reviewed ?? {},
      );
    }

    final plan = await planAll();
    if (plan == null) return _cancelled(items.length);
    return _commitPlaced(
      plan,
      dest: destFolderId,
      ids: fileIds,
      replan: planAll,
      cancelled: () => _cancelled(items.length),
      commit: (plan) => _commit(
        'Copy',
        plan.intents,
        applied: plan.applied,
        skipped: items.length - plan.applied,
        requireFolder: destFolderId,
        newIds: idsOf(plan.intents),
      ),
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
    return _naming([
      if (_unmade(parentId)) parentId,
    ], () => _newFolder(parentId, name, id));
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
    final older = {for (final x in from) x.batchId};
    _notify();
    // Keeps the entry so the user can retry, below any newer one.
    final redoEpoch = _redoEpoch;
    void putBack() {
      // A newer change emptied Redo: a failed redo must not come back.
      if (identical(from, _redo) && redoEpoch != _redoEpoch) return;
      // Entries not in `older` were pushed since: e goes below the first.
      final at = from.indexWhere((x) => !older.contains(x.batchId));
      from.insert(at < 0 ? from.length : at, e);
      _notify();
    }

    // Kept, still owed, below the newer entries that touch its items.
    void holdBack() {
      final at = from.indexWhere((x) => x.ids.any(e.ids.contains));
      from.insert(at < 0 ? from.length : at, e);
      _notify();
    }

    final b = _Batch('undo:${e.batchId}', e.ids, e.label);
    await _claim(b); // waits for e's own batch and any later one
    final List<int> opIds;
    try {
      opIds = _journal.undoBatch(
        e.batchId,
        earlier: e.earlier,
        // An inverse must not jump ahead of a newer change still owed its own
        // undo: a retained entry would then replay that change forward.
        keep: (id) => !_journal.owesNewer(_journal.get(id).fileId, id),
      );
    } catch (_) {
      _settle(b, false);
      putBack();
      rethrow;
    }
    if (opIds.isEmpty) {
      _settle(b, true);
      // Nothing to run: either e is already undone, or its inverses are owed
      // behind a newer change on the same items, which goes first.
      if (_journal.canUndoBatch(e.batchId)) holdBack();
      return true;
    }
    b.opIds = opIds;
    for (final id in opIds) {
      final op = _journal.get(id);
      _capture(b, op.kind, op.fileId, op.after);
    }
    final undone = (
      batchId: b.id,
      earlier: const <String>[],
      label: e.label,
      ids: e.ids,
    );
    // Not all landed: e is still owed; the inverse stays while any of its
    // items (from this or an earlier try under the same id) can be reversed.
    unawaited(
      b.done.future.then((ok) {
        if (ok) return;
        if (!_journal.canUndoBatch(b.id)) {
          to.removeWhere((x) => x.batchId == b.id);
          _notify(); // putBack may return before notifying
        }
        putBack();
      }),
    );
    _applyAndEnqueue(b, () {
      // A retry reuses b.id: one entry covers every try.
      to.removeWhere((x) => x.batchId == b.id);
      _push(to, undone);
    });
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
  Future<void> recoverAtLaunch() {
    if (_disposed) return Future<void>.value();
    return _recovering ??= _recover().whenComplete(() => _recovering = null);
  }

  /// Blocks the ids of unfinished ops until recovery settles them, while
  /// loading complete journal batches (including already-settled ops) so
  /// Replace rollbacks retain completed trash ops across restarts.
  void _holdUnfinished() {
    final seenBatches = <String>{};
    for (final op in _journal.unfinished(upTo: _upTo)) {
      final batchId = op.batchId;
      final id = batchId ?? 'op${op.id}';
      final b = _held.putIfAbsent(id, () => _Batch(id, {}, 'Saving changes'));
      b.ids.addAll(_touched(op.kind, op.fileId, op.newId));
      if (batchId == null) {
        _holdSingleOp(b, op);
      } else if (seenBatches.add(batchId)) {
        _holdFullBatch(b, batchId);
      }
    }
    for (final b in _held.values) {
      for (final id in b.ids) {
        _latest[id] = b;
      }
    }
  }

  void _holdSingleOp(_Batch b, OpRow op) {
    b.opIds = [...b.opIds, op.id];
    _capture(
      b,
      op.kind,
      op.fileId,
      op.after,
      oldParent: op.before['parent_id'] as String?,
    );
  }

  void _holdFullBatch(_Batch b, String batchId) {
    final fullBatch = _journal.batchOps(batchId, upTo: _upTo);
    b.opIds = [for (final member in fullBatch) member.id];
    for (final member in fullBatch) {
      // A Replace's original, even trashed already: it may be put back.
      if (member.after['replacedBy'] != null) b.ids.add(member.fileId);
      _capture(
        b,
        member.kind,
        member.fileId,
        member.after,
        oldParent: member.before['parent_id'] as String?,
      );
    }
  }

  Future<void> _recover() async {
    if (_recovered || _disposed) return;
    _recoveryTimer?.cancel();
    final RecoveryReport report;
    try {
      report = await _journal.recover(_drive, upTo: _upTo);
    } catch (e, st) {
      final delay = Duration(
        seconds: math.min(900, 30 * (1 << math.min(_recoveryRetries++, 5))),
      );
      AppLogger.instance.error(
        'FileOperationsService',
        'Journal recovery failed; retrying in ${delay.inSeconds}s',
        e,
        st,
      );
      // Nothing may be scheduled once the service is gone.
      if (_disposed) return;
      _recoveryTimer = _timer(delay, () => unawaited(recoverAtLaunch()));
      return;
    }
    // The await let the service be disposed: stop before touching anything.
    if (_disposed) return;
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

  Future<OpResult> _commitNonBlocking({
    required String label,
    required int totalCount,
    required List<({_Item item, String incomingId})> incoming,
    required String dest,
    required Map<String, String> names,
    required ConflictResolver? onConflict,
    required BatchConflictResolver? onBatchConflict,
    required int? remainingQuotaBytes,
    required List<_Intent> Function(_Item item, String name) placeAs,
  }) async {
    final immediateIntents = <_Intent>[];
    final conflicting = <({_Item item, String incomingId})>[];
    var immediateApplied = 0;
    for (final entry in incoming) {
      final lower = entry.item.name.toLowerCase();
      if (names.containsKey(lower)) {
        conflicting.add(entry);
      } else {
        names[lower] = entry.incomingId;
        immediateIntents.addAll(placeAs(entry.item, entry.item.name));
        immediateApplied++;
      }
    }
    // Items with no rival land at once, before the review: the conflict
    // prompt must not hold them, and it must not hold a folder creation.
    final firstResult = immediateIntents.isEmpty
        ? null
        : await _commit(label, immediateIntents, applied: immediateApplied);
    if (conflicting.isEmpty) return _rest(firstResult, totalCount);
    final placed = await _place(
      conflicting,
      dest,
      names,
      onConflict,
      placeAs,
      onBatchConflict: onBatchConflict,
      remainingQuotaBytes: remainingQuotaBytes,
    );
    if (placed == null) return _rest(firstResult, totalCount);
    return _commitPlaced(
      placed,
      dest: dest,
      ids: [for (final entry in incoming) entry.item.id],
      // [names] gained the names planned so far: plan afresh.
      replan: (previous) => _place(
        _reread(conflicting),
        dest,
        _names(dest),
        onConflict,
        placeAs,
        onBatchConflict: onBatchConflict,
        remainingQuotaBytes: remainingQuotaBytes,
        previous: previous,
      ),
      cancelled: () => _rest(firstResult, totalCount),
      commit: (plan) async {
        final secondResult = await _commit(
          label,
          plan.intents,
          applied: plan.applied,
          joins: firstResult?.batchId,
          requireCreated: plan.unmadeTargets,
          requireFolder: dest,
        );
        final totalApplied = (firstResult?.applied ?? 0) + secondResult.applied;
        return OpResult(
          batchId: secondResult.batchId ?? firstResult?.batchId,
          applied: totalApplied,
          skipped: totalCount - totalApplied,
          settled: Future.wait([
            if (firstResult != null) firstResult.settled,
            secondResult.settled,
          ]).then((r) => r.every((ok) => ok)),
        );
      },
    );
  }

  /// Asks about each name conflict in [dest] and returns the intents, or null
  /// if the resolver cancelled. [names] (lowercased name -> id) gains the
  /// names placed, so later items conflict with earlier ones.
  Future<_Placed?> _place(
    List<({_Item item, String incomingId})> incoming,
    String dest,
    Map<String, String> names,
    ConflictResolver? onConflict,
    List<_Intent> Function(_Item item, String name) placeAs, {
    BatchConflictResolver? onBatchConflict,
    int? remainingQuotaBytes,
    _Placed? previous,
  }) async {
    final resolve = onConflict ?? _resolver;
    ConflictResolution? forAllFile;
    ConflictResolution? forAllFolder;
    final intents = <_Intent>[];
    final unmadeTargets = <String>{};
    final answersOut = <String, ConflictResolution>{...?previous?.answers};
    var applied = 0;

    var batch = previous?.batch;
    final batchMap = <String, ConflictResolution>{...?previous?.reviewed};
    if (onBatchConflict != null && previous == null) {
      final conflicts = <NameConflict>[];
      final previewTaken = Map<String, String>.from(names);
      final previewNames = <String, Map<String, String>>{};
      final slice = Stopwatch()..start();
      for (var k = 0; k < incoming.length; k++) {
        final (:item, :incomingId) = incoming[k];
        final existing = previewTaken[item.name.toLowerCase()];
        if (existing != null) {
          conflicts.add(
            _buildNameConflict(
              id: _conflictId(dest, item, existing),
              item: item,
              existingId: existing,
              dest: dest,
              remaining: 0,
              remainingFiles: 0,
              remainingFolders: 0,
              remainingQuotaBytes: remainingQuotaBytes,
              children: item.isFolder && (_find(existing)?.isFolder ?? false)
                  ? await _nestedConflicts(
                      item.id,
                      existing,
                      slice,
                      previewNames,
                    )
                  : const [],
            ),
          );
        } else {
          previewTaken[item.name.toLowerCase()] = incomingId;
        }
      }
      if (conflicts.isNotEmpty) {
        batch = await onBatchConflict(conflicts);
        if (batch == null || batch.cancelled) return null;
        for (final c in conflicts) {
          batchMap[c.id] =
              batch.decide(c) ??
              const ConflictResolution(action: ConflictAction.skip);
        }
      }
    }
    final ask =
        resolve ??
        (NameConflict c) async {
          if (onBatchConflict == null) {
            return const ConflictResolution(
              action: ConflictAction.keepBoth,
              applyToAll: true,
            );
          }
          // A pair the review could not list: its rival arrived since.
          final again = await onBatchConflict([c]);
          if (again == null || again.cancelled) return null;
          return again.decide(c) ??
              const ConflictResolution(action: ConflictAction.skip);
        };
    final mergedNames = <String, Map<String, String>>{};

    /// A Rename whose name was taken before the commit: ask again.
    bool outdated(ConflictResolution r, Map<String, String> taken) =>
        previous != null &&
        r.action == ConflictAction.rename &&
        taken.containsKey(r.customName?.trim().toLowerCase());

    Future<ConflictResolution?> asked(NameConflict c) async {
      final known = answersOut[c.id];
      if (known != null &&
          !outdated(known, mergedNames[c.destFolderId] ?? names)) {
        return known;
      }
      final given = await ask(c);
      if (given != null) answersOut[c.id] = given;
      return given;
    }

    Future<ConflictResolution?> resolveOne(
      _Item item,
      String existing,
      int remTotal,
      int remFiles,
      int remFolders,
    ) async {
      // Another item of this batch may have taken the name since the review.
      final id = _conflictId(dest, item, existing);
      final reviewed = batchMap[id];
      if (reviewed != null && !outdated(reviewed, names)) return reviewed;
      final isDir = item.isFolder || (_find(existing)?.isFolder ?? false);
      late final conflict = _buildNameConflict(
        id: id,
        item: item,
        existingId: existing,
        dest: dest,
        remaining: remTotal,
        remainingFiles: remFiles,
        remainingFolders: remFolders,
        remainingQuotaBytes: remainingQuotaBytes,
      );
      final known =
          batch?.decide(conflict) ?? (isDir ? forAllFolder : forAllFile);
      if (known != null && !outdated(known, names)) return known;
      final resolution = await asked(conflict);
      if (resolution == null || resolution.action == ConflictAction.stop) {
        return null;
      }
      if (resolution.applyToAll) {
        if (isDir) {
          forAllFolder = resolution;
        } else {
          forAllFile = resolution;
        }
      }
      return resolution;
    }

    for (var k = 0; k < incoming.length; k++) {
      final (:item, :incomingId) = incoming[k];
      // A source that reached [dest] while the prompt was open is not its own
      // rival: a move has nothing left to do, a copy is a "Copy of" there.
      final arrived = _find(item.id)?.parentId == dest;
      if (arrived && incomingId == item.id) continue;
      var name = arrived
          ? freeName(
              'Copy of ${item.name}',
              (c) => names.containsKey(c.toLowerCase()),
            )
          : item.name;
      final existing = names[name.toLowerCase()];
      if (existing != null) {
        var remTotal = 0;
        var remFiles = 0;
        var remFolders = 0;
        for (final e in incoming.skip(k + 1)) {
          final hitId = names[e.item.name.toLowerCase()];
          if (hitId != null) {
            remTotal++;
            final hitIsFolder =
                e.item.isFolder || (_find(hitId)?.isFolder ?? false);
            if (hitIsFolder) {
              remFolders++;
            } else {
              remFiles++;
            }
          }
        }
        final choice = await resolveOne(
          item,
          existing,
          remTotal,
          remFiles,
          remFolders,
        );
        if (choice == null) return null;
        switch (choice.action) {
          case ConflictAction.stop:
            return null;
          case ConflictAction.skip:
          case ConflictAction.resume:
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
          case ConflictAction.rename:
            final custom = choice.customName?.trim() ?? '';
            if (custom.isEmpty) {
              throw const FileOpException('A name can’t be empty.');
            }
            if (names.containsKey(custom.toLowerCase())) {
              throw FileOpException(
                'The name “$custom” is already taken. '
                'Please choose a different name.',
              );
            }
            name = custom;
          case ConflictAction.merge:
            final existingItem = _find(existing);
            if (item.isFolder && (existingItem?.isFolder ?? false)) {
              if (_unmade(existing)) unmadeTargets.add(existing);
              final merged = await _mergeFolder(
                srcFolderId: item.id,
                destFolderId: existing,
                namesIn: mergedNames,
                unmadeInto: unmadeTargets,
                onConflict: asked,
                batch: batch,
                outdated: outdated,
                forAllFile: () => forAllFile,
                setForAllFile: (r) => forAllFile = r,
                forAllFolder: () => forAllFolder,
                setForAllFolder: (r) => forAllFolder = r,
                remainingQuotaBytes: remainingQuotaBytes,
              );
              if (merged == null) return null;
              // One selected item, however many children it moved.
              if (merged.intents.isNotEmpty) applied++;
              intents.addAll(merged.intents);
              continue;
            }
            // Fallback for non-folder merge: keepBoth.
            name = freeName(name, (c) => names.containsKey(c.toLowerCase()));
        }
      }
      names[name.toLowerCase()] = incomingId;
      intents.addAll(placeAs(item, name));
      applied++;
    }
    return (
      intents: intents,
      applied: applied,
      unmadeTargets: unmadeTargets,
      answers: answersOut,
      batch: batch,
      reviewed: batchMap,
    );
  }

  /// The New Folders [placed] enters whose creation a batch still holds: the
  /// wait must cover those, and a creation that settles as refused leaves a
  /// folder there is nothing to put items into.
  Set<String> _creating(_Placed placed) =>
      _foldersWithin(placed).where(_settling).toSet();

  /// Whether a New Folder's creation has not settled yet: a batch still holds
  /// it, or its task is still working on it.
  bool _settling(String folder) =>
      _unsettled({folder}).isNotEmpty || _creationTasks({folder}).isNotEmpty;

  /// The creation tasks working on [folders], so a wait covers a creation
  /// that Drive has not settled yet whether it will take.
  Set<int> _creationTasks(Set<String> folders) {
    if (folders.isEmpty) return const {};
    final out = <int>{};
    for (final t in _tasks.live) {
      if (t.state.isTerminal) continue;
      if (t.args['ids'] case final List<Object?> ops) {
        for (final opId in ops) {
          final op = opId is int ? _journal.getOrNull(opId) : null;
          if (op != null &&
              op.kind == OpKind.createFolder &&
              folders.contains(op.newId)) {
            out.add(t.id);
          }
        }
      }
    }
    return out;
  }

  /// The folders [placed] enters, merge targets and destinations alike.
  Set<String> _foldersWithin(_Placed placed) => {
    ...placed.unmadeTargets,
    for (final i in placed.intents)
      if (i.after['parent_id'] case final String parent) parent,
  };

  /// [moves] as the index names them now: a move keeps the item's own name, so
  /// a plan made from an old one would never pass [_recheck].
  List<({_Item item, String incomingId})> _reread(
    List<({_Item item, String incomingId})> moves,
  ) => [
    for (final m in moves) (item: _item(m.item.id), incomingId: m.incomingId),
  ];

  /// Commits [placed] under the names lock once it still fits the index. If it
  /// no longer does, [replan] runs with the lock released, so a prompt never
  /// holds it. Answers are reused; conflict ids name the rival, so a new rival
  /// is asked about.
  Future<OpResult> _commitPlaced(
    _Placed placed, {
    required String? dest,
    required Iterable<String> ids,
    required Future<_Placed?> Function(_Placed previous) replan,
    required OpResult Function() cancelled,
    required Future<OpResult> Function(_Placed plan) commit,
  }) async {
    var plan = placed;
    while (true) {
      // All skipped: nothing to check or commit, whatever became of [dest].
      if (plan.intents.isEmpty) return cancelled();
      final result = await _naming<OpResult?>(
        _namingKeys(plan, dest, ids),
        () async {
          // The prompt let the destination be trashed, or its New Folder
          // reverted: nothing may be committed into a folder that is gone.
          if (dest != null) _checkFolder(dest);
          final current = _recheck(plan);
          return current == null ? null : await commit(current);
        },
      );
      if (result != null) return result;
      final next = await replan(plan);
      if (next == null) return cancelled();
      plan = next;
    }
  }

  Set<String> _namingKeys(_Placed plan, String? dest, Iterable<String> ids) => {
    ...ids,
    if (dest != null && _unmade(dest)) dest,
    ..._creating(plan),
    for (final i in plan.intents) i.id,
  };

  /// [plan] against the index as it is now. A Replace whose rival no longer
  /// holds the name is dropped; null if another item holds a planned name, or a
  /// folder to be entered is gone, so it must be planned again.
  _Placed? _recheck(_Placed plan) {
    if (plan.unmadeTargets.any((f) => !_folderAvailable(f))) return null;
    final places = _plannedPlaces(plan);
    if (places == null) return null;
    final names = <String?, Map<String, String>>{};
    String? holder(String? folder, String name) =>
        (names[folder] ??= _names(folder))[name];
    final rivals = _sortRivals(plan, places, holder);
    if (rivals == null || _collides(places, rivals.trashed, holder)) {
      return null;
    }
    final spared = rivals.spared;
    if (spared.isEmpty) return plan;
    return (
      intents: [
        for (final i in plan.intents)
          if (i.kind != OpKind.trash || !spared.contains(i.id)) i,
      ],
      applied: plan.applied,
      unmadeTargets: plan.unmadeTargets,
      answers: plan.answers,
      batch: plan.batch,
      reviewed: plan.reviewed,
    );
  }

  /// Where each item [plan] moves or copies will sit, by source id; null if a
  /// folder to move into is gone.
  Map<String, _Place>? _plannedPlaces(_Placed plan) {
    final renamed = {
      for (final i in plan.intents)
        if (i.kind == OpKind.rename) i.id: i.after['name']! as String,
    };
    final places = <String, _Place>{};
    // Many moves share a destination: ask about each folder once.
    final available = <String, bool>{};
    for (final i in plan.intents) {
      final folder = i.after['parent_id'] as String?;
      if (i.kind == OpKind.move) {
        if (!(available[folder!] ??= _folderAvailable(folder))) return null;
        final name = renamed[i.id] ?? _item(i.id).name;
        places[i.id] = (
          folder: folder,
          name: name.toLowerCase(),
          arrives: i.id,
        );
      } else if (i.kind == OpKind.copy) {
        final name = i.after['name']! as String;
        places[i.id] = (
          folder: folder,
          name: name.toLowerCase(),
          arrives: i.after['newId'],
        );
      }
    }
    return places;
  }

  /// Splits [plan]'s Replace targets into those still to be trashed and those
  /// no longer in the way; null if an arriving rival moved apart.
  ({Set<String> trashed, Set<String> spared})? _sortRivals(
    _Placed plan,
    Map<String, _Place> places,
    String? Function(String? folder, String name) holder,
  ) {
    // By arrival id: a copy's source may itself be an existing file replaced here.
    final arriving = {for (final at in places.values) at.arrives: at};
    final trashed = <String>{};
    final spared = <String>{};
    for (final i in plan.intents) {
      if (i.kind != OpKind.trash) continue;
      final at = places[i.after['replacedBy']];
      // A rival from this same batch is not in the folder yet. If it or its
      // replacement was renamed meanwhile, it no longer has to give way.
      final rival = arriving[i.id];
      if (at != null &&
          rival != null &&
          (rival.folder, rival.name) != (at.folder, at.name)) {
        return null;
      }
      final gone =
          at != null && rival == null && holder(at.folder, at.name) != i.id;
      (gone ? spared : trashed).add(i.id);
    }
    return (trashed: trashed, spared: spared);
  }

  bool _collides(
    Map<String, _Place> places,
    Set<String> trashed,
    String? Function(String? folder, String name) holder,
  ) {
    final claimed = <(String?, String)>{};
    for (final at in places.values) {
      // Two arrivals must not share a name, unless one of them replaces the other.
      if (!trashed.contains(at.arrives) && !claimed.add((at.folder, at.name))) {
        return true;
      }
      final other = holder(at.folder, at.name);
      if (other != null && other != at.arrives && !trashed.contains(other)) {
        return true;
      }
    }
    return false;
  }

  List<_Item> _childrenOf(String folderId) => [
    for (final r in _db.select(
      'SELECT id, name, parent_id, trashed, starred, 0 AS folder '
      'FROM files WHERE parent_id = ?1 AND trashed = 0 '
      'UNION ALL '
      'SELECT id, name, parent_id, trashed, 0, 1 AS folder '
      'FROM folders WHERE parent_id = ?1 AND trashed = 0',
      [folderId],
    ))
      (
        id: r['id'] as String,
        name: r['name'] as String,
        parentId: r['parent_id'] as String?,
        isFolder: r['folder'] == 1,
        trashed: r['trashed'] == 1,
        starred: r['starred'] == 1,
      ),
  ];

  /// Holds the rival's id, so an answer never applies to an item that took
  /// its place while the review was open.
  static String _conflictId(String dest, _Item child, String existingId) =>
      '$dest:${child.id}:$existingId';

  /// What [_mergeFolder] would ask about, for a review up front. Yields to
  /// the event loop once [slice] has run for half a frame. [namesIn] is
  /// shared as it is there.
  Future<List<NameConflict>> _nestedConflicts(
    String srcFolderId,
    String destFolderId,
    Stopwatch slice,
    Map<String, Map<String, String>> namesIn,
  ) async {
    final names = namesIn[destFolderId] ??= _names(destFolderId);
    final out = <NameConflict>[];
    for (final child in _childrenOf(srcFolderId)) {
      if (slice.elapsedMilliseconds >= 8) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
      final lower = child.name.toLowerCase();
      final existingId = names[lower];
      if (existingId == null) {
        names[lower] = child.id;
        continue;
      }
      out.add(
        _buildNameConflict(
          id: _conflictId(destFolderId, child, existingId),
          item: child,
          existingId: existingId,
          dest: destFolderId,
          remaining: 0,
          remainingFiles: 0,
          remainingFolders: 0,
          children: child.isFolder && (_find(existingId)?.isFolder ?? false)
              ? await _nestedConflicts(child.id, existingId, slice, namesIn)
              : const [],
        ),
      );
    }
    return out;
  }

  /// Recursively merges [srcFolderId] into [destFolderId], moving unique
  /// children and resolving clashes. A clashing subfolder merges too, unless
  /// a batch or apply-to-all answer says otherwise. [namesIn] holds the names
  /// planned per folder, so two merges into one folder see each other's items.
  Future<({List<_Intent> intents, bool hasSkipped})?> _mergeFolder({
    required String srcFolderId,
    required String destFolderId,
    required Map<String, Map<String, String>> namesIn,
    required Set<String> unmadeInto,
    required ConflictResolver onConflict,
    required ConflictBatchResolution? batch,
    required bool Function(ConflictResolution, Map<String, String>) outdated,
    required ConflictResolution? Function() forAllFile,
    required void Function(ConflictResolution?) setForAllFile,
    required ConflictResolution? Function() forAllFolder,
    required void Function(ConflictResolution?) setForAllFolder,
    int? remainingQuotaBytes,
  }) async {
    final children = _childrenOf(srcFolderId);
    final destNames = namesIn[destFolderId] ??= _names(destFolderId);
    final intents = <_Intent>[];
    var hasSkipped = false;

    for (var k = 0; k < children.length; k++) {
      final child = children[k];
      final existingId = destNames[child.name.toLowerCase()];
      if (existingId == null) {
        destNames[child.name.toLowerCase()] = child.id;
        intents.add((
          kind: OpKind.move,
          id: child.id,
          after: {'parent_id': destFolderId},
        ));
        continue;
      }

      final existingItem = _find(existingId);
      final existingIsFolder = existingItem?.isFolder ?? false;
      final bothFolders = child.isFolder && existingIsFolder;
      final isDir = child.isFolder || existingIsFolder;
      final id = _conflictId(destFolderId, child, existingId);
      late final conflict = _buildNameConflict(
        id: id,
        item: child,
        existingId: existingId,
        dest: destFolderId,
        remaining: children
            .skip(k + 1)
            .where((e) => destNames.containsKey(e.name.toLowerCase()))
            .length,
        remainingFiles: children
            .skip(k + 1)
            .where(
              (e) => !e.isFolder && destNames.containsKey(e.name.toLowerCase()),
            )
            .length,
        remainingFolders: children
            .skip(k + 1)
            .where(
              (e) => e.isFolder && destNames.containsKey(e.name.toLowerCase()),
            )
            .length,
        remainingQuotaBytes: remainingQuotaBytes,
      );
      var choice =
          batch?.perConflict[id] ??
          batch?.decide(conflict) ??
          (isDir ? forAllFolder() : forAllFile());
      // Unless reviewed against a rival since replaced: ask again, as files do.
      if (choice == null &&
          bothFolders &&
          !(batch?.perConflict.keys.any(
                (k) => k.startsWith('$destFolderId:${child.id}:'),
              ) ??
              false)) {
        choice = const ConflictResolution(action: ConflictAction.merge);
      }
      if (choice == null || outdated(choice, destNames)) {
        choice = await onConflict(conflict);
        if (choice == null || choice.action == ConflictAction.stop) {
          return null;
        }
        if (choice.applyToAll) {
          if (isDir) {
            setForAllFolder(choice);
          } else {
            setForAllFile(choice);
          }
        }
      }

      var targetName = child.name;
      switch (choice.action) {
        case ConflictAction.stop:
          return null;
        case ConflictAction.skip:
        case ConflictAction.resume:
          hasSkipped = true;
          continue;
        case ConflictAction.replace:
          intents.add((
            kind: OpKind.trash,
            id: existingId,
            after: {'trashed': 1, 'replacedBy': child.id},
          ));
        case ConflictAction.merge when bothFolders:
          if (_unmade(existingId)) unmadeInto.add(existingId);
          final sub = await _mergeFolder(
            srcFolderId: child.id,
            destFolderId: existingId,
            namesIn: namesIn,
            unmadeInto: unmadeInto,
            onConflict: onConflict,
            batch: batch,
            outdated: outdated,
            forAllFile: forAllFile,
            setForAllFile: setForAllFile,
            forAllFolder: forAllFolder,
            setForAllFolder: setForAllFolder,
            remainingQuotaBytes: remainingQuotaBytes,
          );
          if (sub == null) return null;
          intents.addAll(sub.intents);
          if (sub.hasSkipped) hasSkipped = true;
          continue;
        case ConflictAction.keepBoth:
        case ConflictAction.merge:
          targetName = freeName(
            child.name,
            (c) => destNames.containsKey(c.toLowerCase()),
          );
        case ConflictAction.rename:
          final custom = choice.customName?.trim() ?? '';
          if (custom.isEmpty) {
            throw const FileOpException('A name can’t be empty.');
          }
          if (destNames.containsKey(custom.toLowerCase())) {
            throw FileOpException(
              'The name “$custom” is already taken. '
              'Please choose a different name.',
            );
          }
          targetName = custom;
      }
      destNames[targetName.toLowerCase()] = child.id;
      if (targetName != child.name) {
        intents.add((
          kind: OpKind.rename,
          id: child.id,
          after: {'name': targetName},
        ));
      }
      intents.add((
        kind: OpKind.move,
        id: child.id,
        after: {'parent_id': destFolderId},
      ));
    }

    if (!hasSkipped) {
      intents.add((
        kind: OpKind.trash,
        id: srcFolderId,
        // A refused move or an unindexed child is still inside: keep both.
        after: const {'trashed': 1, 'requireEmptyFolder': true},
      ));
    }
    return (intents: intents, hasSkipped: hasSkipped);
  }

  /// Runs [body] after every earlier one has finished, failed or not. Waits
  /// for [ids]' unsettled batches first, so the lock is not held through them.
  Future<T> _naming<T>(Iterable<String> ids, Future<T> Function() body) async {
    final wanted = {...ids};
    for (var p = _unsettled(wanted); p.isNotEmpty; p = _unsettled(wanted)) {
      await Future.wait(p);
    }
    // A creation's row settles after its batch does: wait for the task itself,
    // so what the body plans against is what Drive ended up with.
    await _tasks.whenStopped(_creationTasks(wanted));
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

  /// [first], the batch committed before the conflict prompt, with every
  /// other item of [total] counted as skipped.
  OpResult _rest(OpResult? first, int total) => first == null
      ? _cancelled(total)
      : OpResult(
          batchId: first.batchId,
          applied: first.applied,
          skipped: total - first.applied,
          newIds: first.newIds,
          settled: first.settled,
        );

  /// The ordering rule, then record, apply locally, refresh the UI, enqueue.
  /// Shares one Undo with batch [joins], unless a later change touched the
  /// same items or a folder Undo puts them back in, and must be undone first.
  Future<OpResult> _commit(
    String label,
    List<_Intent> intents, {
    required int applied,
    int skipped = 0,
    List<String> newIds = const [],
    bool undoable = true,
    String? joins,
    Set<String> requireCreated = const {},
    String? requireFolder,
  }) async {
    if (intents.isEmpty) return _cancelled(skipped);
    // A prompt answered after dispose must settle the caller, not claim a
    // batch the closed centre can never run.
    if (_disposed) return _cancelled(skipped);
    // A folder the dialog merged into while Drive did not have it yet: the
    // wait above saw it settle, so check it exists before recording against it.
    final unmade = {..._unmadeTargets(intents), ...requireCreated};
    final b = _Batch(_newBatchId(), {
      for (final i in intents)
        ..._touched(i.kind, i.id, i.after['newId'] as String?),
      ...unmade,
    }, label);
    await _claim(b);
    // Drive refused one meanwhile: it is gone, so nothing may go in it, and a
    // held prompt may have let the destination itself be trashed.
    final destTrashed =
        requireFolder != null && !_folderAvailable(requireFolder);
    if (unmade.any((f) => _find(f) == null) || destTrashed) {
      _settle(b, false);
      throw const FileOpException('That folder is no longer available.');
    }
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
      final at = _undo.indexWhere((e) => e.batchId == joins);
      final needed = at < 0 ? const <String>{} : _undoNeeds(_undo[at]);
      final first =
          at >= 0 && !_undo.skip(at + 1).any((e) => e.ids.any(needed.contains))
          ? _undo.removeAt(at)
          : null;
      _push(_undo, (
        batchId: b.id,
        earlier: [?first?.batchId],
        label: label,
        ids: {...?first?.ids, ...b.ids},
      ));
      _redo.clear();
      _redoEpoch++;
    });
    return OpResult(
      batchId: b.id,
      applied: applied,
      skipped: skipped,
      newIds: newIds,
      settled: b.done.future,
    );
  }

  /// The items of [e] and every folder above where they are or were.
  Set<String> _undoNeeds(_Entry e) {
    final out = {...e.ids};
    final seen = <String>{};
    for (final op in _journal.batchOps(e.batchId)) {
      for (final state in [op.before, op.after]) {
        var folder = state['parent_id'] as String?;
        while (folder != null && seen.add(folder)) {
          out.add(folder);
          folder = _find(folder)?.parentId;
        }
      }
    }
    return out;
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
      _notify();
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
    _notify();
  }

  /// Each folder [intents] put items in that Drive does not have yet.
  Set<String> _unmadeTargets(List<_Intent> intents) => {
    for (final i in intents)
      i.kind == OpKind.createFolder ? i.id : i.after['parent_id'],
  }.whereType<String>().where(_unmade).toSet();

  /// Whether [folderId] is a New Folder not on Drive yet: Drive refuses an
  /// item put in it before then.
  bool _unmade(String folderId) =>
      _latest.containsKey(folderId) &&
      _db.select(
        'SELECT 1 FROM operations WHERE kind = ? AND state IN (?, ?) '
        "AND json_extract(payload, '\$.after.newId') = ? LIMIT 1",
        [
          OpKind.createFolder.name,
          OpState.pending.db,
          OpState.appliedLocal.db,
          folderId,
        ],
      ).isNotEmpty;

  /// Settlement of the unsettled batches on [ids], other than [self].
  Set<Future<bool>> _unsettled(Set<String> ids, [_Batch? self]) => {
    for (final id in ids)
      if (_latest[id] case final p? when p != self) p.done.future,
  };

  void _settle(_Batch b, bool ok) {
    if (b.done.isCompleted) return;
    b.done.complete(ok);
    _latest.removeWhere((_, v) => v == b);
    _notify();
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
    var ran = false;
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
      ran = true;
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
        throw TaskError(msg, canRetry: _owesPutBack(opIds));
      }
    }
    // A Retry finds its ops undone: only a refused put-back can run again.
    if (!ran && !_allDone(opIds)) return _retryUndone(b, opIds);
    await _finish(b, opIds);
    // A refused put-back leaves the original in the Trash: not saved.
    if (_owesPutBack(opIds)) throw const TaskError(_notRestored);
  }

  /// A Retry of ops already undone: returns if it handed over to a fresh
  /// put-back, else throws.
  Future<void> _retryUndone(_Batch? b, List<int> opIds) async {
    final putBack = opIds.any(
      (id) => _journal.get(id).after['restoreOf'] != null,
    );
    // A put-back's Retry hands over to the fresh one it started.
    if (await _finish(b, opIds, alsoOps: _replaceOps(opIds)) && putBack) {
      return;
    }
    final owed = _owesPutBack(opIds);
    throw TaskError(
      owed ? _notRestored : 'The change was undone. Make it again.',
      canRetry: owed,
    );
  }

  /// The Replace batch a put-back among [opIds] undoes, or [opIds].
  List<int> _replaceOps(List<int> opIds) => [
    for (final id in opIds)
      if (_journal.get(id).after['restoreOf'] case final int t)
        for (final o in _journal.batchOps(_journal.get(t).batchId ?? '')) o.id
      else
        id,
  ];

  bool _owesPutBack(List<int> opIds) =>
      _owedBack([for (final id in _replaceOps(opIds)) _journal.get(id)])
          .isNotEmpty;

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
        _finish(b, ids)
            .catchError((Object e, StackTrace st) {
              AppLogger.instance.error(
                'FileOperationsService',
                'Failed to finish batch ${b.id}',
                e,
                st,
              );
              return false;
            })
            .whenComplete(() => _finishing.remove(b.id)),
      );
    }
  }

  /// Ends a batch: settle, refresh the UI and the mount, kick a quiet sync.
  /// True if it started a put-back. [alsoOps] adds ops outside the batch, such
  /// as the Replace ops a put-back among [opIds] undoes.
  Future<bool> _finish(
    _Batch? b,
    List<int> opIds, {
    List<int> alsoOps = const [],
  }) async {
    final own = b != null && b.opIds.isNotEmpty ? b.opIds : opIds;
    final putBack = _putBackReplaced({...own, ...alsoOps}.toList(), b);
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
    if (rc != null && b != null) await _refreshMount(rc, b);
    unawaited(_kickSyncLogged());
    return putBack;
  }

  /// Tells the mount what [b] changed. rc errors are non-fatal: the next
  /// sync catches the mount up anyway.
  Future<void> _refreshMount(RcloneRcClient rc, _Batch b) async {
    if (b.forget.isNotEmpty) {
      try {
        await rc.forget(dirs: [...b.forget]);
      } catch (e) {
        AppLogger.instance.warn(
          'FileOperationsService',
          'rc.forget failed for batch ${b.id}',
          e,
        );
      }
    }
    if (b.refresh.isNotEmpty) {
      final dirs = [...b.refresh];
      try {
        await rc.call('vfs/refresh', {
          for (var k = 0; k < dirs.length; k++)
            'dir${k == 0 ? '' : k + 1}': dirs[k],
          'recursive': 'false', // rclone rc wants a string here
        });
      } catch (e) {
        AppLogger.instance.warn(
          'FileOperationsService',
          'rc vfs/refresh failed for batch ${b.id}',
          e,
        );
      }
    }
  }

  Future<void> _kickSyncLogged() => _kickSync().then(
    (_) {},
    onError: (Object e, StackTrace st) {
      AppLogger.instance.error(
        'FileOperationsService',
        'Post-batch sync kick failed',
        e,
        st,
      );
    },
  );

  /// Trash ops among [ops] whose Replace never landed its replacement, with
  /// the original still owed back from the Trash.
  Iterable<OpRow> _owedBack(List<OpRow> ops) => ops.where((t) {
    final by = t.after['replacedBy'];
    // A trash whose reply was lost may have reached Drive before the revert.
    final trashed =
        t.state == OpState.done ||
        (t.state == OpState.reverted && _maybeSent.contains(t.id));
    if (t.kind != OpKind.trash || !trashed || by is! String) return false;
    // The placement ops only: a later Replace may trash this very item, and a
    // Restore puts an original back rather than landing a replacement, so it
    // never counts here. Require at least one matching placement op so a
    // missing op never masquerades as a landed replacement.
    final placementOps = ops
        .where(
          (o) =>
              o.fileId == by &&
              o.after['replacedBy'] == null &&
              o.after['restoreOf'] == null,
        )
        .toList();
    final landed =
        placementOps.isNotEmpty &&
        placementOps.every((o) => o.state == OpState.done);
    if (landed) return false;
    // A later trash or restore of it, such as a put-back, decides instead.
    return _db.select(
      'SELECT 1 FROM operations WHERE file_id = ? AND id > ? '
      'AND kind IN (?, ?) AND state NOT IN (?, ?) LIMIT 1',
      [
        t.fileId,
        t.id,
        OpKind.trash.name,
        OpKind.restore.name,
        OpState.failed.db,
        OpState.reverted.db,
      ],
    ).isEmpty;
  });

  /// Restores items a Replace moved to Trash whose replacement never landed.
  /// True if it started one. An item another batch than [owner] holds is
  /// left in the Trash, still owed.
  bool _putBackReplaced(List<int> opIds, _Batch? owner) {
    var started = false;
    for (final t in _owedBack([for (final id in opIds) _journal.get(id)])) {
      if (_latest[t.fileId] case final other? when other != owner) continue;
      try {
        final rb = _Batch(_newBatchId(), {t.fileId}, 'Restore');
        // undoOf: the restore takes the trash's own cascade, not an older one.
        rb.opIds = [
          _journal.record(
            OpKind.restore,
            t.fileId,
            before: const {'trashed': 1},
            after: {'trashed': 0, 'restoreOf': t.id},
            batchId: rb.id,
            undoOf: t.id,
          ),
        ];
        _capture(rb, OpKind.restore, t.fileId, const {});
        // Not _claim: the batch finishing here, if any, still holds the id.
        _latest[t.fileId] = rb;
        started = true;
        // An op task retries blips; refused, exhausted or cancelled is false.
        unawaited(
          rb.done.future.then((ok) {
            if (!ok) _onMessage?.call(_notRestored);
          }),
        );
        _applyAndEnqueue(rb, () {});
      } catch (e, st) {
        AppLogger.instance.error(
          'FileOperationsService',
          'Failed to restore replaced item ${t.fileId}',
          e,
          st,
        );
        _onMessage?.call(_notRestored);
      }
    }
    return started;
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
      'UNION ALL SELECT name, parent_id, trashed, 0, 1 FROM folders WHERE id = ?1 '
      // A stale upload temporary is not a library item, so it has no star.
      'UNION ALL SELECT name, parent_id, trashed, 0, 0 '
      'FROM transient_artifacts WHERE id = ?1',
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

  /// Whether [id] is My Drive's root or an untrashed indexed folder.
  bool _folderAvailable(String id) {
    if (id == _rootId()) return true;
    final r = _db.select('SELECT trashed FROM folders WHERE id = ?', [id]);
    return r.isNotEmpty && r.single['trashed'] != 1;
  }

  /// Throws unless [id] is My Drive's root or an untrashed indexed folder.
  void _checkFolder(String id) {
    if (!_folderAvailable(id)) {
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

  /// Whether an untrashed item in [folderId] already has [name] (any case).
  bool nameTaken(String folderId, String name) =>
      _names(folderId).containsKey(name.toLowerCase());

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

  List<String> _destBreadcrumb(String destFolderId) {
    if (destFolderId == _rootId()) return const ['My Drive'];
    final r = _db.select(
      'SELECT rel_path, name, in_my_drive FROM folders WHERE id = ?',
      [destFolderId],
    ).firstOrNull;
    if (r == null) return const ['My Drive'];
    final rel = r['rel_path'] as String?;
    final rootLabel = r['in_my_drive'] == 1 ? 'My Drive' : 'Shared';
    if (rel == null || rel.isEmpty) {
      final name = r['name'] as String?;
      return [rootLabel, if (name != null && name.isNotEmpty) name];
    }
    return [rootLabel, ...rel.split('/').where((s) => s.isNotEmpty)];
  }

  bool _isReadOnlyDest(String destFolderId) {
    if (destFolderId == _rootId()) return false;
    final r = _db.select(
      'SELECT in_my_drive, trashed FROM folders WHERE id = ?',
      [destFolderId],
    ).firstOrNull;
    if (r == null) return true;
    return r['in_my_drive'] != 1 || r['trashed'] == 1;
  }

  ({
    String name,
    bool isFolder,
    int? size,
    DateTime? modifiedTime,
    String? md5,
    String? sha256,
    int? width,
    int? height,
    int? durationMs,
    String? mimeType,
    bool isNonEmptyFolder,
  })?
  _conflictMeta(String id) {
    final f = _db.select(
      'SELECT name, size, modified_time, md5, sha256, width, height, '
      'duration_ms, mime_type FROM files WHERE id = ?',
      [id],
    ).firstOrNull;
    if (f != null) {
      final w = f['width'] as int?;
      final h = f['height'] as int?;
      final d = f['duration_ms'] as int?;
      return (
        name: f['name'] as String,
        isFolder: false,
        size: f['size'] as int?,
        modifiedTime: DateTime.tryParse(f['modified_time'] as String? ?? ''),
        md5: f['md5'] as String?,
        sha256: f['sha256'] as String?,
        width: w != null && w > 0 ? w : null,
        height: h != null && h > 0 ? h : null,
        durationMs: d != null && d > 0 ? d : null,
        mimeType: f['mime_type'] as String?,
        isNonEmptyFolder: false,
      );
    }
    final fld = _db.select(
      'SELECT name, modified_time FROM folders WHERE id = ?',
      [id],
    ).firstOrNull;
    if (fld == null) return null;
    final hasChild = _db.select(
      'SELECT 1 FROM files WHERE parent_id = ?1 AND trashed = 0 '
      'UNION ALL '
      'SELECT 1 FROM folders WHERE parent_id = ?1 AND trashed = 0 LIMIT 1',
      [id],
    ).isNotEmpty;
    return (
      name: fld['name'] as String,
      isFolder: true,
      size: null,
      modifiedTime: DateTime.tryParse(fld['modified_time'] as String? ?? ''),
      md5: null,
      sha256: null,
      width: null,
      height: null,
      durationMs: null,
      mimeType: 'application/vnd.google-apps.folder',
      isNonEmptyFolder: hasChild,
    );
  }

  NameConflict _buildNameConflict({
    required String id,
    required _Item item,
    required String existingId,
    required String dest,
    required int remaining,
    required int remainingFiles,
    required int remainingFolders,
    int? remainingQuotaBytes,
    List<NameConflict> children = const [],
  }) {
    final incMeta = _conflictMeta(item.id);
    final extMeta = _conflictMeta(existingId);
    final existingName = extMeta?.name ?? item.name;
    final existingIsFolder = extMeta?.isFolder ?? false;
    final isIdentical =
        !item.isFolder &&
        !existingIsFolder &&
        incMeta != null &&
        extMeta != null &&
        incMeta.size != null &&
        incMeta.size == extMeta.size &&
        (((incMeta.md5 ?? '').isNotEmpty && incMeta.md5 == extMeta.md5) ||
            ((incMeta.sha256 ?? '').isNotEmpty &&
                incMeta.sha256 == extMeta.sha256));
    return NameConflict(
      id: id,
      incomingId: item.id,
      children: children,
      name: item.name,
      existingName: existingName,
      destFolderId: dest,
      destPathBreadcrumb: _destBreadcrumb(dest),
      existingId: existingId,
      existingIsFolder: existingIsFolder,
      incomingIsFolder: item.isFolder,
      incomingSize: incMeta?.size,
      existingSize: extMeta?.size,
      incomingModifiedTime: incMeta?.modifiedTime,
      existingModifiedTime: extMeta?.modifiedTime,
      incomingWidth: incMeta?.width,
      incomingHeight: incMeta?.height,
      incomingDurationMs: incMeta?.durationMs,
      existingWidth: extMeta?.width,
      existingHeight: extMeta?.height,
      existingDurationMs: extMeta?.durationMs,
      existingIsNonEmptyFolder: extMeta?.isNonEmptyFolder ?? false,
      isCaseOnlyCollision:
          item.name != existingName &&
          item.name.toLowerCase() == existingName.toLowerCase(),
      isReadOnlyDestination: _isReadOnlyDest(dest),
      remainingQuotaBytes: remainingQuotaBytes,
      isIdentical: isIdentical,
      incomingMimeType: incMeta?.mimeType,
      existingMimeType: extMeta?.mimeType,
      remaining: remaining,
      remainingFiles: remainingFiles,
      remainingFolders: remainingFolders,
    );
  }
}
