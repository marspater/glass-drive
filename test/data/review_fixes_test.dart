import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:drive_glass/data/drive_sync_isolate.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/thumbnail_fetcher.dart';
import 'package:drive_glass/data/video_stream_prewarmer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Uint8List _jpeg(int tag) => Uint8List.fromList(<int>[
  0xFF, 0xD8, 0xFF, 0xE0, //
  for (var i = 0; i < 400; i++) (tag + i) & 0xFF,
  0xFF, 0xD9,
]);

DriveFile _clip(String id) => DriveFile(
  id: id,
  name: '$id.mp4',
  parentId: 'root',
  relPath: '$id.mp4',
  inMyDrive: true,
  mimeType: 'video/mp4',
  size: 4096,
  modifiedTime: '2026-12-02T08:00:00Z',
  durationMs: 1000,
  width: 640,
  height: 360,
  thumbStatus: 'ok',
  lastOpened: 0,
);

void main() {
  group('runProcessWithTimeout', () {
    test('returns the output of a command that finishes', () async {
      final r = await runProcessWithTimeout('/bin/echo', <String>[
        'mounted',
      ], const Duration(seconds: 5));
      expect(r!.exitCode, 0);
      expect(r.stdout, 'mounted\n');
    });

    test('kills a command that outlives the timeout', () async {
      final pidFile = File(
        p.join(Directory.systemTemp.createTempSync('gd_kill_').path, 'pid'),
      );
      addTearDown(() => pidFile.parent.deleteSync(recursive: true));
      final watch = Stopwatch()..start();
      final r = await runProcessWithTimeout('/bin/sh', <String>[
        '-c',
        'echo \$\$ > "${pidFile.path}"; exec /bin/sleep 30',
      ], const Duration(milliseconds: 300));
      expect(r, isNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      // The killed command is gone, not left behind for the next poll.
      final pid = pidFile.readAsStringSync().trim();
      var alive = true;
      for (var i = 0; i < 30 && alive; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        alive = Process.runSync('/bin/kill', <String>['-0', pid]).exitCode == 0;
      }
      expect(alive, isFalse);
    });

    test('times out when a child keeps stdout open after exit', () async {
      final watch = Stopwatch()..start();
      // The backgrounded sleep inherits stdout; the shell itself exits at once.
      final r = await runProcessWithTimeout('/bin/sh', <String>[
        '-c',
        '/bin/sleep 3 & echo hi',
      ], const Duration(milliseconds: 300));
      expect(r, isNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('is null for a binary that does not exist', () async {
      expect(
        await runProcessWithTimeout(
          '/nonexistent/mount',
          const <String>[],
          const Duration(seconds: 1),
        ),
        isNull,
      );
    });
  });

  group('lost custom thumbnail lock', () {
    late Directory tmp;
    late String thumbs;
    late LibraryDatabase lib;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('gd_lost_custom_');
      thumbs = p.join(tmp.path, 'thumbs');
      Directory(thumbs).createSync();
      lib = LibraryDatabase(
        dbPath: p.join(tmp.path, 'library.db'),
        thumbsDirPath: thumbs,
      );
      for (final id in <String>['gone', 'kept']) {
        upsertFiles(lib.database, [
          {
            'id': id,
            'name': '$id.mp4',
            'rel_path': '$id.mp4',
            'mime_type': 'video/mp4',
            'modified_time': '2026-11-01T00:00:00Z',
          },
        ]);
        lib.upsertThumbQuality(id, thumbStatus: 'ok', isCustomThumb: true);
      }
      File(p.join(thumbs, 'kept.jpg')).writeAsBytesSync(_jpeg(1));
    });

    tearDown(() {
      lib.close();
      tmp.deleteSync(recursive: true);
    });

    test(
      'a download never replaces a custom pick, but does a lost one',
      () async {
        final client = MockClient(
          (_) async => http.Response.bytes(_jpeg(9), 200),
        );
        Future<int> fetch(String id) => fetchThumbnailOnce(
          client: client,
          token: 't',
          url: 'https://lh3.googleusercontent.com/$id',
          thumbsDirPath: thumbs,
          fileId: id,
          guardDb: lib.database,
        );
        expect(await fetch('kept'), 304);
        expect(File(p.join(thumbs, 'kept.jpg')).readAsBytesSync(), _jpeg(1));
        expect(await fetch('gone'), 200);
        expect(customThumbLocked(lib.database, 'gone'), isFalse);
        expect(File(p.join(thumbs, 'gone.jpg')).readAsBytesSync(), _jpeg(9));
      },
    );

    test(
      'a commit that fails after the rename does not lock the download',
      () async {
        final db = lib.database;
        // A deferred foreign key fails at COMMIT, after the rename has run.
        db.execute(
          'CREATE TABLE commit_breaker(ref TEXT REFERENCES files(id) '
          'DEFERRABLE INITIALLY DEFERRED)',
        );
        db.execute(
          'CREATE TRIGGER break_commit AFTER UPDATE OF is_custom_thumb '
          "ON file_local BEGIN INSERT INTO commit_breaker VALUES ('none'); END",
        );
        final client = MockClient(
          (_) async => http.Response.bytes(_jpeg(9), 200),
        );
        Future<int> fetch() => fetchThumbnailOnce(
          client: client,
          token: 't',
          url: 'https://lh3.googleusercontent.com/gone',
          thumbsDirPath: thumbs,
          fileId: 'gone',
          guardDb: db,
        );
        await expectLater(fetch(), throwsA(isA<SqliteException>()));
        // Lock rolled back to its lost pick; the download's bytes went with it.
        expect(customThumbLocked(db, 'gone'), isTrue);
        expect(File(p.join(thumbs, 'gone.jpg')).existsSync(), isFalse);

        db.execute('DROP TRIGGER break_commit');
        expect(await fetch(), 200);
        expect(customThumbLocked(db, 'gone'), isFalse);
        expect(File(p.join(thumbs, 'gone.jpg')).readAsBytesSync(), _jpeg(9));
      },
    );

    test('a failed background fetch never marks a custom pick failed', () {
      upsertThumbStates(lib.database, [('kept', 'failed', 'x')]);
      final row = lib.database
          .select("SELECT thumb_status FROM file_local WHERE file_id = 'kept'")
          .single;
      expect(row['thumb_status'], 'ok');
    });

    test('is released only where the JPEG is gone', () {
      final db = lib.database;
      for (final id in <String>['gone', 'kept']) {
        lib.upsertThumbQuality(id, thumbScore: 0.8, phash: 42);
      }
      expect(releaseLostCustomThumbs(db, thumbs, ['gone', 'kept']), 1);
      expect(customThumbLocked(db, 'gone'), isFalse);
      expect(customThumbLocked(db, 'kept'), isTrue);
      // The lost pick's score must not make the quality scan skip its successor.
      Map<String, Object?> q(String id) => db.select(
        'SELECT thumb_score, phash FROM file_local WHERE file_id = ?',
        [id],
      ).single;
      expect(q('gone'), {'thumb_score': null, 'phash': null});
      expect(q('kept'), {'thumb_score': 0.8, 'phash': 42});
    });

    test('does not pass to the image a Drive sync downloads', () async {
      final conf = File(p.join(tmp.path, 'rclone.conf'))
        ..writeAsStringSync(
          '[gdrive]\ntype = drive\nclient_id = c\nclient_secret = s\ntoken = '
          '{"access_token":"at","refresh_token":"rt","expiry":"2099-01-01T00:00:00Z"}\n',
        );
      final api = <String, Object>{
        '/token': {'access_token': 'at', 'expires_in': 3600},
        '/drive/v3/about': {
          'user': {'permissionId': 'me'},
        },
        '/drive/v3/files/root': {'id': 'root'},
        '/drive/v3/changes/startPageToken': {'startPageToken': 's1'},
        '/drive/v3/files': {
          'files': [
            for (final id in <String>['gone', 'kept'])
              {
                'id': id,
                'name': '$id.mp4',
                'mimeType': 'video/mp4',
                'parents': ['root'],
                'modifiedTime': '2026-12-01T00:00:00Z',
                'thumbnailLink': 'https://lh3.googleusercontent.com/$id=s220',
              },
          ],
        },
      };
      final client = MockClient((req) async {
        if (req.url.host == 'lh3.googleusercontent.com') {
          return http.Response.bytes(_jpeg(9), 200);
        }
        final body = api[req.url.path];
        return http.Response(jsonEncode(body ?? {}), 200);
      });

      final status = await runDriveSync(
        db: lib.database,
        client: client,
        rcloneConfPath: conf.path,
        thumbsDirPath: thumbs,
      );

      expect(status.phase, SyncPhase.done, reason: status.message);
      expect(status.updatedThumbVideoIds, ['gone']);
      expect(customThumbLocked(lib.database, 'gone'), isFalse);
      expect(customThumbLocked(lib.database, 'kept'), isTrue);
      expect(File(p.join(thumbs, 'kept.jpg')).readAsBytesSync(), _jpeg(1));
    });
  });

  test('hover-out and a cache clear drop the queued prewarm', () async {
    final calls = <String>[];
    var gate = Completer<void>();
    final prewarmer = VideoStreamPrewarmer(
      debounce: const Duration(milliseconds: 10),
      hoverDebounce: const Duration(milliseconds: 10),
      enabledOverride: true,
      runnerOverride: (_, relPath) async {
        calls.add(relPath);
        await gate.future;
        return (warmed: true, layout: MediaBoxLayout.fastStart, bytesRead: 1);
      },
    );
    addTearDown(prewarmer.dispose);
    const tick = Duration(milliseconds: 30);

    prewarmer.schedule(video: _clip('a'), mountDir: '/mnt');
    await Future<void>.delayed(tick); // a running
    prewarmer.scheduleHover(video: _clip('h'), mountDir: '/mnt');
    await Future<void>.delayed(tick); // h queued
    prewarmer.cancelHover();
    gate.complete();
    await Future<void>.delayed(tick);
    expect(calls, <String>['a.mp4']);

    gate = Completer<void>();
    prewarmer.schedule(video: _clip('b'), mountDir: '/mnt');
    await Future<void>.delayed(tick); // b running
    prewarmer.schedule(video: _clip('c'), mountDir: '/mnt');
    await Future<void>.delayed(tick); // c queued
    prewarmer.clearCache();
    gate.complete();
    await Future<void>.delayed(tick);
    expect(calls, <String>['a.mp4', 'b.mp4']);
  });

  test(
    'a newer selection drops the one queued behind a running prewarm',
    () async {
      final calls = <String>[];
      final gate = Completer<void>();
      final prewarmer = VideoStreamPrewarmer(
        debounce: const Duration(milliseconds: 20),
        enabledOverride: true,
        runnerOverride: (_, relPath) async {
          calls.add(relPath);
          if (calls.length == 1) await gate.future;
          return (warmed: true, layout: MediaBoxLayout.fastStart, bytesRead: 1);
        },
      );
      addTearDown(prewarmer.dispose);

      prewarmer.schedule(video: _clip('a'), mountDir: '/mnt');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      prewarmer.schedule(video: _clip('b'), mountDir: '/mnt');
      await Future<void>.delayed(const Duration(milliseconds: 40)); // b queued
      prewarmer.schedule(video: _clip('c'), mountDir: '/mnt');
      gate.complete(); // a ends while c is still debouncing
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(calls, <String>['a.mp4', 'c.mp4']);
    },
  );
}
