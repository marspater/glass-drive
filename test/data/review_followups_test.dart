import 'dart:io';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/thumbnail_quality_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../ui/fakes.dart';
import 'fake_drive.dart';

const _folderMime = 'application/vnd.google-apps.folder';

class _OpenGate extends DriveRateGate {
  @override
  Future<void> acquire({bool write = false}) async {}
}

class _Ctx implements TaskContext {
  @override
  bool get isCancelled => false;
  @override
  void progress(double fraction) {}
  @override
  void saveResume(Map<String, Object?> resume) {}
}

void main() {
  test(
    'a hold is cut short when the task is promoted to a forced fix',
    () async {
      final tmp = Directory.systemTemp.createTempSync('gd_promote_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final runner = ThumbnailQualityRunner(
        dbPath: p.join(tmp.path, 'x.db'),
        thumbsDirPath: tmp.path,
        mountDir: () => tmp.path,
        hostBridge: FakeHostPlatformBridge(),
      );
      addTearDown(runner.close);
      runner.holdFor(const Duration(seconds: 5));
      final centre = TaskCentre(runners: [runner]);
      addTearDown(centre.dispose);
      final t = TaskRecord(
        kind: thumbQualityKind,
        key: thumbQualityKey('f'),
        cls: TaskClass.maintenance,
        args: {'fileId': ''},
        persistent: false,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );
      final sw = Stopwatch()..start();
      final done = runner.run(t, _Ctx());
      await Future<void>.delayed(const Duration(milliseconds: 150));
      t.args['force'] =
          true; // what enqueueThumbnailQuality does to a queued task
      await done;
      expect(sw.elapsedMilliseconds, lessThan(1000));
    },
  );

  group('move into a folder some selected items already sit in', () {
    late Directory tmp;
    late FakeDrive drive;
    late DriveApiClient api;
    late Database db;
    late OperationJournal j;
    late TaskCentre centre;
    late FileOperationsService svc;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('gd_mixed_move_');
      drive = FakeDrive()
        ..items['p'] = FakeItem(name: 'P', mimeType: _folderMime)
        ..items['q'] = FakeItem(name: 'Q', mimeType: _folderMime)
        ..items['a'] = FakeItem(name: 'a.mp4', parents: ['p'])
        ..items['b'] = FakeItem(name: 'b.mp4', parents: ['q']);
      api = DriveApiClient(
        tokens: drive.tokens(tmp),
        gate: _OpenGate(),
        client: MockClient((req) async {
          final copy = http.Request(req.method, req.url)
            ..headers.addAll(req.headers)
            ..bodyBytes = req.bodyBytes;
          return http.Response.fromStream(await drive.client.send(copy));
        }),
      );
      db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
      ensureLibrarySchema(db);
      upsertMeta(db, {'root_id': 'root'});
      upsertFolders(db, [
        for (final id in ['p', 'q'])
          {
            'id': id,
            'name': id.toUpperCase(),
            'parent_id': 'root',
            'rel_path': id.toUpperCase(),
            'in_my_drive': 1,
          },
      ]);
      upsertFiles(db, [
        {'id': 'a', 'name': 'a.mp4', 'parent_id': 'p', 'in_my_drive': 1},
        {'id': 'b', 'name': 'b.mp4', 'parent_id': 'q', 'in_my_drive': 1},
      ]);
      j = OperationJournal(db);
      final runner = FileOpRunner();
      centre = TaskCentre(runners: [runner]);
      svc = FileOperationsService(
        db: db,
        journal: j,
        drive: api,
        tasks: centre,
        runner: runner,
        onIndexChanged: () {},
        kickSync: () async => true,
      );
    });

    tearDown(() {
      svc.dispose();
      centre.dispose();
      api.close();
      db.close();
      tmp.deleteSync(recursive: true);
    });

    String? parentOf(String id) =>
        db.select('SELECT parent_id FROM files WHERE id = ?', [
              id,
            ]).single['parent_id']
            as String?;

    test('the one already there stays put, the rest move, nothing fails', () async {
      var conflicts = 0;
      // The app's own call: blocking, so a failed or cancelled batch is whole.
      final r = await svc.moveBatch(
        ['a', 'b'],
        'p',
        onBatchConflict: (_) async {
          conflicts++;
          return const ConflictBatchResolution();
        },
        nonBlocking: false,
      );
      expect(conflicts, 0);
      expect(r.applied, 1);
      expect(r.skipped, 1);
      expect(await r.settled, isTrue);
      expect(parentOf('a'), 'p');
      expect(parentOf('b'), 'p');
      expect(drive.items['b']!.parents, ['p']);
      expect(
        db.select("SELECT id FROM operations WHERE file_id = 'a'"),
        isEmpty,
      );
    });
  });
}
