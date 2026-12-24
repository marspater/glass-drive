import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

/// One file or folder in [FakeDrive].
class FakeItem {
  FakeItem({
    required this.name,
    this.parents = const ['root'],
    this.mimeType = 'video/mp4',
    this.trashed = false,
    this.starred = false,
    this.content = const <int>[],
    this.modifiedTime = '2026-01-01T00:00:00Z',
    this.version = '1',
  });

  String name;
  List<String> parents;
  String mimeType;
  bool trashed;
  bool starred;
  List<int> content;
  String modifiedTime;
  String version;
  final permissions = <Map<String, Object?>>[];
}

/// An in-memory Google Drive (v3 subset) behind a [MockClient], plus the
/// OAuth token endpoint, so a real [GoogleTokenManager] can run against it.
class FakeDrive {
  final items = <String, FakeItem>{};

  /// Every Drive request (not token requests), in order.
  final log = <http.Request>[];

  /// Answers for the next Drive requests, before routing. Status 0 throws a
  /// [http.ClientException] instead.
  final _failures = <(int, String?)>[];

  /// Token endpoint hits; the current token is `tok<tokenRefreshes>`.
  int tokenRefreshes = 0;

  /// The token endpoint answers `invalid_grant`, as after a 7-day expiry.
  bool grantRevoked = false;

  /// Bodies of permission create requests' `sendNotificationEmail`.
  final notified = <bool>[];

  /// Answer for `GET about?fields=storageQuota`.
  Map<String, Object?> storageQuota = <String, Object?>{
    'limit': '2199023255552',
    'usage': '0',
    'usageInDrive': '0',
    'usageInDriveTrash': '0',
  };

  /// Caps every list page (files, permissions), to force paging.
  int? maxPageSize;

  /// Answer for `incompleteSearch` on files.list.
  bool incompleteSearch = false;

  var _nextId = 0;
  var _nextPermission = 0;

  late final http.Client client = MockClient(_handle);

  /// The next [times] Drive requests answer [status] with [reason].
  void failNext(int status, {String? reason, int times = 1}) {
    for (var i = 0; i < times; i++) {
      _failures.add((status, reason));
    }
  }

  /// A token manager reading a dummy `rclone.conf` in [dir], refreshing
  /// against this fake.
  GoogleTokenManager tokens(Directory dir) {
    final conf = File(p.join(dir.path, 'rclone.conf'))
      ..writeAsStringSync(
        '[gdrive]\nclient_id = cid\nclient_secret = cs\n'
        'token = {"refresh_token":"rt"}\n',
      );
    return GoogleTokenManager(rcloneConfPath: conf.path, httpClient: client);
  }

  /// The next [n] successful PATCHes apply, then fail as a lost reply.
  int loseReplies = 0;

  Future<http.Response> _handle(http.Request req) async {
    final res = await _route(req);
    if (req.method == 'PATCH' && res.statusCode < 300 && loseReplies > 0) {
      loseReplies--;
      throw http.ClientException('connection reset');
    }
    return res;
  }

  Future<http.Response> _route(http.Request req) async {
    if (req.url.host == 'oauth2.googleapis.com') {
      if (grantRevoked) {
        return http.Response('{"error":"invalid_grant"}', 400);
      }
      tokenRefreshes++;
      return _json({'access_token': 'tok$tokenRefreshes', 'expires_in': 3600});
    }
    log.add(req);
    if (_failures.isNotEmpty) {
      final (status, reason) = _failures.removeAt(0);
      if (status == 0) throw http.ClientException('connection reset');
      return _error(status, reason);
    }
    if (req.headers['Authorization'] != 'Bearer tok$tokenRefreshes') {
      return _error(401, 'authError');
    }
    final seg = req.url.pathSegments.skip(2).toList(); // after drive/v3
    final q = req.url.queryParameters;
    final body = req.body.isEmpty
        ? const <String, dynamic>{}
        : jsonDecode(req.body) as Map<String, dynamic>;
    final m = req.method;

    if (m == 'GET' && seg.join('/') == 'files/generateIds') {
      final n = int.parse(q['count'] ?? '10');
      return _json({
        'ids': [for (var i = 0; i < n; i++) 'gen${_nextId++}'],
      });
    }
    if (m == 'GET' && seg.join('/') == 'about') {
      return _json({'storageQuota': storageQuota});
    }
    if (m == 'GET' && seg.length == 1 && seg.single == 'files') {
      // Pages over all children, then filters, so a page can come back empty
      // with a next token, as Drive's can.
      final query = q['q'] ?? '';
      final children = [
        for (final MapEntry(key: id, value: item) in items.entries)
          if (item.parents.any((p) => query.contains("'$p' in parents")))
            {
              'id': id,
              'name': item.name,
              'mimeType': item.mimeType,
              'trashed': _inTrash(id),
              'explicitlyTrashed': item.trashed,
            },
      ];
      return _page('files', children, q, (f) {
        if (query.contains("mimeType != '${f['mimeType']}'")) return false;
        if (query.contains('trashed = false')) return f['trashed'] == false;
        if (query.contains('trashed = true')) return f['trashed'] == true;
        return true;
      }, {'incompleteSearch': incompleteSearch});
    }
    if (m == 'POST' && seg.length == 1) {
      return _create(body['id'] as String?, body, body['parents'] as List?);
    }
    final item = seg.length > 1 ? items[seg[1]] : null;
    if (item == null) return _error(404, 'notFound');
    final id = seg[1];

    switch ((m, seg.length > 2 ? seg[2] : null)) {
      case ('GET', null):
        if (q['alt'] == 'media') return http.Response.bytes(item.content, 200);
        return _json({
          'id': id,
          'name': item.name,
          'parents': item.parents,
          'trashed': item.trashed,
          'starred': item.starred,
          'mimeType': item.mimeType,
          'size': '${item.content.length}',
          'modifiedTime': item.modifiedTime,
          'version': item.version,
          'webViewLink': 'https://drive.google.com/file/d/$id/view',
        });
      case ('PATCH', null):
        if (body['name'] case final String n) item.name = n;
        if (body['trashed'] case final bool t) item.trashed = t;
        if (body['starred'] case final bool s) item.starred = s;
        final remove = q['removeParents'];
        final add = q['addParents'];
        item.parents = [
          for (final x in item.parents)
            if (x != remove) x,
          if (add != null && !item.parents.contains(add)) add,
        ];
        return _json({'id': id});
      case ('POST', 'copy'):
        if (item.mimeType == 'application/vnd.google-apps.folder') {
          return _error(403, 'cannotCopyFile');
        }
        return _create(body['id'] as String?, {
          'name': body['name'] ?? 'Copy of ${item.name}',
          'mimeType': item.mimeType,
        }, body['parents'] as List? ?? item.parents);
      case ('GET', 'permissions'):
        return _page('permissions', item.permissions, q);
      case ('POST', 'permissions'):
        notified.add(q['sendNotificationEmail'] == 'true');
        final perm = {'id': 'perm${_nextPermission++}', ...body};
        item.permissions.add(perm);
        return _json(perm);
      case ('DELETE', 'permissions') when seg.length == 4:
        final before = item.permissions.length;
        item.permissions.removeWhere((x) => x['id'] == seg[3]);
        return before == item.permissions.length
            ? _error(404, 'notFound')
            : http.Response('', 204);
      case ('DELETE', _):
        // The client must never get here: files are only ever trashed.
        throw StateError('FakeDrive: forbidden ${req.method} ${req.url.path}');
    }
    return _error(400, 'badRequest');
  }

  /// Trashed itself or under a trashed folder (Drive's implicit trash).
  bool _inTrash(String id, [Set<String>? seen]) {
    final item = items[id];
    if (item == null || !(seen ??= {}).add(id)) return false;
    return item.trashed || item.parents.any((p) => _inTrash(p, seen));
  }

  /// One page of [all] at `pageToken` (an offset), `pageSize` long (100 by
  /// default, capped by [maxPageSize]), filtered by [keep] after paging.
  http.Response _page(
    String key,
    List<Map<String, Object?>> all,
    Map<String, String> q, [
    bool Function(Map<String, Object?>)? keep,
    Map<String, Object?> extra = const {},
  ]) {
    final start = int.tryParse(q['pageToken'] ?? '') ?? 0;
    var size = int.tryParse(q['pageSize'] ?? '') ?? 100;
    if (maxPageSize case final cap?) size = math.min(size, cap);
    final end = math.min(start + size, all.length);
    return _json({
      key: [
        for (final x in all.sublist(start, end))
          if (keep?.call(x) ?? true) x,
      ],
      if (end < all.length) 'nextPageToken': '$end',
      ...extra,
    });
  }

  http.Response _create(
    String? id,
    Map<String, dynamic> body,
    List<dynamic>? parents,
  ) {
    id ??= 'gen${_nextId++}';
    if (items.containsKey(id)) return _error(409, 'duplicate');
    items[id] = FakeItem(
      name: body['name'] as String,
      mimeType: body['mimeType'] as String? ?? 'application/octet-stream',
      parents: (parents ?? const ['root']).cast<String>(),
    );
    return _json({'id': id});
  }

  static http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );

  static http.Response _error(int status, String? reason) => http.Response(
    jsonEncode({
      'error': {
        'code': status,
        'message': 'fake $status',
        'errors': [
          if (reason != null) {'reason': reason},
        ],
      },
    }),
    status,
    headers: {'content-type': 'application/json'},
  );
}

/// A [DriveRateGate] that never waits and records each acquire's `write`.
class SpyGate extends DriveRateGate {
  final writes = <bool>[];
  @override
  Future<void> acquire({bool write = false}) async => writes.add(write);
}
