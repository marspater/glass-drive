import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:flutter_test/flutter_test.dart';

const _main = 'main';
const _status = 'status';
const _rcNoop = 'rc/noop';
const _group1 = 'task/1';
const _logLevel = 'LogLevel';
const _debug = 'DEBUG';
const _execId = 'exec-1';
const _error = 'error';
const _gdrive = 'gdrive:';

/// The status and reply the fake rc server gives [method].
(int, Object) _fakeReply(String method, Map<dynamic, dynamic> body) {
  switch (method) {
    case _rcNoop:
      return (200, body);
    case 'operations/copyfile':
      return (200, {'jobid': 7, 'executeId': _execId});
    case 'job/status' when body['jobid'] == 7:
      return (
        200,
        {
          'id': 7,
          'executeId': _execId,
          'group': _group1,
          'finished': true,
          'success': false,
          _error: 'boom',
        },
      );
    case 'job/status':
      return (500, {_error: 'job not found', _status: 500});
    case 'core/stats':
      return (200, {'bytes': 10, 'totalBytes': 30, 'speed': 1.5, 'errors': 0});
    case 'operations/stat':
      return (403, {_error: 'authentication must be set up', _status: 403});
    default:
      return (200, {});
  }
}

/// Serves one socket: stalls mid-body for rc/noop, answers anything else late.
void _serveStalledBody(Socket s, Completer<void> stalledClosed) {
  var stalled = false, seen = false;
  s.listen(
    (data) async {
      if (seen) return;
      seen = true;
      if (latin1.decode(data).contains('/rc/noop')) {
        // Headers and part of the body, then nothing.
        stalled = true;
        s.write(
          'HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n'
          'content-length: 100\r\n\r\n{',
        );
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
      s.write(
        'HTTP/1.1 200 OK\r\ncontent-type: application/json\r\n'
        'content-length: 7\r\nconnection: close\r\n\r\n{"v":1}',
      );
      await s.close();
    },
    // The client closed its end.
    onDone: () {
      if (stalled) stalledClosed.complete();
    },
    onError: (_) {},
  );
}

/// Fake rc server on a Unix socket that replies like rclone 1.76.
void main() {
  late Directory dir;
  late HttpServer server;
  late RcloneRcClient client;
  final calls = <(String, Map<String, dynamic>)>[];

  setUp(() async {
    calls.clear();
    // Short path: sun_path is 104 bytes.
    dir = Directory.systemTemp.createTempSync('rc');
    final sock = '${dir.path}/rc.sock';
    server = await HttpServer.bind(
      InternetAddress(sock, type: InternetAddressType.unix),
      0,
    );
    server.listen((req) async {
      final method = req.uri.path.substring(1);
      final body = jsonDecode(await utf8.decodeStream(req)) as Map;
      calls.add((method, body.cast<String, dynamic>()));
      final (status, reply) = _fakeReply(method, body);
      req.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(reply));
      await req.response.close();
    });
    client = RcloneRcClient(sock, timeout: const Duration(seconds: 2));
  });

  tearDown(() async {
    client.close();
    await server.close(force: true);
    dir.deleteSync(recursive: true);
  });

  test('disallowed methods never reach the socket', () async {
    for (final m in [
      'operations/delete',
      'operations/purge',
      'operations/deletefile',
      'operations/movefile',
      'config/dump',
      'core/command',
      'sync/sync',
      'sync/move',
      'sync/bisync',
      'operations/rmdir',
      'operations/rmdirs',
      'operations/cleanup',
    ]) {
      expect(() => client.call(m), throwsArgumentError, reason: m);
    }
    expect(calls, isEmpty);
  });

  test('options/set only passes exactly main.LogLevel with a known level', () {
    for (final bad in <Map<String, Object?>>[
      {},
      {
        'log': {'File': '/tmp/x'},
      },
      {
        _main: {'DryRun': true},
      },
      {
        _main: {_logLevel: 'notice'},
      },
      {
        _main: {_logLevel: _debug, 'DryRun': true},
      },
      {
        _main: {_logLevel: _debug},
        'log': {'File': '/tmp/x'},
      },
      {
        _main: {_logLevel: _debug},
        '_async': true,
      },
      {_main: 'LogLevel=DEBUG'},
    ]) {
      expect(
        () => client.call('options/set', bad),
        throwsArgumentError,
        reason: '$bad',
      );
    }
    expect(() => client.call('options/get'), throwsArgumentError);
    expect(calls, isEmpty);
  });

  test('typed wrappers send the documented params', () async {
    await client.setLogLevel(_debug);
    await client.setBwLimit('2M:8M');
    await client.setBwLimit(' ');
    await client.about(_gdrive);
    await client.vfsStats();
    await client.version();
    expect(calls.map((c) => c.$1), [
      'options/set',
      'core/bwlimit',
      'core/bwlimit',
      'operations/about',
      'vfs/stats',
      'core/version',
    ]);
    expect(calls.map((c) => c.$2), [
      {
        _main: {_logLevel: _debug},
      },
      {'rate': '2M:8M'},
      {'rate': 'off'},
      {'fs': _gdrive},
      isEmpty,
      isEmpty,
    ]);
    expect(() => client.setLogLevel('TRACE'), throwsArgumentError);
  });

  test('sync/copy is allowed and reaches the socket', () async {
    await client.call('sync/copy', {'srcFs': '/a', 'dstFs': 'gdrive:b'});
    expect(calls.single.$1, 'sync/copy');
  });

  test('isAvailable and noop round-trip', () async {
    expect(await client.isAvailable(), isTrue);
    expect(await client.call(_rcNoop, {'a': 1}), {'a': 1});
  });

  test('isAvailable is false without a socket file', () async {
    final missing = RcloneRcClient('${dir.path}/none.sock');
    addTearDown(missing.close);
    expect(await missing.isAvailable(), isFalse);
  });

  test('startJob sends _async, _group, _config and reads executeId', () async {
    final job = await client.startJob(
      'operations/copyfile',
      {'srcFs': _gdrive, 'srcRemote': 'a', 'dstFs': '/d', 'dstRemote': 'a'},
      group: _group1,
      config: {'MultiThreadStreams': 4},
    );
    expect(job, (id: 7, executeId: _execId));
    final sent = calls.single.$2;
    expect(sent['_async'], isTrue);
    expect(sent['_group'], _group1);
    expect(sent['_config'], {'MultiThreadStreams': 4});
  });

  test('jobStatus parses a job and returns null when not found', () async {
    final s = await client.jobStatus(7);
    expect(s!.finished, isTrue);
    expect(s.success, isFalse);
    expect(s.error, 'boom');
    expect(s.executeId, _execId);
    expect(await client.jobStatus(1), isNull);
  });

  test('error replies become RcException with status and message', () async {
    await expectLater(
      client.call('operations/stat', {'fs': 'x', 'remote': 'y'}),
      throwsA(
        isA<RcException>()
            .having((e) => e.status, _status, 403)
            .having((e) => e.message, 'message', contains('authentication')),
      ),
    );
  });

  test('stats parses a group', () async {
    final s = await client.stats(_group1);
    expect((s.bytes, s.totalBytes, s.errors), (10, 30, 0));
    expect(calls.single.$2, {'group': _group1});
  });

  test('forget numbers repeated keys', () async {
    await client.forget(dirs: ['a', 'b'], files: ['c']);
    expect(calls.single.$2, {'dir': 'a', 'dir2': 'b', 'file': 'c'});
  });

  test('a dead server is a status-0 RcException', () async {
    await server.close(force: true);
    File('${dir.path}/rc.sock').createSync();
    await expectLater(
      client.call(_rcNoop),
      throwsA(isA<RcException>().having((e) => e.status, _status, 0)),
    );
  });

  test('a hung reply times out as status 0 and frees the connection', () async {
    final sock = '${dir.path}/hang.sock';
    final hung = await HttpServer.bind(
      InternetAddress(sock, type: InternetAddressType.unix),
      0,
    );
    final reqs = <HttpRequest>[];
    hung.listen(reqs.add); // never answers
    final c = RcloneRcClient(sock);
    await expectLater(
      c.call(
        _rcNoop,
        const <String, Object?>{},
        const Duration(milliseconds: 200),
      ),
      throwsA(isA<RcException>().having((e) => e.status, _status, 0)),
    );
    c.close();
    await hung.close(force: true);
  });

  test('a reply that stalls mid-body times out and closes its socket; a '
      'concurrent call still gets its reply', () async {
    final sock = '${dir.path}/body.sock';
    final srv = await ServerSocket.bind(
      InternetAddress(sock, type: InternetAddressType.unix),
      0,
    );
    final stalledClosed = Completer<void>();
    srv.listen((s) => _serveStalledBody(s, stalledClosed));
    final c = RcloneRcClient(sock);
    final other = c.call(
      'core/version',
      const <String, Object?>{},
      const Duration(seconds: 2),
    );
    await expectLater(
      c.call(
        _rcNoop,
        const <String, Object?>{},
        const Duration(milliseconds: 200),
      ),
      throwsA(
        isA<RcException>()
            .having((e) => e.status, _status, 0)
            .having((e) => e.message, 'message', contains('timed out')),
      ),
    );
    await stalledClosed.future.timeout(const Duration(seconds: 1));
    expect(await other, {'v': 1});
    c.close();
    await srv.close();
  });
}
