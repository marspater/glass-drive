import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/platform/path_utils.dart' show rcloneSanitizeName;
import 'drive_rate_gate.dart';
import 'drive_sync_isolate.dart' show isMacSidecar;
import 'operation_journal.dart';
import 'rclone_config.dart';

/// A failed Drive call. `status` is 0 for a network error or timeout.
class DriveWriteError extends OpExecutionError {
  DriveWriteError(
    super.message, {
    required super.retryable,
    this.status = 0,
    this.reason,
    this.rateLimited = false,
  });

  final int status;

  /// `error.errors[0].reason` from Drive's answer.
  final String? reason;

  /// Drive answered 429 or a rate-limit 403. Implies retryable.
  final bool rateLimited;

  @override
  String toString() => 'DriveWriteError($status ${reason ?? ''}: $message)';
}

/// One entry of a file's sharing list.
typedef DrivePermission = ({
  String id,
  String type,
  String role,
  String? emailAddress,
  String? displayName,
  String? domain,
  bool deleted,
});

const _folderMime = 'application/vnd.google-apps.folder';

const _permissionFields =
    'id,type,role,emailAddress,displayName,domain,deleted';

/// Page size for the children listings that skip Finder side files: enough
/// that a folder of `._` files is a handful of calls, not one per file.
const _sidecarPageSize = 1000;

/// The app's own Drive v3 calls: the journal's executor, the probe for
/// recovery, and sharing. There is no file delete and no empty-trash call:
/// [_send] refuses every DELETE except removing a permission.
class DriveApiClient implements DriveItemProbe {
  DriveApiClient({
    required this._tokens,
    required this._gate,
    http.Client? client,
    this._ownsTokens = false,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final GoogleTokenManager _tokens;
  final DriveRateGate _gate;
  final http.Client _client;
  final bool _ownsClient;
  final bool _ownsTokens;
  final _rng = math.Random();

  void close() {
    if (_ownsClient) {
      _client.close();
    }
    if (_ownsTokens) {
      _tokens.close();
    }
  }

  // Drive ids are [A-Za-z0-9_-]; anything else (`..`, `%2F`) could re-route.
  static final _deletable = RegExp(
    r'^files/[A-Za-z0-9_-]+/permissions/[A-Za-z0-9_-]+$',
  );

  /// Throws unless a DELETE of [path] (under `drive/v3/`) is allowed.
  static void checkDelete(String path) {
    if (!_deletable.hasMatch(path)) {
      throw StateError('Refusing DELETE $path: only permissions are deleted');
    }
  }

  // ---- ids ----

  final _ids = <String>[];
  Future<void>? _refilling;

  /// [n] pre-generated file ids, for copy and new folder (so a replay makes
  /// no duplicate). Keeps at least 10 in the pool.
  Future<List<String>> takeIds(int n) async {
    while (_ids.length < n + 10) {
      await (_refilling ??= _refill().whenComplete(() => _refilling = null));
    }
    final out = _ids.sublist(0, n);
    _ids.removeRange(0, n);
    return out;
  }

  Future<void> _refill() async {
    // No supportsAllDrives here: generateIds does not take it.
    final r = await _send(
      'GET',
      'files/generateIds',
      query: {
        'count': '100',
        'space': 'drive',
        'type': 'files',
        'fields': 'ids',
      },
      allDrives: false,
    );
    if (r case {'ids': final List<Object?> rawIds}) {
      final ids = rawIds.whereType<String>().where((s) => s.isNotEmpty);
      final before = _ids.length;
      _ids.addAll(ids);
      if (_ids.length > before) return;
    }
    throw DriveWriteError(
      'Google Drive generateIds returned no file IDs',
      retryable: true,
    );
  }

  // ---- probe ----

  @override
  Future<DriveItemState?> get(String fileId) async {
    try {
      final r = await _send(
        'GET',
        'files/${Uri.encodeComponent(fileId)}',
        query: {'fields': 'name,parents,trashed,starred'},
      );
      return DriveItemState(
        name: r['name'] as String? ?? '',
        parents: ((r['parents'] as List?) ?? const []).cast<String>(),
        trashed: r['trashed'] == true,
        starred: r['starred'] == true,
      );
    } on DriveWriteError catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  // ---- executor ----

  /// Runs [op]'s Drive call; pass as the journal's [DriveOpExecutor]. When
  /// Drive refuses with a 4xx (409 included) but already shows `after`, as
  /// after a retried call whose first attempt landed, that counts as done.
  Future<void> execute(OpRow op) async {
    try {
      await _write(op);
    } on DriveWriteError catch (e) {
      if (e.retryable ||
          e.status < 400 ||
          e.status >= 500 ||
          e.status == 401 ||
          e.status == 404 ||
          (op.kind == OpKind.trash && op.after['requireEmptyFolder'] == true)) {
        rethrow;
      }
      DriveItemState? now;
      try {
        now = await get(op.kind.makesItem ? op.newId! : op.fileId);
      } on DriveWriteError catch (probeError) {
        // A blip while probing must not revert an op that may have landed.
        if (probeError.retryable) rethrow;
        throw e;
      }
      if (now != null && OperationJournal.matches(op, now)) return;
      rethrow;
    }
  }

  Future<void> _write(OpRow op) {
    final a = op.after;
    final encodedId = Uri.encodeComponent(op.fileId);
    Future<void> patch(Map<String, Object?> body, [Map<String, String>? q]) =>
        _send(
          'PATCH',
          'files/$encodedId',
          query: {'fields': 'id', ...?q},
          body: body,
          write: true,
        );
    if (op.kind == OpKind.trash && a['requireEmptyFolder'] == true) {
      return () async {
        const notEmpty = 'Folder is no longer empty; cleanup cancelled.';
        final folder = await _send(
          'GET',
          'files/${Uri.encodeComponent(op.fileId)}',
          query: {'fields': 'id,mimeType,trashed'},
        );
        if (folder['id'] != op.fileId || folder['mimeType'] != _folderMime) {
          throw DriveWriteError(notEmpty, retryable: false);
        }
        if (folder['trashed'] == false) {
          if (await _hasLiveChildren(op.fileId)) {
            throw DriveWriteError(notEmpty, retryable: false);
          }
          await patch({'trashed': true});
        } else if (folder['trashed'] != true) {
          throw DriveWriteError(notEmpty, retryable: false);
        }
        // A child added between the check and the trash went with it; also
        // runs on retry/recovery when the folder was trashed on an earlier
        // attempt whose post-trash check or restore failed.
        final bool hasTrashedChild;
        try {
          hasTrashedChild = await _trashedWithFolder(op.fileId);
        } catch (_) {
          // Best-effort compensating restore before propagating the error.
          // If this also fails, the op stays applied_local and retry/recovery
          // re-enters here with folder['trashed'] == true.
          try {
            await patch({'trashed': false});
          } catch (e, st) {
            AppLogger.instance.error(
              'DriveApiClient',
              'Compensating restore failed for folder ${op.fileId}',
              e,
              st,
            );
          }
          rethrow;
        }
        if (hasTrashedChild) {
          await patch({'trashed': false});
          throw DriveWriteError(notEmpty, retryable: false);
        }
      }();
    }
    return switch (op.kind) {
      OpKind.rename => patch({'name': a['name']}),
      OpKind.move => patch({}, {
        'addParents': a['parent_id'] as String,
        if (op.before['parent_id'] case final String p) 'removeParents': p,
      }),
      OpKind.trash || OpKind.restore => patch({'trashed': _bool(a['trashed'])}),
      OpKind.star => patch({'starred': _bool(a['starred'])}),
      // Drive refuses to copy a folder; that 4xx reverts the op.
      OpKind.copy => _send(
        'POST',
        'files/$encodedId/copy',
        query: {'fields': 'id'},
        body: {
          'id': op.newId,
          if (a['name'] != null) 'name': a['name'],
          if (a['parent_id'] != null) 'parents': [a['parent_id']],
        },
        write: true,
      ),
      OpKind.createFolder => _send(
        'POST',
        'files',
        query: {'fields': 'id,name,parents,modifiedTime,driveId'},
        body: {
          'id': op.newId,
          'name': a['name'],
          'mimeType': _folderMime,
          'parents': [op.fileId],
        },
        write: true,
      ),
    };
  }

  static bool _bool(Object? v) => v == true || v == 1;

  // ---- sharing ----

  Future<List<DrivePermission>> permissions(String fileId) async {
    final out = <DrivePermission>[];
    final encodedId = Uri.encodeComponent(fileId);
    final seenTokens = <String>{};
    String? page;
    do {
      if (page != null) seenTokens.add(page);
      final r = await _send(
        'GET',
        'files/$encodedId/permissions',
        query: {
          'fields': 'nextPageToken,permissions($_permissionFields)',
          'pageToken': ?page,
        },
      );
      for (final p in (r['permissions'] as List? ?? const [])) {
        if (p is Map<String, dynamic> && p['id'] is String) {
          out.add(_permission(p));
        }
      }
      final next = r['nextPageToken'];
      page = next is String && next.isNotEmpty ? next : null;
      if (page != null && !seenTokens.add(page)) {
        throw DriveWriteError(
          'Google Drive permissions returned a cyclic page token',
          retryable: false,
        );
      }
    } while (page != null);
    return out;
  }

  Future<String?> webViewLink(String fileId) async =>
      (await _send(
            'GET',
            'files/${Uri.encodeComponent(fileId)}',
            query: {'fields': 'webViewLink'},
          ))['webViewLink']
          as String?;

  /// Shares [fileId] with one person. [role] is `reader`, `commenter` or
  /// `writer`.
  Future<DrivePermission> addPermission(
    String fileId, {
    required String emailAddress,
    required String role,
    bool notify = true,
  }) async => _permission(
    await _send(
      'POST',
      'files/${Uri.encodeComponent(fileId)}/permissions',
      query: {'sendNotificationEmail': '$notify', 'fields': _permissionFields},
      body: {'type': 'user', 'role': role, 'emailAddress': emailAddress},
      write: true,
    ),
  );

  Future<void> removePermission(String fileId, String permissionId) => _send(
    'DELETE',
    'files/${Uri.encodeComponent(fileId)}/permissions/${Uri.encodeComponent(permissionId)}',
    write: true,
  );

  /// Verify that a folder has no live children. Fail closed on incomplete
  /// results or API errors; this is called only after cleanup confirmation.
  Future<bool> isFolderEmpty(String folderId) async {
    final folder = await _send(
      'GET',
      'files/${Uri.encodeComponent(folderId)}',
      query: {'fields': 'id,mimeType,trashed'},
    );
    if (folder['id'] != folderId ||
        folder['mimeType'] != _folderMime ||
        folder['trashed'] != false) {
      return false;
    }
    return !await _hasLiveChildren(folderId);
  }

  /// Whether [folderId] currently has any non-trashed children other than
  /// Finder side files. Fails closed (returns true) on an incomplete listing.
  Future<bool> _hasLiveChildren(String folderId) async {
    final escaped = folderId.replaceAll('\\', '\\\\').replaceAll("'", "\\'");
    String? page;
    // One item answers the common case; a page of side files only pays for
    // the next one in bulk, so a folder full of `._` files costs few calls.
    var pageSize = 1;
    do {
      final result = await _send(
        'GET',
        'files',
        query: {
          'q': "'$escaped' in parents and trashed = false",
          'fields': 'nextPageToken,incompleteSearch,files(id,name,mimeType)',
          'pageSize': '$pageSize',
          'spaces': 'drive',
          'includeItemsFromAllDrives': 'true',
          'pageToken': ?page,
        },
      );
      final files = result['files'];
      if (result['incompleteSearch'] == true ||
          files is! List ||
          files.any((f) => !isMacSidecar(f))) {
        return true;
      }
      page = result['nextPageToken'] as String?;
      pageSize = _sidecarPageSize;
    } while (page != null && page.isNotEmpty);
    return false;
  }

  /// Whether [folderId] (just trashed) has a child that is in the trash only
  /// because of it. Fails closed (true) on an incomplete listing.
  Future<bool> _trashedWithFolder(String folderId) async {
    final escaped = folderId.replaceAll('\\', '\\\\').replaceAll("'", "\\'");
    String? page;
    // As in [_hasLiveChildren]: one item first, then side files in bulk.
    var pageSize = 1;
    do {
      final result = await _send(
        'GET',
        'files',
        query: {
          'q': "'$escaped' in parents and trashed = true",
          'fields':
              'nextPageToken,incompleteSearch,'
              'files(id,name,mimeType,explicitlyTrashed)',
          'pageSize': '$pageSize',
          'spaces': 'drive',
          'includeItemsFromAllDrives': 'true',
          'pageToken': ?page,
        },
      );
      final files = result['files'];
      if (result['incompleteSearch'] == true || files is! List) return true;
      // A side file went to the Trash with its folder; that is expected.
      if (files.any(
        (f) =>
            f is! Map || (f['explicitlyTrashed'] != true && !isMacSidecar(f)),
      )) {
        return true;
      }
      page = result['nextPageToken'] as String?;
      pageSize = _sidecarPageSize;
    } while (page != null && page.isNotEmpty);
    return false;
  }

  /// Whether a file other than [fileId] in [folderId] has rclone's path name
  /// [leaf], in the Trash or out of it as [trashed] says. Fails closed (true)
  /// on an incomplete listing.
  Future<bool> hasNamesake(
    String fileId, {
    required String folderId,
    required String leaf,
    required bool trashed,
  }) async {
    String quoted(String s) =>
        "'${s.replaceAll('\\', '\\\\').replaceAll("'", "\\'")}'";
    // As rclone looks a path up: `\uFF0F` in it stands for a `/` on Drive.
    final name = leaf.replaceAll('\uFF0F', '/');
    String? page;
    do {
      final result = await _send(
        'GET',
        'files',
        query: {
          'q':
              '${quoted(folderId)} in parents and trashed = $trashed '
              "and mimeType != '$_folderMime' and name = ${quoted(name)}",
          'fields': 'nextPageToken,incompleteSearch,files(id,name)',
          'pageSize': '100',
          'spaces': 'drive',
          'includeItemsFromAllDrives': 'true',
          'pageToken': ?page,
        },
      );
      final files = result['files'];
      if (result['incompleteSearch'] == true || files is! List) return true;
      // `name =` ignores case; rclone then compares exactly.
      for (final f in files) {
        if (f case {'id': final String id, 'name': final String name}
            when id != fileId && rcloneSanitizeName(name) == leaf) {
          return true;
        }
      }
      page = result['nextPageToken'] as String?;
    } while (page != null && page.isNotEmpty);
    return false;
  }

  /// Live identity and revision for an ID-addressed content download.
  Future<({String version, int size, String modifiedTime})?> contentRevision(
    String fileId,
  ) async {
    final data = await _send(
      'GET',
      'files/${Uri.encodeComponent(fileId)}',
      query: {'fields': 'id,version,size,modifiedTime,trashed'},
    );
    final version = data['version']?.toString();
    final size = int.tryParse(data['size']?.toString() ?? '');
    final modified = data['modifiedTime'] as String?;
    if (data['id'] != fileId ||
        data['trashed'] != false ||
        version == null ||
        version.isEmpty ||
        size == null ||
        modified == null) {
      return null;
    }
    return (version: version, size: size, modifiedTime: modified);
  }

  /// Stream binary content by unique Drive ID, never by mounted filename.
  Stream<List<int>> fileContent(String fileId) async* {
    final uri = Uri.https(
      'www.googleapis.com',
      '/drive/v3/files/${Uri.encodeComponent(fileId)}',
      {'alt': 'media', 'supportsAllDrives': 'true'},
    );
    for (var attempt = 0; attempt < 2; attempt++) {
      await _gate.acquire();
      final token = await _tokens.getToken(forceRefresh: attempt > 0);
      final response = await _client
          .send(
            http.Request('GET', uri)
              ..headers['Authorization'] = 'Bearer $token',
          )
          .timeout(const Duration(seconds: 30));
      if (response.statusCode == 401 && attempt == 0) {
        await response.stream.drain<void>().timeout(
          const Duration(seconds: 10),
          onTimeout: () {},
        );
        continue;
      }
      if (response.statusCode != 200) {
        throw _errorOf(
          await http.Response.fromStream(response)
              .timeout(const Duration(seconds: 30)),
        );
      }
      yield* response.stream.timeout(const Duration(seconds: 30));
      return;
    }
  }

  // ---- quota ----

  /// Reads Drive storage quota via `about?fields=storageQuota`.
  Future<DriveStorageQuota> getStorageQuota() async {
    final r = await _send(
      'GET',
      'about',
      query: {'fields': 'storageQuota'},
      allDrives: false,
    );
    final raw =
        (r['storageQuota'] as Map?)?.cast<String, dynamic>() ?? const {};
    return DriveStorageQuota.fromJson(raw);
  }

  static DrivePermission _permission(Map<String, dynamic> p) {
    final id = p['id'];
    if (id is! String || id.isEmpty) {
      throw const FormatException('Drive permission missing string id');
    }
    return (
      id: id,
      type: p['type'] is String ? p['type'] as String : '',
      role: p['role'] is String ? p['role'] as String : '',
      emailAddress: p['emailAddress'] is String
          ? p['emailAddress'] as String
          : null,
      displayName: p['displayName'] is String
          ? p['displayName'] as String
          : null,
      domain: p['domain'] is String ? p['domain'] as String : null,
      deleted: p['deleted'] == true,
    );
  }

  // ---- transport ----

  /// One Drive call. Writes get one retry, after a forced token refresh on a
  /// 401, and no backoff of their own (TaskCentre backs off). Reads get 2
  /// attempts, with 600 ms backoff plus jitter between them.
  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, String> query = const {},
    Map<String, Object?>? body,
    bool write = false,
    bool allDrives = true,
  }) async {
    if (method == 'DELETE') checkDelete(path);
    final uri = Uri.https('www.googleapis.com', '/drive/v3/$path', {
      if (allDrives) 'supportsAllDrives': 'true',
      ...query,
    });
    var hasRefreshed = false;
    var forceRefreshNext = false;
    for (var attempt = 0; ; attempt++) {
      await _gate.acquire(write: write);
      DriveWriteError err;
      try {
        final shouldRefresh = forceRefreshNext;
        forceRefreshNext = false;
        final token = await _tokens.getToken(forceRefresh: shouldRefresh);
        final req = http.Request(method, uri)
          ..headers['Authorization'] = 'Bearer $token';
        if (body != null) {
          req.headers['Content-Type'] = 'application/json';
          req.body = jsonEncode(body);
        }
        final resp = await _client
            .send(req)
            .then(http.Response.fromStream)
            .timeout(const Duration(seconds: 30));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          if (resp.body.isEmpty) return const {};
          var why = 'Expected JSON object from Google Drive';
          try {
            final decoded = jsonDecode(resp.body);
            if (decoded is Map<String, dynamic>) return decoded;
          } on FormatException catch (e) {
            why = e.message;
          }
          // Transient, like a timeout: a read retries below, a write through
          // its journal.
          err = DriveWriteError(
            redactAndCap('Invalid Google Drive response: $why'),
            retryable: true,
            status: resp.statusCode,
          );
        } else if (resp.statusCode == 401 && !hasRefreshed) {
          hasRefreshed = true;
          forceRefreshNext = true;
          continue;
        } else {
          err = _errorOf(resp);
        }
      } on OAuthExpiredException {
        throw _reconnect();
      } on ConfigMissingException {
        throw _reconnect();
      } on DriveRateLimitException catch (e) {
        err = DriveWriteError(e.message, retryable: true);
      } on HttpException catch (e) {
        // Only the token refresh throws this; the http client wraps its own.
        throw DriveWriteError(redactAndCap(e.message), retryable: false);
      } on IOException catch (e) {
        err = DriveWriteError(redactAndCap('$e'), retryable: true);
      } on http.ClientException catch (e) {
        err = DriveWriteError(redactAndCap(e.message), retryable: true);
      } on TimeoutException {
        err = DriveWriteError('Google Drive timed out', retryable: true);
      } on FormatException catch (e) {
        err = DriveWriteError(
          redactAndCap('Invalid Google Drive response: ${e.message}'),
          retryable: true,
        );
      }
      if (write || attempt >= 1 || !err.retryable) throw err;
      await Future<void>.delayed(
        Duration(milliseconds: 600 * (1 << attempt) + _rng.nextInt(300)),
      );
    }
  }

  static DriveWriteError _reconnect() =>
      DriveWriteError('Reconnect Google Drive', retryable: false, status: 401);

  static DriveWriteError _errorOf(http.Response r) {
    String? reason, message;
    var hasRateLimitReason = false;
    try {
      if (jsonDecode(r.body) case {'error': final Map<String, dynamic> e}) {
        message = e['message'] as String?;
        if (e['errors'] case final List<Object?> errs) {
          for (final item in errs) {
            if (item case {'reason': final String itemReason}) {
              reason ??= itemReason;
              if (itemReason == 'rateLimitExceeded' ||
                  itemReason == 'userRateLimitExceeded') {
                hasRateLimitReason = true;
                reason = itemReason;
              }
            }
          }
        }
      }
    } catch (e) {
      AppLogger.instance.warn(
        'DriveApiClient',
        'Failed to parse Drive error response body (status ${r.statusCode})',
        e,
      );
    }
    final s = r.statusCode;
    final rateLimited = s == 429 || (s == 403 && hasRateLimitReason);
    return DriveWriteError(
      switch (s) {
        401 => 'Reconnect Google Drive',
        404 => 'gone',
        _ => redactAndCap(message ?? 'Google Drive error $s'),
      },
      retryable: rateLimited || s >= 500,
      status: s,
      reason: reason,
      rateLimited: rateLimited,
    );
  }
}
