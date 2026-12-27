import 'dart:async';
import 'dart:collection' show Queue;
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/tasks/task_models.dart';
import 'file_operations_service.dart' show ConflictBulkRule;
import 'index_writer.dart';
import 'library_database.dart' show openLibraryDatabase, withSqliteBusyRetry;
import '../core/platform/rclone_rc_client.dart';
import 'task_centre.dart';
import 'task_store.dart';
import 'transfer_runner.dart';

// Upload-prefixed so they never clash with file_operations_service.dart's
// conflict types; the controller maps one onto the other.
enum UploadConflictAction {
  keepBoth,
  replace,
  skip,
  stop,
  rename,
  merge,
  resume,
}

class UploadConflictResolution {
  const UploadConflictResolution({
    required this.action,
    this.applyToAll = false,
    this.customName,
  });

  final UploadConflictAction action;
  final bool applyToAll;
  final String? customName;
}

class UploadConflictBatchResolution {
  const UploadConflictBatchResolution({
    this.perConflict = const <String, UploadConflictResolution>{},
    this.bulkRule,
    this.fileDefault,
    this.folderDefault,
    this.cancelled = false,
  });

  final Map<String, UploadConflictResolution> perConflict;
  final ConflictBulkRule? bulkRule;
  final UploadConflictResolution? fileDefault;
  final UploadConflictResolution? folderDefault;
  final bool cancelled;

  /// The answer for [c], also inside merged folders; null when undecided.
  UploadConflictResolution? decide(UploadConflict c) =>
      perConflict[c.id] ??
      (bulkRule == null
          ? null
          : resolveUploadConflictWithBulkRule(bulkRule!, c)) ??
      (c.isDirectory ? folderDefault : fileDefault);
}

/// Evaluates [rule] for [conflict], returning null when the rule does not
/// decide. Rules compare files only: a newer date must not replace a folder.
UploadConflictResolution? resolveUploadConflictWithBulkRule(
  ConflictBulkRule rule,
  UploadConflict conflict,
) {
  if (conflict.isDirectory) return null;
  switch (rule) {
    case ConflictBulkRule.skipIdentical:
      return conflict.isIdentical
          ? const UploadConflictResolution(action: UploadConflictAction.skip)
          : null;
    case ConflictBulkRule.keepNewer:
      final inc = conflict.incomingModifiedTime;
      final ext = conflict.existingModifiedTime;
      if (inc == null || ext == null) return null;
      return UploadConflictResolution(
        action: inc.isAfter(ext)
            ? UploadConflictAction.replace
            : UploadConflictAction.skip,
      );
    case ConflictBulkRule.keepLarger:
      final inc = conflict.incomingSize;
      final ext = conflict.existingSize;
      if (inc == null || ext == null) return null;
      return UploadConflictResolution(
        action: inc > ext
            ? UploadConflictAction.replace
            : UploadConflictAction.skip,
      );
  }
}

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
    this.id = '',
    this.children = const <UploadConflict>[],
    String? existingName,
    this.destFolderId = '',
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
    this.incomingIsLocal = true,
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

  final String id;

  /// Conflicts inside, if this folder merges. Only a batch review fills it.
  final List<UploadConflict> children;
  final String name;
  final String existingName;
  final String destFolderId;
  final List<String> destPathBreadcrumb;
  final String existingId;
  final bool existingIsFolder;
  final bool incomingIsFolder;

  bool get isDirectory => existingIsFolder || incomingIsFolder;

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

  /// Items after this one that may still conflict.
  final int remaining;
  final int remainingFiles;
  final int remainingFolders;
}

/// null cancels the whole upload.
typedef UploadConflictResolver = Future<UploadConflictResolution?> Function(
  UploadConflict c,
);

/// Batch conflict resolver for 1-pass review tables and bulk rules.
typedef BatchUploadConflictResolver =
    Future<UploadConflictBatchResolution?> Function(
      List<UploadConflict> conflicts,
    );

bool _isProbeableImagePath(String path) {
  final ext = p.extension(path).toLowerCase();
  return ext == '.jpg' ||
      ext == '.jpeg' ||
      ext == '.png' ||
      ext == '.webp' ||
      ext == '.gif';
}

({int width, int height})? _readImageDimensionsSync(String path) {
  try {
    final f = File(path);
    if (!f.existsSync()) return null;
    final raf = f.openSync();
    try {
      final h = raf.readSync(32);
      if (h.length >= 24 &&
          h[0] == 0x89 &&
          h[1] == 0x50 &&
          h[2] == 0x4E &&
          h[3] == 0x47 &&
          h[4] == 0x0D &&
          h[5] == 0x0A &&
          h[6] == 0x1A &&
          h[7] == 0x0A &&
          h[12] == 0x49 &&
          h[13] == 0x48 &&
          h[14] == 0x44 &&
          h[15] == 0x52) {
        final w = (h[16] << 24) | (h[17] << 16) | (h[18] << 8) | h[19];
        final hPx = (h[20] << 24) | (h[21] << 16) | (h[22] << 8) | h[23];
        return w > 0 && hPx > 0 ? (width: w, height: hPx) : null;
      }
      if (h.length >= 10 &&
          h[0] == 0x47 &&
          h[1] == 0x49 &&
          h[2] == 0x46 &&
          h[3] == 0x38 &&
          (h[4] == 0x37 || h[4] == 0x39) &&
          h[5] == 0x61) {
        final w = h[6] | (h[7] << 8);
        final hPx = h[8] | (h[9] << 8);
        return w > 0 && hPx > 0 ? (width: w, height: hPx) : null;
      }
      if (h.length >= 30 &&
          h[0] == 0x52 &&
          h[1] == 0x49 &&
          h[2] == 0x46 &&
          h[3] == 0x46 &&
          h[8] == 0x57 &&
          h[9] == 0x45 &&
          h[10] == 0x42 &&
          h[11] == 0x50 &&
          h[12] == 0x56 &&
          h[13] == 0x50 &&
          h[14] == 0x38) {
        if (h[15] == 0x20 && h[23] == 0x9D && h[24] == 0x01 && h[25] == 0x2A) {
          final w = (h[26] | (h[27] << 8)) & 0x3FFF;
          final hPx = (h[28] | (h[29] << 8)) & 0x3FFF;
          return w > 0 && hPx > 0 ? (width: w, height: hPx) : null;
        }
        if (h[15] == 0x4C && h[20] == 0x2F) {
          final bits = h[21] | (h[22] << 8) | (h[23] << 16) | (h[24] << 24);
          final w = (bits & 0x3FFF) + 1;
          final hPx = ((bits >> 14) & 0x3FFF) + 1;
          return w > 0 && hPx > 0 ? (width: w, height: hPx) : null;
        }
        if (h[15] == 0x58) {
          final w = (h[24] | (h[25] << 8) | (h[26] << 16)) + 1;
          final hPx = (h[27] | (h[28] << 8) | (h[29] << 16)) + 1;
          return w > 0 && hPx > 0 ? (width: w, height: hPx) : null;
        }
        return null;
      }
      if (h.length >= 2 && h[0] == 0xFF && h[1] == 0xD8) {
        raf.setPositionSync(2);
        for (var i = 0; i < 512; i++) {
          var marker = raf.readByteSync();
          if (marker != 0xFF) return null;
          while (marker == 0xFF) {
            marker = raf.readByteSync();
            if (marker == -1) return null;
          }
          if (marker == 0x00 || marker == 0xD9 || marker == 0xDA) return null;
          if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) continue;
          final lenBuf = raf.readSync(2);
          if (lenBuf.length < 2) return null;
          final segLen = (lenBuf[0] << 8) | lenBuf[1];
          if (segLen < 2) return null;
          final isSof =
              (marker >= 0xC0 && marker <= 0xC3) ||
              (marker >= 0xC5 && marker <= 0xC7) ||
              (marker >= 0xC9 && marker <= 0xCB) ||
              (marker >= 0xCD && marker <= 0xCF);
          if (isSof) {
            if (segLen < 7) return null;
            final sof = raf.readSync(5);
            if (sof.length < 5) return null;
            final hPx = (sof[1] << 8) | sof[2];
            final w = (sof[3] << 8) | sof[4];
            return w > 0 && hPx > 0 ? (width: w, height: hPx) : null;
          }
          raf.setPositionSync(raf.positionSync() + segLen - 2);
        }
      }
      return null;
    } finally {
      raf.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}

typedef _ExistingEntry = ({
  String id,
  String name,
  bool isFolder,
  int? size,
  DateTime? modifiedTime,
  String? md5,
  int? width,
  int? height,
  int? durationMs,
  String? mimeType,
  bool isNonEmptyFolder,
});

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
    this._dbPath,
    DateTime Function()? now,
    TimerFactory? timer,
  }) : _now = now ?? DateTime.now,
       _timer = timer ?? Timer.new {
    _retainLegacyReplacements();
    _tasks.addListener(_onTasks);
    _onTasks();
  }

  static const _pendingMetaKey = 'upload_replace_pending';
  static const _resolveWait = Duration(seconds: 5);

  final Database _db;

  /// Where [_db] lives, so a settled task's row can be rewritten off the UI
  /// isolate. Null keeps those writes on this isolate.
  final String? _dbPath;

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

  /// Resolves links on the IO thread pool, so a hung mount never blocks
  /// this isolate. Replaceable in tests.
  Future<String> Function(String path) resolveLinks = (path) =>
      File(path).resolveSymbolicLinks();

  /// Whether [path] is itself a link, looked at without following it.
  /// Replaceable in tests.
  Future<bool> Function(String path) isLink = FileSystemEntity.isLink;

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
    if (inTrash(destFolderId)) {
      return 'The folder is inside a folder in the Trash';
    }
    return null;
  }

  /// Whether [folderId] or a folder above it is in the Trash: Drive puts
  /// what lands there in the Trash too. UNION (not ALL) ends the walk on a
  /// parent cycle.
  bool inTrash(String folderId) => _db
      .select(
        '''
      WITH RECURSIVE up(id) AS (
        SELECT ?
        UNION SELECT f.parent_id FROM folders f JOIN up ON f.id = up.id
      )
      SELECT 1 FROM folders f JOIN up ON f.id = up.id WHERE f.trashed = 1
      LIMIT 1
    ''',
        [folderId],
      )
      .isNotEmpty;

  /// [path] absolute and through any links: the identity two paths are
  /// compared by. Lowercased only on a case-insensitive volume, where two
  /// spellings are one file; a case-sensitive one keeps `Drive` and `drive`
  /// apart.
  Future<String> _realPathKey(String path) async =>
      _foldedKey(await _resolvedPath(path));

  /// [path] absolute and through any links, spelled the way the volume holds
  /// it. Not there: the path as given.
  Future<String> _resolvedPath(String path) async {
    final abs = p.normalize(p.absolute(path));
    try {
      return await resolveLinks(abs);
    } on FileSystemException {
      return abs;
    }
  }

  /// [real] lowercased on a volume that folds case, kept as it is otherwise.
  Future<String> _foldedKey(String real) async =>
      await _foldsCase(real) ? real.toLowerCase() : real;

  /// Whether [real] is [other], inside it, or holds it.
  bool _around(String real, String other) =>
      p.equals(real, other) ||
      p.isWithin(other, real) ||
      p.isWithin(real, other);

  /// Whether the volume holding [real] treats a path in another case as the
  /// same file: the swapped spelling then resolves back to [real] as stored.
  ///
  /// The nearest name on the path that has a case to swap answers, so the
  /// result is the volume's answer for every path on it: a source with a
  /// numeric-only name such as `123` folds exactly like its mount, and the
  /// mount guard cannot miss. A probe that is a link is not resolved — its
  /// target may be a stalled share — so the name above it answers instead.
  Future<bool> _foldsCase(String real) async {
    var path = real;
    while (true) {
      final name = p.basename(path);
      final swapped = name == name.toLowerCase()
          ? name.toUpperCase()
          : name.toLowerCase();
      if (swapped != name) {
        final probe = p.join(p.dirname(path), swapped);
        try {
          if (!await isLink(probe)) {
            return p.equals(await resolveLinks(probe), path);
          }
        } on FileSystemException {
          return false;
        }
      }
      final up = p.dirname(path);
      if (up == path) return false; // nothing on the path has a case
      path = up;
    }
  }

  /// [_realPathKey], except a link itself is not followed: it is skipped
  /// later, and its target may be a stalled share that would fail the whole
  /// batch.
  Future<String> _sourceKey(String path) async =>
      await FileSystemEntity.isLink(path)
      ? p.normalize(p.absolute(path))
      : _realPathKey(path);

  /// Resolves name conflicts in [destFolderId] (case-insensitive, against the
  /// index, in-flight uploads and earlier items of this batch), trashes what
  /// "replace" answers name, and queues one upload task per kept item.
  /// Returns [] when the resolver cancels; throws [StateError] when uploads
  /// into the folder are refused. With [moveSources], each source goes to the
  /// Trash once its upload is verified.
  ///
  /// When [nonBlocking] is true, non-conflicting items are enqueued
  /// immediately before prompting on conflicts so transfers start at once.
  Future<List<TaskRecord>> plan(
    List<String> localPaths,
    String destFolderId,
    UploadConflictResolver resolver, {
    bool moveSources = false,
  }) => planBatch(
    localPaths,
    destFolderId,
    resolver: resolver,
    moveSources: moveSources,
    nonBlocking: false,
  );

  /// Non-blocking batch upload planner with rich conflict metadata,
  /// separated file/folder apply-to-all, recursive folder merge, partial
  /// upload resume, and bulk rules.
  Future<List<TaskRecord>> planBatch(
    List<String> localPaths,
    String destFolderId, {
    UploadConflictResolver? resolver,
    bool moveSources = false,
    bool nonBlocking = true,
    BatchUploadConflictResolver? batchResolver,
    void Function(List<TaskRecord> enqueued)? onNonConflictingEnqueued,
    int? remainingQuotaBytes,
  }) => _serializePlan<List<TaskRecord>>(const <TaskRecord>[], () async {
    final refused = refusal(destFolderId);
    if (refused != null) throw StateError(refused);
    // Resolved before any other look at a source, so nothing below touches
    // a hung mount.
    final home = requireHomeDir();
    final mountSetting = _settings().mountDir;
    final String mount;
    // The same path as the volume spells it: the folding above can come from
    // a name outside the mounted volume, so a source inside the mount is
    // matched against both spellings, never skipped by a missed fold.
    final String mountSpelled;
    final List<String> reals;
    try {
      mountSpelled = await _resolvedPath(
        RcloneBackendSettings.expandHome(
          mountSetting.trim().isEmpty
              ? RcloneBackendSettings.defaults(homeDir: home).mountDir
              : mountSetting,
          home,
        ),
      ).timeout(_resolveWait);
      mount = await _foldedKey(mountSpelled).timeout(_resolveWait);
    } on TimeoutException {
      throw StateError(
        'Nothing was uploaded: the Google Drive folder is not responding. '
        'Try again once it is.',
      );
    }
    try {
      reals = await Future.wait(localPaths.map(_sourceKey))
          .timeout(_resolveWait);
    } on TimeoutException {
      throw StateError(
        'Nothing was uploaded: a folder holding these items is not '
        'responding. Try again once it is.',
      );
    }
    if (_disposed) return const <TaskRecord>[];
    final destRel = _folderRelPath(destFolderId);
    final breadcrumb = _destBreadcrumb(destFolderId);
    final existing = _loadFolderEntries(destFolderId);
    final idsByName = _loadIdsByName(destFolderId);
    final claimed = {
      for (final u in placeholders(destFolderId)) u.name.toLowerCase(),
    };
    final inFlightSources = <String>{};
    // Source key -> the live move already bringing that source here.
    final liveMoves = <String, TaskRecord>{};
    if (moveSources) {
      final candidates = [
        for (final t in _tasks.live)
          if (t.kind == TransferRunner.uploadKind &&
              !t.state.isTerminal &&
              t.args['moveSource'] == true &&
              t.args['destFolderId'] == destFolderId &&
              t.args['src'] is String)
            t,
      ];
      if (candidates.isNotEmpty) {
        final srcs = [for (final t in candidates) t.args['src']! as String];
        List<String> keys;
        try {
          keys = await Future.wait(srcs.map(_sourceKey)).timeout(_resolveWait);
        } on TimeoutException {
          keys = srcs.map(p.normalize).toList();
        }
        for (var i = 0; i < keys.length; i++) {
          liveMoves[keys[i]] = candidates[i];
        }
      }
    }
    final resumedMoves = <TaskRecord>[];
    var skippedDuplicateMoves = 0;
    bool taken(String c) =>
        existing.containsKey(c.toLowerCase()) ||
        claimed.contains(c.toLowerCase());

    final immediatePlanned =
        <
          ({
            int origIndex,
            String src,
            String name,
            FileStat st,
            String destId,
            String destRel,
            bool resume,
            bool merge,
          })
        >[];
    final conflictingItems =
        <
          ({
            String src,
            String name,
            FileStat st,
            _ExistingEntry hit,
            int origIndex,
          })
        >[];

    for (var i = 0; i < localPaths.length; i++) {
      final src = localPaths[i];
      // A link is never followed: its target lies outside what was dropped,
      // and a move would send that target's files to the Trash.
      if (FileSystemEntity.isLinkSync(src)) {
        _onMessage?.call('Skipped “${p.basename(src)}” because it is a link.');
        continue;
      }
      // The Drive itself: it would upload into itself, and a move would
      // trash the originals.
      final real = reals[i];
      if (_around(real, mount) || _around(real, mountSpelled)) {
        _onMessage?.call(
          'Skipped “${p.basename(src)}” because it is the Google Drive '
          'folder, inside it, or contains it.',
        );
        continue;
      }
      // Dropping or moving the exact same local source into the same folder
      // while its move-upload is already queued would rename it to "(2)" and
      // then fail once the first upload trashes the source.
      final liveMove = liveMoves[real] ?? liveMoves[p.normalize(src)];
      if (liveMove != null && liveMove.state == TaskState.paused) {
        // Dropping it again means "carry on", as Resume in the task panel.
        _tasks.resume(liveMove.id);
        resumedMoves.add(liveMove);
        continue;
      }
      if (liveMove != null ||
          (moveSources &&
              (inFlightSources.contains(real) ||
                  inFlightSources.contains(p.normalize(src))))) {
        skippedDuplicateMoves++;
        continue;
      }
      final st = FileStat.statSync(src);
      if (st.type == FileSystemEntityType.notFound) {
        _onMessage?.call(
          'Skipped “${p.basename(src)}” because the file was not found.',
        );
        continue;
      }
      var name = p.basename(src);
      final lower = name.toLowerCase();
      final hit = existing[lower];
      if (hit != null &&
          (!claimed.contains(lower) ||
              _hasPartialUpload(destFolderId, name, src))) {
        conflictingItems.add((
          src: src,
          name: name,
          st: st,
          hit: hit,
          origIndex: i,
        ));
        continue;
      }
      if (taken(name)) {
        name = freeName(name, taken);
      }
      claimed.add(name.toLowerCase());
      if (moveSources) {
        inFlightSources
          ..add(real)
          ..add(p.normalize(src));
      }
      immediatePlanned.add((
        origIndex: i,
        src: src,
        name: name,
        st: st,
        destId: destFolderId,
        destRel: destRel,
        resume: false,
        merge: false,
      ));
    }

    final immediateOut = <TaskRecord>[...resumedMoves];
    if (nonBlocking && immediatePlanned.isNotEmpty && !_disposed) {
      immediateOut.addAll(
        _enqueueSimplePlanned(immediatePlanned, moveSources: moveSources),
      );
      onNonConflictingEnqueued?.call(List.unmodifiable(immediateOut));
    }
    if (skippedDuplicateMoves > 0) {
      _onMessage?.call(
        skippedDuplicateMoves == 1
            ? 'Skipped 1 item already queued to move here.'
            : 'Skipped $skippedDuplicateMoves items already queued to move here.',
      );
    }

    final conflictPlanned =
        <
          ({
            int origIndex,
            String src,
            String name,
            FileStat st,
            String destId,
            String destRel,
            bool resume,
            bool merge,
          })
        >[if (!nonBlocking) ...immediatePlanned];
    // Upload key ('destFolderId/lowercasedName') -> ids Replace moves to Trash.
    final toTrash =
        <String, ({String destId, String nameKey, List<String> ids})>{};

    if (conflictingItems.isNotEmpty) {
      UploadConflictBatchResolution? batch;
      final batchMap = <String, UploadConflictResolution>{};
      final listed = <String, UploadConflict>{};
      if (batchResolver != null) {
        final built = <UploadConflict>[];
        final deadline = DateTime.now().add(_reviewHashTime);
        // A lone conflict gets the full comparison dialog, so probe it fully.
        final identical = conflictingItems.length == 1
            ? null
            : await _identicalSources([
                for (final i in conflictingItems)
                  (src: i.src, st: i.st, hit: i.hit),
              ], deadline);
        for (var k = 0; k < conflictingItems.length; k++) {
          final item = conflictingItems[k];
          built.add(
            await _buildUploadConflict(
              id: '$destFolderId:${item.name.toLowerCase()}:$k',
              src: item.src,
              name: item.name,
              st: item.st,
              hit: item.hit,
              destFolderId: destFolderId,
              breadcrumb: breadcrumb,
              remaining: conflictingItems.length - k - 1,
              remainingFiles: conflictingItems
                  .skip(k + 1)
                  .where(
                    (e) =>
                        e.st.type != FileSystemEntityType.directory &&
                        !e.hit.isFolder,
                  )
                  .length,
              remainingFolders: conflictingItems
                  .skip(k + 1)
                  .where(
                    (e) =>
                        e.st.type == FileSystemEntityType.directory ||
                        e.hit.isFolder,
                  )
                  .length,
              remainingQuotaBytes: remainingQuotaBytes,
              identical: identical,
              children:
                  item.st.type == FileSystemEntityType.directory &&
                      item.hit.isFolder
                  ? await _nestedConflicts(item.src, item.hit.id, deadline)
                  : const [],
            ),
          );
          if (_disposed) return nonBlocking ? immediateOut : const [];
        }
        void list(List<UploadConflict> conflicts) {
          for (final c in conflicts) {
            listed[c.id] = c;
            list(c.children);
          }
        }

        list(built);
        batch = await batchResolver(built);
        if (_disposed || batch == null || batch.cancelled) {
          return nonBlocking ? immediateOut : const [];
        }
        for (final c in built) {
          batchMap[c.id] =
              batch.decide(c) ??
              const UploadConflictResolution(action: UploadConflictAction.skip);
        }
      }

      UploadConflictResolution? forAllFile;
      UploadConflictResolution? forAllFolder;

      UploadConflictResolution? reviewedAnswer(String id) =>
          batchMap[id] ?? batch?.perConflict[id];

      // What the review found for this pair, or a new check within its limits
      // if either side changed since.
      Future<Set<String>> identicalNow(
        String id,
        String src,
        FileStat st,
        _ExistingEntry hit,
      ) async => switch (listed[id]) {
        final seen?
            when seen.incomingModifiedTime == st.modified &&
                seen.incomingSize == st.size &&
                seen.existingModifiedTime == hit.modifiedTime &&
                seen.existingSize == hit.size =>
          {if (seen.isIdentical) src},
        _ => await _identicalSources([
          (src: src, st: st, hit: hit),
        ], DateTime.now().add(_reviewHashTime)),
      };

      Future<UploadConflictResolution?> resolveOne({
        required String id,
        required String src,
        required String name,
        required FileStat st,
        required _ExistingEntry hit,
        required String folderId,
        required List<String> folderBreadcrumb,
        required int remaining,
        required int remainingFiles,
        required int remainingFolders,
      }) async {
        final isDir = st.type == FileSystemEntityType.directory || hit.isFolder;
        final reviewed = reviewedAnswer(id);
        if (reviewed != null) return reviewed;
        final cached = isDir ? forAllFolder : forAllFile;
        if (batch == null && cached != null) return cached;
        final conflict = await _buildUploadConflict(
          id: id,
          src: src,
          name: name,
          st: st,
          hit: hit,
          destFolderId: folderId,
          breadcrumb: folderBreadcrumb,
          remaining: remaining,
          remainingFiles: remainingFiles,
          remainingFolders: remainingFolders,
          remainingQuotaBytes: remainingQuotaBytes,
          identical: batch == null
              ? null
              : await identicalNow(id, src, st, hit),
        );
        final known = batch?.decide(conflict) ?? cached;
        if (known != null) return known;
        // Merging a folder merges its clashing subfolders without asking.
        if (folderId != destFolderId &&
            st.type == FileSystemEntityType.directory &&
            hit.isFolder) {
          return const UploadConflictResolution(
            action: UploadConflictAction.merge,
          );
        }
        final res = resolver != null
            ? await resolver(conflict)
            : batch != null
            ? const UploadConflictResolution(action: UploadConflictAction.skip)
            : const UploadConflictResolution(
                action: UploadConflictAction.keepBoth,
                applyToAll: true,
              );
        if (_disposed ||
            res == null ||
            res.action == UploadConflictAction.stop) {
          return null;
        }
        if (res.applyToAll) {
          if (isDir) {
            forAllFolder = res;
          } else {
            forAllFile = res;
          }
        }
        return res;
      }

      // Names an earlier item of this batch replaced, resumed or merged into.
      // A second source of that name gets a free one, or it would share the
      // first one's task key and never upload.
      final used = <String>{};
      for (var k = 0; k < conflictingItems.length; k++) {
        final item = conflictingItems[k];
        var name = item.name;
        final isFolder = item.st.type == FileSystemEntityType.directory;
        if (used.contains(name.toLowerCase())) {
          switch (reviewedAnswer('$destFolderId:${name.toLowerCase()}:$k')
              ?.action) {
            case UploadConflictAction.skip:
              continue;
            case UploadConflictAction.stop:
              return nonBlocking ? immediateOut : const [];
            case _:
              break;
          }
          name = freeName(name, taken);
          claimed.add(name.toLowerCase());
          conflictPlanned.add((
            origIndex: item.origIndex,
            src: item.src,
            name: name,
            st: item.st,
            destId: destFolderId,
            destRel: destRel,
            resume: false,
            merge: false,
          ));
          continue;
        }
        final res = await resolveOne(
          id: '$destFolderId:${name.toLowerCase()}:$k',
          src: item.src,
          name: name,
          st: item.st,
          hit: item.hit,
          folderId: destFolderId,
          folderBreadcrumb: breadcrumb,
          remaining: conflictingItems.length - k - 1,
          remainingFiles: conflictingItems
              .skip(k + 1)
              .where(
                (e) =>
                    e.st.type != FileSystemEntityType.directory &&
                    !e.hit.isFolder,
              )
              .length,
          remainingFolders: conflictingItems
              .skip(k + 1)
              .where(
                (e) =>
                    e.st.type == FileSystemEntityType.directory ||
                    e.hit.isFolder,
              )
              .length,
        );
        if (_disposed || res == null) {
          return nonBlocking ? immediateOut : const [];
        }
        switch (res.action) {
          case UploadConflictAction.stop:
            return nonBlocking ? immediateOut : const [];
          case UploadConflictAction.skip:
            continue;
          case UploadConflictAction.replace:
            _checkNotUploading(destFolderId, name);
            final key = name.toLowerCase();
            used.add(key);
            toTrash['$destFolderId/$key'] = (
              destId: destFolderId,
              nameKey: key,
              ids: idsByName[key] ?? [item.hit.id],
            );
            existing.remove(key);
          case UploadConflictAction.keepBoth:
            name = freeName(name, taken);
          case UploadConflictAction.rename:
            name = _customName(res, taken);
          case UploadConflictAction.resume:
            used.add(name.toLowerCase());
            claimed.add(name.toLowerCase());
            conflictPlanned.add((
              origIndex: item.origIndex,
              src: item.src,
              name: name,
              st: item.st,
              destId: destFolderId,
              destRel: destRel,
              resume: true,
              merge: false,
            ));
            continue;
          case UploadConflictAction.merge:
            if (isFolder && item.hit.isFolder) {
              _checkNotUploading(destFolderId, name);
              used.add(name.toLowerCase());
              final mergedOk = await _planMergeFolder(
                origIndex: item.origIndex,
                localDir: item.src,
                destFolderId: item.hit.id,
                destRel: _folderRelPath(item.hit.id),
                resolveOne: resolveOne,
                reviewedAnswer: reviewedAnswer,
                planned: conflictPlanned,
                toTrash: toTrash,
              );
              if (!mergedOk) {
                return nonBlocking ? immediateOut : const [];
              }
              continue;
            }
            name = freeName(name, taken);
        }
        claimed.add(name.toLowerCase());
        conflictPlanned.add((
          origIndex: item.origIndex,
          src: item.src,
          name: name,
          st: item.st,
          destId: destFolderId,
          destRel: destRel,
          resume: false,
          merge: false,
        ));
      }
    }

    if (conflictPlanned.isEmpty || _disposed) {
      return immediateOut;
    }
    if (!nonBlocking) {
      conflictPlanned.sort((a, b) => a.origIndex.compareTo(b.origIndex));
    }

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
          'destFolderId': value.destId,
          'name': value.nameKey,
          'taskKey': 'upload:$key',
          'ids': value.ids,
          'originalIds': value.ids,
          'phase': 'trashing',
        });
      }
      _savePending(pending);
      _planningTxIds.addAll(txIds.values);
    }

    try {
      final replaced = <String, List<String>>{};
      for (final MapEntry(:key, :value) in toTrash.entries) {
        for (final id in value.ids) {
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
      final out = <TaskRecord>[...immediateOut];
      try {
        _tasks.batch(() {
          for (final item in conflictPlanned) {
            final isFolder = item.st.type == FileSystemEntityType.directory;
            final trashKey = '${item.destId}/${item.name.toLowerCase()}';
            final taskKey = 'upload:$trashKey';
            if (item.resume) {
              final existingTask = _tasks.live
                  .where(
                    (t) =>
                        t.kind == TransferRunner.uploadKind &&
                        (t.key == taskKey ||
                            (t.args['destFolderId'] == item.destId &&
                                t.args['src'] == item.src)),
                  )
                  .firstOrNull;
              if (existingTask != null) {
                existingTask.args
                  ..['resumeUpload'] = true
                  ..remove('rolledBack'); // the user chose Resume
                if (existingTask.state == TaskState.paused) {
                  _tasks.resume(existingTask.id);
                } else if (existingTask.state == TaskState.failed) {
                  _tasks.retry(existingTask.id);
                }
                out.add(existingTask);
                continue;
              }
            }
            out.add(
              _tasks.enqueue(
                TransferRunner.uploadKind,
                key: taskKey,
                cls: TaskClass.transfer,
                args: {
                  ...uploadArgs(
                    src: item.src,
                    name: item.name,
                    isFolder: isFolder,
                    destFolderId: item.destId,
                    destRelPath: item.destRel,
                    settings: s,
                    size: isFolder || item.st.size < 0 ? 0 : item.st.size,
                    moveSource: moveSources,
                  ),
                  if (item.resume) 'resumeUpload': true,
                  if (item.merge) 'mergeFolder': true,
                  // In the args so a restart still knows what to put back.
                  'replaced': ?replaced[trashKey],
                  'replacementTxId': ?txIds[trashKey],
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

  List<TaskRecord> _enqueueSimplePlanned(
    List<
      ({
        int origIndex,
        String src,
        String name,
        FileStat st,
        String destId,
        String destRel,
        bool resume,
        bool merge,
      })
    >
    items, {
    required bool moveSources,
  }) {
    final s = _settings();
    final out = <TaskRecord>[];
    _tasks.batch(() {
      for (final item in items) {
        final isFolder = item.st.type == FileSystemEntityType.directory;
        out.add(
          _tasks.enqueue(
            TransferRunner.uploadKind,
            key: 'upload:${item.destId}/${item.name.toLowerCase()}',
            cls: TaskClass.transfer,
            args: {
              ...uploadArgs(
                src: item.src,
                name: item.name,
                isFolder: isFolder,
                destFolderId: item.destId,
                destRelPath: item.destRel,
                settings: s,
                size: isFolder || item.st.size < 0 ? 0 : item.st.size,
                moveSource: moveSources,
              ),
              if (item.resume) 'resumeUpload': true,
              if (item.merge) 'mergeFolder': true,
            },
          ),
        );
      }
    });
    return out;
  }

  /// Comparing contents must not hold up a review: past these limits a file
  /// of equal size counts as different, so nothing is skipped unchecked.
  static const _reviewHashTime = Duration(seconds: 2);
  static const _reviewHashBytes = 128 << 20;

  /// The sources whose bytes match their rival, hashed in one isolate.
  static Future<Set<String>> _identicalSources(
    Iterable<({String src, FileStat st, _ExistingEntry hit})> items,
    DateTime deadline,
  ) async {
    final same = [
      for (final (:src, :st, :hit) in items)
        if (st.type == FileSystemEntityType.file &&
            !hit.isFolder &&
            st.size == hit.size &&
            st.size <= _reviewHashBytes &&
            (hit.md5 ?? '').isNotEmpty)
          (src: src, size: st.size, md5: hit.md5!.toLowerCase()),
    ];
    if (same.isEmpty) return const {};
    return Isolate.run(() {
      final out = <String>{};
      for (final (:src, :size, md5: expected) in same) {
        if (DateTime.now().isAfter(deadline)) break;
        try {
          // Checked again: opening a pipe that took its place would block.
          if (FileSystemEntity.typeSync(src, followLinks: false) !=
              FileSystemEntityType.file) {
            continue;
          }
          final actual = fileMd5(File(src), maxBytes: size, deadline: deadline);
          if (actual == expected) out.add(src);
        } on FileSystemException {
          // Unreadable: not known to match. The upload itself reports it.
          continue;
        }
      }
      return out;
    });
  }

  /// Links are skipped unread, as rclone skips them. With none followed the
  /// walk stays inside one real tree, so it cannot loop.
  static Future<List<({String path, String name, FileStat st})>> _localChildren(
    String localDir,
  ) => Isolate.run(() {
    final dir = Directory(localDir);
    if (!dir.existsSync()) return [];
    return [
      for (final e in dir.listSync(followLinks: false))
        if (e is! Link)
          (path: e.path, name: p.basename(e.path), st: e.statSync()),
    ];
  });

  /// Holds the rival's id, so an answer never applies to an item that took
  /// its place while the review was open.
  static String _nestedId(String dest, String src, _ExistingEntry hit) =>
      '$dest:$src:${hit.id}';

  /// What [_planMergeFolder] would ask about, for a review up front.
  Future<List<UploadConflict>> _nestedConflicts(
    String localDir,
    String destFolderId,
    DateTime deadline,
  ) async {
    final List<({String path, String name, FileStat st})> children;
    try {
      children = await _localChildren(localDir);
    } on FileSystemException catch (e) {
      // Still offered as one conflict; choosing Merge reports the error.
      AppLogger.instance.warn('UploadService', 'Cannot list $localDir', e);
      return const [];
    }
    if (_disposed) return const [];
    final existing = _loadFolderEntries(destFolderId);
    final claimed = {
      for (final u in placeholders(destFolderId)) u.name.toLowerCase(),
    };
    final breadcrumb = _destBreadcrumb(destFolderId);
    final clashes =
        <({String src, String name, FileStat st, _ExistingEntry hit})>[
          for (final c in children)
            if (c.st.type != FileSystemEntityType.notFound &&
                (!claimed.contains(c.name.toLowerCase()) ||
                    _hasPartialUpload(destFolderId, c.name, c.path)))
              if (existing[c.name.toLowerCase()] case final hit?)
                (src: c.path, name: c.name, st: c.st, hit: hit),
        ];
    final identical = await _identicalSources([
      for (final c in clashes) (src: c.src, st: c.st, hit: c.hit),
    ], deadline);
    final out = <UploadConflict>[];
    final slice = Stopwatch()..start();
    for (final (:src, :name, :st, :hit) in clashes) {
      if (slice.elapsedMilliseconds >= 8) {
        await Future<void>.delayed(Duration.zero);
        slice.reset();
      }
      if (_disposed) return const [];
      out.add(
        await _buildUploadConflict(
          id: _nestedId(destFolderId, src, hit),
          src: src,
          name: name,
          st: st,
          hit: hit,
          destFolderId: destFolderId,
          breadcrumb: breadcrumb,
          remaining: 0,
          remainingFiles: 0,
          remainingFolders: 0,
          identical: identical,
          children: st.type == FileSystemEntityType.directory && hit.isFolder
              ? await _nestedConflicts(src, hit.id, deadline)
              : const [],
        ),
      );
    }
    return out;
  }

  Future<bool> _planMergeFolder({
    required int origIndex,
    required String localDir,
    required String destFolderId,
    required String destRel,
    required Future<UploadConflictResolution?> Function({
      required String id,
      required String src,
      required String name,
      required FileStat st,
      required _ExistingEntry hit,
      required String folderId,
      required List<String> folderBreadcrumb,
      required int remaining,
      required int remainingFiles,
      required int remainingFolders,
    })
    resolveOne,
    required UploadConflictResolution? Function(String id) reviewedAnswer,
    required List<
      ({
        int origIndex,
        String src,
        String name,
        FileStat st,
        String destId,
        String destRel,
        bool resume,
        bool merge,
      })
    >
    planned,
    required Map<String, ({String destId, String nameKey, List<String> ids})>
    toTrash,
  }) async {
    final children = await _localChildren(localDir);
    final existing = _loadFolderEntries(destFolderId);
    final idsByName = _loadIdsByName(destFolderId);
    final claimed = {
      for (final u in placeholders(destFolderId)) u.name.toLowerCase(),
    };
    final breadcrumb = _destBreadcrumb(destFolderId);
    bool taken(String c) =>
        existing.containsKey(c.toLowerCase()) ||
        claimed.contains(c.toLowerCase());
    // Rivals as the review listed them; a Replace takes its out of [existing].
    final rivals = {...existing};
    // As in planBatch: a case-sensitive volume can hold both `A` and `a`.
    final used = <String>{};
    // Clashes still to come, for the "Apply to all" label.
    final clashing = {
      for (final c in children)
        if (existing.containsKey(c.name.toLowerCase())) c,
    };
    var foldersLeft = clashing
        .where((c) => c.st.type == FileSystemEntityType.directory)
        .length;
    var filesLeft = clashing.length - foldersLeft;

    for (final child in children) {
      final isFolder = child.st.type == FileSystemEntityType.directory;
      if (clashing.contains(child)) isFolder ? foldersLeft-- : filesLeft--;
      if (child.st.type == FileSystemEntityType.notFound) continue;
      var name = child.name;
      final lower = name.toLowerCase();
      if (used.contains(lower)) {
        if (rivals[lower] case final rival?) {
          switch (reviewedAnswer(_nestedId(destFolderId, child.path, rival))
              ?.action) {
            case UploadConflictAction.skip:
              continue;
            case UploadConflictAction.stop:
              return false;
            case _:
              break;
          }
        }
      }
      // A name in use by this merge or a running upload gets a free one below.
      final hit =
          used.contains(lower) ||
              (claimed.contains(lower) &&
                  !_hasPartialUpload(destFolderId, name, child.path))
          ? null
          : existing[lower];
      if (hit == null && !taken(name)) {
        claimed.add(name.toLowerCase());
        planned.add((
          origIndex: origIndex,
          src: child.path,
          name: name,
          st: child.st,
          destId: destFolderId,
          destRel: destRel,
          resume: false,
          merge: false,
        ));
        continue;
      }
      if (hit != null) {
        final res = await resolveOne(
          id: _nestedId(destFolderId, child.path, hit),
          src: child.path,
          name: name,
          st: child.st,
          hit: hit,
          folderId: destFolderId,
          folderBreadcrumb: breadcrumb,
          remaining: filesLeft + foldersLeft,
          remainingFiles: filesLeft,
          remainingFolders: foldersLeft,
        );
        if (res == null) return false;
        switch (res.action) {
          case UploadConflictAction.stop:
            return false;
          case UploadConflictAction.skip:
            continue;
          case UploadConflictAction.replace:
            _checkNotUploading(destFolderId, name);
            used.add(lower);
            toTrash['$destFolderId/$lower'] = (
              destId: destFolderId,
              nameKey: lower,
              ids: idsByName[lower] ?? [hit.id],
            );
            existing.remove(lower);
          case UploadConflictAction.merge when isFolder && hit.isFolder:
            _checkNotUploading(destFolderId, name);
            used.add(lower);
            final ok = await _planMergeFolder(
              origIndex: origIndex,
              localDir: child.path,
              destFolderId: hit.id,
              destRel: _folderRelPath(hit.id),
              resolveOne: resolveOne,
              reviewedAnswer: reviewedAnswer,
              planned: planned,
              toTrash: toTrash,
            );
            if (!ok) return false;
            continue;
          case UploadConflictAction.keepBoth:
          case UploadConflictAction.merge:
            name = freeName(name, taken);
          case UploadConflictAction.rename:
            name = _customName(res, taken);
          case UploadConflictAction.resume:
            used.add(lower);
            claimed.add(lower);
            planned.add((
              origIndex: origIndex,
              src: child.path,
              name: name,
              st: child.st,
              destId: destFolderId,
              destRel: destRel,
              resume: true,
              merge: false,
            ));
            continue;
        }
      } else {
        name = freeName(name, taken);
      }
      claimed.add(name.toLowerCase());
      planned.add((
        origIndex: origIndex,
        src: child.path,
        name: name,
        st: child.st,
        destId: destFolderId,
        destRel: destRel,
        resume: false,
        merge: false,
      ));
    }
    return true;
  }

  String _folderRelPath(String folderId) => folderId == _rootId
      ? ''
      : (_db.select('SELECT rel_path FROM folders WHERE id = ?', [
                  folderId,
                ]).firstOrNull?['rel_path']
                as String? ??
            '');

  List<String> _destBreadcrumb(String destFolderId) {
    if (destFolderId == _rootId) return const ['My Drive'];
    final rel = _folderRelPath(destFolderId);
    if (rel.isEmpty) return const ['My Drive'];
    return ['My Drive', ...rel.split('/').where((s) => s.isNotEmpty)];
  }

  Map<String, _ExistingEntry> _loadFolderEntries(String folderId) {
    final out = <String, _ExistingEntry>{};
    for (final r in _db.select(
      'SELECT id, name, size, modified_time, md5, width, height, '
      'duration_ms, mime_type, 0 AS d '
      'FROM files WHERE parent_id = ? AND trashed = 0 '
      'UNION ALL '
      'SELECT id, name, NULL, modified_time, NULL, NULL, NULL, NULL, NULL, 1 '
      'FROM folders WHERE parent_id = ? AND trashed = 0',
      [folderId, folderId],
    )) {
      final id = r['id'] as String;
      final isFolder = r['d'] == 1;
      final w = r['width'] as int?;
      final h = r['height'] as int?;
      final d = r['duration_ms'] as int?;
      var nonEmpty = false;
      if (isFolder) {
        nonEmpty = _db.select(
          'SELECT 1 FROM files WHERE parent_id = ?1 AND trashed = 0 '
          'UNION ALL '
          'SELECT 1 FROM folders WHERE parent_id = ?1 AND trashed = 0 LIMIT 1',
          [id],
        ).isNotEmpty;
      }
      out[(r['name'] as String).toLowerCase()] = (
        id: id,
        name: r['name'] as String,
        isFolder: isFolder,
        size: r['size'] as int?,
        modifiedTime: DateTime.tryParse(r['modified_time'] as String? ?? ''),
        md5: r['md5'] as String?,
        width: w != null && w > 0 ? w : null,
        height: h != null && h > 0 ? h : null,
        durationMs: d != null && d > 0 ? d : null,
        mimeType: isFolder
            ? 'application/vnd.google-apps.folder'
            : r['mime_type'] as String?,
        isNonEmptyFolder: nonEmpty,
      );
    }
    return out;
  }

  Map<String, List<String>> _loadIdsByName(String folderId) {
    final idsByName = <String, List<String>>{};
    for (final r in _db.select(
      'SELECT id, name FROM files WHERE parent_id = ? AND trashed = 0 '
      'UNION ALL '
      'SELECT id, name FROM folders WHERE parent_id = ? AND trashed = 0',
      [folderId, folderId],
    )) {
      (idsByName[(r['name'] as String).toLowerCase()] ??= []).add(
        r['id'] as String,
      );
    }
    return idsByName;
  }

  /// Throws while an upload to this name is unfinished: [TaskCentre.enqueue]
  /// would return that task, so a Replace would trash the Drive item and
  /// upload nothing, and a Merge would race it.
  void _checkNotUploading(String destFolderId, String name) {
    final key = 'upload:$destFolderId/${name.toLowerCase()}';
    if (_tasks.live.any((t) => t.key == key && !t.state.isTerminal)) {
      throw StateError(
        '“$name” is still uploading. Finish or cancel that upload first.',
      );
    }
  }

  static String _customName(
    UploadConflictResolution res,
    bool Function(String) taken,
  ) {
    final name = res.customName?.trim() ?? '';
    if (name.isEmpty) throw StateError('A name can’t be empty.');
    // rclone takes the name as a path.
    if (name.contains('/') || name == '.' || name == '..') {
      throw StateError('“$name” can’t be used as a name.');
    }
    if (taken(name)) throw StateError('The name “$name” is already taken.');
    return name;
  }

  /// A paused or failed upload the user may want to resume. A running one is
  /// not: its name is simply in use.
  bool _hasPartialUpload(String destFolderId, String name, String src) {
    final key = 'upload:$destFolderId/${name.toLowerCase()}';
    for (final t in _tasks.live) {
      if (t.kind != TransferRunner.uploadKind) continue;
      if (t.key == key ||
          (t.args['destFolderId'] == destFolderId && t.args['src'] == src)) {
        if (t.state == TaskState.paused || t.state == TaskState.failed) {
          return true;
        }
      }
    }
    return false;
  }

  Future<UploadConflict> _buildUploadConflict({
    required String id,
    required String src,
    required String name,
    required FileStat st,
    required _ExistingEntry hit,
    required String destFolderId,
    required List<String> breadcrumb,
    required int remaining,
    required int remainingFiles,
    required int remainingFolders,
    int? remainingQuotaBytes,
    Set<String>? identical,
    List<UploadConflict> children = const [],
  }) async {
    final isFolder = st.type == FileSystemEntityType.directory;
    final incomingSize = isFolder || st.size < 0 ? null : st.size;
    // With [identical] known, nothing is read from disk here.
    var isIdentical = identical?.contains(src) ?? false;
    if (identical == null &&
        !isFolder &&
        !hit.isFolder &&
        incomingSize != null &&
        incomingSize == hit.size &&
        (hit.md5 ?? '').isNotEmpty) {
      final localMd5 = await Isolate.run(() => localDigests(src)?['']?.md5);
      isIdentical = localMd5 != null && localMd5 == hit.md5!.toLowerCase();
    }
    final incomingDims =
        identical == null && !isFolder && _isProbeableImagePath(src)
        ? await Isolate.run(() => _readImageDimensionsSync(src))
        : null;
    return UploadConflict(
      id: id,
      children: children,
      name: name,
      existingName: hit.name,
      destFolderId: destFolderId,
      destPathBreadcrumb: breadcrumb,
      existingId: hit.id,
      existingIsFolder: hit.isFolder,
      incomingIsFolder: isFolder,
      incomingSize: incomingSize,
      existingSize: hit.size,
      incomingModifiedTime: st.modified,
      existingModifiedTime: hit.modifiedTime,
      incomingWidth: incomingDims?.width,
      incomingHeight: incomingDims?.height,
      existingWidth: hit.width,
      existingHeight: hit.height,
      existingDurationMs: hit.durationMs,
      existingIsNonEmptyFolder: hit.isNonEmptyFolder,
      isCaseOnlyCollision:
          name != hit.name && name.toLowerCase() == hit.name.toLowerCase(),
      isReadOnlyDestination: refusal(destFolderId) != null,
      canResumePartial: _hasPartialUpload(destFolderId, name, src),
      remainingQuotaBytes: remainingQuotaBytes,
      isIdentical: isIdentical,
      incomingPath: src,
      existingMimeType: hit.mimeType,
      remaining: remaining,
      remainingFiles: remainingFiles,
      remainingFolders: remainingFolders,
    );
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

  bool _adoptedPersistedFailed = false;

  /// Non-retryable missing-source failures of earlier sessions, not live.
  final _dormantMissing = <TaskRecord>[];

  /// Reconciles failed upload tasks against local disk and saved checkpoints.
  ///
  /// - Includes persisted recoverable failed uploads from previous sessions.
  /// - Missing-source uploads with a verified completion checkpoint are
  ///   resolved as `done`.
  /// - Missing-source uploads whose local file reappeared are requeued.
  /// - Unverified missing-source or already-exists failures that still cannot
  ///   proceed are marked non-retryable so the UI does not offer a dead Retry
  ///   button.
  Future<({int resolved, int requeued, int markedNonRetryable})>
  reconcileFailedUploads() async {
    if (_disposed) return (resolved: 0, requeued: 0, markedNonRetryable: 0);
    // Once: rows failed in earlier sessions cannot change later, and this is
    // a synchronous SQLite read that would otherwise run on every sync end.
    if (!_adoptedPersistedFailed) {
      _adoptedPersistedFailed = true;
      for (final t in _tasks.persistedFailed(kind: TransferRunner.uploadKind)) {
        final err = t.error ?? '';
        final missing = err.contains('no longer exists on this Mac');
        if (t.canRetry &&
            (missing ||
                err.contains('already exists in the destination folder'))) {
          _tasks.adoptFailed(t);
        } else if (missing && t.args['src'] is String) {
          _dormantMissing.add(t);
        }
      }
    }
    await _adoptReappearedSources();
    if (_disposed) return (resolved: 0, requeued: 0, markedNonRetryable: 0);
    final failed = [
      for (final t in _tasks.live)
        if (t.kind == TransferRunner.uploadKind && t.state == TaskState.failed)
          t,
    ];
    if (failed.isEmpty) {
      return (resolved: 0, requeued: 0, markedNonRetryable: 0);
    }
    final srcPaths = <String>{
      for (final t in failed)
        if (t.args['src'] is String && (t.args['src']! as String).isNotEmpty)
          t.args['src']! as String,
    }.toList(growable: false);
    final existsMap = srcPaths.isEmpty
        ? const <String, bool>{}
        : await _checkPathsExistAsync(srcPaths);
    if (_disposed) return (resolved: 0, requeued: 0, markedNonRetryable: 0);

    var resolved = 0;
    var requeued = 0;
    var markedNonRetryable = 0;
    _tasks.batch(() {
      for (final t in failed) {
        if (t.state != TaskState.failed) continue;
        final src = t.args['src'];
        final name = t.args['name'];
        final destId = t.args['destFolderId'];
        if (src is! String ||
            name is! String ||
            destId is! String ||
            src.isEmpty) {
          continue;
        }
        final err = t.error ?? '';
        final isMissingLocal = err.contains('no longer exists on this Mac');
        final isAlreadyExists = err.contains(
          'already exists in the destination folder',
        );
        final existsLocally = existsMap[src] ?? false;

        if (isMissingLocal) {
          if (existsLocally) {
            if (_tasks.retry(t.id)) requeued++;
            continue;
          }
          final localBasename = p.basename(src);
          final verifiedCheckpoint =
              t.args['moveSource'] == true && t.resume['verified'] == true;
          if (verifiedCheckpoint) {
            if (_tasks.resolveFailed(t.id)) resolved++;
          } else {
            final normalizedErr =
                '"$localBasename" no longer exists on this Mac';
            if (_tasks.markNonRetryable(t.id, error: normalizedErr)) {
              markedNonRetryable++;
            }
          }
        } else if (isAlreadyExists) {
          if (_tasks.markNonRetryable(t.id)) markedNonRetryable++;
        }
      }
    });
    if (resolved > 0 || requeued > 0) {
      AppLogger.instance.info(
        'UploadService',
        'Reconciled failed uploads: $resolved resolved, $requeued requeued, '
            '$markedNonRetryable marked non-retryable',
      );
    }
    return (
      resolved: resolved,
      requeued: requeued,
      markedNonRetryable: markedNonRetryable,
    );
  }

  /// Adopts each dormant row whose source is back, so the pass above requeues
  /// it; the rest stay out of the task panel, where Retry could do nothing.
  Future<void> _adoptReappearedSources() async {
    if (_dormantMissing.isEmpty) return;
    final exists = await _checkPathsExistAsync([
      for (final t in _dormantMissing) t.args['src']! as String,
    ]);
    if (_disposed) return;
    final liveKeys = {for (final t in _tasks.live) t.key};
    _dormantMissing.removeWhere((t) {
      // A newer task owns the name: retry would refuse, so let the row go.
      if (liveKeys.contains(t.key)) return true;
      if (exists[t.args['src']] != true) return false;
      _tasks.adoptFailed(t);
      return true;
    });
  }

  static Future<Map<String, bool>> _checkPathsExistAsync(List<String> paths) =>
      Isolate.run(() {
        final existsMap = <String, bool>{};
        for (final path in paths) {
          existsMap[path] =
              FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
        }
        return existsMap;
      });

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
        _clearReplacementArgs(t);
      } else if (t.args['replaced'] case final List<Object?> ids
          when ids.isNotEmpty) {
        // The replacement never arrived: persist the rollback before calling
        // restore so failures or crashes retain it for retry.
        final idList = ids.cast<String>();
        final pending = _loadPending();
        final txId =
            t.args['replacementTxId'] ??
            pending.where((e) => e['taskId'] == t.id).firstOrNull?['txId'];
        final prior = pending
            .where((e) => txId != null && e['txId'] == txId)
            .firstOrNull;
        pending.removeWhere((e) => txId != null && e['txId'] == txId);
        pending.add(<String, Object?>{
          'txId':
              txId ??
              'restore_${t.id}_${_now().microsecondsSinceEpoch}_${_txSeq++}',
          'destFolderId': t.args['destFolderId'],
          'name': t.args['name'],
          'taskKey': t.key,
          'ids': idList,
          'originalIds': ?prior?['originalIds'],
          'partialFolder': ?_partialFolder(t.args, t.resume),
          'phase': 'restore_needed',
        });
        _savePending(pending);
        _markRolledBack(t);
        unawaited(retryPendingRestorations());
      } else {
        final txId = t.args['replacementTxId'];
        final before = _loadPending();
        final cleaned = [
          for (final e in before)
            // A retry of a rolled-back Replace must not drop its restore.
            if (e['phase'] == 'restore_needed' ||
                (e['taskId'] != t.id && (txId == null || e['txId'] != txId)))
              e,
        ];
        if (cleaned.length != before.length) _savePending(cleaned);
        _clearReplacementArgs(t);
      }
    }
    // A failed or stopped folder upload may still have landed some files.
    final relPaths = ended
        .map((t) => t.args['destRelPath'])
        .whereType<String>()
        .toSet();
    if (relPaths.isNotEmpty) unawaited(_refresh(relPaths));
  }

  /// The original is on its way back from the Trash, so [TransferRunner] must
  /// not run this task again: it would race the restore.
  void _markRolledBack(TaskRecord t) {
    t.args['rolledBack'] = true;
    _clearReplacementArgs(t);
  }

  /// Strips one-shot replacement metadata once [t] has settled so a manual
  /// retry cannot re-use stale replaced Drive IDs or transaction IDs.
  void _clearReplacementArgs(TaskRecord t) {
    final hadReplaced = t.args.containsKey('replaced');
    final hadTxId = t.args.containsKey('replacementTxId');
    if (!hadReplaced && !hadTxId) return;
    t.args.remove('replaced');
    t.args.remove('replacementTxId');
    if (!t.persistent || t.id <= 0) return;
    final path = _dbPath;
    // Any pending rollback was saved before this call, so the clear can land
    // off the UI isolate without reordering the two writes.
    if (path == null) {
      _persistSettledTask(t);
    } else {
      unawaited(_persistSettledTaskOffUi(path, t));
    }
  }

  void _persistSettledTask(TaskRecord t) {
    try {
      TaskStore(_db).updateIfSettledNotNewer(t);
    } on SqliteException catch (e) {
      AppLogger.instance.warn(
        'UploadService',
        'Could not clear replacement args for task ${t.id}',
        e,
      );
    }
  }

  Future<void> _persistSettledTaskOffUi(String path, TaskRecord t) async {
    final id = t.id;
    final state = t.state;
    final progress = t.progress;
    final payload = TaskStore.encodePayload(t);
    final updatedAtMs = t.updatedAt?.millisecondsSinceEpoch;
    if (!state.isTerminal) return;
    try {
      await Isolate.run(() {
        final db = openLibraryDatabase(path);
        try {
          TaskStore(db).updateSettledSnapshot(
            id: id,
            state: state,
            progress: progress,
            payload: payload,
            updatedAtMs: updatedAtMs,
          );
        } finally {
          db.close();
        }
      });
    } on Object catch (e) {
      AppLogger.instance.warn(
        'UploadService',
        'Could not clear replacement args for task $id',
        e,
      );
    }
  }

  /// What a failed folder Replace may have left: once its rclone job
  /// started, a new folder of that name holding part of the files.
  static Map<String, Object?>? _partialFolder(
    Map<String, Object?> args,
    Map<String, Object?> resume,
  ) => args['op'] == 'uploadFolder' && resume['jobId'] != null
      ? {'name': args['name']}
      : null;

  /// Tells the user to clear a failed folder Replace's partial copy: nothing
  /// proves which same-named folder it is, so none is trashed. Clears the flag
  /// so a restore retry does not repeat it.
  void _announcePartialFolder(Map<String, Object?> entry) {
    final name = (entry['partialFolder']! as Map<Object?, Object?>)['name'];
    // An older entry may have no folder: then only the name can be given.
    final dest = entry['destFolderId'];
    final where = p.posix.join(
      dest is String ? _folderRelPath(dest) : '',
      '$name',
    );
    _onMessage?.call(
      '“$name” could not be replaced. Its original comes back from the '
      'Trash: check “$where” and move the incomplete “$name” to the Trash.',
    );
    _savePending([
      for (final e in _loadPending())
        if (e['txId'] == entry['txId']) {...e}..remove('partialFolder') else e,
    ]);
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
      final task = withSqliteBusyRetry(() {
        if (taskId is int) {
          return _db.select('SELECT state, payload FROM tasks WHERE id = ?', [
            taskId,
          ]).firstOrNull;
        }
        // A crash can happen after enqueue persists the task but before its
        // id is written back to the replacement transaction.
        return _db.select(
          "SELECT state, payload FROM tasks WHERE kind = ? AND "
          "json_extract(payload, '\$.args.replacementTxId') = ? "
          'ORDER BY id DESC LIMIT 1',
          [TransferRunner.uploadKind, entry['txId']],
        ).firstOrNull;
      });
      final state = task?['state'];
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
      Object? payload;
      try {
        payload = jsonDecode(task?['payload'] as String? ?? '{}');
      } on FormatException {
        payload = null; // unreadable: no partial folder known
      }
      for (final t in _tasks.live) {
        if (t.kind == TransferRunner.uploadKind &&
            (t.id == taskId || t.args['replacementTxId'] == entry['txId'])) {
          _markRolledBack(t);
        }
      }
      updated.add({
        ...entry,
        if (payload case {
          'args': final Map<String, Object?> a,
          'rc': final Map<String, Object?> r,
        })
          'partialFolder': ?_partialFolder(a, r),
        'phase': 'restore_needed',
      });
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
        if (entry['partialFolder'] != null) _announcePartialFolder(entry);
        // One at a time, each forgotten once it is back: a retry for another
        // must not restore it again after the user has re-trashed it.
        for (final id in ids) {
          if (_disposed) return;
          try {
            await restore([id]);
            _dropPendingId(txId, id);
          } catch (e) {
            AppLogger.instance.warn(
              'UploadService',
              'Could not restore $id',
              e,
            );
            anyFailed = true;
          }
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

  void _dropPendingId(Object? txId, String id) {
    final entries = <Map<String, Object?>>[];
    for (final e in _loadPending()) {
      if (e['txId'] != txId) {
        entries.add(e);
        continue;
      }
      final left = [
        for (final other in (e['ids'] as List<Object?>? ?? const []))
          if (other != id) other,
      ];
      if (left.isNotEmpty) entries.add({...e, 'ids': left});
    }
    _savePending(entries);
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
