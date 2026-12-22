import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/core/platform/path_utils.dart'
    show isValidThumbnailBytes;
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/thumbnail_fetcher.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/thumbnail_image.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show Database;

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
  late Database db;
  late String thumbs;
  late List<http.BaseRequest> requests;
  // Answer for a thumbnail GET; null serves a JPEG.
  late Future<http.Response> Function(http.BaseRequest req)? thumbAnswer;
  late ThumbnailRunner runner;
  late List<String> landed;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gd_thumb_');
    final dbPath = p.join(tmp.path, 'library.db');
    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    thumbs = p.join(tmp.path, 'thumbs');
    Directory(thumbs).createSync();
    final conf = p.join(tmp.path, 'rclone.conf');
    File(conf).writeAsStringSync(
      '[gdrive]\ntype = drive\nclient_id = cid\nclient_secret = cs\n'
      'token = {"access_token":"a","refresh_token":"r"}\n',
    );
    Process.runSync('/bin/chmod', ['600', conf]);
    requests = [];
    thumbAnswer = null;
    landed = [];
    final client = MockClient((req) async {
      requests.add(req);
      if (req.url.host == 'oauth2.googleapis.com') {
        return http.Response(
          jsonEncode({'access_token': 'at', 'expires_in': 3600}),
          200,
        );
      }
      if (req.url.host == 'lh3.googleusercontent.com') {
        return thumbAnswer?.call(req) ?? http.Response.bytes(_jpeg, 200);
      }
      if (req.url.path.startsWith('/drive/v3/files/')) {
        final id = req.url.pathSegments.last;
        return http.Response(
          jsonEncode({
            'thumbnailLink': 'https://lh3.googleusercontent.com/$id=s220',
          }),
          200,
        );
      }
      return http.Response('unexpected', 404);
    });
    runner = ThumbnailRunner(
      dbPath: dbPath,
      thumbsDirPath: thumbs,
      auth: () => (conf, 'gdrive'),
      client: client,
      onLanded: landed.add,
    );
    upsertFiles(db, [
      for (final id in ['v1', 'v2'])
        {'id': id, 'name': '$id.mp4', 'modified_time': 'm-$id'},
    ]);
    upsertThumbStates(db, [('v1', 'pending', ''), ('v2', 'pending', '')]);
  });

  tearDown(() {
    runner.close();
    db.close();
    tmp.deleteSync(recursive: true);
  });

  /// Waits for [done], which a loaded CI runner reaches after many turns.
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await pumpEventQueue();
    }
    expect(done(), isTrue);
  }

  TaskRecord task(String id, {bool link = true, int attempts = 1}) =>
      TaskRecord(
          kind: thumbnailKind,
          key: thumbnailKey(id),
          cls: TaskClass.maintenance,
          createdAt: DateTime(2026),
          persistent: false,
          args: {
            'fileId': id,
            if (link) 'link': 'https://lh3.googleusercontent.com/$id=s220',
            'modTime': 'm-$id',
          },
        )
        ..id = -1
        ..attempts = attempts;

  (String, String?) state(String id) {
    final r = db.select(
      'SELECT thumb_status, thumb_modified FROM file_local '
      'WHERE file_id = ?',
      [id],
    ).single;
    return (r['thumb_status'] as String, r['thumb_modified'] as String?);
  }

  Iterable<http.BaseRequest> thumbGets() =>
      requests.where((r) => r.url.host == 'lh3.googleusercontent.com');
  Iterable<http.BaseRequest> fileGets() =>
      requests.where((r) => r.url.path.startsWith('/drive/v3/files/'));

  test('writes the JPEG atomically and records ok', () async {
    final dest = File(p.join(thumbs, 'v1.jpg'))..writeAsBytesSync([1, 2, 3]);
    await runner.run(task('v1'), _Ctx());
    expect(dest.readAsBytesSync(), _jpeg); // replaced by rename
    expect(
      Directory(thumbs).listSync().map((e) => p.basename(e.path)),
      ['v1.jpg'], // no temp file left
    );
    expect(state('v1'), ('ok', 'm-v1'));
    expect(landed, ['v1']);
    expect(thumbGets().single.url.path, '/v1=s480');
    expect(fileGets(), isEmpty);
  });

  test('the Drive token goes only to Google hosts over https', () async {
    final seen = <Uri>[];
    final client = MockClient((req) async {
      seen.add(req.url);
      expect(req.headers['Authorization'], 'Bearer tok');
      return http.Response.bytes(_jpeg, 200);
    });
    Future<int> get(String url) => fetchThumbnailOnce(
      client: client,
      token: 'tok',
      url: url,
      thumbsDirPath: thumbs,
      fileId: 'v1',
    );
    for (final bad in [
      'https://evil.example.com/x',
      'https://googleusercontent.com.evil.io/x',
      'https://notgoogle.com/x',
      'http://lh3.googleusercontent.com/x',
    ]) {
      expect(await get(bad), isNot(200), reason: bad);
    }
    expect(seen, isEmpty);
    for (final ok in [
      'https://lh3.googleusercontent.com/x',
      'https://drive.google.com/x',
      'https://www.googleapis.com/x',
    ]) {
      expect(await get(ok), 200, reason: ok);
    }
    expect(seen, hasLength(3));
  });

  test('a task without a link asks files.get once, then fetches', () async {
    await runner.run(task('v2', link: false), _Ctx());
    final get = fileGets().single;
    expect(get.url.queryParameters['fields'], 'thumbnailLink');
    expect(get.url.queryParameters['supportsAllDrives'], 'true');
    expect(state('v2'), ('ok', 'm-v2'));
  });

  test('a task without a link skips a file no longer pending', () async {
    upsertThumbStates(db, [('v2', 'failed', 'm-v2')]);
    await runner.run(task('v2', link: false), _Ctx());
    expect(requests, isEmpty);
    expect(state('v2'), ('failed', 'm-v2'));
  });

  test('PNG, GIF and WebP thumbnails are kept; truncated ones are not', () {
    const pngSig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    const iend = [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82];
    final png = [...pngSig, ...List.filled(64, 1), ...iend];
    final gif = [...ascii.encode('GIF89a'), ...List.filled(64, 1), 0x3B];
    final body = [...ascii.encode('WEBP'), ...List.filled(60, 1)];
    final n = body.length;
    final webp = [
      ...ascii.encode('RIFF'),
      n & 0xFF,
      (n >> 8) & 0xFF,
      (n >> 16) & 0xFF,
      n >> 24,
      ...body,
    ];
    for (final ok in [_jpeg, png, gif, webp]) {
      expect(isValidThumbnailBytes(ok), isTrue);
      expect(isValidThumbnailBytes(ok.sublist(0, ok.length - 3)), isFalse);
    }
    expect(isValidThumbnailBytes(List.filled(300, 1)), isFalse);
  });

  test(
    'a PNG thumbnail (an image with transparency) lands like a JPEG',
    () async {
      final png = [
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        ...List.filled(300, 2),
        0x49,
        0x45,
        0x4E,
        0x44,
        0xAE,
        0x42,
        0x60,
        0x82,
      ];
      thumbAnswer = (_) async => http.Response.bytes(png, 200);
      await runner.run(task('i1'), _Ctx());
      expect(File(p.join(thumbs, 'i1.jpg')).readAsBytesSync(), png);
      expect(state('i1'), ('ok', 'm-i1'));
    },
  );

  test('image thumbnails failed by the old JPEG-only check retry once', () {
    upsertFiles(db, [
      {'id': 'png', 'name': 'a.png', 'mime_type': 'image/png'},
      {'id': 'vid', 'name': 'b.mp4', 'mime_type': 'video/mp4'},
    ]);
    upsertThumbStates(db, [('png', 'failed', 'm'), ('vid', 'failed', 'm')]);
    final lib = LibraryDatabase(
      dbPath: p.join(tmp.path, 'library.db'),
      thumbsDirPath: thumbs,
    );
    addTearDown(lib.close);
    lib.initialize();
    expect(state('png').$1, 'pending');
    expect(state('vid').$1, 'failed');
    // Once only: a later failure stays failed.
    upsertThumbStates(db, [('png', 'failed', 'm')]);
    lib.initialize();
    expect(state('png').$1, 'failed');
  });

  test('a bad answer marks failed (with modTime) and is not retried', () async {
    thumbAnswer = (_) async => http.Response.bytes(List.filled(300, 1), 200);
    final centre = TaskCentre(runners: [runner]);
    addTearDown(centre.dispose);
    final t = enqueueThumbnail(
      centre,
      'v1',
      TaskClass.maintenance,
      link: 'https://lh3.googleusercontent.com/v1=s220',
      modTime: 'm-v1',
    );
    await until(() => t.state.isTerminal);
    expect(t.state, TaskState.failed);
    expect(t.attempts, 1);
    expect(state('v1'), ('failed', 'm-v1'));
    expect(thumbGets().length, 2); // =s480, then the link as given
    expect(File(p.join(thumbs, 'v1.jpg')).existsSync(), isFalse);
  });

  test('a 5xx is retryable and stays pending until the last attempt', () async {
    thumbAnswer = (_) async => http.Response('busy', 503);
    await expectLater(
      runner.run(task('v1'), _Ctx()),
      throwsA(isA<TaskError>().having((e) => e.retryable, 'retryable', true)),
    );
    expect(state('v1'), ('pending', ''));
    await expectLater(
      runner.run(task('v1', attempts: maxTaskAttempts), _Ctx()),
      throwsA(isA<TaskError>()),
    );
    expect(state('v1'), ('failed', 'm-v1'));
  });

  test('a 429 is rate limited', () async {
    thumbAnswer = (_) async => http.Response('slow down', 429);
    await expectLater(
      runner.run(task('v1'), _Ctx()),
      throwsA(
        isA<TaskError>().having((e) => e.rateLimited, 'rateLimited', true),
      ),
    );
    expect(state('v1'), ('pending', ''));
  });

  test(
    'a visible request overtakes 500 queued maintenance thumbnails',
    () async {
      final gates = <String, Completer<http.Response>>{};
      final started = <String>[];
      thumbAnswer = (req) {
        final id = req.url.pathSegments.single.split('=').first;
        started.add(id);
        return (gates[id] = Completer()).future;
      };
      final centre = TaskCentre(runners: [runner]);
      addTearDown(centre.dispose);
      for (var i = 0; i < 500; i++) {
        enqueueThumbnail(
          centre,
          'b$i',
          TaskClass.maintenance,
          link: 'https://lh3.googleusercontent.com/b$i=s220',
          modTime: 'm',
        );
      }
      // Starting a task opens its DB and reads its row, so a loaded runner
      // needs more than one event-queue pump; the bound is the assertion.
      await until(() => started.length >= 2);
      expect(started, ['b0', 'b1']); // maintenance cap 2

      // The card for b499 is built: same key, promoted to Interactive.
      final t = enqueueThumbnail(centre, 'b499', TaskClass.interactive);
      expect(t.cls, TaskClass.interactive);
      expect(t.args['link'], isNotNull); // keeps the queued link
      await until(() => started.length >= 3);
      expect(started, ['b0', 'b1', 'b499']);
      expect(t.state, TaskState.running);
      expect(fileGets(), isEmpty);

      gates['b499']!.complete(http.Response.bytes(_jpeg, 200));
      // Real file I/O: under a loaded suite one event-queue pump is not enough.
      final jpg = File(p.join(thumbs, 'b499.jpg'));
      for (var i = 0; i < 200 && (!jpg.existsSync() || landed.isEmpty); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(jpg.existsSync(), isTrue);
      expect(landed, ['b499']);
      expect(started, ['b0', 'b1', 'b499']); // no maintenance slot freed
    },
  );

  testWidgets('a pending card requests once and shows the JPEG when it lands', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('gd_card_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final requested = <String>[];
    DriveFile file(String id, String status) => DriveFile(
      id: id,
      name: '$id.mp4',
      parentId: null,
      relPath: '$id.mp4',
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: 1,
      modifiedTime: 'm',
      durationMs: 0,
      width: 0,
      height: 0,
      thumbStatus: status,
      lastOpened: 0,
    );
    Widget card(DriveFile f) => VideoGridCard(
      video: f,
      thumbsDirPath: dir.path,
      targetCardWidth: 240,
      selected: false,
      showFolderPath: false,
      onPlay: () {},
      onDownload: () {},
      onQuickLook: () {},
      onRevealInFinder: () {},
      onCopyPath: () {},
      onOpenInDriveWeb: () {},
      onSelect: () {},
    );
    await tester.pumpWidget(
      ThumbnailRequests(
        request: requested.add,
        child: MaterialApp(
          theme: DriveGlassTheme.build(
            brightness: Brightness.light,
            accentColor: const Color(0xFF0A84FF),
          ),
          home: Row(
            children: [
              SizedBox(width: 240, child: card(file('wp1', 'pending'))),
              SizedBox(width: 240, child: card(file('wok', 'ok'))),
            ],
          ),
        ),
      ),
    );
    expect(requested, ['wp1']);
    Finder images() => find.descendant(
      of: find.byType(ThumbnailImage).first,
      matching: find.byType(Image),
    );
    expect(images(), findsNothing);

    File(p.join(dir.path, 'wp1.jpg')).writeAsBytesSync(_jpeg);
    ThumbnailImage.thumbnailLanded(thumbsDirPath: dir.path, videoId: 'wp1');
    await tester.pump();
    expect(images(), findsOneWidget);
    expect(ThumbnailImage.hasLanded('wp1'), isTrue);
    await tester.pump();
    expect(requested, ['wp1']); // no repeat request
  });

  group('mayGetThumbnailLink', () {
    String ago(Duration d) =>
        DateTime.now().subtract(d).toUtc().toIso8601String();

    test('a video from the last day may still get a link', () {
      expect(
        mayGetThumbnailLink('video/mp4', ago(const Duration(hours: 1)), null),
        isTrue,
      );
      expect(
        mayGetThumbnailLink(
          'video/mp4',
          ago(const Duration(days: 30)),
          ago(const Duration(hours: 2)),
        ),
        isTrue,
        reason: 'a recent modification counts too',
      );
    });

    test('an older video, a non-video and unknown times may not', () {
      expect(
        mayGetThumbnailLink(
          'video/mp4',
          ago(const Duration(days: 2)),
          ago(const Duration(days: 2)),
        ),
        isFalse,
      );
      expect(
        mayGetThumbnailLink('image/jpeg', ago(const Duration(hours: 1)), null),
        isFalse,
      );
      expect(mayGetThumbnailLink('video/mp4', null, null), isFalse);
      expect(mayGetThumbnailLink(null, null, null), isFalse);
    });

    test('a created time in the future still counts as fresh', () {
      expect(
        mayGetThumbnailLink(
          'video/mp4',
          DateTime.now()
              .add(const Duration(hours: 1))
              .toUtc()
              .toIso8601String(),
          null,
        ),
        isTrue,
      );
    });
  });

  test(
    'a recent video without a thumbnail link cools down instead of looping',
    () async {
      final noLinkClient = MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com') {
          return http.Response(
            jsonEncode({'access_token': 'at', 'expires_in': 3600}),
            200,
          );
        }
        return http.Response('{}', 200);
      });
      final conf = p.join(tmp.path, 'rclone.conf');
      var remote = 'gdrive';
      final coolingRunner = ThumbnailRunner(
        dbPath: p.join(tmp.path, 'library.db'),
        thumbsDirPath: thumbs,
        auth: () => (conf, remote),
        client: noLinkClient,
      );
      addTearDown(coolingRunner.close);
      final freshTime = DateTime.now()
          .subtract(const Duration(hours: 1))
          .toUtc()
          .toIso8601String();
      upsertFiles(db, [
        {
          'id': 'fresh1',
          'name': 'fresh1.mp4',
          'mime_type': 'video/mp4',
          'created_time': freshTime,
          'modified_time': freshTime,
        },
      ]);
      upsertThumbStates(db, [('fresh1', 'pending', '')]);

      await coolingRunner.run(task('fresh1', link: false), _Ctx());
      expect(state('fresh1').$1, 'pending');
      expect(coolingRunner.isLinkCheckCoolingDown('fresh1'), isTrue);
      expect(coolingRunner.isLinkCheckCoolingDown('v1'), isFalse);
      // A card asking again inside the cooldown neither re-asks Drive nor
      // counts another miss.
      final firstCheck = coolingRunner.nextLinkCheckAtForTest('fresh1');
      await coolingRunner.run(task('fresh1', link: false), _Ctx());
      expect(coolingRunner.nextLinkCheckAtForTest('fresh1'), firstCheck);
      // Re-checking after expiry must not drop the miss count; the second miss
      // escalates from 2 minutes to 5 minutes.
      coolingRunner.expireLinkCheckForTest('fresh1');
      expect(coolingRunner.isLinkCheckCoolingDown('fresh1'), isFalse);
      await coolingRunner.run(task('fresh1', link: false), _Ctx());
      final nextCheck = coolingRunner.nextLinkCheckAtForTest('fresh1')!;
      expect(
        nextCheck.difference(DateTime.now()),
        greaterThan(const Duration(minutes: 4)),
      );
      // Another account's cooldowns do not outlive a backend switch.
      remote = 'other';
      expect(coolingRunner.isLinkCheckCoolingDown('fresh1'), isFalse);
    },
  );
}
