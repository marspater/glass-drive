import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import 'index_writer.dart';
import 'library_database.dart';
import '../core/platform/path_utils.dart';
import 'rclone_config.dart';
import 'storage_analytics.dart' show driveQuotaMetaKey;
import 'thumbnail_fetcher.dart';
import 'transient_artifacts.dart' show isTransientArtifactName;

class _SyncIsolateArgs {
  const _SyncIsolateArgs({
    required this.sendPort,
    required this.dbPath,
    required this.thumbsDirPath,
    required this.rcloneConfPath,
    required this.remoteName,
    required this.thumbSyncConcurrency,
    required this.retryFailed,
    required this.quiet,
    required this.fetchThumbnails,
  });

  final SendPort sendPort;
  final String dbPath;
  final String thumbsDirPath;
  final String rcloneConfPath;
  final String remoteName;
  final int thumbSyncConcurrency;
  final bool retryFailed;
  final bool quiet;
  final bool fetchThumbnails;
}

/// Classifies a sync exception into a structured [SyncErrorKind] and optional recovery command.
({SyncErrorKind kind, String? recoveryActionLabel, String? recoveryCommand})
classifySyncError(Object error, {String remoteName = 'gdrive'}) {
  switch (error) {
    case OAuthExpiredException(:final recoveryCommand):
      return (
        kind: SyncErrorKind.oauthExpired,
        recoveryActionLabel: 'Reconnect Google Drive',
        recoveryCommand: recoveryCommand,
      );
    case ConfigMissingException():
      return (
        kind: SyncErrorKind.configMissing,
        recoveryActionLabel: null,
        recoveryCommand: null,
      );
    case DriveRateLimitException():
      return (
        kind: SyncErrorKind.rateLimited,
        recoveryActionLabel: null,
        recoveryCommand: null,
      );
    case SocketException() || TimeoutException() || HandshakeException():
      return (
        kind: SyncErrorKind.networkOffline,
        recoveryActionLabel: null,
        recoveryCommand: null,
      );
    case final e when isSqliteBusyError(e):
      return (
        kind: SyncErrorKind.sqliteBusy,
        recoveryActionLabel: null,
        recoveryCommand: null,
      );
    default:
      break;
  }
  final msg = error.toString().toLowerCase();
  if (msg.contains('invalid_grant') ||
      msg.contains('token has been expired or revoked')) {
    return (
      kind: SyncErrorKind.oauthExpired,
      recoveryActionLabel: 'Reconnect Google Drive',
      recoveryCommand: 'rclone config reconnect ${shellQuote('$remoteName:')}',
    );
  }
  if (msg.contains('socketexception') ||
      msg.contains('failed host lookup') ||
      msg.contains('timed out')) {
    return (
      kind: SyncErrorKind.networkOffline,
      recoveryActionLabel: null,
      recoveryCommand: null,
    );
  }
  return (
    kind: SyncErrorKind.unknown,
    recoveryActionLabel: null,
    recoveryCommand: null,
  );
}

/// Runs incremental Google Drive v3 metadata & thumbnail sync in a background Isolate.
Future<void> runDriveSyncInIsolate({
  required String dbPath,
  required String thumbsDirPath,
  required String rcloneConfPath,
  String remoteName = 'gdrive',
  int thumbSyncConcurrency = 16,
  required bool retryFailed,
  bool quiet = false,
  bool fetchThumbnails = true,
  required void Function(SyncStatus status) onStatus,
  void Function(Isolate isolate)? onIsolateSpawned,
  @visibleForTesting void Function(SendPort statusPort)? entryForTest,
}) async {
  final receivePort = ReceivePort();
  final doneCompleter = Completer<void>();
  String? crash;

  final sub = receivePort.listen((message) {
    if (doneCompleter.isCompleted) return;
    switch (message) {
      case final Map<String, dynamic> map:
        final status = _statusFromMap(map);
        onStatus(status);
        if (!status.running) doneCompleter.complete();
      // An uncaught error in the isolate: [error, stack] as strings.
      case [final String error, final String? stack]:
        crash = error;
        AppLogger.instance.error(
          'DriveSync',
          'Sync isolate crashed',
          error,
          stack == null ? null : StackTrace.fromString(stack),
        );
      case null:
        // Exited without a final status (crash, kill, OOM): end the run with
        // an error so the UI never sits on "Syncing" forever.
        onStatus(
          syncErrorStatus(
            'Sync stopped unexpectedly${crash == null ? '' : ': $crash'}',
            remoteName: remoteName,
            quiet: quiet,
          ),
        );
        doneCompleter.complete();
    }
  });

  try {
    final args = _SyncIsolateArgs(
      sendPort: receivePort.sendPort,
      dbPath: dbPath,
      thumbsDirPath: thumbsDirPath,
      rcloneConfPath: rcloneConfPath,
      remoteName: remoteName,
      thumbSyncConcurrency: thumbSyncConcurrency.clamp(4, 24),
      retryFailed: retryFailed,
      quiet: quiet,
      fetchThumbnails: fetchThumbnails,
    );
    final isolate = entryForTest == null
        ? await Isolate.spawn(
            _syncIsolateEntry,
            args,
            onError: receivePort.sendPort,
            onExit: receivePort.sendPort,
          )
        : await Isolate.spawn(
            entryForTest,
            receivePort.sendPort,
            onError: receivePort.sendPort,
            onExit: receivePort.sendPort,
          );
    onIsolateSpawned?.call(isolate);
    await doneCompleter.future;
  } finally {
    await sub.cancel();
    receivePort.close();
  }
}

Map<String, dynamic> _statusToMap(SyncStatus s) => <String, dynamic>{
  'running': s.running,
  'phase': s.phase.index,
  'message': s.message,
  'totalToFetch': s.totalToFetch,
  'fetched': s.fetched,
  'failed': s.failed,
  'error': s.error,
  'errorKind': s.errorKind.index,
  'recoveryActionLabel': s.recoveryActionLabel,
  'recoveryCommand': s.recoveryCommand,
  'updatedThumbVideoIds': s.updatedThumbVideoIds,
  'apiCalls': s.apiCalls,
  'rowsWritten': s.rowsWritten,
  'quiet': s.quiet,
  'pendingThumbs': [
    for (final t in s.pendingThumbs) [t.id, t.link, t.modTime],
  ],
};

SyncStatus _statusFromMap(Map<String, dynamic> m) {
  final phaseIdx = switch (m['phase']) {
    final int i when i >= 0 && i < SyncPhase.values.length => i,
    _ => 0,
  };
  final errorKindIdx = switch (m['errorKind']) {
    final int i when i >= 0 && i < SyncErrorKind.values.length => i,
    _ => 0,
  };
  return SyncStatus(
    running: m['running'] is bool ? m['running'] as bool : false,
    phase: SyncPhase.values[phaseIdx],
    message: switch (m['message']) {
      final String s => s,
      _ => '',
    },
    totalToFetch: switch (m['totalToFetch']) {
      final int i => i,
      _ => 0,
    },
    fetched: switch (m['fetched']) {
      final int i => i,
      _ => 0,
    },
    failed: switch (m['failed']) {
      final int i => i,
      _ => 0,
    },
    error: m['error'] is String ? m['error'] as String : null,
    errorKind: SyncErrorKind.values[errorKindIdx],
    recoveryActionLabel: m['recoveryActionLabel'] is String
        ? m['recoveryActionLabel'] as String
        : null,
    recoveryCommand: m['recoveryCommand'] is String
        ? m['recoveryCommand'] as String
        : null,
    updatedThumbVideoIds: [
      if (m['updatedThumbVideoIds'] case final List<Object?> ids)
        for (final id in ids)
          if (id is String) id,
    ],
    apiCalls: switch (m['apiCalls']) {
      final int i => i,
      _ => 0,
    },
    rowsWritten: switch (m['rowsWritten']) {
      final int i => i,
      _ => 0,
    },
    quiet: m['quiet'] is bool ? m['quiet'] as bool : false,
    pendingThumbs: [
      if (m['pendingThumbs'] case final List<Object?> list)
        for (final e in list)
          if (e case [final String id, final String link, final String modTime])
            (id: id, link: link, modTime: modTime),
    ],
  );
}

const _folderMime = 'application/vnd.google-apps.folder';

/// macOS metadata side files (AppleDouble `._name`, `.DS_Store`) that Finder
/// writes through the mount. They are not library items. A folder, or
/// anything unclear, is real.
bool isMacSidecar(Object? f) {
  if (f is! Map || f['mimeType'] == _folderMime) return false;
  final name = f['name'];
  return name is String && (name.startsWith('._') || name == '.DS_Store');
}

/// Upload temporaries (`name.temp.mp4`, `name.partial`, `~$lock.docx`): kept
/// out of `files`, recorded in `transient_artifacts`. A folder is never one.
bool isTransientArtifact(Object? f) {
  if (f is! Map || f['mimeType'] == _folderMime) return false;
  final name = f['name'];
  return name is String && isTransientArtifactName(name);
}

/// Indexed Drive fields, shared by files.list and changes.list.
const _fileFields =
    'id,name,mimeType,parents,driveId,size,createdTime,modifiedTime,'
    'md5Checksum,sha1Checksum,sha256Checksum,starred,trashed,ownedByMe,'
    'owners(emailAddress),shared,version,headRevisionId,thumbnailLink,'
    'imageMediaMetadata(width,height),'
    'videoMediaMetadata(durationMillis,width,height)';

/// A full listing is forced once the last one is older than this.
const _fullSyncMaxAge = Duration(days: 7);

/// A Drive API error that is not retried. [body] is kept raw for checks;
/// [toString] redacts it.
class DriveHttpException implements Exception {
  const DriveHttpException(this.path, this.status, this.body);

  final String path;
  final int status;
  final String body;

  /// The stored changes page token is expired or invalid.
  bool get rejectsPageToken =>
      status == 404 ||
      status == 410 ||
      (status == 400 && body.contains('pageToken'));

  @override
  String toString() =>
      'Drive API $path failed ($status): ${redactAndCap(body)}';
}

/// Counts requests for [SyncStatus.apiCalls]; leaves [_inner] open.
class _CountingClient extends http.BaseClient {
  _CountingClient(this._inner);

  final http.Client _inner;
  int calls = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    calls++;
    return _inner.send(request);
  }
}

/// The error status for [error], classified for recovery hints.
SyncStatus syncErrorStatus(
  Object error, {
  String remoteName = 'gdrive',
  bool quiet = false,
  int apiCalls = 0,
  int rowsWritten = 0,
}) {
  final classified = classifySyncError(error, remoteName: remoteName);
  return SyncStatus(
    phase: SyncPhase.error,
    error: error.toString(),
    errorKind: classified.kind,
    recoveryActionLabel: classified.recoveryActionLabel,
    recoveryCommand: classified.recoveryCommand,
    message: 'Sync error: $error',
    apiCalls: apiCalls,
    rowsWritten: rowsWritten,
    quiet: quiet,
  );
}

/// Whether [dbPath] holds a changes token, i.e. a full sync has completed.
bool hasChangesToken(String dbPath) {
  if (!File(dbPath).existsSync()) return false;
  final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
  try {
    return db
        .select("SELECT 1 FROM meta WHERE key = 'changes_token'")
        .isNotEmpty;
  } on SqliteException {
    return false;
  } finally {
    db.close();
  }
}

Future<void> _syncIsolateEntry(_SyncIsolateArgs args) async {
  void emit(SyncStatus status) => args.sendPort.send(_statusToMap(status));

  final client = http.Client();
  Database? db;
  try {
    db = openLibraryDatabase(args.dbPath);
    ensureLibrarySchema(db);
    await runDriveSync(
      db: db,
      client: client,
      rcloneConfPath: args.rcloneConfPath,
      thumbsDirPath: args.thumbsDirPath,
      remoteName: args.remoteName,
      thumbSyncConcurrency: args.thumbSyncConcurrency,
      retryFailed: args.retryFailed,
      quiet: args.quiet,
      fetchThumbnails: args.fetchThumbnails,
      onStatus: emit,
    );
  } catch (e) {
    emit(syncErrorStatus(e, remoteName: args.remoteName, quiet: args.quiet));
  } finally {
    db?.close();
    client.close();
  }
}

/// Syncs [db] with Drive: the changes feed since the stored token, or a full
/// listing when there is none, it was rejected, or the last full listing is
/// older than 7 days. Then downloads missing or outdated thumbnails into
/// [thumbsDirPath]; with [fetchThumbnails] false it fetches none and returns
/// them, plus every thumbnail still `pending` from earlier runs, as
/// [SyncStatus.pendingThumbs]. Never throws: failures come back (and through
/// [onStatus]) as a [SyncPhase.error] status.
Future<SyncStatus> runDriveSync({
  required Database db,
  required http.Client client,
  required String rcloneConfPath,
  required String thumbsDirPath,
  String remoteName = 'gdrive',
  int thumbSyncConcurrency = 16,
  bool retryFailed = false,
  bool quiet = false,
  bool fetchThumbnails = true,
  void Function(SyncStatus status)? onStatus,
}) async {
  final api = _CountingClient(client);
  final tokenMgr = GoogleTokenManager(
    rcloneConfPath: rcloneConfPath,
    remoteName: remoteName,
    httpClient: api,
  );
  final sync = _Sync(db, api, tokenMgr, thumbsDirPath, retryFailed);
  var rowsWritten = 0;

  void progress(
    SyncPhase phase,
    String message, {
    int total = 0,
    int fetched = 0,
    int failed = 0,
  }) => onStatus?.call(
    SyncStatus(
      running: true,
      phase: phase,
      message: message,
      totalToFetch: total,
      fetched: fetched,
      failed: failed,
      apiCalls: api.calls,
      rowsWritten: rowsWritten,
      quiet: quiet,
    ),
  );

  try {
    Directory(thumbsDirPath).createSync(recursive: true);
    final about = await sync.get('about', const {
      'fields': 'user(permissionId)',
    });
    final accountId = (about['user'] as Map?)?['permissionId'] as String?;
    var meta = sync.readMeta();
    final knownAccount = meta['account_id'];
    if (accountId != null && accountId != knownAccount) {
      // A missing id is an install from before this check: adopt, never wipe.
      if (knownAccount != null) sync.forgetAccount();
      withSqliteBusyRetry(() => upsertMeta(db, {'account_id': accountId}));
      meta = sync.readMeta();
    }
    final token = meta['changes_token'];
    final lastFull = int.tryParse(meta['last_full_sync'] ?? '') ?? 0;
    final incremental =
        token != null && _nowEpoch() - lastFull < _fullSyncMaxAge.inSeconds;

    progress(
      SyncPhase.listing,
      incremental
          ? 'Checking Google Drive for changes...'
          : 'Fetching the file list from Google Drive...',
    );
    final storedRoot = meta['root_id'];
    var result = incremental && storedRoot != null
        ? await sync.incremental(storedRoot, token)
        : null;
    if (result == null) {
      if (incremental) {
        progress(SyncPhase.listing, 'Re-listing Google Drive...');
      }
      final rootResp = await sync.get('files/root', const {'fields': 'id'});
      final rootId = rootResp['id'];
      if (rootId is! String || rootId.isEmpty) {
        throw const FormatException('Drive files/root response missing id.');
      }
      result = await sync.full(rootId);
    }
    rowsWritten = result.written;

    final tasks = fetchThumbnails ? result.tasks : const <_ThumbTask>[];
    final totalToFetch = tasks.length;
    var fetched = 0;
    var failed = 0;
    final updatedThumbVideoIds = <String>[];

    if (tasks.isNotEmpty) {
      progress(
        SyncPhase.downloading,
        'Downloading ${_formatInt(totalToFetch)} new thumbnails (0 video bytes)...',
        total: totalToFetch,
      );
      final batchUpdates = <(String, String, String?)>[];

      void flushUpdates() {
        if (batchUpdates.isEmpty) return;
        try {
          rowsWritten += _inTransaction(
            db,
            () => upsertThumbStates(db, batchUpdates),
          );
        } finally {
          batchUpdates.clear();
        }
      }

      var cursor = 0;
      Future<void> worker() async {
        while (cursor < tasks.length) {
          final task = tasks[cursor++];
          final outcome = await downloadThumbnail(
            client: client,
            tokenMgr: tokenMgr,
            thumbsDirPath: thumbsDirPath,
            fileId: task.id,
            thumbnailLink: task.link,
            guardDb: db,
          );
          switch (outcome) {
            case ThumbnailDownloadResult.saved:
              batchUpdates.add((task.id, 'ok', task.modTime));
              updatedThumbVideoIds.add(task.id);
              fetched++;
            case ThumbnailDownloadResult.skipped:
              break;
            case ThumbnailDownloadResult.failed:
              // Keeps modTime so the failure is retried only once the file changes.
              batchUpdates.add((task.id, 'failed', task.modTime));
              failed++;
          }
          if (batchUpdates.length >= 50) {
            flushUpdates();
            progress(
              SyncPhase.downloading,
              'Cached ${_formatInt(fetched + failed)} / ${_formatInt(totalToFetch)} thumbnails...',
              total: totalToFetch,
              fetched: fetched,
              failed: failed,
            );
          }
        }
      }

      await Future.wait(<Future<void>>[
        for (var i = 0; i < math.min(tasks.length, thumbSyncConcurrency); i++)
          worker(),
      ]);
      flushUpdates();
    }

    final status = SyncStatus(
      phase: SyncPhase.done,
      totalToFetch: totalToFetch,
      fetched: fetched,
      failed: failed,
      message: fetched > 0
          ? '${result.summary} (${_formatInt(fetched)} new thumbnails saved).'
          : '${result.summary}.',
      updatedThumbVideoIds: updatedThumbVideoIds,
      apiCalls: api.calls,
      rowsWritten: rowsWritten,
      quiet: quiet,
      pendingThumbs: fetchThumbnails ? const [] : sync.pendingThumbs(result),
    );
    onStatus?.call(status);
    return status;
  } catch (e) {
    final status = syncErrorStatus(
      e,
      remoteName: remoteName,
      quiet: quiet,
      apiCalls: api.calls,
      rowsWritten: rowsWritten,
    );
    onStatus?.call(status);
    return status;
  }
}

typedef _Result = ({int written, List<_ThumbTask> tasks, String summary});

/// Maps a parent folder id to (in My Drive, rclone-style path).
typedef _Resolver = (bool, String) Function(String? folderId);

class _Sync {
  _Sync(this.db, this.api, this.tokenMgr, this.thumbsDirPath, this.retryFailed);

  final Database db;
  final http.Client api;
  final GoogleTokenManager tokenMgr;
  final String thumbsDirPath;
  final bool retryFailed;

  Future<Map<String, dynamic>> get(String path, Map<String, String> params) =>
      _driveApiGet(api, tokenMgr, path, params);

  Map<String, String> readMeta() => {
    for (final r in db.select('SELECT key, value FROM meta'))
      r['key'] as String: r['value'] as String,
  };

  /// Drops the previous account's index. Ratings, labels and tags stay:
  /// Drive ids are unique across accounts, so they attach to nothing here
  /// and are back if the user returns to that account. Thumbnail state is
  /// reset because the full sync prunes that account's thumbnail files.
  void forgetAccount() => _inTransaction(db, () {
    db.execute(
      'DELETE FROM files; DELETE FROM folders; DELETE FROM transient_artifacts; '
      "UPDATE file_local SET thumb_status = 'pending', thumb_modified = NULL, "
      'thumb_score = NULL, phash = NULL, is_custom_thumb = 0;',
    );
    db.execute(
      'DELETE FROM meta WHERE key IN '
      "('root_id', 'changes_token', 'last_full_sync', 'last_sync', ?)",
      [driveQuotaMetaKey],
    );
    return 0;
  });

  /// Lists everything (all types, trashed included) and makes the index
  /// match it: upserts, deletes what is gone, prunes orphan thumbnails.
  Future<_Result> full(String rootId) async {
    // Taken before listing, so edits made meanwhile replay next time.
    final startTokenResp = await get('changes/startPageToken', const {
      'supportsAllDrives': 'true',
    });
    final startToken = startTokenResp['startPageToken'];
    if (startToken is! String || startToken.isEmpty) {
      throw const FormatException(
        'Drive changes/startPageToken response missing token.',
      );
    }
    final folders = <String, Map<String, Object?>>{};
    final files = <Map<String, dynamic>>[];
    final transient = <Map<String, dynamic>>[];
    for (final f in await _listAllDriveItems(api, tokenMgr, _fileFields)) {
      final id = f['id'];
      if (id is! String || id.isEmpty) {
        throw const FormatException(
          'Google Drive file list returned an item without a valid id.',
        );
      }
      if (f['mimeType'] == _folderMime) {
        folders[id] = _folderRow(f);
      } else if (isTransientArtifact(f)) {
        transient.add(f);
      } else if (!isMacSidecar(f)) {
        files.add(f);
      }
    }
    final resolve = _resolvePaths(folders, rootId);
    final batch = _prepareFiles(files, resolve);
    final fileIds = {for (final r in batch.rows) r['id'] as String};
    final transientRows = [
      for (final f in transient) _transientRow(f, resolve),
    ];
    final transientIds = {for (final r in transientRows) r['id'] as String};
    final lostCustomCandidates = _missingCustomThumbs(batch.lostCustom);

    final written = _inTransaction(db, () {
      final n =
          upsertFolders(db, folders.values) +
          deleteMissing(db, 'folders', folders.keys) +
          upsertFiles(db, batch.rows) +
          deleteMissing(db, 'files', fileIds) +
          upsertTransientArtifacts(db, transientRows) +
          deleteMissing(db, 'transient_artifacts', transientIds) +
          // Before the states: a held lock would keep them from landing.
          releaseLostCustomThumbs(db, thumbsDirPath, lostCustomCandidates) +
          upsertThumbStates(db, batch.thumbStates);
      upsertMeta(db, {
        'root_id': rootId,
        'changes_token': startToken,
        'last_full_sync': '${_nowEpoch()}',
        if (n > 0) 'last_sync': _nowStamp(),
      });
      return n;
    });
    _pruneThumbnails(fileIds);
    return (
      written: written,
      tasks: batch.tasks,
      summary:
          'Indexed ${_formatInt(files.length)} files in '
          '${_formatInt(folders.length)} folders',
    );
  }

  /// Applies the changes feed since [token]. Returns null when a full
  /// listing is needed instead.
  Future<_Result?> incremental(String rootId, String token) async {
    final (List<Map<String, dynamic>>, String) feed;
    try {
      feed = await _fetchChanges(token);
    } on DriveHttpException catch (e) {
      if (e.rejectsPageToken) return null;
      rethrow;
    }
    final (changes, newToken) = feed;

    final latest = <String, Map<String, dynamic>?>{}; // null: removed
    for (final c in changes) {
      final id = c['fileId'];
      // The root is implicit in paths and is never a `folders` row.
      if (id is! String ||
          id.isEmpty ||
          id == rootId ||
          c['changeType'] == 'drive') {
        continue;
      }
      if (c['removed'] == true) {
        latest[id] = null;
      } else if (c['file'] case final Map<String, dynamic> file) {
        latest[id] = file;
      }
    }
    if (latest.isEmpty) {
      withSqliteBusyRetry(() => upsertMeta(db, {'changes_token': newToken}));
      return (written: 0, tasks: const <_ThumbTask>[], summary: 'Up to date');
    }

    final folders = {
      for (final r in db.select(
        'SELECT id, name, parent_id, modified_time, trashed, drive_id '
        'FROM folders',
      ))
        r['id'] as String: Map<String, Object?>.of(r),
    };
    final removed = <String>[];
    final files = <Map<String, dynamic>>[];
    final transient = <Map<String, dynamic>>[];
    var foldersChanged = false;
    for (final MapEntry(key: id, value: f) in latest.entries) {
      if (f == null) {
        removed.add(id);
        foldersChanged |= folders.remove(id) != null;
      } else if (f['mimeType'] != _folderMime) {
        if (isTransientArtifact(f)) {
          transient.add(f);
          // A file renamed into a temporary leaves the library.
          removed.add(id);
        } else if (isMacSidecar(f)) {
          // A file renamed to a sidecar leaves the library.
          removed.add(id);
        } else {
          files.add(f);
        }
      } else {
        final row = _folderRow(f);
        // shortcut: trashing or restoring a folder may send no changes for
        // its contents, so re-list; derive from explicitlyTrashed if common.
        if (folders[id]?['trashed'] case final was?
            when was != row['trashed']) {
          return null;
        }
        folders[id] = row;
        foldersChanged = true;
      }
    }
    final resolve = _resolvePaths(folders, rootId);
    final batch = _prepareFiles(files, resolve);
    final transientRows = [
      for (final f in transient) _transientRow(f, resolve),
    ];
    // A temporary that left this table: gone from Drive, renamed into the
    // library, or renamed into a temporary in this same batch.
    final transientGone = {
      ...removed,
      for (final r in batch.rows) r['id'] as String,
    };
    final lostCustomCandidates = _missingCustomThumbs(batch.lostCustom);

    final written = _inTransaction(db, () {
      var n =
          deleteIds(db, 'files', removed) +
          deleteIds(db, 'folders', removed) +
          deleteIds(db, 'transient_artifacts', transientGone) +
          upsertTransientArtifacts(db, transientRows) +
          upsertFiles(db, batch.rows) +
          releaseLostCustomThumbs(db, thumbsDirPath, lostCustomCandidates) +
          upsertThumbStates(db, batch.thumbStates);
      if (foldersChanged) {
        // Drive sends no changes for the contents of a renamed/moved folder.
        n += upsertFolders(db, folders.values);
        for (final table in ['files', 'transient_artifacts']) {
          n += updatePaths(db, table, [
            for (final r in db.select('SELECT id, name, parent_id FROM $table'))
              if (_placeIn(
                    resolve(r['parent_id'] as String?),
                    r['name'] as String,
                  )
                  case (final inMd, final relPath))
                (r['id'] as String, relPath, inMd),
          ]);
        }
      }
      upsertMeta(db, {
        'root_id': rootId,
        'changes_token': newToken,
        if (n > 0) 'last_sync': _nowStamp(),
      });
      return n;
    });
    for (final id in removed) {
      _deleteThumb(id);
    }
    return (
      written: written,
      tasks: batch.tasks,
      summary: 'Applied ${_formatInt(latest.length)} changes',
    );
  }

  Future<(List<Map<String, dynamic>>, String)> _fetchChanges(
    String token,
  ) async {
    final changes = <Map<String, dynamic>>[];
    final seenTokens = <String>{};
    var pageToken = token;
    while (true) {
      seenTokens.add(pageToken);
      final data = await get('changes', <String, String>{
        'pageToken': pageToken,
        'pageSize': '1000',
        'includeItemsFromAllDrives': 'true',
        'supportsAllDrives': 'true',
        'restrictToMyDrive': 'false',
        'fields':
            'nextPageToken,newStartPageToken,'
            'changes(changeType,removed,fileId,file($_fileFields))',
      });
      changes.addAll(
        ((data['changes'] as List<dynamic>?) ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>(),
      );
      final next = data['nextPageToken'];
      if (next is! String || next.isEmpty) {
        final newStart = data['newStartPageToken'];
        return (
          changes,
          newStart is String && newStart.isNotEmpty ? newStart : pageToken,
        );
      }
      if (!seenTokens.add(next)) {
        throw StateError('Google Drive changes feed returned a cyclic token.');
      }
      pageToken = next;
    }
  }

  /// Rows, thumbnail states and thumbnail downloads for listed files.
  ({
    List<Map<String, Object?>> rows,
    List<(String, String, String?)> thumbStates,
    List<_ThumbTask> tasks,
    List<String> lostCustom,
  })
  _prepareFiles(List<Map<String, dynamic>> raw, _Resolver resolve) {
    final prev = <String, (String, String, bool)>{
      for (final r in db.select(
        'SELECT file_id, thumb_status, thumb_modified, is_custom_thumb '
        'FROM file_local',
      ))
        r['file_id'] as String: (
          r['thumb_status'] as String,
          (r['thumb_modified'] as String?) ?? '',
          ((r['is_custom_thumb'] as int?) ?? 0) != 0,
        ),
    };
    final batch = (
      rows: <Map<String, Object?>>[],
      thumbStates: <(String, String, String?)>[],
      tasks: <_ThumbTask>[],
      // Custom picks whose JPEG is gone: their lock must not pass to the
      // replacement this run downloads.
      lostCustom: <String>[],
    );
    for (final f in raw) {
      final row = _fileRow(f, resolve);
      final id = row['id'];
      if (id is! String || id.isEmpty) continue;
      final modTime = (row['modified_time'] as String?) ?? '';
      final link = f['thumbnailLink'] is String
          ? f['thumbnailLink'] as String
          : '';
      final hasLocal = isValidDriveId(id) && _hasLocalThumb(id);
      final (prevStatus, prevMod, isCustom) =
          prev[id] ?? const ('pending', '', false);
      batch.rows.add(row);
      if (isCustom && !hasLocal) batch.lostCustom.add(id);
      if (hasLocal && (isCustom || prevMod == modTime || link.isEmpty)) {
        batch.thumbStates.add((id, 'ok', prevMod));
      } else if (link.isEmpty) {
        final later = mayGetThumbnailLink(
          row['mime_type'] as String?,
          row['created_time'] as String?,
          modTime,
        );
        batch.thumbStates.add((id, later ? 'pending' : 'none', ''));
      } else if (prevStatus == 'failed' && prevMod == modTime && !retryFailed) {
        batch.thumbStates.add((id, 'failed', prevMod));
      } else {
        batch.thumbStates.add((id, hasLocal ? 'ok' : 'pending', prevMod));
        batch.tasks.add(_ThumbTask(id, link, modTime));
      }
    }
    return batch;
  }

  /// This run's thumbnail downloads, then (without a link) the rows left
  /// `pending` by earlier runs, whose non-persistent tasks a quit dropped.
  List<PendingThumb> pendingThumbs(_Result result) {
    final listed = {for (final t in result.tasks) t.id};
    return [
      for (final t in result.tasks)
        (id: t.id, link: t.link, modTime: t.modTime),
      for (final r in db.select(
        'SELECT l.file_id AS id, f.modified_time AS m FROM file_local l '
        "JOIN files f ON f.id = l.file_id WHERE l.thumb_status = 'pending'",
      ))
        if (!listed.contains(r['id']))
          (id: r['id'] as String, link: '', modTime: (r['m'] as String?) ?? ''),
    ];
  }

  /// Filters [fileIds] down to valid IDs whose cached thumbnail is still
  /// missing before opening a write transaction. Callers still pass the result
  /// to [releaseLostCustomThumbs] inside the transaction to guard against a
  /// custom thumbnail committing concurrently.
  List<String> _missingCustomThumbs(Iterable<String> fileIds) => [
    for (final id in fileIds)
      if (isValidDriveId(id) && !_hasLocalThumb(id)) id,
  ];

  bool _hasLocalThumb(String id) {
    final thumb = File(p.join(thumbsDirPath, '$id.jpg'));
    try {
      return thumb.existsSync() && thumb.lengthSync() > 200;
    } on FileSystemException catch (e) {
      AppLogger.instance.warn(
        'DriveSync',
        'Failed to inspect local thumbnail ${thumb.path}',
        e,
      );
      return false;
    }
  }

  void _deleteThumb(String id) {
    if (!isValidDriveId(id)) return;
    try {
      final f = File(p.join(thumbsDirPath, '$id.jpg'));
      if (f.existsSync()) f.deleteSync();
    } on FileSystemException {
      // Ignore unlink errors.
    }
  }

  /// Deletes cached thumbnails whose file is no longer indexed. Only called
  /// after a complete listing; trashed files keep theirs.
  void _pruneThumbnails(Set<String> fileIds) {
    try {
      for (final entity in Directory(thumbsDirPath).listSync()) {
        final name = p.basename(entity.path);
        if (entity is File &&
            p.extension(name) == '.jpg' &&
            !name.startsWith('.') &&
            !fileIds.contains(name.substring(0, name.length - 4))) {
          _deleteThumb(name.substring(0, name.length - 4));
        }
      }
    } on FileSystemException {
      // Ignore directory scan errors.
    }
  }
}

/// Fills `rel_path`/`in_my_drive` on every row of [folders] (keyed by id,
/// with `name` and `parent_id`) and returns the memoised resolver. Cycles and
/// folders outside My Drive resolve to (false, '').
_Resolver _resolvePaths(
  Map<String, Map<String, Object?>> folders,
  String rootId,
) {
  final pathCache = <String, (bool, String)>{rootId: (true, '')};

  (bool, String) resolve(String? fid) {
    if (fid == null || fid.isEmpty) return const (false, '');
    final cached = pathCache[fid];
    if (cached != null) return cached;

    final visited = <String>{};
    final chain = <String>[];
    String? cur = fid;

    while (cur != null && !pathCache.containsKey(cur)) {
      final info = folders[cur];
      if (!visited.add(cur) || info == null) {
        for (final node in chain) {
          pathCache[node] = const (false, '');
        }
        return const (false, '');
      }
      chain.add(cur);
      cur = info['parent_id'] as String?;
    }

    var (inMd, currPath) = (cur != null && pathCache.containsKey(cur))
        ? pathCache[cur]!
        : const (false, '');

    for (final node in chain.reversed) {
      if (inMd) {
        final seg = rcloneSanitizeName(folders[node]!['name'] as String);
        currPath = currPath.isNotEmpty ? p.posix.join(currPath, seg) : seg;
        pathCache[node] = (true, currPath);
      } else {
        pathCache[node] = const (false, '');
      }
    }
    return pathCache[fid] ?? const (false, '');
  }

  for (final MapEntry(key: id, value: row) in folders.entries) {
    final (inMd, relPath) = resolve(id);
    row['rel_path'] = relPath;
    row['in_my_drive'] = inMd ? 1 : 0;
  }
  return resolve;
}

/// (`in_my_drive`, `rel_path`) of an item named [name] in [parent].
(int, String) _placeIn((bool, String) parent, String name) {
  final (inMd, parentPath) = parent;
  if (!inMd) return (0, '');
  final seg = rcloneSanitizeName(name);
  return (1, parentPath.isNotEmpty ? p.posix.join(parentPath, seg) : seg);
}

String? _firstParent(Map<String, dynamic> f) => switch (f['parents']) {
  [final String first, ...] => first,
  _ => null,
};

int _flag(Object? v) => v == true ? 1 : 0;

int _int(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;

Map<String, Object?> _folderRow(Map<String, dynamic> f) => <String, Object?>{
  'id': f['id'],
  'name': (f['name'] as String?) ?? 'Untitled',
  'parent_id': _firstParent(f),
  'modified_time': (f['modifiedTime'] as String?) ?? '',
  'trashed': _flag(f['trashed']),
  'drive_id': f['driveId'],
};

Map<String, Object?> _fileRow(Map<String, dynamic> f, _Resolver resolve) {
  final parentId = _firstParent(f);
  final name = (f['name'] as String?) ?? 'Untitled';
  final (inMd, relPath) = _placeIn(resolve(parentId), name);
  final video = f['videoMediaMetadata'] is Map<String, dynamic>
      ? f['videoMediaMetadata'] as Map<String, dynamic>
      : null;
  final media =
      video ??
      (f['imageMediaMetadata'] is Map<String, dynamic>
          ? f['imageMediaMetadata'] as Map<String, dynamic>
          : null);
  final owner = switch (f['owners']) {
    [final first, ...] => first,
    _ => null,
  };
  return <String, Object?>{
    'id': f['id'],
    'name': name,
    'mime_type': (f['mimeType'] as String?) ?? '',
    'parent_id': parentId,
    'rel_path': relPath,
    'in_my_drive': inMd,
    'drive_id': f['driveId'],
    'size': _int(f['size']),
    'created_time': f['createdTime'],
    'modified_time': (f['modifiedTime'] as String?) ?? '',
    'md5': f['md5Checksum'],
    'sha1': f['sha1Checksum'],
    'sha256': f['sha256Checksum'],
    'starred': _flag(f['starred']),
    'trashed': _flag(f['trashed']),
    'owned_by_me': _flag(f['ownedByMe']),
    'owner_email': owner is Map ? owner['emailAddress'] : null,
    'shared': _flag(f['shared']),
    'width': _int(media?['width']),
    'height': _int(media?['height']),
    'duration_ms': _int(video?['durationMillis']),
    'version': int.tryParse('${f['version'] ?? ''}'),
    'head_revision_id': f['headRevisionId'],
  };
}

/// A `transient_artifacts` row: what the cleanup view needs to name and move
/// the artifact to the Trash, without the media metadata a library item has.
Map<String, Object?> _transientRow(Map<String, dynamic> f, _Resolver resolve) {
  final parentId = _firstParent(f);
  final name = (f['name'] as String?) ?? 'Untitled';
  final (inMd, relPath) = _placeIn(resolve(parentId), name);
  return <String, Object?>{
    'id': f['id'],
    'name': name,
    'mime_type': (f['mimeType'] as String?) ?? '',
    'parent_id': parentId,
    'rel_path': relPath,
    'in_my_drive': inMd,
    'size': _int(f['size']),
    'created_time': f['createdTime'],
    'modified_time': (f['modifiedTime'] as String?) ?? '',
    'trashed': _flag(f['trashed']),
  };
}

/// Runs [body] in a `BEGIN IMMEDIATE` transaction, retried when busy.
int _inTransaction(Database db, int Function() body) =>
    withSqliteBusyRetry(() => inImmediateTransaction(db, body));

int _nowEpoch() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

String _nowStamp() {
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-'
      '${two(now.day)} ${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
}

Future<Map<String, dynamic>> _driveApiGet(
  http.Client client,
  GoogleTokenManager tokenMgr,
  String path,
  Map<String, String> params,
) async {
  final uri = Uri.https('www.googleapis.com', '/drive/v3/$path', params);
  final rng = math.Random();
  var hasRefreshed = false;
  var forceRefreshNext = false;
  var attempt = 0;
  while (attempt < 4) {
    final shouldRefresh = forceRefreshNext;
    forceRefreshNext = false;
    final token = await tokenMgr.getToken(forceRefresh: shouldRefresh);
    final resp = await client
        .get(uri, headers: <String, String>{'Authorization': 'Bearer $token'})
        .timeout(const Duration(seconds: 30));

    if (resp.statusCode == 200) {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map<String, dynamic>) return decoded;
      throw FormatException('Drive API $path returned unexpected JSON payload');
    }
    if (resp.statusCode == 401 && !hasRefreshed) {
      hasRefreshed = true;
      forceRefreshNext = true;
      continue;
    }
    final isRateLimit =
        resp.statusCode == 429 ||
        // Also matches userRateLimitExceeded (capital R).
        (resp.statusCode == 403 && resp.body.contains('ateLimitExceeded'));
    final isRateOrServer = isRateLimit || resp.statusCode >= 500;
    if (isRateOrServer) {
      if (attempt < 3) {
        final delayMs = (600 * (1 << attempt)) + rng.nextInt(300);
        attempt++;
        await Future<void>.delayed(Duration(milliseconds: delayMs));
        continue;
      }
      throw DriveRateLimitException(
        isRateLimit
            ? 'Google Drive API rate limited (${resp.statusCode}).'
            : 'Google Drive API temporarily unavailable (${resp.statusCode}).',
      );
    }
    throw DriveHttpException(path, resp.statusCode, resp.body);
  }
  throw StateError('Unreachable');
}

/// Every item visible to the user (all types, trashed included, shared
/// drives too), 1000 per page. Throws if Drive reports the search incomplete.
Future<List<Map<String, dynamic>>> _listAllDriveItems(
  http.Client client,
  GoogleTokenManager tokenMgr,
  String fields,
) async {
  final items = <Map<String, dynamic>>[];
  final seenTokens = <String>{};
  String? pageToken;

  while (true) {
    final params = <String, String>{
      'pageSize': '1000',
      'fields': 'nextPageToken,incompleteSearch,files($fields)',
      'supportsAllDrives': 'true',
      'includeItemsFromAllDrives': 'true',
    };
    if (pageToken != null && pageToken.isNotEmpty) {
      seenTokens.add(pageToken);
      params['pageToken'] = pageToken;
    }
    final data = await _driveApiGet(client, tokenMgr, 'files', params);
    // A partial listing would make the full sync delete what it missed.
    if (data['incompleteSearch'] == true) {
      throw StateError('Google Drive returned an incomplete file list.');
    }
    final files = (data['files'] as List<dynamic>?) ?? const <dynamic>[];
    items.addAll(files.whereType<Map<String, dynamic>>());
    final next = data['nextPageToken'];
    if (next == null) {
      break;
    }
    if (next is! String) {
      throw const FormatException(
        'Google Drive file list returned a non-string nextPageToken.',
      );
    }
    if (next.isEmpty) {
      break;
    }
    if (!seenTokens.add(next)) {
      throw StateError('Google Drive file list returned a cyclic page token.');
    }
    pageToken = next;
  }
  return items;
}

String _formatInt(int value) {
  final s = value.toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) {
      buf.write(',');
    }
    buf.write(s[i]);
  }
  return buf.toString();
}

class _ThumbTask {
  const _ThumbTask(this.id, this.link, this.modTime);

  final String id;
  final String link;
  final String modTime;
}
