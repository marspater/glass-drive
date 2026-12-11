import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'fake_drive.dart';

const _folderMime = 'application/vnd.google-apps.folder';

class _OpenGate extends DriveRateGate {
  @override
  Future<void> acquire({bool write = false}) async {}
}

class _ManualTimer implements Timer {
  _ManualTimer(this.due, this.callback);
  final DateTime due;
  final void Function() callback;
  var active = true;
  @override
  void cancel() => active = false;
  @override
  bool get isActive => active;
  @override
  int get tick => 0;
}

/// What Drive shows, for recovery run on the journal alone.
class _Probe implements DriveItemProbe {
  _Probe(this.items);
  final Map<String, DriveItemState> items;
  @override
  Future<DriveItemState?> get(String fileId) async => items[fileId];
}

void main() {
  late Directory tmp;
  late FakeDrive drive;
  late DriveApiClient api;
  late Database db;
  late OperationJournal j;
  late TaskCentre centre;
  late FileOperationsService svc;
  late DateTime now;
  late List<_ManualTimer> timers;
  late List<String> messages;
  // Each matching Drive request gets one 503 before FakeDrive sees it.
  late List<bool Function(http.Request)> blipOnce;

  Timer timer(Duration d, void Function() cb) {
    final t = _ManualTimer(now.add(d), cb);
    timers.add(t);
    return t;
  }

  Future<void> advance(Duration d) async {
    now = now.add(d);
    for (final t in timers.toList()) {
      if (t.active && !t.due.isAfter(now)) {
        t.active = false;
        t.callback();
      }
    }
    await pumpEventQueue();
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await pumpEventQueue();
    }
    expect(done(), isTrue);
  }

  void build() {
    final runner = FileOpRunner();
    centre = TaskCentre(runners: [runner], now: () => now, timer: timer);
    svc = FileOperationsService(
      db: db,
      journal: j,
      drive: api,
      tasks: centre,
      runner: runner,
      onIndexChanged: () {},
      kickSync: () async => true,
      onMessage: messages.add,
      timer: timer,
    );
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_fileops_audit_');
    now = DateTime(2026, 3, 2);
    timers = [];
    messages = [];
    blipOnce = [];
    drive = FakeDrive()
      ..items['p1'] = FakeItem(name: 'P1', mimeType: _folderMime)
      ..items['p2'] = FakeItem(name: 'P2', mimeType: _folderMime)
      ..items['a'] = FakeItem(name: 'a.mp4', parents: ['p1'])
      ..items['b'] = FakeItem(name: 'b.mp4', parents: ['p1']);
    final client = MockClient((req) async {
      final hit = blipOnce.indexWhere((f) => f(req));
      if (hit >= 0) {
        blipOnce.removeAt(hit);
        return http.Response(
          '{"error":{"code":503,"message":"busy","errors":[]}}',
          503,
          headers: {'content-type': 'application/json'},
        );
      }
      final copy = http.Request(req.method, req.url)
        ..headers.addAll(req.headers)
        ..bodyBytes = req.bodyBytes;
      return http.Response.fromStream(await drive.client.send(copy));
    });
    api = DriveApiClient(
      tokens: drive.tokens(tmp),
      gate: _OpenGate(),
      client: client,
    );
    db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': 'root'});
    upsertFolders(db, [
      for (final id in ['p1', 'p2'])
        {
          'id': id,
          'name': id.toUpperCase(),
          'parent_id': 'root',
          'rel_path': id.toUpperCase(),
          'in_my_drive': 1,
        },
    ]);
    upsertFiles(db, [
      for (final id in ['a', 'b'])
        {'id': id, 'name': '$id.mp4', 'parent_id': 'p1', 'in_my_drive': 1},
    ]);
    j = OperationJournal(db);
    build();
  });

  tearDown(() {
    // Nothing is ever deleted on Drive: only trash.
    expect(drive.log.where((r) => r.method == 'DELETE'), isEmpty);
    svc.dispose();
    centre.dispose();
    api.close();
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Map<String, Object?> file(String id) => Map.of(
    db.select('SELECT name, trashed FROM files WHERE id = ?', [id]).single,
  );
  int ops() => j.maxId();
  void addFile(String id, String name, String? parent) {
    drive.items[id] = FakeItem(name: name, parents: [?parent]);
    upsertFiles(db, [
      {'id': id, 'name': name, 'parent_id': parent, 'in_my_drive': 1},
    ]);
  }

  Future<ConflictResolution?> replace(NameConflict _) async =>
      const ConflictResolution(action: ConflictAction.replace);

  test('a Replace put-back that hits a blip is retried, as one op', () async {
    addFile('x', 'a.mp4', 'p2');
    drive.items.remove('a'); // the move is refused, so x must come back
    blipOnce.add(
      (r) => r.method == 'PATCH' && r.body.contains('"trashed":false'),
    );
    final r = await svc.move(['a'], 'p2', onConflict: replace);
    expect(await r.settled, isFalse);
    await until(() => timers.any((t) => t.active));
    await advance(const Duration(minutes: 10));
    await until(() => drive.items['x']!.trashed == false);
    await until(() => svc.pendingIds.isEmpty);
    expect(file('x')['trashed'], 0);
    expect(
      db
          .select("SELECT state FROM operations WHERE kind = 'restore'")
          .map((row) => row['state']),
      [OpState.done.db],
    );
    expect(messages, isNot(contains(contains('Check the Trash'))));
  });

  test('recovery replays a Replace put-back however old it is', () async {
    final id = j.record(
      OpKind.restore,
      'a',
      before: const {'trashed': 1},
      after: const {'trashed': 0, 'restoreOf': 1},
      batchId: 'put-back',
    );
    j.applyLocal(id);
    db.execute(
      'UPDATE operations SET created_at = created_at - ? WHERE id = ?',
      [const Duration(days: 2).inSeconds, id],
    );
    final report = await j.recover(
      _Probe({
        'a': const DriveItemState(
          name: 'a.mp4',
          parents: ['p1'],
          trashed: true,
          starred: false,
        ),
      }),
    );
    expect(report.replay, [id]);
    expect(j.get(id).state, OpState.appliedLocal);
  });

  test('a refused undo keeps its entry for the next Undo', () async {
    final r = await svc.rename('a', 'x.mp4');
    expect(await r.settled, isTrue);
    drive.failNext(403, reason: 'insufficientFilePermissions');
    expect(await svc.undoBatchIfLatest(r.batchId!), isFalse);
    expect(
      (svc.canUndo, svc.undoLabel, svc.latestUndoBatchId, svc.canRedo),
      (true, 'Rename', r.batchId, false),
    );
    expect(await svc.undoBatchIfLatest(r.batchId!), isTrue);
    expect(drive.items['a']!.name, 'a.mp4');
  });

  test(
    'Retry of a failed op task fails again, never reports it saved',
    () async {
      drive.failNext(500, times: maxTaskAttempts);
      final r = await svc.trash(['a']);
      for (var i = 0; i < maxTaskAttempts - 1; i++) {
        await until(() => timers.any((t) => t.active));
        await advance(const Duration(minutes: 10));
      }
      expect(await r.settled, isFalse);
      final t = centre.live.single;
      expect(t.state, TaskState.failed);
      centre.retry(t.id);
      await pumpEventQueue();
      expect(centre.live.single.state, TaskState.failed);
      expect(drive.items['a']!.trashed, isFalse);
    },
  );

  test('a move into a folder Drive does not have yet waits for it, '
      'without holding up other changes', () async {
    blipOnce.add((r) => r.method == 'POST' && r.url.path.endsWith('/files'));
    final f = await svc.newFolder('p2');
    final folderId = f.newIds.single;
    await until(() => centre.live.single.state == TaskState.retrying);

    final moving = svc.move(['a'], folderId);
    await pumpEventQueue();
    expect(ops(), 1); // not recorded until the folder is on Drive
    var renamed = false;
    unawaited(svc.rename('b', 'free.mp4').then((_) => renamed = true));
    await pumpEventQueue();
    expect(renamed, isTrue);

    await advance(const Duration(minutes: 10));
    expect(await (await moving).settled, isTrue);
    expect(drive.items['a']!.parents, [folderId]);
    final log = [for (final r in drive.log) '${r.method} ${r.url.path}'];
    expect(
      log.indexWhere((l) => l.startsWith('POST')),
      lessThan(
        log.indexWhere((l) => l.startsWith('PATCH') && l.endsWith('/a')),
      ),
    );
  });

  test(
    'a rename with no known parent ignores other parentless items',
    () async {
      addFile('s1', 'x.mp4', null);
      addFile('s2', 'y.mp4', null);
      final r = await svc.rename('s2', 'x.mp4');
      expect(await r.settled, isTrue);
      expect(drive.items['s2']!.name, 'x.mp4');
    },
  );

  test(
    'old settled ops of a held batch outlive recovery, so Replace puts back',
    () async {
      addFile('x', 'b.mp4', 'p2');
      final [trashId, moveId] = j.recordBatch('rep', [
        (
          kind: OpKind.trash,
          fileId: 'x',
          before: const {'trashed': 0},
          after: const {'trashed': 1, 'replacedBy': 'b'},
        ),
        (
          kind: OpKind.move,
          fileId: 'b',
          before: const {'parent_id': 'p1'},
          after: const {'parent_id': 'p2'},
        ),
      ]);
      j.complete(trashId);
      drive.items['x']!.trashed = true;
      drive.items.remove('b'); // recovery fails the move as gone
      final old =
          DateTime.now()
              .subtract(const Duration(days: 31))
              .millisecondsSinceEpoch ~/
          1000;
      db.execute(
        'UPDATE operations SET created_at = ?, finished_at = ? WHERE id = ?',
        [old, old, trashId],
      );
      db.execute('UPDATE operations SET created_at = ? WHERE id = ?', [
        old,
        moveId,
      ]);
      svc.dispose();
      centre.dispose();
      build();
      expect(svc.pendingIds, {'b'});
      await svc.recoverAtLaunch();
      await until(() => drive.items['x']!.trashed == false);
      await until(() => svc.pendingIds.isEmpty);
    },
  );

  test(
    'a nested folder whose reviewed rival was replaced is asked again',
    () async {
      void addFolder(String id, String name, String parent) {
        drive.items[id] = FakeItem(
          name: name,
          mimeType: _folderMime,
          parents: [parent],
        );
        upsertFolders(db, [
          {
            'id': id,
            'name': name,
            'parent_id': parent,
            'rel_path': id,
            'in_my_drive': 1,
          },
        ]);
      }

      addFolder('e', 'Photos', 'p2');
      addFolder('esub', 'Sub', 'e');
      addFolder('m1', 'Photos', 'p1');
      addFolder('m1sub', 'Sub', 'm1');
      addFolder('m2', 'Photos', 'root');
      addFolder('m2sub', 'Sub', 'm2');
      addFile('f', 'f.txt', 'm2sub');
      final reviews = <List<String>>[];
      final r = await svc.moveBatch(
        ['m1', 'm2'],
        'p2',
        onBatchConflict: (roots) async {
          final listed = <String>[];
          final answers = <String, ConflictResolution>{};
          void visit(List<NameConflict> conflicts) {
            for (final c in conflicts) {
              listed.add('${c.incomingId} vs ${c.existingId}');
              answers[c.id] = ConflictResolution(
                action: switch (c.incomingId) {
                  'm1sub' => ConflictAction.replace,
                  'm2sub' => ConflictAction.skip,
                  _ => ConflictAction.merge,
                },
              );
              visit(c.children);
            }
          }

          visit(roots);
          reviews.add(listed);
          return ConflictBatchResolution(perConflict: answers);
        },
      );
      expect(await r.settled, isTrue);
      // m1sub took esub's place, so m2sub's Skip was for a rival now gone.
      expect(reviews, [
        ['m1 vs e', 'm1sub vs esub', 'm2 vs e', 'm2sub vs esub'],
        ['m2sub vs m1sub'],
      ]);
      expect(drive.items['m2sub']!.trashed, isFalse);
      expect(drive.items['f']!.parents, ['m2sub']);
    },
  );
}
