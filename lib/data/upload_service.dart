import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/models/drive_models.dart';
import '../core/tasks/task_models.dart';
import 'rclone_rc_client.dart';
import 'task_centre.dart';
import 'transfer_runner.dart';

// Upload-prefixed so they never clash with file_operations_service.dart's
// conflict types; the controller maps one onto the other.
enum UploadConflictAction { keepBoth, replace, skip }

typedef UploadConflictChoice = ({UploadConflictAction action, bool applyToAll});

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
    this._rc,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    _tasks.addListener(_onTasks);
    _onTasks();
  }

  final Database _db;
  final TaskCentre _tasks;
  final RcloneBackendSettings Function() _settings;
  final Future<void> Function(String existingId) _trashExisting;
  final Future<void> Function(List<String> ids)? _restoreExisting;
  final Future<bool> Function() _kickSync;
  final RcloneRcClient? _rc;
  final DateTime Function() _now;

  // done and cancelled tasks leave `live` at once: hold the records.
  final _watched = <int, TaskRecord>{};
  // Finished uploads whose synced row has not landed yet.
  final _landing = <int, (TaskRecord, DateTime)>{};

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
  /// into the folder are refused.
  Future<List<TaskRecord>> plan(
    List<String> localPaths,
    String destFolderId,
    UploadConflictResolver resolver,
  ) async {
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
        if (choice == null) return const [];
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

    final replaced = <String, List<String>>{};
    for (final e in toTrash.entries) {
      for (final id in e.value) {
        try {
          await _trashExisting(id);
          (replaced[e.key] ??= []).add(id);
        } catch (_) {
          // The upload's stat check then fails it with "already exists", so
          // a failed trash never leaves two items of one name.
        }
      }
    }

    final s = _settings();
    final out = <TaskRecord>[];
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
              ),
              // In the args so a restart still knows what to put back.
              'replaced': ?replaced[name.toLowerCase()],
            },
          ),
        );
      }
    });
    return out;
  }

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
      if (t.state == TaskState.done) {
        _landing[t.id] = (t, _now());
      } else if (t.args['replaced'] case final List<Object?> ids
          when ids.isNotEmpty) {
        // The replacement never arrived: put the replaced items back.
        unawaited(
          _restoreExisting?.call(ids.cast<String>()).catchError((Object _) {}),
        );
      }
    }
    // A failed or stopped folder upload may still have landed some files.
    unawaited(
      _refresh({for (final t in ended) t.args['destRelPath']! as String}),
    );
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

  void dispose() => _tasks.removeListener(_onTasks);
}
