import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/tasks/task_models.dart';
import 'drive_rate_gate.dart';
import 'index_writer.dart';
import 'library_database.dart';
import '../core/platform/path_utils.dart';
import 'rclone_config.dart';
import 'task_centre.dart';

const thumbnailKind = 'thumbnail';

String thumbnailKey(String fileId) => 'thumb:$fileId';

/// Queues [fileId]'s thumbnail, or raises the queued one to [cls]. Without a
/// [link] the runner asks Drive for one first.
TaskRecord enqueueThumbnail(
  TaskCentre centre,
  String fileId,
  TaskClass cls, {
  String link = '',
  String modTime = '',
}) => centre.enqueue(
  thumbnailKind,
  key: thumbnailKey(fileId),
  cls: cls,
  persistent: false,
  args: {
    'fileId': fileId,
    if (link.isNotEmpty) 'link': link,
    if (modTime.isNotEmpty) 'modTime': modTime,
  },
);

/// Whether Drive may still add a thumbnail link it has not got: it renders
/// a video's after the upload, so a video created or modified within the
/// last day stays `pending` (and is asked again) instead of settling `none`.
/// Missing times count as old.
// shortcut: a new video Drive never renders is asked about again after each
// sync poll (a few files.get a minute) for a day; store a next-ask time if
// that shows in the API quota.
bool mayGetThumbnailLink(
  String? mimeType,
  String? createdTime,
  String? modifiedTime,
) {
  if (!(mimeType ?? '').startsWith('video/')) return false;
  final now = DateTime.now();
  return [createdTime, modifiedTime].any((s) {
    final t = DateTime.tryParse(s ?? '');
    return t != null && now.difference(t).abs() < const Duration(hours: 24);
  });
}

/// The 480 px variant of a Drive thumbnail link first, then the link itself.
List<String> thumbnailUrls(String link) {
  final hi = link.replaceFirst(RegExp(r'=s\d+$'), '=s480');
  return hi == link ? [link] : [hi, link];
}

/// Hosts allowed to receive the Drive token, with their subdomains.
const _googleHosts = ['googleapis.com', 'googleusercontent.com', 'google.com'];

/// Whether [uri] is https on a Google host, so a bearer token may go there.
bool _isGoogleHttps(Uri uri) =>
    uri.scheme == 'https' &&
    _googleHosts.any((d) => uri.host == d || uri.host.endsWith('.$d'));

final RegExp _driveIdPattern = RegExp(r'^[A-Za-z0-9_-]+$');
int _tmpFileCounter = 0;

/// Whether [fileId] is safe to join into a local filename (`^[A-Za-z0-9_-]+$`).
bool isValidDriveId(String fileId) => _driveIdPattern.hasMatch(fileId);

/// Outcome of [downloadThumbnail].
enum ThumbnailDownloadResult { saved, skipped, failed }

/// One GET of [url]. A whole image ([isValidThumbnailBytes]) is written to
/// `<fileId>.jpg` through a temp file and rename, so readers never see a
/// partial file. Returns 200 when written, 0 for a 200 that was not one, 429 for any rate-limit
/// answer, 400 without a request for a URL off Google or an invalid [fileId],
/// 304 when [guardDb] refused the write, else the HTTP status. Network errors are thrown.
///
/// With [guardDb] the custom-thumbnail check and the rename run under one
/// write lock, which the picker also holds while it writes its JPEG and lock,
/// so a pick made while HTTP was in flight is never overwritten, from any
/// isolate.
Future<int> fetchThumbnailOnce({
  required http.Client client,
  required String token,
  required String url,
  required String thumbsDirPath,
  required String fileId,
  Database? guardDb,
}) async {
  if (!isValidDriveId(fileId)) return 400;
  final uri = Uri.tryParse(url);
  if (uri == null || !_isGoogleHttps(uri)) return 400;
  final resp = await client
      .get(
        uri,
        headers: <String, String>{
          'Authorization': 'Bearer $token',
          'User-Agent': 'GlassDrive/1.0',
        },
      )
      .timeout(const Duration(seconds: 20));
  if (resp.statusCode == 403 && resp.body.contains('ateLimitExceeded')) {
    return 429;
  }
  if (resp.statusCode != 200) return resp.statusCode;
  if (!isValidThumbnailBytes(resp.bodyBytes)) return 0;
  final suffix =
      '${pid}_${DateTime.now().microsecondsSinceEpoch}_${_tmpFileCounter++}';
  final tmp = File(p.join(thumbsDirPath, '.$fileId.$suffix.jpg.tmp'));
  final backup = File(p.join(thumbsDirPath, '.$fileId.$suffix.jpg.bak'));
  try {
    await tmp.writeAsBytes(resp.bodyBytes, flush: true);
    final dest = p.join(thumbsDirPath, '$fileId.jpg');
    final destFile = File(dest);
    var renamed = false;
    var backedUp = false;
    bool commit() {
      if (guardDb != null &&
          !mayReplaceThumbnail(guardDb, thumbsDirPath, fileId)) {
        return false;
      }
      if (destFile.existsSync()) {
        destFile.renameSync(backup.path);
        backedUp = true;
      }
      tmp.renameSync(dest);
      renamed = true;
      return true;
    }

    bool guardedCommit(Database db) {
      renamed = false;
      backedUp = false;
      try {
        return inImmediateTransaction(db, commit);
      } catch (_) {
        // The rollback restored any lock it released, but not the rename:
        // restore the previous thumbnail if one existed, or remove the new
        // bytes so a retry never mistakes them for a locked pick.
        if (renamed) {
          try {
            if (destFile.existsSync()) {
              destFile.renameSync(tmp.path);
            }
            if (backedUp && backup.existsSync()) {
              backup.renameSync(dest);
            }
          } on FileSystemException catch (e) {
            AppLogger.instance.warn(
              'ThumbnailFetcher',
              'Failed to roll back thumbnail rename for $fileId',
              e,
            );
          }
        } else if (backedUp && backup.existsSync() && !destFile.existsSync()) {
          try {
            backup.renameSync(dest);
          } on FileSystemException catch (e) {
            AppLogger.instance.warn(
              'ThumbnailFetcher',
              'Failed to restore backed-up thumbnail for $fileId',
              e,
            );
          }
        }
        rethrow;
      }
    }

    final committed = guardDb == null
        ? commit()
        : withSqliteBusyRetry(() => guardedCommit(guardDb));
    if (backedUp) {
      try {
        if (backup.existsSync()) backup.deleteSync();
      } on FileSystemException catch (e) {
        AppLogger.instance.warn(
          'ThumbnailFetcher',
          'Failed to delete thumbnail backup ${backup.path}',
          e,
        );
      }
    }
    if (!committed) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } on FileSystemException catch (e) {
        AppLogger.instance.warn(
          'ThumbnailFetcher',
          'Failed to delete temp thumbnail ${tmp.path}',
          e,
        );
      }
      return 304;
    }
  } catch (_) {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } on FileSystemException catch (e) {
      AppLogger.instance.warn(
        'ThumbnailFetcher',
        'Failed to delete temp thumbnail ${tmp.path}',
        e,
      );
    }
    try {
      if (backup.existsSync() &&
          !File(p.join(thumbsDirPath, '$fileId.jpg')).existsSync()) {
        backup.renameSync(p.join(thumbsDirPath, '$fileId.jpg'));
      }
    } on FileSystemException catch (e) {
      AppLogger.instance.warn(
        'ThumbnailFetcher',
        'Failed to restore thumbnail backup ${backup.path}',
        e,
      );
    }
    rethrow;
  }
  return 200;
}

/// Whether [fileId] carries the custom-thumbnail lock in [db].
bool customThumbLocked(Database db, String fileId) =>
    withSqliteBusyRetry(() => _isCustomThumbLocked(db, fileId));

/// Unlocked variant of [customThumbLocked] for use inside an active
/// transaction / outer [withSqliteBusyRetry] boundary.
bool _isCustomThumbLocked(Database db, String fileId) {
  final row = db.select(
    'SELECT is_custom_thumb FROM file_local WHERE file_id = ?',
    [fileId],
  ).firstOrNull;
  return ((row?['is_custom_thumb'] as int?) ?? 0) != 0;
}

/// Inside a write transaction: whether a download may replace [fileId]'s
/// JPEG. A lock whose file is gone is released first.
bool mayReplaceThumbnail(Database db, String thumbsDirPath, String fileId) =>
    !_isCustomThumbLocked(db, fileId) ||
    releaseLostCustomThumbs(db, thumbsDirPath, [fileId]) > 0;

/// Drops the custom-thumbnail lock of each of [fileIds] whose `<id>.jpg` is
/// gone, so the download that replaces it is not taken for the user's pick.
/// Run it inside a write transaction: the picker writes its JPEG and lock in
/// one, so a file missing here belongs to no pick that has committed.
int releaseLostCustomThumbs(
  Database db,
  String thumbsDirPath,
  Iterable<String> fileIds,
) {
  var released = 0;
  for (final id in fileIds) {
    if (!isValidDriveId(id)) continue;
    if (!_isCustomThumbLocked(db, id)) continue;
    final thumb = File(p.join(thumbsDirPath, '$id.jpg'));
    if (thumb.existsSync() && thumb.lengthSync() > 200) continue;
    db.execute(
      // The score and phash described the lost pick, not the next download.
      'UPDATE file_local SET is_custom_thumb = 0, thumb_score = NULL, '
      'phash = NULL WHERE file_id = ? AND is_custom_thumb = 1',
      [id],
    );
    released += db.updatedRows;
  }
  return released;
}

/// The sync isolate's own fetch (used when thumbnails are not task-centre
/// work): retries 401 once with a fresh token, and 403, 429, 5xx and network
/// errors twice with backoff. Returns [ThumbnailDownloadResult.saved] when
/// `<fileId>.jpg` was written, [ThumbnailDownloadResult.skipped] when
/// [guardDb] refused the write (see [fetchThumbnailOnce]), or
/// [ThumbnailDownloadResult.failed].
Future<ThumbnailDownloadResult> downloadThumbnail({
  required http.Client client,
  required GoogleTokenManager tokenMgr,
  required String thumbsDirPath,
  required String fileId,
  required String thumbnailLink,
  Database? guardDb,
}) async {
  if (!isValidDriveId(fileId)) return ThumbnailDownloadResult.failed;
  final rng = math.Random();
  for (final url in thumbnailUrls(thumbnailLink)) {
    var forceRefreshNext = false;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final shouldRefresh = forceRefreshNext;
        forceRefreshNext = false;
        final status = await fetchThumbnailOnce(
          client: client,
          token: await tokenMgr.getToken(forceRefresh: shouldRefresh),
          url: url,
          thumbsDirPath: thumbsDirPath,
          fileId: fileId,
          guardDb: guardDb,
        );
        if (status == 200) return ThumbnailDownloadResult.saved;
        if (status == 304) return ThumbnailDownloadResult.skipped;
        if (status == 401 && attempt == 0) {
          forceRefreshNext = true;
          continue;
        }
        if ((status == 403 || status == 429 || status >= 500) && attempt < 2) {
          final delayMs = (600 * (1 << attempt)) + rng.nextInt(250);
          await Future<void>.delayed(Duration(milliseconds: delayMs));
          continue;
        }
        break;
      } catch (_) {
        if (attempt < 2) {
          final delayMs = (500 * (attempt + 1)) + rng.nextInt(200);
          await Future<void>.delayed(Duration(milliseconds: delayMs));
          continue;
        }
        break;
      }
    }
  }
  return ThumbnailDownloadResult.failed;
}

/// Runs `thumbnail` tasks: one Drive thumbnail per task, through the read
/// rate gate, with transient errors left to the task centre's backoff.
///
/// Records `ok`/`failed` (with the file's modified time, so the sync retry
/// rule still applies) on its own connection to the library DB.
class ThumbnailRunner implements TaskRunner {
  ThumbnailRunner({
    required this.dbPath,
    required this.thumbsDirPath,
    required this.auth,
    DriveRateGate? rateGate,
    http.Client? client,
    this.onLanded,
  }) : _gate = rateGate,
       _client = client ?? http.Client(),
       _ownsClient = client == null;

  final String dbPath;
  final String thumbsDirPath;

  /// Current rclone.conf path and remote name (settings may change them).
  final (String confPath, String remote) Function() auth;

  /// Called after `<fileId>.jpg` was replaced and recorded.
  void Function(String fileId)? onLanded;

  final DriveRateGate? _gate;
  final http.Client _client;
  final bool _ownsClient;
  Database? _db;
  GoogleTokenManager? _tokens;
  (DateTime, TaskError)? _authFailure;
  final _nextLinkCheck = <String, (DateTime at, int misses)>{};
  var _closed = false;

  static const _authBackoff = Duration(minutes: 1);
  static const _linkCheckBackoffs = <Duration>[
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(minutes: 60),
  ];
  static const _maxLinkCooldownEntries = 5000;

  /// Returns whether [fileId] is waiting out a missing-link cooldown.
  ///
  /// Keeps expired entries so progressive backoff continues on the next miss.
  bool isLinkCheckCoolingDown(String fileId) {
    _tokenMgr(); // a backend switch drops the old account's cooldowns
    final entry = _nextLinkCheck[fileId];
    if (entry == null) return false;
    return DateTime.now().isBefore(entry.$1);
  }

  @visibleForTesting
  void expireLinkCheckForTest(String fileId) {
    final entry = _nextLinkCheck[fileId];
    if (entry == null) return;
    _nextLinkCheck[fileId] = (
      DateTime.now().subtract(const Duration(seconds: 1)),
      entry.$2,
    );
  }

  @visibleForTesting
  DateTime? nextLinkCheckAtForTest(String fileId) => _nextLinkCheck[fileId]?.$1;

  @override
  String get kind => thumbnailKind;

  /// Whether [id] shows the user's custom thumbnail. A lock whose JPEG is
  /// gone is released here, so this run's download records normally.
  bool _hasProtectedCustomThumb(String id) {
    final conn = _conn();
    if (!customThumbLocked(conn, id)) return false;
    final thumb = File(p.join(thumbsDirPath, '$id.jpg'));
    if (thumb.existsSync() && thumb.lengthSync() > 200) return true;
    withSqliteBusyRetry(
      () => inImmediateTransaction(
        conn,
        () => releaseLostCustomThumbs(conn, thumbsDirPath, [id]),
      ),
    );
    return false;
  }

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    final id = t.args['fileId']! as String;
    var link = (t.args['link'] as String?) ?? '';
    var modTime = (t.args['modTime'] as String?) ?? '';
    final fromArgs = link.isNotEmpty;
    try {
      // Never overwrite a user-chosen custom thumbnail that is present on disk.
      if (_hasProtectedCustomThumb(id)) return;
      if (!fromArgs) {
        final row = withSqliteBusyRetry(
          () => _conn().select(
            'SELECT f.modified_time AS m, l.thumb_status AS s FROM files f '
            'LEFT JOIN file_local l ON l.file_id = f.id WHERE f.id = ?',
            [id],
          ).firstOrNull,
        );
        // Gone, or settled since the card saw it pending.
        if (row == null || (row['s'] ?? 'pending') != 'pending') return;
        modTime = (row['m'] as String?) ?? '';
        // A card scrolled back into view must not re-ask Drive, nor count
        // another miss, before the cooldown ends.
        if (isLinkCheckCoolingDown(id)) return;
        try {
          link = await _link(id, modTime);
        } on TaskError catch (e) {
          // Out of attempts on a transient error, but a link may still come.
          if ((e.retryable || e.rateLimited) &&
              t.attempts >= maxTaskAttempts &&
              !ctx.isCancelled &&
              _mayGetLink(id)) {
            return;
          }
          rethrow;
        }
        if (link.isEmpty) return _noLink(id, t.attempts);
      }
      if (_hasProtectedCustomThumb(id)) return;
      var status = await _fetchAll(id, link, ctx);
      // A link queued a long time ago may have expired: ask for a fresh one.
      if (fromArgs && (status == 403 || status == 404)) {
        link = await _link(id, modTime);
        if (link.isEmpty) return _noLink(id, t.attempts);
        status = await _fetchAll(id, link, ctx);
      }
      if (status == 304) {
        return;
      }
      if (status == 200) {
        _nextLinkCheck.remove(id);
        if (_hasProtectedCustomThumb(id)) return;
        _record(id, 'ok', modTime);
        onLanded?.call(id);
        return;
      }
      _record(id, 'failed', modTime);
      throw TaskError('No thumbnail (HTTP $status)');
    } on TaskError catch (e) {
      final transient = e.retryable || e.rateLimited;
      if (transient && t.attempts >= maxTaskAttempts && !ctx.isCancelled) {
        _tryRecord(id, 'failed', modTime);
      }
      rethrow;
    }
  }

  /// No link from Drive: final, unless a new video may still get one. Then
  /// record a progressive per-file cooldown and end the task quietly with the
  /// row still `pending`, so the queue does not spin or stay stuck retrying.
  void _noLink(String id, int attempts) {
    if (_mayGetLink(id)) {
      final prev = _nextLinkCheck.remove(id);
      final misses = (prev?.$2 ?? 0) + 1;
      final wait =
          _linkCheckBackoffs[math.min(
            misses - 1,
            _linkCheckBackoffs.length - 1,
          )];
      _nextLinkCheck[id] = (DateTime.now().add(wait), misses);
      while (_nextLinkCheck.length > _maxLinkCooldownEntries) {
        _nextLinkCheck.remove(_nextLinkCheck.keys.first);
      }
      return;
    }
    _nextLinkCheck.remove(id);
    _record(id, 'none', '');
  }

  bool _mayGetLink(String id) {
    final r = withSqliteBusyRetry(
      () => _conn().select(
        'SELECT mime_type, created_time, modified_time FROM files WHERE id = ?',
        [id],
      ),
    ).firstOrNull;
    return r != null &&
        mayGetThumbnailLink(
          r['mime_type'] as String?,
          r['created_time'] as String?,
          r['modified_time'] as String?,
        );
  }

  /// Nothing to abort: each step is short and the run checks for a stop
  /// between steps.
  @override
  Future<void> cancel(TaskRecord t) async {}

  /// Thumbnail tasks are never persisted.
  @override
  Future<TaskState> reattach(TaskRecord t) async => TaskState.queued;

  void close() {
    _closed = true;
    _nextLinkCheck.clear();
    _db?.close();
    _db = null;
    if (_ownsClient) _client.close();
  }

  Future<int> _fetchAll(String id, String link, TaskContext ctx) async {
    var status = 0;
    for (final url in thumbnailUrls(link)) {
      if (ctx.isCancelled) throw const TaskError('Stopped');
      status = await _send(
        (token) => fetchThumbnailOnce(
          client: _client,
          token: token,
          url: url,
          thumbsDirPath: thumbsDirPath,
          fileId: id,
          guardDb: _conn(),
        ),
      );
      if (status == 200 || status == 304) return status;
    }
    return status;
  }

  /// `files.get(id, fields=thumbnailLink)`; '' when Drive has none.
  Future<String> _link(String id, String modTime) async {
    String? body;
    final status = await _send((token) async {
      final resp = await _client
          .get(
            Uri.https(
              'www.googleapis.com',
              '/drive/v3/files/${Uri.encodeComponent(id)}',
              {'fields': 'thumbnailLink', 'supportsAllDrives': 'true'},
            ),
            headers: <String, String>{'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 30));
      body = resp.body;
      return resp.statusCode == 403 && resp.body.contains('ateLimitExceeded')
          ? 429
          : resp.statusCode;
    });
    if (status == 404) return '';
    if (status != 200) {
      // Definitive (403, 400...): settle it, or every poll would requeue it.
      if (status != 401) _record(id, 'failed', modTime);
      throw TaskError('Drive files.get failed ($status)');
    }
    try {
      return switch (jsonDecode(body ?? '')) {
        {'thumbnailLink': final String link} => link,
        Map<String, dynamic>() => '',
        _ => throw const FormatException('Expected JSON object'),
      };
    } on FormatException catch (e) {
      throw TaskError('Drive files.get invalid JSON: ${e.message}');
    }
  }

  /// Sends through the read gate with a bearer token, retrying a 401 once
  /// with a fresh one. Maps rate limits, 5xx and network errors to
  /// retryable [TaskError]s; auth errors fail the task without a DB write.
  Future<int> _send(Future<int> Function(String token) send) async {
    for (var attempt = 0; ; attempt++) {
      final failure = _authFailure;
      if (failure != null &&
          DateTime.now().difference(failure.$1) < _authBackoff) {
        throw failure.$2;
      }
      await _gate?.acquire();
      final int status;
      try {
        status = await send(
          await _tokenMgr().getToken(forceRefresh: attempt == 1),
        );
      } on DriveRateLimitException catch (e) {
        throw TaskError('$e', rateLimited: true);
      } on OAuthExpiredException catch (e) {
        throw _authFailed(TaskError('$e'));
      } on ConfigMissingException catch (e) {
        throw _authFailed(TaskError('$e'));
      } on Exception catch (e) {
        // SocketException, TimeoutException, ClientException, file errors.
        throw TaskError('$e', retryable: true);
      }
      if (status == 401 && attempt == 0) continue;
      if (status == 429) {
        throw const TaskError('Drive rate limit', rateLimited: true);
      }
      if (status >= 500) {
        throw TaskError('Drive answered $status', retryable: true);
      }
      return status;
    }
  }

  TaskError _authFailed(TaskError e) {
    // shortcut: a bad login fails queued thumbnails for a minute without
    // asking Google again; they stay `pending` and the next sync requeues them.
    _authFailure = (DateTime.now(), e);
    return e;
  }

  GoogleTokenManager _tokenMgr() {
    final (conf, remote) = auth();
    final t = _tokens;
    if (t != null && t.rcloneConfPath == conf && t.remoteName == remote) {
      return t;
    }
    _authFailure = null;
    _nextLinkCheck.clear();
    return _tokens = GoogleTokenManager(
      rcloneConfPath: conf,
      remoteName: remote,
      httpClient: _client,
    );
  }

  Database _conn() {
    if (_closed) throw const TaskError('Closed');
    final existing = _db;
    if (existing != null) return existing;
    final opened = openLibraryDatabase(dbPath);
    try {
      // A restored task can run before the app's own migration succeeded.
      ensureLibrarySchema(opened);
    } catch (_) {
      opened.close();
      rethrow;
    }
    return _db = opened;
  }

  void _record(String id, String status, String modTime) {
    try {
      withSqliteBusyRetry(
        () => upsertThumbStates(_conn(), [(id, status, modTime)]),
      );
    } on SqliteException catch (e) {
      throw TaskError('$e', retryable: true);
    }
  }

  void _tryRecord(String id, String status, String modTime) {
    try {
      _record(id, status, modTime);
    } on TaskError {
      // Stays `pending`; the next sync requeues it.
    }
  }
}
