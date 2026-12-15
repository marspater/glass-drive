import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/drive_write_client.dart';
import 'package:drive_glass/data/rclone_config.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('Audit fixes: JSON deserialization & HTTP client edge cases', () {
    test(
      'TagItem.fromJson throws FormatException when id is missing or bad',
      () {
        expect(
          () => TagItem.fromJson(const <String, dynamic>{'name': 'Clips'}),
          throwsFormatException,
        );
        expect(
          () => TagItem.fromJson(const <String, dynamic>{
            'id': 'not-a-number',
            'name': 'Clips',
          }),
          throwsFormatException,
        );
        final ok = TagItem.fromJson(const <String, dynamic>{
          'id': 7.0,
          'name': 'Clips',
          'color': 'blue',
        });
        expect(ok, const TagItem(id: 7, name: 'Clips', color: 'blue'));
      },
    );

    test(
      'RcloneBackendSettings.fromJson tolerates numeric doubles and bad types',
      () {
        final parsed = RcloneBackendSettings.fromJson(const <String, dynamic>{
          'multiThreadStreams': 6.0,
          'maxConcurrentDownloads': 'bad',
          'readOnly': 'nope',
          'remoteName': 123,
        }, homeDir: '/tmp/home');
        final defaults = RcloneBackendSettings.defaults(homeDir: '/tmp/home');
        expect(parsed.multiThreadStreams, 6);
        expect(parsed.maxConcurrentDownloads, defaults.maxConcurrentDownloads);
        expect(parsed.readOnly, defaults.readOnly);
        expect(parsed.remoteName, defaults.remoteName);
      },
    );

    test('RcJobStatus.fromJson throws FormatException when id is missing', () {
      expect(
        () => RcJobStatus.fromJson(const <String, dynamic>{'finished': true}),
        throwsFormatException,
      );
      final status = RcJobStatus.fromJson(const <String, dynamic>{
        'id': 42.0,
        'finished': true,
        'success': true,
      });
      expect(status.id, 42);
      expect(status.finished, isTrue);
      expect(status.success, isTrue);
    });

    test(
      'DriveWriteClient refreshes token on 401 even after transient 503s',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('gd_audit_wc_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));
        final conf = File('${tmpDir.path}/rclone.conf')
          ..writeAsStringSync('''
[gdrive]
type = drive
client_id = cid
client_secret = csec
token = {"refresh_token":"rtok"}
''');

        var patchCalls = 0;
        var tokenCalls = 0;
        final mock = MockClient((req) async {
          if (req.url.host == 'oauth2.googleapis.com') {
            tokenCalls++;
            return http.Response(
              jsonEncode({
                'access_token': 'tok_$tokenCalls',
                'expires_in': 3600,
              }),
              200,
            );
          }
          patchCalls++;
          if (patchCalls <= 3) {
            return http.Response('unavailable', 503);
          }
          if (patchCalls == 4) {
            return http.Response('unauthorized', 401);
          }
          return http.Response(
            jsonEncode({'id': 'file1', 'starred': true}),
            200,
          );
        });

        final client = DriveWriteClient.fromRcloneConfig(
          rcloneConfPath: conf.path,
          httpClient: mock,
          retryDelay: (_) => Duration.zero,
        );
        addTearDown(client.close);

        final result = await client.patchFileMetadata('file1', {
          'starred': true,
        });
        expect(result['starred'], isTrue);
        expect(tokenCalls, 2);
        expect(patchCalls, 5);
      },
    );

    test('DriveApiClient.takeIds throws DriveWriteError instead of looping on empty ids', () async {
      final tmpDir = Directory.systemTemp.createTempSync('gd_audit_api_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final conf = File('${tmpDir.path}/rclone.conf')
        ..writeAsStringSync('''
[gdrive]
type = drive
client_id = cid
client_secret = csec
token = {"refresh_token":"rtok"}
''');

      final mock = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com') {
          return http.Response(
            jsonEncode({'access_token': 'tok', 'expires_in': 3600}),
            200,
          );
        }
        return http.Response(jsonEncode({'ids': <String>[]}), 200);
      });

      final tokens = GoogleTokenManager(
        rcloneConfPath: conf.path,
        httpClient: mock,
      );
      final api = DriveApiClient(
        tokens: tokens,
        gate: DriveRateGate(),
        client: mock,
      );
      addTearDown(api.close);

      await expectLater(() => api.takeIds(1), throwsA(isA<DriveWriteError>()));
    });

    test(
      'DriveApiClient converts non-object 200 JSON to DriveWriteError',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('gd_audit_json_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));
        final conf = File('${tmpDir.path}/rclone.conf')
          ..writeAsStringSync('''
[gdrive]
type = drive
client_id = cid
client_secret = csec
token = {"refresh_token":"rtok"}
''');

        var driveCalls = 0;
        final mock = MockClient((req) async {
          if (req.url.host == 'oauth2.googleapis.com') {
            return http.Response(
              jsonEncode({'access_token': 'tok', 'expires_in': 3600}),
              200,
            );
          }
          driveCalls++;
          return http.Response('<html>not json</html>', 200);
        });

        final tokens = GoogleTokenManager(
          rcloneConfPath: conf.path,
          httpClient: mock,
        );
        final api = DriveApiClient(
          tokens: tokens,
          gate: DriveRateGate(),
          client: mock,
        );
        addTearDown(api.close);

        await expectLater(
          () => api.get('file123'),
          throwsA(
            isA<DriveWriteError>().having(
              (e) => e.retryable,
              'retryable',
              isTrue,
            ),
          ),
        );
        // A read gets its one retry, as after a timeout.
        expect(driveCalls, 2);
      },
    );
  });
}
