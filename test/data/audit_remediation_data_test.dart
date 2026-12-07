import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_mount_controller.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_library_service_impl.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/duplicate_finder.dart'
    show localHashMetaPrefix, ContentHashRunner, enqueueContentHashVerification;
import 'package:drive_glass/data/drive_write_client.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../tasks/fakes.dart';
import '../ui/fakes.dart' show FakeHostPlatformBridge;
import 'fake_drive.dart';

void _exitingHashWorker(SendPort port) {}

void _exitingStartedHashWorker(SendPort port) {
  final requests = ReceivePort();
  port.send(requests.sendPort);
  requests.listen((_) => requests.close());
}

void _crashingHashWorker(SendPort port) {
  final requests = ReceivePort();
  port.send(requests.sendPort);
  requests.listen((_) => throw StateError('worker crashed'));
}

class _RecordingGate extends DriveRateGate {
  final acquired = <bool>[];
  final coolDowns = <Duration>[];

  @override
  Future<void> acquire({bool write = false}) async => acquired.add(write);

  @override
  void coolDown(Duration d) => coolDowns.add(d);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('dg_audit_data_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('BUG-06 DriveWriteClient', () {
    late _RecordingGate gate;
    late List<http.Request> patches;
    late List<int> answers;
    late DriveWriteClient client;

    setUp(() {
      gate = _RecordingGate();
      patches = <http.Request>[];
      answers = <int>[];
      final drive = FakeDrive();
      client = DriveWriteClient(
        tokenManager: drive.tokens(tmp),
        httpClient: MockClient((req) async {
          patches.add(req);
          final status = answers.isEmpty ? 200 : answers.removeAt(0);
          return http.Response(status == 200 ? '{"id":"ok"}' : '{}', status);
        }),
        retryDelay: (_) => Duration.zero,
        rateGate: gate,
      );
    });

    test('rejects ids that could re-route the request, sends none', () async {
      for (final bad in <String>['', ' abc', '../x', 'a/b', 'a%2Fb', 'a?b']) {
        await expectLater(
          client.patchFileMetadata(bad, const {'starred': true}),
          throwsArgumentError,
          reason: bad,
        );
      }
      expect(patches, isEmpty);
      expect(gate.acquired, isEmpty);
    });

    test(
      'takes a write slot per attempt and cools the shared gate on 429',
      () async {
        answers.add(429);
        final out = await client.patchFileMetadata('abc_-1', const {
          'starred': true,
        });
        expect(out['id'], 'ok');
        expect(patches.map((r) => r.url.path), [
          '/drive/v3/files/abc_-1',
          '/drive/v3/files/abc_-1',
        ]);
        expect(gate.acquired, [true, true]);
        expect(gate.coolDowns, hasLength(1));
      },
    );
  });

  group('BUG-02 UploadService.plan', () {
    late Database db;
    late TaskCentre tasks;
    late List<String> messages;
    late Future<void> Function(String id) trash;
    late UploadService svc;

    setUp(() {
      db = sqlite3.openInMemory();
      runLibraryMigrations(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'ROOT')");
      db.execute(
        "INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) "
        "VALUES ('F1', 'Work', 'ROOT', 'Work', 1, 0)",
      );
      db.execute('''
        INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
          ('A1', 'a.mov', 'F1', 'Work/a.mov', 1, 0),
          ('A2', 'A.mov', 'F1', 'Work/A.mov', 1, 0)
      ''');
      tasks = TaskCentre(runners: [FakeRunner(TransferRunner.uploadKind)]);
      messages = <String>[];
      trash = (_) async {};
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => RcloneBackendSettings.defaults(homeDir: tmp.path),
        trashExisting: (id) => trash(id),
        onMessage: messages.add,
        kickSync: () async => true,
      );
    });
    tearDown(() {
      svc.dispose();
      tasks.dispose();
      db.close();
    });

    String local(String name) {
      final f = File(p.join(tmp.path, 'src', name))
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[1, 2, 3]);
      return f.path;
    }

    List<Map<String, Object?>> pending() {
      final raw =
          db
                  .select(
                    "SELECT value FROM meta WHERE key = 'upload_replace_pending'",
                  )
                  .firstOrNull?['value']
              as String?;
      if (raw == null) return const [];
      return [
        for (final e in jsonDecode(raw) as List<Object?>)
          (e! as Map).cast<String, Object?>(),
      ];
    }

    test('a second plan waits for the first to finish resolving', () async {
      final answer = Completer<UploadConflictResolution?>();
      final first = svc.plan([local('a.mov')], 'F1', (_) => answer.future);
      final second = svc.plan(
        [local('z.mov')],
        'F1',
        (c) => fail('unexpected conflict ${c.name}'),
      );
      var secondDone = false;
      unawaited(second.then((_) => secondDone = true));
      await pumpEventQueue();
      expect(secondDone, isFalse);
      expect(tasks.live, isEmpty);

      answer.complete(
        const UploadConflictResolution(action: UploadConflictAction.keepBoth),
      );
      expect((await first).single.args['name'], 'a (2).mov');
      expect((await second).single.args['name'], 'z.mov');
    });

    test('a source that vanished is skipped with a message', () async {
      final out = await svc.plan(
        [local('keep.mov'), p.join(tmp.path, 'src', 'gone.mov')],
        'F1',
        (c) => fail('unexpected conflict ${c.name}'),
      );
      expect(out.map((t) => t.args['name']), ['keep.mov']);
      expect(messages.single, contains('gone.mov'));
    });

    test(
      'a replace whose trash never started leaves no pending transaction',
      () async {
        trash = (_) async => throw const ReplaceTrashNotStarted('gone');
        final out = await svc.plan(
          [local('a.mov')],
          'F1',
          (_) async => const UploadConflictResolution(
            action: UploadConflictAction.replace,
          ),
        );
        expect(out, hasLength(1));
        expect(out.single.args['replacementTxId'], isNull);
        expect(pending(), isEmpty);
      },
    );

    test('a replace whose trash may have landed stays restorable', () async {
      // e.g. Drive applied the trash but the reply or settle failed.
      trash = (_) async => throw StateError('lost reply');
      final out = await svc.plan(
        [local('a.mov')],
        'F1',
        (_) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      );
      final tx = out.single.args['replacementTxId'];
      expect(tx, isNotNull);
      expect(out.single.args['replaced'], ['A1', 'A2']);
      expect(pending().single['txId'], tx);
      expect(pending().single['ids'], ['A1', 'A2']);
    });

    test(
      'a partly failed replace keeps only the ids that may be in Trash',
      () async {
        trash = (id) async {
          if (id == 'A2') throw const ReplaceTrashNotStarted('gone');
        };
        final out = await svc.plan(
          [local('a.mov')],
          'F1',
          (_) async => const UploadConflictResolution(
            action: UploadConflictAction.replace,
          ),
        );
        expect(out.single.args['replaced'], ['A1']);
        expect(pending().single['ids'], ['A1']);
      },
    );
  });

  group('BUG-04 setCustomThumbnail', () {
    late FakeHostPlatformBridge bridge;
    late DriveLibraryServiceImpl svc;
    late String thumbsDir;
    late File existing;

    setUp(() async {
      final dbPath = p.join(tmp.path, 'library.db');
      thumbsDir = p.join(tmp.path, 'thumbs');
      Directory(thumbsDir).createSync();
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      upsertFiles(db, [
        {'id': 'v1', 'name': 'Reel.mp4', 'rel_path': 'Reel.mp4'},
      ]);
      db.close();
      bridge = FakeHostPlatformBridge();
      svc = DriveLibraryServiceImpl(
        dbPath: dbPath,
        thumbsDirPath: thumbsDir,
        mountDirPath: p.join(tmp.path, 'mount'),
        hostBridge: bridge,
      );
      await svc.initialize();
      existing = File(p.join(thumbsDir, 'v1.jpg'))
        ..writeAsBytesSync(<int>[0xFF, 0xD8, 0xFF, 1]);
    });
    tearDown(() => svc.dispose());

    List<String> leftovers() => [
      for (final e in Directory(thumbsDir).listSync())
        if (p.basename(e.path) != 'v1.jpg') p.basename(e.path),
    ];

    test('an unscorable image keeps the current thumbnail', () async {
      final src = File(p.join(tmp.path, 'broken.jpg'))
        ..writeAsBytesSync(<int>[0xFF, 0xD8, 0xFF, 9, 9]);
      bridge.onScoreThumbnail = (_) => null;
      expect(
        await svc.setCustomThumbnail('v1', sourceImagePath: src.path),
        isNull,
      );
      // Scored before the rename, under a name ImageIO reads as a JPEG.
      expect(
        bridge.scoredThumbnailPaths.single,
        allOf(endsWith('.jpg'), isNot(existing.path)),
      );
      expect(existing.readAsBytesSync(), [0xFF, 0xD8, 0xFF, 1]);
      expect(leftovers(), isEmpty);
    });

    test('non-JPEG bytes never land in <id>.jpg', () async {
      final png = File(p.join(tmp.path, 'frame.png'))
        ..writeAsBytesSync(<int>[0x89, 0x50, 0x4E, 0x47]);
      expect(
        await svc.setCustomThumbnail('v1', sourceImagePath: png.path),
        isNull,
      );
      expect(existing.readAsBytesSync(), [0xFF, 0xD8, 0xFF, 1]);
      expect(bridge.scoredThumbnailPaths, isEmpty);
      expect(leftovers(), isEmpty);
    });
  });

  test('BUG-08 the hash worker isolate yields the known digests', () async {
    final dbPath = p.join(tmp.path, 'hash.db');
    final db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': 'root'});
    upsertFiles(db, [
      {
        'id': 'h1',
        'name': 'abc.bin',
        'rel_path': 'abc.bin',
        'size': 3,
        'modified_time': '2026-01-01T00:00:00Z',
      },
    ]);
    final fake = FakeDrive()
      ..items['h1'] = FakeItem(name: 'abc.bin', content: 'abc'.codeUnits);
    final svc = DriveLibraryServiceImpl(
      dbPath: dbPath,
      thumbsDirPath: p.join(tmp.path, 'thumbs'),
      mountDirPath: p.join(tmp.path, 'mount'),
      driveApiClient: DriveApiClient(
        tokens: fake.tokens(tmp),
        gate: DriveRateGate(),
        client: fake.client,
      ),
    );
    await svc.initialize();
    final centre = TaskCentre(runners: svc.createPhase7Runners());
    svc.taskCentre = centre;
    addTearDown(() async {
      centre.dispose();
      await svc.dispose();
      db.close();
    });

    final task = await svc.queueDuplicateHashVerification(['h1']);
    for (var i = 0; i < 1000 && !task.state.isTerminal; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(task.state, TaskState.done);
    final row = db.select('SELECT value FROM meta WHERE key = ?', [
      '${localHashMetaPrefix}h1',
    ]).single;
    final hashes = jsonDecode(row['value'] as String) as Map<String, Object?>;
    expect(hashes['md5'], '900150983cd24fb0d6963f7d28e17f72');
    expect(
      hashes['sha256'],
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  for (final entry in <String, void Function(SendPort)>{
    'exit before startup': _exitingHashWorker,
    'crash while hashing': _crashingHashWorker,
    'exit while hashing': _exitingStartedHashWorker,
  }.entries) {
    test('hash worker ${entry.key} makes the task retry promptly', () async {
      final dbPath = p.join(tmp.path, 'worker.db');
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      upsertFiles(db, [
        {
          'id': 'h1',
          'name': 'abc.bin',
          'rel_path': 'abc.bin',
          'size': 3,
          'modified_time': '2026-01-01T00:00:00Z',
        },
      ]);
      final fake = FakeDrive()
        ..items['h1'] = FakeItem(name: 'abc.bin', content: 'abc'.codeUnits);
      final runner = ContentHashRunner(
        dbPath: dbPath,
        mountDir: () => tmp.path,
        driveClient: () => DriveApiClient(
          tokens: fake.tokens(tmp),
          gate: DriveRateGate(),
          client: fake.client,
        ),
        hashWorkerEntry: entry.value,
      );
      final centre = TaskCentre(runners: [runner]);
      addTearDown(() {
        centre.dispose();
        runner.close();
        db.close();
      });
      final task = enqueueContentHashVerification(centre, ['h1']);
      await Future<void>(() async {
        while (task.state != TaskState.retrying && !task.state.isTerminal) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }).timeout(const Duration(seconds: 3));
      expect(task.state, TaskState.retrying);
      expect(task.error, contains('Hash worker'));
    });
  }

  test('Reset to defaults keeps the Drive identity on disk', () async {
    final ctl = MacosMountController(homeDir: tmp.path);
    final saved = RcloneBackendSettings.defaults(homeDir: tmp.path).copyWith(
      remoteName: 'work',
      rcloneConfigPath: p.join(tmp.path, 'work.conf'),
      bwLimit: '9M',
    );
    File(ctl.settingsFilePath)
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(saved.toJson()));

    final reset = await ctl.resetSettingsToDefaults();
    final loaded = await ctl.loadSettings();
    final defaults = RcloneBackendSettings.defaults(homeDir: tmp.path);
    for (final s in [reset, loaded]) {
      expect(s.remoteName, 'work');
      expect(s.rcloneConfigPath, p.join(tmp.path, 'work.conf'));
      expect(s.bwLimit, defaults.bwLimit);
    }
  });

  group('BUG-08 batched subfolder counts', () {
    late LibraryDatabase lib;

    setUp(() {
      final dbPath = p.join(tmp.path, 'library.db');
      final db = openLibraryDatabase(dbPath);
      ensureLibrarySchema(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root')");
      db.execute('''
        INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, modified_time, trashed) VALUES
        ('docs', 'Docs', 'root', 'Docs', 1, '2026-01-01T00:00:00Z', 0),
        ('gone', 'Gone', 'root', 'Gone', 1, '2026-01-01T00:00:00Z', 1)
      ''');
      // 'lost' and 'lost_t' have no folders row: only rel_path ties them in.
      db.execute('''
        INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, modified_time, trashed) VALUES
        ('direct', 'a.mp4', 'docs', 'Docs/a.mp4', 1, 'video/mp4', '2026-01-02T00:00:00Z', 0),
        ('orphan', 'b.mp4', 'lost', 'Docs/Lost/b.mp4', 1, 'video/mp4', '2026-01-03T00:00:00Z', 0),
        ('t_direct', 'c.mp4', 'gone', 'Gone/c.mp4', 1, 'video/mp4', '2026-01-02T00:00:00Z', 1),
        ('t_orphan', 'd.mp4', 'lost_t', 'Gone/Lost/d.mp4', 1, 'video/mp4', '2026-01-03T00:00:00Z', 1)
      ''');
      db.execute(
        "INSERT INTO file_local(file_id, thumb_status) VALUES ('orphan', 'ok')",
      );
      db.close();
      lib = LibraryDatabase(
        dbPath: dbPath,
        thumbsDirPath: p.join(tmp.path, 'thumbs'),
      )..initialize();
    });
    tearDown(() => lib.close());

    test('count files reached by parent or by rel_path, as before', () {
      final home = lib.queryFiles(const FileQuery());
      final docs = home.subfolders.single;
      expect(docs.videoCount, 2);
      expect(docs.previewVideoIds, ['orphan']);

      final trash = lib.queryFiles(const FileQuery(scope: LibraryScope.trash));
      expect(trash.subfolders.single.videoCount, 2);
    });
  });
}
