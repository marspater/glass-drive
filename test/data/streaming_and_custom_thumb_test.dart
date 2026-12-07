import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/drive_sync_isolate.dart';
import 'package:drive_glass/data/drive_write_client.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/thumbnail_fetcher.dart';
import 'package:drive_glass/data/thumbnail_quality_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import '../ui/fakes.dart';

Uint8List _fakeJpegBytes({int length = 512, int tag = 0xAA}) {
  final out = Uint8List(length);
  out[0] = 0xFF;
  out[1] = 0xD8;
  out[2] = 0xFF;
  out[3] = 0xE0;
  for (var i = 4; i < length - 2; i++) {
    out[i] = (tag + i) & 0xFF;
  }
  out[length - 2] = 0xFF;
  out[length - 1] = 0xD9;
  return out;
}

class _StaticTokenManager extends GoogleTokenManager {
  _StaticTokenManager()
    : super(rcloneConfPath: '/nonexistent/rclone.conf', remoteName: 'gdrive');

  @override
  Future<String> getToken({bool forceRefresh = false}) async => 'tok_test';
}

Future<void> _waitForTask(TaskRecord task) async {
  for (var i = 0; i < 1000 && !task.state.isTerminal; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(task.state, TaskState.done);
}

String _writeFakeRcloneConf(Directory dir) {
  final conf = File(p.join(dir.path, 'rclone.conf'))
    ..writeAsStringSync('''[gdrive]
type = drive
client_id = test_cid
client_secret = test_csec
token = {"access_token":"at","refresh_token":"rt","expiry":"2099-01-01T00:00:00Z"}
''');
  return conf.path;
}

void main() {
  group('Rclone streaming chunk-size defaults & legacy upgrade', () {
    test('defaults have vfsReadChunkSizeLimit >= vfsReadChunkSize', () {
      final defaults = RcloneBackendSettings.defaults();
      expect(defaults.vfsReadChunkSize, '128M');
      expect(defaults.vfsReadChunkSizeLimit, '256M');
      expect(defaults.validate(), isNull);
    });

    test('upgradeLegacy lifts legacy 64M chunk limit to 256M', () {
      final legacy = RcloneBackendSettings.defaults().copyWith(
        vfsReadChunkSize: '128M',
        vfsReadChunkSizeLimit: '64M',
      );
      final upgraded = RcloneProfile.upgradeLegacy(legacy);
      expect(upgraded.vfsReadChunkSizeLimit, '256M');
    });
  });

  group('MacosMountController ensureMounted TTL fast path', () {
    test('caches online mount status and re-checks on forceCheck', () async {
      final home = Directory.systemTemp.createTempSync('gd_mount_ttl_');
      addTearDown(() => home.deleteSync(recursive: true));

      final mountDir = Directory(p.join(home.path, 'RcloneDrive'))
        ..createSync(recursive: true);
      final counterFile = File(p.join(home.path, 'mount_calls.txt'));
      final fakeMount = File(p.join(home.path, 'fake_mount.sh'))
        ..writeAsStringSync('''#!/bin/sh
echo x >> "${counterFile.path}"
echo "localhost:/ on ${mountDir.path} (nfs, nodev, nosuid, mounted by test)"
''');
      Process.runSync('chmod', <String>['+x', fakeMount.path]);

      final controller = MacosMountController(
        homeDir: home.path,
        mountBinary: fakeMount.path,
      );

      expect(await controller.ensureMounted(), isTrue);
      expect(await controller.ensureMounted(), isTrue);
      expect(await controller.ensureMounted(), isTrue);
      expect(counterFile.readAsLinesSync(), hasLength(1));

      // forceCheck bypasses the TTL fast path and runs mount again.
      expect(await controller.ensureMounted(forceCheck: true), isTrue);
      expect(counterFile.readAsLinesSync(), hasLength(2));
    });
  });

  group('DriveWriteClient.setContentHintsThumbnail', () {
    test(
      'PATCHes Drive v3 with URL-safe Base64 JPEG and rejects invalid sizes',
      () async {
        Map<String, dynamic>? sentBody;
        Uri? sentUri;
        final client = DriveWriteClient(
          tokenManager: _StaticTokenManager(),
          httpClient: MockClient((req) async {
            sentUri = req.url;
            expect(req.method, 'PATCH');
            sentBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response('{"id":"vid123"}', 200);
          }),
        );
        addTearDown(client.close);

        // Include bytes that produce '+' and '/' in standard base64 to verify
        // URL-safe base64 encoding.
        final bytes = Uint8List.fromList(<int>[
          0xFF,
          0xD8,
          0xFF,
          0xFB,
          0xEF,
          0xFF,
        ]);
        await client.setContentHintsThumbnail('vid123', bytes);

        expect(sentUri?.path, '/drive/v3/files/vid123');
        expect(sentUri?.queryParameters['supportsAllDrives'], 'true');
        final thumb =
            (sentBody?['contentHints'] as Map<String, dynamic>)['thumbnail']
                as Map<String, dynamic>;
        expect(thumb['mimeType'], 'image/jpeg');
        expect(thumb['image'], base64Url.encode(bytes));
        expect(thumb['image'] as String, isNot(contains('+')));
        expect(thumb['image'] as String, isNot(contains('/')));

        await expectLater(
          client.setContentHintsThumbnail('vid123', Uint8List(0)),
          throwsArgumentError,
        );
        await expectLater(
          client.setContentHintsThumbnail(
            'vid123',
            Uint8List(DriveWriteClient.maxContentHintsThumbnailBytes + 1),
          ),
          throwsArgumentError,
        );
      },
    );
  });

  test(
    'Drive thumbnail hints go out one at a time, newest pick last',
    () async {
      final tmp = Directory.systemTemp.createTempSync('gd_hint_order_');
      final gate = Completer<void>();
      final sent = <int>[];
      final svc = DriveLibraryServiceImpl(
        dbPath: p.join(tmp.path, 'library.db'),
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
        writeClient: DriveWriteClient(
          tokenManager: _StaticTokenManager(),
          httpClient: MockClient((req) async {
            final hints = (jsonDecode(req.body) as Map)['contentHints'] as Map;
            final image = (hints['thumbnail'] as Map)['image'] as String;
            sent.add(base64Url.decode(image).length);
            if (sent.length == 1) await gate.future; // the first pick is slow
            return http.Response('{"id":"v1"}', 200);
          }),
        ),
      );
      addTearDown(() async {
        await svc.dispose();
        tmp.deleteSync(recursive: true);
      });

      for (final size in <int>[300, 400, 500]) {
        await svc.debugSyncCustomThumbnail('v1', _fakeJpegBytes(length: size));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sent, <int>[300]); // the newer picks wait for it
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(sent, <int>[300, 500]); // 400 was superseded before it went out
    },
  );

  test(
    'a pick queued under one Drive account is not sent under the next',
    () async {
      final tmp = Directory.systemTemp.createTempSync('gd_hint_account_');
      final gate = Completer<void>();
      final sent = <int>[];
      final svc = DriveLibraryServiceImpl(
        dbPath: p.join(tmp.path, 'library.db'),
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
        writeClient: DriveWriteClient(
          tokenManager: _StaticTokenManager(),
          httpClient: MockClient((req) async {
            sent.add(1);
            if (sent.length == 1) await gate.future;
            return http.Response('{"id":"v1"}', 200);
          }),
        ),
      );
      addTearDown(() async {
        await svc.dispose();
        tmp.deleteSync(recursive: true);
      });

      await svc.debugSyncCustomThumbnail('v1', _fakeJpegBytes(length: 300));
      await svc.debugSyncCustomThumbnail('v1', _fakeJpegBytes(length: 400));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      svc.updateBackendSettings(
        RcloneBackendSettings.defaults(homeDir: tmp.path)
            .copyWith(remoteName: 'other-account'),
      );
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(sent, hasLength(1));
    },
  );

  group('Custom thumbnail SQLite protection & Drive sync survival', () {
    late Directory tmp;
    late String dbPath;
    late String thumbsDir;
    late String confPath;
    late LibraryDatabase libDb;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('gd_custom_thumb_');
      dbPath = p.join(tmp.path, 'library.db');
      thumbsDir = p.join(tmp.path, 'thumbs');
      Directory(thumbsDir).createSync(recursive: true);
      confPath = _writeFakeRcloneConf(tmp);
      libDb = LibraryDatabase(dbPath: dbPath, thumbsDirPath: thumbsDir);
    });

    tearDown(() {
      libDb.close();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('setCustomThumbnail marks is_custom_thumb=1, invokes Drive hint sync, and survives Drive sync failures', () async {
      upsertFiles(libDb.database, [
        {
          'id': 'v1',
          'name': 'Clip.mp4',
          'rel_path': 'Clip.mp4',
          'mime_type': 'video/mp4',
          'modified_time': '2026-11-01T00:00:00Z',
          'duration_ms': 60000,
        },
      ]);

      final srcBytes = _fakeJpegBytes(length: 600, tag: 0x33);
      final srcFile = File(p.join(tmp.path, 'chosen.jpg'))
        ..writeAsBytesSync(srcBytes);

      final bridge = FakeHostPlatformBridge()
        ..onScoreThumbnail = (_) => const ThumbnailScoreResult(
          score: 0.91,
          isBad: false,
          phash: 42,
          reason: 'sharp',
        );

      final syncedCalls = <(String, int)>[];
      final svc = ThumbnailQualityService(
        db: libDb,
        thumbsDirPath: thumbsDir,
        mountDir: () => tmp.path,
        hostBridge: bridge,
        onSyncCustomThumbnail: (id, bytes) async {
          syncedCalls.add((id, bytes.length));
          throw StateError('Simulated offline Drive PATCH');
        },
      );

      final info = await svc.setCustomThumbnail(
        'v1',
        sourceImagePath: srcFile.path,
      );
      expect(info, isNotNull);
      expect(syncedCalls, <(String, int)>[('v1', srcBytes.length)]);

      final local = libDb.database
          .select(
            "SELECT thumb_status, is_custom_thumb FROM file_local WHERE file_id = 'v1'",
          )
          .single;
      expect(local['thumb_status'], 'ok');
      expect(local['is_custom_thumb'], 1);
      expect(
        File(p.join(thumbsDir, 'v1.jpg')).readAsBytesSync(),
        equals(srcBytes),
      );
    });

    test('Drive sync and ThumbnailRunner never overwrite a custom thumbnail even when modifiedTime changes', () async {
      final customBytes = _fakeJpegBytes(length: 640, tag: 0x77);
      final thumbFile = File(p.join(thumbsDir, 'v1.jpg'))
        ..writeAsBytesSync(customBytes);

      upsertFiles(libDb.database, [
        {
          'id': 'v1',
          'name': 'Clip.mp4',
          'rel_path': 'Clip.mp4',
          'mime_type': 'video/mp4',
          'modified_time': '2026-11-01T00:00:00Z',
        },
      ]);
      libDb.upsertThumbQuality(
        'v1',
        thumbStatus: 'ok',
        thumbModified: '2026-11-01T00:00:00Z',
        thumbScore: 0.88,
        phash: 99,
        isCustomThumb: true,
      );

      var thumbFetchRequests = 0;
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com') {
          return http.Response(
            jsonEncode({'access_token': 'at', 'expires_in': 3600}),
            200,
          );
        }
        if (req.url.host == 'lh3.googleusercontent.com') {
          thumbFetchRequests++;
          return http.Response.bytes(_fakeJpegBytes(tag: 0x11), 200);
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
          return http.Response(jsonEncode({'id': 'root1'}), 200);
        }
        if (req.url.path.endsWith('/changes/startPageToken')) {
          return http.Response(jsonEncode({'startPageToken': 'tok_1'}), 200);
        }
        if (req.url.path.endsWith('/files')) {
          return http.Response(
            jsonEncode({
              'files': [
                {
                  'id': 'v1',
                  'name': 'Clip.mp4',
                  'mimeType': 'video/mp4',
                  'parents': ['root1'],
                  // Newer modifiedTime on Drive than when custom thumb was set!
                  'modifiedTime': '2026-12-03T12:00:00Z',
                  'thumbnailLink': 'https://lh3.googleusercontent.com/t=s220',
                  'size': '1000',
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final status = await runDriveSync(
        db: libDb.database,
        client: mockHttp,
        rcloneConfPath: confPath,
        thumbsDirPath: thumbsDir,
      );
      expect(status.phase, SyncPhase.done, reason: status.message);
      expect(thumbFetchRequests, 0);
      expect(thumbFile.readAsBytesSync(), equals(customBytes));

      // Even if a stale ThumbnailRunner task executes for v1, it skips overwriting.
      final runner = ThumbnailRunner(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        auth: () => (confPath, 'gdrive'),
        client: mockHttp,
      );
      addTearDown(runner.close);
      final centre = TaskCentre(runners: <TaskRunner>[runner]);
      addTearDown(centre.dispose);

      final task = enqueueThumbnail(
        centre,
        'v1',
        TaskClass.interactive,
        link: 'https://lh3.googleusercontent.com/t=s220',
        modTime: '2026-12-03T12:00:00Z',
      );
      await _waitForTask(task);

      expect(thumbFetchRequests, 0);
      expect(thumbFile.readAsBytesSync(), equals(customBytes));
    });

    test('background ThumbnailQualityRunner does not auto-replace a custom thumbnail even with low score', () async {
      final customBytes = _fakeJpegBytes(length: 600, tag: 0x55);
      final thumbFile = File(p.join(thumbsDir, 'v_custom.jpg'))
        ..writeAsBytesSync(customBytes);
      File(p.join(tmp.path, 'ArtisticDark.mp4')).writeAsStringSync('mp4');

      upsertFiles(libDb.database, [
        {
          'id': 'v_custom',
          'name': 'ArtisticDark.mp4',
          'rel_path': 'ArtisticDark.mp4',
          'mime_type': 'video/mp4',
          'modified_time': '2026-11-01T00:00:00Z',
          'duration_ms': 60000,
        },
      ]);
      libDb.upsertThumbQuality(
        'v_custom',
        thumbStatus: 'ok',
        thumbModified: '2026-11-01T00:00:00Z',
        isCustomThumb: true,
      );

      final bridge = FakeHostPlatformBridge()
        ..onScoreThumbnail = (_) => const ThumbnailScoreResult(
          score: 0.15, // Below badThumbnailScoreThreshold (0.45)
          isBad: true,
          phash: 77,
          reason: 'dark',
        );

      final runner = ThumbnailQualityRunner(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDir: () => tmp.path,
        hostBridge: bridge,
      );
      addTearDown(runner.close);
      final centre = TaskCentre(runners: <TaskRunner>[runner]);
      addTearDown(centre.dispose);

      final task = enqueueThumbnailQuality(centre, 'v_custom');
      await _waitForTask(task);

      expect(bridge.sampledVideoFrameCalls, isEmpty);
      expect(thumbFile.readAsBytesSync(), equals(customBytes));
      expect(bridge.textModelWaitPaths, hasLength(1));

      // A fix the user asked for never waits for the text model to compile.
      await _waitForTask(
        enqueueThumbnailQuality(centre, 'v_custom', force: true),
      );
      expect(bridge.scoredThumbnailPaths, hasLength(2));
      expect(bridge.textModelWaitPaths, hasLength(1));
    });
  });
}
