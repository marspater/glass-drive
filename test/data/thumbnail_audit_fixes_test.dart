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

late Directory _tmp;
late String _dbPath;
late Database _db;
late String _thumbs;
late String _conf;

final _fresh = DateTime.now()
    .toUtc()
    .subtract(const Duration(hours: 1))
    .toIso8601String();
const _old = '2020-01-01T00:00:00Z';

String _status(String id) =>
    _db.select('SELECT thumb_status FROM file_local WHERE file_id = ?', [
          id,
        ]).single['thumb_status']
        as String;

/// Answers the OAuth refresh itself, and every other request with [other].
http.Client _client(http.Response Function(http.BaseRequest req) other) =>
    MockClient(
      (req) async => req.url.host == _oauthHost
          ? http.Response(
              jsonEncode({_accessToken: _accessVal, _expiresIn: 3600}),
              200,
            )
          : other(req),
    );

Map<String, Object?> _item(String id, String mime, String created) => {
  _idKey: id,
  _nameKey: '$id.bin',
  'mimeType': mime,
  'parents': ['root'],
  'createdTime': created,
  // rclone keeps the local mtime: only createdTime is fresh.
  'modifiedTime': _old,
};

http.Response _driveReply(http.BaseRequest req) {
  final Object body = switch (req.url.path) {
    '/drive/v3/files/root' => {_idKey: 'root'},
    '/drive/v3/about' => {
      'user': {'permissionId': 'acct'},
    },
    '/drive/v3/changes/startPageToken' => {'startPageToken': 't1'},
    '/drive/v3/files' => {
      'files': [
        _item(_newId, _mp4Mime, _fresh),
        _item(_oldId, _mp4Mime, _old),
        _item('zip', 'application/zip', _fresh),
      ],
    },
    _ => 'unexpected',
  };
  return http.Response(jsonEncode(body), 200);
}

Future<void> _syncKeepsFreshPending() async {
  final s = await runDriveSync(
    db: _db,
    client: _client(_driveReply),
    rcloneConfPath: _conf,
    thumbsDirPath: _thumbs,
    fetchThumbnails: false,
  );
  expect(s.phase, SyncPhase.done, reason: s.message);
  expect(_status(_newId), _pending);
  expect(_status(_oldId), _none);
  expect(_status('zip'), _none);
  expect(s.pendingThumbs.map((t) => t.id), [_newId]);
}

ThumbnailRunner _thumbnailRunner(http.Client client) => ThumbnailRunner(
  dbPath: _dbPath,
  thumbsDirPath: _thumbs,
  auth: () => (_conf, 'gdrive'),
  client: client,
);

TaskRecord _task(String id, int attempts) => TaskRecord(
  kind: thumbnailKind,
  key: thumbnailKey(id),
  cls: TaskClass.maintenance,
  createdAt: DateTime(2026),
  persistent: false,
  args: {'fileId': id},
)..attempts = attempts;

void _runnerGroup() {
  group('runner', () {
    late List<http.BaseRequest> fileGets;
    late ThumbnailRunner runner;

    setUp(() {
      fileGets = [];
      runner = _thumbnailRunner(
        _client((req) {
          fileGets.add(req);
          return http.Response('{}', 200); // no thumbnailLink yet
        }),
      );
      upsertFiles(_db, [
        {
          _idKey: _newId,
          _nameKey: 'new.mp4',
          _mimeKey: _mp4Mime,
          'created_time': _fresh,
          _modifiedKey: _old,
        },
        {
          _idKey: _oldId,
          _nameKey: 'old.mp4',
          _mimeKey: _mp4Mime,
          'created_time': _old,
          _modifiedKey: _old,
        },
      ]);
      upsertThumbStates(_db, [(_newId, _pending, ''), (_oldId, _pending, '')]);
    });
    tearDown(() => runner.close());

    test(
      'cools down a fresh video with no link yet and leaves it pending',
      () async {
        // Ends quietly instead of looping in TaskCentre retries so the Tasks
        // panel never stalls or flickers while Drive finishes rendering.
        await runner.run(_task(_newId, 1), _Ctx());
        expect(_status(_newId), _pending);
        expect(runner.isLinkCheckCoolingDown(_newId), isTrue);
        expect(fileGets, hasLength(1));

        // Inside the cooldown a re-request does not ask Drive again.
        await runner.run(_task(_newId, 2), _Ctx());
        expect(fileGets, hasLength(1));

        runner.expireLinkCheckForTest(_newId);
        await runner.run(_task(_newId, maxTaskAttempts), _Ctx());
        expect(_status(_newId), _pending);
        expect(runner.isLinkCheckCoolingDown(_newId), isTrue);
        expect(fileGets, hasLength(2));
      },
    );

    test('a transient error on the last attempt keeps a fresh video pending, '
        'an old one failed', () async {
      final failing = _thumbnailRunner(
        _client((_) => http.Response('oops', 500)),
      );
      addTearDown(failing.close);
      await failing.run(_task(_newId, maxTaskAttempts), _Ctx());
      expect(_status(_newId), _pending);
      await expectLater(
        failing.run(_task(_oldId, maxTaskAttempts), _Ctx()),
        throwsA(isA<TaskError>()),
      );
      expect(_status(_oldId), 'failed');
    });

    test('an old video without a link is settled as none', () async {
      await runner.run(_task(_oldId, 1), _Ctx());
      expect(_status(_oldId), _none);
    });
  });
}

Future<void> _customPickKeepsScore() async {
  upsertFiles(_db, [
    {
      _idKey: 'v1',
      _nameKey: _v1Mp4,
      _mimeKey: _mp4Mime,
      'rel_path': _v1Mp4,
      _modifiedKey: _old,
    },
  ]);
  _db.execute(
    "INSERT INTO file_local(file_id, thumb_status, thumb_modified, "
    "thumb_score, phash) VALUES ('v1', 'ok', ?, 0.5, 1)",
    [_old],
  );
  final thumb = File(p.join(_thumbs, 'v1.jpg'))..writeAsBytesSync(_jpeg);
  final video = File(p.join(_tmp.path, _v1Mp4))..writeAsBytesSync([1]);
  final bridge = FakeHostPlatformBridge()
    ..onScoreThumbnail = (path) {
      // The user applies a custom thumbnail while the score runs.
      thumb.writeAsBytesSync([..._jpeg, 9]);
      _db.execute(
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
    dbPath: _dbPath,
    thumbsDirPath: _thumbs,
    mountDir: () => _tmp.path,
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
  final row = _db
      .select("SELECT thumb_score, phash FROM file_local WHERE file_id = 'v1'")
      .single;
  expect(row['thumb_score'], 0.99);
  expect(row['phash'], 42);
  expect(bridge.sampledVideoFrameCalls, isEmpty);
}

void main() {
  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('gd_thumbfix_');
    _dbPath = p.join(_tmp.path, 'library.db');
    _db = openLibraryDatabase(_dbPath);
    ensureLibrarySchema(_db);
    _thumbs = p.join(_tmp.path, 'thumbs');
    Directory(_thumbs).createSync();
    _conf = p.join(_tmp.path, 'rclone.conf');
    File(_conf).writeAsStringSync(
      '[gdrive]\ntype = drive\nclient_id = cid\nclient_secret = cs\n'
      'token = {"access_token":"a","refresh_token":"r"}\n',
    );
    Process.runSync('/bin/chmod', ['600', _conf]);
  });
  tearDown(() {
    _db.close();
    _tmp.deleteSync(recursive: true);
  });

  group('U20 a video Drive has not rendered yet', () {
    test(
      'sync keeps a fresh video without a link pending, an old one none',
      _syncKeepsFreshPending,
    );
    _runnerGroup();
  });

  group('U25 quality score after the thumbnail changed', () {
    test(
      'a custom pick during scoring keeps its score and skips sampling',
      _customPickKeepsScore,
    );
  });

  test(
    'ThumbnailQualityRunner ensures schema on a fresh unmigrated database',
    () async {
      final freshDbPath = p.join(_tmp.path, 'fresh.db');
      File(p.join(_thumbs, 'v_fresh.jpg')).writeAsBytesSync(_jpeg);
      final bridge = FakeHostPlatformBridge();
      final runner = ThumbnailQualityRunner(
        dbPath: freshDbPath,
        thumbsDirPath: _thumbs,
        mountDir: () => _tmp.path,
        hostBridge: bridge,
      );
      addTearDown(runner.close);
      await runner.run(
        TaskRecord(
          kind: thumbQualityKind,
          key: 'q_fresh',
          cls: TaskClass.maintenance,
          createdAt: DateTime(2026),
          persistent: false,
          args: {'fileId': 'v_fresh'},
        ),
        _Ctx(),
      );
      final opened = openLibraryDatabase(freshDbPath);
      addTearDown(opened.close);
      expect(
        opened
            .select("SELECT name FROM sqlite_master WHERE name = 'file_local'")
            .isNotEmpty,
        isTrue,
      );
    },
  );
}
