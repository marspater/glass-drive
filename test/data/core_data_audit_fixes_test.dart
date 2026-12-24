import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/drive_sync_isolate.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:drive_glass/data/video_stream_prewarmer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

class _ClosingClient extends http.BaseClient {
  int closeCalls = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(const Stream<List<int>>.empty(), 200);

  @override
  void close() {
    closeCalls++;
  }
}

/// On a volume that has stopped answering.
class _StalledFile implements File {
  @override
  Future<bool> exists() => Completer<bool>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('classifyMediaHeader handles 64-bit extended box overflow safely', () {
    final buf = Uint8List(48);
    final view = ByteData.sublistView(buf);
    // ftyp box (24 bytes)
    view.setUint32(0, 24);
    buf.setRange(4, 8, 'ftyp'.codeUnits);
    // Extended-size free box with huge 64-bit size near INT64_MAX.
    view.setUint32(24, 1);
    buf.setRange(28, 32, 'free'.codeUnits);
    view.setUint32(32, 0x7FFFFFFF);
    view.setUint32(36, 0xFFFFFFFF);
    expect(classifyMediaHeader(buf), MediaBoxLayout.indexAtEnd);
  });

  test('DriveRateGate recovers after a throwing timer factory', () async {
    var failFirst = true;
    var now = DateTime.utc(2026);
    final gate = DriveRateGate(
      now: () => now,
      timer: (duration, callback) {
        if (failFirst) {
          failFirst = false;
          throw StateError('timer boom');
        }
        now = now.add(duration);
        return Timer(Duration.zero, callback);
      },
    );
    // Exhaust the 2/s write burst so the next acquire schedules a timer.
    await gate.acquire(write: true);
    await gate.acquire(write: true);
    await expectLater(gate.acquire(write: true), throwsStateError);
    // A subsequent waiter must still succeed instead of hanging on a failed tail.
    await gate.acquire(write: true);
  });

  test('GoogleTokenManager.close only closes an owned http.Client', () {
    final shared = _ClosingClient();
    final borrowed = GoogleTokenManager(
      rcloneConfPath: '/nonexistent/rclone.conf',
      httpClient: shared,
    );
    borrowed.close();
    expect(shared.closeCalls, 0);

    final owned = GoogleTokenManager(
      rcloneConfPath: '/nonexistent/rclone.conf',
    );
    owned.close();
  });

  testWidgets('a stalled rclone.conf fails the Drive call, to be retried', (
    tester,
  ) async {
    final client = MockClient((_) async => fail('no token to send'));
    final api = DriveApiClient(
      tokens: GoogleTokenManager(
        rcloneConfPath: '/stalled/rclone.conf',
        httpClient: client,
      ),
      gate: DriveRateGate(),
      client: client,
    );
    Object? error;
    IOOverrides.runZoned(
      () => unawaited(
        api.get('file1').then((_) {}, onError: (Object e) => error = e),
      ),
      createFile: (_) => _StalledFile(),
    );
    await tester.pump(const Duration(seconds: 21)); // the first try
    await tester.pump(const Duration(seconds: 1)); // its retry delay
    await tester.pump(const Duration(seconds: 21)); // the second
    expect(
      error,
      isA<DriveWriteError>().having((e) => e.retryable, 'retryable', isTrue),
    );
  });

  test('DriveApiClient rejects cyclic nextPageToken on permissions', () async {
    final confDir = Directory.systemTemp.createTempSync('gd_tok_');
    addTearDown(() => confDir.deleteSync(recursive: true));
    final conf = File(p.join(confDir.path, 'rclone.conf'))
      ..writeAsStringSync(
        '[gdrive]\n'
        'type = drive\n'
        'client_id = cid\n'
        'client_secret = csec\n'
        'token = {"refresh_token":"rtok"}\n',
      );
    final client = MockClient((req) async {
      if (req.url.host == 'oauth2.googleapis.com') {
        return http.Response(
          jsonEncode({'access_token': 'tok', 'expires_in': 3600}),
          200,
        );
      }
      return http.Response(
        jsonEncode({'permissions': <Object?>[], 'nextPageToken': 'loop'}),
        200,
      );
    });
    final tokens = GoogleTokenManager(
      rcloneConfPath: conf.path,
      httpClient: client,
    );
    final api = DriveApiClient(
      tokens: tokens,
      gate: DriveRateGate(),
      client: client,
    );
    await expectLater(
      () => api.permissions('file1'),
      throwsA(
        isA<DriveWriteError>().having(
          (e) => e.message,
          'message',
          contains('cyclic'),
        ),
      ),
    );
  });

  test('sync skips change without file when removed is not true', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_sync_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    addTearDown(db.close);
    ensureLibrarySchema(db);
    db.execute(
      'INSERT INTO files(id, name, mime_type, parent_id, rel_path, in_my_drive, '
      'size, modified_time, trashed) '
      "VALUES('keep1', 'keep.mp4', 'video/mp4', 'root', 'keep.mp4', 1, 10, "
      "'2026-01-01T00:00:00Z', 0)",
    );
    db.execute(
      "INSERT OR REPLACE INTO meta(key, value) VALUES "
      "('root_id', 'root'), ('changes_token', 't1'), "
      "('last_full_sync', '${DateTime.now().millisecondsSinceEpoch ~/ 1000}')",
    );
    final conf = File(p.join(tmp.path, 'rclone.conf'))
      ..writeAsStringSync(
        '[gdrive]\n'
        'type = drive\n'
        'client_id = cid\n'
        'client_secret = csec\n'
        'token = {"refresh_token":"rtok"}\n',
      );
    final client = MockClient((req) async {
      if (req.url.host == 'oauth2.googleapis.com') {
        return http.Response(
          jsonEncode({'access_token': 'tok', 'expires_in': 3600}),
          200,
        );
      }
      if (req.url.path.endsWith('/about')) {
        return http.Response(
          jsonEncode({
            'user': {'permissionId': 'acct1'},
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/changes')) {
        return http.Response(
          jsonEncode({
            'newStartPageToken': 't2',
            'changes': [
              {'changeType': 'file', 'removed': false, 'fileId': 'keep1'},
            ],
          }),
          200,
        );
      }
      return http.Response('{}', 404);
    });
    final status = await runDriveSync(
      db: db,
      client: client,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
      rcloneConfPath: conf.path,
      fetchThumbnails: false,
    );
    expect(status.error, isNull);
    final rows = db.select("SELECT id FROM files WHERE id = 'keep1'");
    expect(rows.length, 1);
  });

  test('sync fails loudly on cyclic nextPageToken in changes feed', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_sync_cyc_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    addTearDown(db.close);
    ensureLibrarySchema(db);
    db.execute(
      "INSERT OR REPLACE INTO meta(key, value) VALUES "
      "('root_id', 'root'), ('changes_token', 't1'), "
      "('last_full_sync', '${DateTime.now().millisecondsSinceEpoch ~/ 1000}')",
    );
    final conf = File(p.join(tmp.path, 'rclone.conf'))
      ..writeAsStringSync(
        '[gdrive]\n'
        'type = drive\n'
        'client_id = cid\n'
        'client_secret = csec\n'
        'token = {"refresh_token":"rtok"}\n',
      );
    final client = MockClient((req) async {
      if (req.url.host == 'oauth2.googleapis.com') {
        return http.Response(
          jsonEncode({'access_token': 'tok', 'expires_in': 3600}),
          200,
        );
      }
      if (req.url.path.endsWith('/about')) {
        return http.Response(
          jsonEncode({
            'user': {'permissionId': 'acct1'},
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/changes')) {
        return http.Response(
          jsonEncode({'nextPageToken': 't1', 'changes': <Object?>[]}),
          200,
        );
      }
      return http.Response('{}', 404);
    });
    final status = await runDriveSync(
      db: db,
      client: client,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
      rcloneConfPath: conf.path,
      fetchThumbnails: false,
    );
    expect(status.error, contains('cyclic'));
  });

  test('full sync rejects non-string nextPageToken in file listing', () async {
    final tmp = Directory.systemTemp.createTempSync('gd_sync_toktype_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    addTearDown(db.close);
    ensureLibrarySchema(db);
    final conf = File(p.join(tmp.path, 'rclone.conf'))
      ..writeAsStringSync(
        '[gdrive]\n'
        'type = drive\n'
        'client_id = cid\n'
        'client_secret = csec\n'
        'token = {"refresh_token":"rtok"}\n',
      );
    final client = MockClient((req) async {
      if (req.url.host == 'oauth2.googleapis.com') {
        return http.Response(
          jsonEncode({'access_token': 'tok', 'expires_in': 3600}),
          200,
        );
      }
      if (req.url.path.endsWith('/about')) {
        return http.Response(
          jsonEncode({
            'user': {'permissionId': 'acct1'},
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/files/root')) {
        return http.Response(jsonEncode({'id': 'root'}), 200);
      }
      if (req.url.path.endsWith('/changes/startPageToken')) {
        return http.Response(jsonEncode({'startPageToken': 't1'}), 200);
      }
      if (req.url.path.endsWith('/files')) {
        return http.Response(
          jsonEncode({'nextPageToken': 123, 'files': <Object?>[]}),
          200,
        );
      }
      return http.Response('{}', 404);
    });
    final status = await runDriveSync(
      db: db,
      client: client,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
      rcloneConfPath: conf.path,
      fetchThumbnails: false,
    );
    expect(status.error, contains('non-string nextPageToken'));
  });

  test(
    'full sync rejects listing item without valid id before deleting rows',
    () async {
      final tmp = Directory.systemTemp.createTempSync('gd_sync_badid_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
      addTearDown(db.close);
      ensureLibrarySchema(db);
      db.execute(
        'INSERT INTO files(id, name, mime_type, parent_id, rel_path, '
        'in_my_drive, size, modified_time, trashed) '
        "VALUES('keep1', 'keep.mp4', 'video/mp4', 'root', 'keep.mp4', 1, 10, "
        "'2026-01-01T00:00:00Z', 0)",
      );
      final thumbsDir = Directory(p.join(tmp.path, 'thumbs'))..createSync();
      final thumbFile = File(p.join(thumbsDir.path, 'keep1.jpg'))
        ..writeAsBytesSync(List<int>.filled(256, 1));
      final conf = File(p.join(tmp.path, 'rclone.conf'))
        ..writeAsStringSync(
          '[gdrive]\n'
          'type = drive\n'
          'client_id = cid\n'
          'client_secret = csec\n'
          'token = {"refresh_token":"rtok"}\n',
        );
      final client = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com') {
          return http.Response(
            jsonEncode({'access_token': 'tok', 'expires_in': 3600}),
            200,
          );
        }
        if (req.url.path.endsWith('/about')) {
          return http.Response(
            jsonEncode({
              'user': {'permissionId': 'acct1'},
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/files/root')) {
          return http.Response(jsonEncode({'id': 'root'}), 200);
        }
        if (req.url.path.endsWith('/changes/startPageToken')) {
          return http.Response(jsonEncode({'startPageToken': 't1'}), 200);
        }
        if (req.url.path.endsWith('/files')) {
          return http.Response(
            jsonEncode({
              'files': [
                {'name': 'broken.mp4', 'mimeType': 'video/mp4'},
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      final status = await runDriveSync(
        db: db,
        client: client,
        thumbsDirPath: thumbsDir.path,
        rcloneConfPath: conf.path,
        fetchThumbnails: false,
      );
      expect(status.error, contains('valid id'));
      expect(db.select("SELECT id FROM files WHERE id = 'keep1'").length, 1);
      expect(thumbFile.existsSync(), isTrue);
    },
  );
}
