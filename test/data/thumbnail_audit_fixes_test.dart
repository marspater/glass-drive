import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_sync_isolate.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/thumbnail_fetcher.dart';
import 'package:drive_glass/data/thumbnail_quality_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show Database;

import '../ui/fakes.dart';

const _newId = 'new';
const _oldId = 'old';
const _pending = 'pending';
const _idKey = 'id';
const _mp4Mime = 'video/mp4';
const _nameKey = 'name';
const _oauthHost = 'oauth2.googleapis.com';
const _accessToken = 'access_token';
const _accessVal = 'at';
const _expiresIn = 'expires_in';
const _none = 'none';
const _mimeKey = 'mime_type';
const _modifiedKey = 'modified_time';
const _v1Mp4 = 'v1.mp4';

final _jpeg = <int>[0xFF, 0xD8, ...List<int>.filled(300, 7), 0xFF, 0xD9];

class _Ctx implements TaskContext {
  @override
  bool isCancelled = false;
  @override
  void progress(double f) {}
  @override
  void saveResume(Map<String, Object?> r) {}
}

void main() {
  late Directory tmp;
  late String dbPath;
  late Database db;
  late String thumbs;
  late String conf;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gd_thumbfix_');
    dbPath = p.join(tmp.path, 'library.db');
    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    thumbs = p.join(tmp.path, 'thumbs');
    Directory(thumbs).createSync();
    conf = p.join(tmp.path, 'rclone.conf');
    File(conf).writeAsStringSync(
      '[gdrive]\ntype = drive\nclient_id = cid\nclient_secret = cs\n'
      'token = {"access_token":"a","refresh_token":"r"}\n',
    );
    Process.runSync('/bin/chmod', ['600', conf]);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  String status(String id) =>
      db.select('SELECT thumb_status FROM file_local WHERE file_id = ?', [
            id,
          ]).single['thumb_status']
          as String;

  final fresh = DateTime.now()
      .toUtc()
      .subtract(const Duration(hours: 1))
      .toIso8601String();
  const old = '2020-01-01T00:00:00Z';

  group('U20 a video Drive has not rendered yet', () {
    test(
      'sync keeps a fresh video without a link pending, an old one none',
      () async {
        Map<String, Object?> item(String id, String mime, String created) => {
          _idKey: id,
          _nameKey: '$id.bin',
          'mimeType': mime,
          'parents': ['root'],
          'createdTime': created,
          // rclone keeps the local mtime: only createdTime is fresh.
          'modifiedTime': old,
        };
        final client = MockClient((req) async {
          if (req.url.host == _oauthHost) {
            return http.Response(
              jsonEncode({_accessToken: _accessVal, _expiresIn: 3600}),
              200,
            );
          }
          final Object body = switch (req.url.path) {
            '/drive/v3/files/root' => {_idKey: 'root'},
            '/drive/v3/about' => {
              'user': {'permissionId': 'acct'},
            },
            '/drive/v3/changes/startPageToken' => {'startPageToken': 't1'},
            '/drive/v3/files' => {
              'files': [
                item(_newId, _mp4Mime, fresh),
                item(_oldId, _mp4Mime, old),
                item('zip', 'application/zip', fresh),
              ],
            },
            _ => 'unexpected',
          };
          return http.Response(jsonEncode(body), 200);
        });
        final s = await runDriveSync(
          db: db,
          client: client,
          rcloneConfPath: conf,
          thumbsDirPath: thumbs,
          fetchThumbnails: false,
        );
        expect(s.phase, SyncPhase.done, reason: s.message);
        expect(status(_newId), _pending);
        expect(status(_oldId), _none);
        expect(status('zip'), _none);
        expect(s.pendingThumbs.map((t) => t.id), [_newId]);
      },
    );

    group('runner', () {
      late List<http.BaseRequest> fileGets;
      late ThumbnailRunner runner;

      setUp(() {
        fileGets = [];
        final client = MockClient((req) async {
          if (req.url.host == _oauthHost) {
            return http.Response(
              jsonEncode({_accessToken: _accessVal, _expiresIn: 3600}),
              200,
            );
          }
          fileGets.add(req);
          return http.Response('{}', 200); // no thumbnailLink yet
        });
        runner = ThumbnailRunner(
          dbPath: dbPath,
          thumbsDirPath: thumbs,
          auth: () => (conf, 'gdrive'),
          client: client,
        );
        upsertFiles(db, [
          {
            _idKey: _newId,
            _nameKey: 'new.mp4',
            _mimeKey: _mp4Mime,
            'created_time': fresh,
            _modifiedKey: old,
          },
          {
            _idKey: _oldId,
            _nameKey: 'old.mp4',
            _mimeKey: _mp4Mime,
            'created_time': old,
            _modifiedKey: old,
          },
        ]);
        upsertThumbStates(db, [(_newId, _pending, ''), (_oldId, _pending, '')]);
      });
      tearDown(() => runner.close());

      TaskRecord task(String id, int attempts) => TaskRecord(
        kind: thumbnailKind,
        key: thumbnailKey(id),
        cls: TaskClass.maintenance,
        createdAt: DateTime(2026),
        persistent: false,
        args: {'fileId': id},
      )..attempts = attempts;

      test(
        'retries a fresh video with backoff and leaves it pending',
        () async {
          await expectLater(
            runner.run(task(_newId, 1), _Ctx()),
            throwsA(
              isA<TaskError>().having((e) => e.retryable, 'retryable', true),
            ),
          );
          expect(status(_newId), _pending);
          // The last attempt ends quietly: no failed task left listed, and
          // the row stays pending so the next sync asks again.
          await runner.run(task(_newId, maxTaskAttempts), _Ctx());
          expect(status(_newId), _pending);
          expect(fileGets, hasLength(2));
        },
      );

      test('a transient error on the last attempt keeps a fresh video pending, '
          'an old one failed', () async {
        final failing = ThumbnailRunner(
          dbPath: dbPath,
          thumbsDirPath: thumbs,
          auth: () => (conf, 'gdrive'),
          client: MockClient(
            (req) async => req.url.host == _oauthHost
                ? http.Response(
                    jsonEncode({_accessToken: _accessVal, _expiresIn: 3600}),
                    200,
                  )
                : http.Response('oops', 500),
          ),
        );
        addTearDown(failing.close);
        await failing.run(task(_newId, maxTaskAttempts), _Ctx());
        expect(status(_newId), _pending);
        await expectLater(
          failing.run(task(_oldId, maxTaskAttempts), _Ctx()),
          throwsA(isA<TaskError>()),
        );
        expect(status(_oldId), 'failed');
      });

      test('an old video without a link is settled as none', () async {
        await runner.run(task(_oldId, 1), _Ctx());
        expect(status(_oldId), _none);
      });
    });
  });

  group('U25 quality score after the thumbnail changed', () {
    test(
      'a custom pick during scoring keeps its score and skips sampling',
      () async {
        upsertFiles(db, [
          {
            _idKey: 'v1',
            _nameKey: _v1Mp4,
            _mimeKey: _mp4Mime,
            'rel_path': _v1Mp4,
            _modifiedKey: old,
          },
        ]);
        db.execute(
          "INSERT INTO file_local(file_id, thumb_status, thumb_modified, "
          "thumb_score, phash) VALUES ('v1', 'ok', ?, 0.5, 1)",
          [old],
        );
        final thumb = File(p.join(thumbs, 'v1.jpg'))..writeAsBytesSync(_jpeg);
        final video = File(p.join(tmp.path, _v1Mp4))..writeAsBytesSync([1]);
        final bridge = FakeHostPlatformBridge()
          ..onScoreThumbnail = (path) {
            // The user applies a custom thumbnail while the score runs.
            thumb.writeAsBytesSync([..._jpeg, 9]);
            db.execute(
              'UPDATE file_local SET is_custom_thumb = 1, thumb_score = 0.99, '
              "phash = 42 WHERE file_id = 'v1'",
            );
            return const ThumbnailScoreResult(
              score: 0.1,
              isBad: true,
              phash: 7,
              reason: 'dark',
            );
          };
        final runner = ThumbnailQualityRunner(
          dbPath: dbPath,
          thumbsDirPath: thumbs,
          mountDir: () => tmp.path,
          hostBridge: bridge,
          resolveLocalPath: (_, _) async => video.path,
        );
        addTearDown(runner.close);
        await runner.run(
          TaskRecord(
            kind: thumbQualityKind,
            key: 'q',
            cls: TaskClass.maintenance,
            createdAt: DateTime(2026),
            persistent: false,
            args: {'fileId': 'v1'},
          ),
          _Ctx(),
        );
        final row = db
            .select(
              "SELECT thumb_score, phash FROM file_local WHERE file_id = 'v1'",
            )
            .single;
        expect(row['thumb_score'], 0.99);
        expect(row['phash'], 42);
        expect(bridge.sampledVideoFrameCalls, isEmpty);
      },
    );
  });
}
