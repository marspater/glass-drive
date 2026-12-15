import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'fake_drive.dart';

const _folderMime = 'application/vnd.google-apps.folder';

/// Never waits unless [hold] is set; then every acquire waits for it.
class HoldGate extends DriveRateGate {
  Completer<void>? hold;
  @override
  Future<void> acquire({bool write = false}) async {
    await hold?.future;
  }
}

class FakeRc extends RcloneRcClient {
  FakeRc() : super('/nonexistent/rc.sock');
  final calls = <String>[];
  var fail = false;

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> params = const {},
    Duration? timeout,
  ]) async {
    calls.add('$method ${jsonEncode(params)}');
    if (fail) throw RcException(500, 'boom');
    return {};
  }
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

void main() {
  late Directory tmp;
  late FakeDrive drive;
  late HoldGate gate;
  late DriveApiClient api;
  late Database db;
  late OperationJournal j;
  late FakeRc rc;
  late TaskCentre centre;
  late FileOperationsService svc;
  late DateTime now;
  late List<_ManualTimer> timers;
  late List<String> messages;
  late int indexChanges, kicks;
  late Set<TaskRecord> seen;
  var built = false;
  var disposedInTest = false;

  Timer timer(Duration d, void Function() cb) {
    final t = _ManualTimer(now.add(d), cb);
    timers.add(t);
    return t;
  }

  /// Moves the clock and fires due timers (the centre's retry wake-ups).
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
    if (built) svc.dispose();
    built = true;
    centre.dispose();
    final runner = FileOpRunner();
    centre = TaskCentre(runners: [runner], now: () => now, timer: timer)
      ..addListener(() => seen.addAll(centre.live));
    svc = FileOperationsService(
      db: db,
      journal: j,
      drive: api,
      tasks: centre,
      runner: runner,
      rc: rc,
      onIndexChanged: () => indexChanges++,
      kickSync: () async {
        kicks++;
        return true;
      },
      onMessage: messages.add,
      timer: timer,
    );
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_fileops_');
    now = DateTime(2026, 3, 2);
    timers = [];
    messages = [];
    indexChanges = 0;
    kicks = 0;
    seen = {};
    built = false;
    disposedInTest = false;
    drive = FakeDrive()
      ..items['p1'] = FakeItem(name: 'P1', mimeType: _folderMime)
      ..items['p2'] = FakeItem(name: 'P2', mimeType: _folderMime)
      ..items['sub'] = FakeItem(
        name: 'Sub',
        mimeType: _folderMime,
        parents: ['p1'],
      )
      ..items['a'] = FakeItem(name: 'a.mp4', parents: ['p1'])
      ..items['b'] = FakeItem(name: 'b.mp4', parents: ['p1']);
    gate = HoldGate();
    api = DriveApiClient(
      tokens: drive.tokens(tmp),
      gate: gate,
      client: drive.client,
    );
    db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': 'root', 'last_full_sync': '123'});
    upsertFolders(
      db,
      [
        {'id': 'p1', 'name': 'P1', 'parent_id': 'root', 'rel_path': 'P1'},
        {'id': 'p2', 'name': 'P2', 'parent_id': 'root', 'rel_path': 'P2'},
        {'id': 'sub', 'name': 'Sub', 'parent_id': 'p1', 'rel_path': 'P1/Sub'},
      ].map((f) => {...f, 'in_my_drive': 1}),
    );
    upsertFiles(db, [
      for (final (id, name) in [('a', 'a.mp4'), ('b', 'b.mp4')])
        {
          'id': id,
          'name': name,
          'parent_id': 'p1',
          'rel_path': 'P1/$name',
          'in_my_drive': 1,
          'mime_type': 'video/mp4',
        },
    ]);
    j = OperationJournal(db);
    rc = FakeRc();
    centre = TaskCentre(runners: const []);
    build();
  });

  tearDown(() {
    // Nothing is ever deleted on Drive: only trash.
    expect(drive.log.where((r) => r.method == 'DELETE'), isEmpty);
    if (!disposedInTest) svc.dispose();
    centre.dispose();
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Map<String, Object?> file(String id) => Map.of(
    db.select(
      'SELECT name, parent_id, trashed, starred FROM files WHERE id = ?',
      [id],
    ).single,
  );
  Map<String, Object?> folder(String id) => Map.of(
    db.select(
      'SELECT name, parent_id, trashed, rel_path FROM folders WHERE id = ?',
      [id],
    ).single,
  );
  int ops() => j.maxId();
  String meta(String k) =>
      db.select('SELECT value FROM meta WHERE key = ?', [k]).single['value']
          as String;
  List<String?> patchedNames() => [
    for (final r in drive.log)
      if (r.method == 'PATCH')
        (jsonDecode(r.body) as Map<String, dynamic>)['name'] as String?,
  ];
  void addFile(String id, String name, String parent) {
    drive.items[id] = FakeItem(name: name, parents: [parent]);
    upsertFiles(db, [
      {'id': id, 'name': name, 'parent_id': parent, 'in_my_drive': 1},
    ]);
  }

  final asked = <NameConflict>[];
  ConflictResolver answer(ConflictAction a, {bool all = false}) => (c) async {
    asked.add(c);
    return ConflictResolution(action: a, applyToAll: all);
  };
  setUp(asked.clear);

  group('rename', () {
    test(
      'applies locally at once, lands on Drive, refreshes and kicks',
      () async {
        final r = await svc.rename('a', 'z.mp4');
        expect(file('a')['name'], 'z.mp4');
        expect(svc.pendingIds, contains('a'));
        expect(indexChanges, greaterThan(0));
        expect(await r.settled, isTrue);
        await pumpEventQueue();
        expect(drive.items['a']!.name, 'z.mp4');
        expect(svc.pendingIds, isEmpty);
        expect(rc.calls, ['vfs/refresh {"dir":"P1","recursive":"false"}']);
        expect(kicks, 1);
        expect(svc.undoLabel, 'Rename');
      },
    );

    test(
      'a taken name (any case) is refused inline; a case change is not',
      () async {
        await expectLater(
          svc.rename('a', 'B.MP4'),
          throwsA(isA<FileOpException>()),
        );
        expect(ops(), 0);
        expect(await (await svc.rename('a', 'A.mp4')).settled, isTrue);
        expect(drive.items['a']!.name, 'A.mp4');
      },
    );

    test(
      'renameAll: swapping names is one batch; a doubled name is refused',
      () async {
        await expectLater(
          svc.renameAll({'a': 'x.mp4', 'b': 'X.mp4'}),
          throwsA(isA<FileOpException>()),
        );
        final r = await svc.renameAll({'a': 'b.mp4', 'b': 'a.mp4'});
        expect(r.applied, 2);
        expect(await r.settled, isTrue);
        expect(drive.items['a']!.name, 'b.mp4');
        expect(drive.items['b']!.name, 'a.mp4');
        await svc.undo();
        await until(() => svc.pendingIds.isEmpty);
        expect(drive.items['a']!.name, 'a.mp4');
        expect(drive.items['b']!.name, 'b.mp4');
      },
    );

    test('a non-undoable trash leaves the Undo stack alone', () async {
      final rename = await svc.renameAll({'a': 'x.mp4'});
      expect(await rename.settled, isTrue);
      final replaced = await svc.trash(['b'], undoable: false);
      expect(await replaced.settled, isTrue);
      expect(drive.items['b']!.trashed, isTrue);
      expect(svc.latestUndoBatchId, rename.batchId);
    });

    test('bulk undo refuses to unwind a newer unrelated batch', () async {
      final rename = await svc.renameAll({'a': 'x.mp4', 'b': 'y.mp4'});
      expect(await rename.settled, isTrue);
      final trash = await svc.trash(['a']);
      expect(await trash.settled, isTrue);
      expect(await svc.undoBatchIfLatest(rename.batchId!), isFalse);
      expect(drive.items['a']!.trashed, isTrue);
      expect(drive.items['a']!.name, 'x.mp4');
      expect(await svc.undoBatchIfLatest(trash.batchId!), isTrue);
      expect(drive.items['a']!.trashed, isFalse);
      expect(await svc.undoBatchIfLatest(rename.batchId!), isTrue);
      expect(drive.items['a']!.name, 'a.mp4');
      expect(drive.items['b']!.name, 'b.mp4');
    });

    test('sibling preview includes hidden files and folders by ID', () {
      expect(siblingNamesIn(db, {'a'})['p1'], containsAll(['b.mp4', 'Sub']));
      expect(siblingNamesIn(db, {'a'})['p1'], isNot(contains('a.mp4')));
      expect(siblingNamesIn(db, {'a', 'b'})['p1'], contains('Sub'));
    });

    test('renaming a folder forgets its old mount path', () async {
      expect(await (await svc.rename('p1', 'Q1')).settled, isTrue);
      await pumpEventQueue();
      expect(folder('p1')['name'], 'Q1');
      expect(rc.calls, [
        'vfs/forget {"dir":"P1"}',
        'vfs/refresh {"dir":"","recursive":"false"}',
      ]);
    });
  });

  group('move', () {
    test('refreshes old and new parents; rc errors are ignored', () async {
      rc.fail = true;
      final r = await svc.move(['a'], 'p2');
      expect(file('a')['parent_id'], 'p2');
      expect(await r.settled, isTrue);
      await pumpEventQueue();
      expect(drive.items['a']!.parents, ['p2']);
      expect(rc.calls, [
        'vfs/refresh {"dir":"P1","dir2":"P2","recursive":"false"}',
      ]);
      expect(kicks, 1);
    });

    test(
      'validation: own subtree, missing destination, already there',
      () async {
        for (final (ids, dest) in [
          (['p1'], 'sub'),
          (['p1'], 'p1'),
          (['a'], 'nope'),
        ]) {
          await expectLater(
            svc.move(ids, dest),
            throwsA(isA<FileOpException>()),
          );
        }
        final r = await svc.move(['a'], 'p1');
        expect((r.batchId, r.applied, r.skipped), (null, 0, 1));
        // The root is not a folders row but is a valid destination.
        expect(await (await svc.move(['sub'], 'root')).settled, isTrue);
        expect(drive.items['sub']!.parents, ['root']);
        expect(ops(), 1);
      },
    );

    test('keep both renames with a free name, then moves', () async {
      addFile('x', 'A.MP4', 'p2');
      final r = await svc.move(
        ['a'],
        'p2',
        onConflict: answer(ConflictAction.keepBoth),
      );
      expect(asked.single.existingId, 'x');
      expect(asked.single.existingIsFolder, isFalse);
      expect(await r.settled, isTrue);
      expect(drive.items['a']!.name, 'a (2).mp4');
      expect(drive.items['a']!.parents, ['p2']);
      expect(drive.items['x']!.name, 'A.MP4');
    });

    test('replace trashes the existing item, never deletes it', () async {
      addFile('x', 'a.mp4', 'p2');
      final r = await svc.move(
        ['a'],
        'p2',
        onConflict: answer(ConflictAction.replace),
      );
      expect(await r.settled, isTrue);
      expect(drive.items['x']!.trashed, isTrue);
      expect(file('x')['trashed'], 1);
      expect(drive.items['a']!.parents, ['p2']);
    });

    test('replace puts the existing item back when the move fails', () async {
      addFile('x', 'a.mp4', 'p2');
      drive.items.remove('a');
      final r = await svc.move(
        ['a'],
        'p2',
        onConflict: answer(ConflictAction.replace),
      );
      expect(await r.settled, isFalse);
      await until(() => drive.items['x']!.trashed == false);
      expect(file('x')['trashed'], 0);
    });

    test('replace restores on Drive a trash whose replies were lost', () async {
      addFile('x', 'a.mp4', 'p2');
      drive.loseReplies = maxTaskAttempts;
      final r = await svc.move(
        ['a'],
        'p2',
        onConflict: answer(ConflictAction.replace),
      );
      for (var i = 0; i < maxTaskAttempts - 1; i++) {
        await until(() => timers.any((t) => t.active));
        await advance(const Duration(minutes: 10));
      }
      expect(await r.settled, isFalse);
      await until(() => drive.items['x']!.trashed == false);
      expect(file('x')['trashed'], 0);
      expect(drive.items['a']!.parents, ['p1']);
    });

    test(
      'replace does not move when the existing item cannot be trashed',
      () async {
        addFile('x', 'a.mp4', 'p2');
        drive.failNext(403, reason: 'insufficientFilePermissions');
        final r = await svc.move(
          ['a'],
          'p2',
          onConflict: answer(ConflictAction.replace),
        );
        expect(await r.settled, isFalse);
        expect(drive.items['x']!.trashed, isFalse);
        expect(drive.items['a']!.parents, isNot(contains('p2')));
      },
    );

    test('skip, apply to all, and cancel', () async {
      addFile('x', 'a.mp4', 'p2');
      addFile('y', 'b.mp4', 'p2');
      final skipped = await svc.move(
        ['a', 'b'],
        'p2',
        onConflict: answer(ConflictAction.skip, all: true),
      );
      expect(asked, hasLength(1));
      expect(asked.single.remaining, 1);
      expect((skipped.applied, skipped.skipped), (0, 2));
      expect(ops(), 0);

      final cancelled = await svc.move(
        ['a'],
        'p2',
        onConflict: (_) async => null,
      );
      expect((cancelled.batchId, cancelled.applied), (null, 0));
      expect(ops(), 0);
      expect(file('a')['parent_id'], 'p1');
    });

    test('names claimed earlier in the batch conflict too', () async {
      addFile('c', 'A.mp4', 'sub');
      final r = await svc.move(
        ['a', 'c'],
        'p2',
        onConflict: answer(ConflictAction.keepBoth),
      );
      expect(asked.single.existingId, 'a');
      expect(await r.settled, isTrue);
      expect(drive.items['c']!.name, 'A (2).mp4');
      expect(drive.items['a']!.name, 'a.mp4');
    });
  });

  group('copy and new folder', () {
    test('copy in place is "Copy of X"; folders are refused', () async {
      await expectLater(svc.copy(['p1']), throwsA(isA<FileOpException>()));
      final r = await svc.copy(['a']);
      final id = r.newIds.single;
      expect(file(id)['name'], 'Copy of a.mp4');
      expect(await r.settled, isTrue);
      expect(drive.items[id]!.name, 'Copy of a.mp4');
      expect(drive.items[id]!.parents, ['p1']);
    });

    test('copy into another folder asks on a conflict', () async {
      addFile('x', 'a.mp4', 'p2');
      final r = await svc.copy(
        ['a'],
        destFolderId: 'p2',
        onConflict: answer(ConflictAction.keepBoth),
      );
      expect(asked, hasLength(1));
      expect(await r.settled, isTrue);
      expect(drive.items[r.newIds.single]!.name, 'a (2).mp4');
      expect(drive.items[r.newIds.single]!.parents, ['p2']);
    });

    test(
      'new folder takes a free name; undo of copy and folder is trash',
      () async {
        upsertFolders(db, [
          {'id': 'u', 'name': 'untitled folder', 'parent_id': 'p2'},
        ]);
        final f = await svc.newFolder('p2');
        final fid = f.newIds.single;
        expect(folder(fid)['name'], 'untitled folder (2)');
        expect(folder(fid)['rel_path'], 'P2/untitled folder (2)');
        expect(await f.settled, isTrue);
        expect(drive.items[fid]!.mimeType, _folderMime);
        expect(svc.undoLabel, 'New Folder');

        final c = await svc.copy(['a']);
        expect(await c.settled, isTrue);
        await svc.undo();
        await until(() => svc.pendingIds.isEmpty);
        expect(drive.items[c.newIds.single]!.trashed, isTrue);
        expect(svc.undoLabel, 'New Folder');
        await svc.undo();
        await until(() => svc.pendingIds.isEmpty);
        expect(drive.items[fid]!.trashed, isTrue);
        expect(folder(fid)['trashed'], 1);
        expect(svc.canUndo, isFalse);
        expect(svc.redoLabel, 'New Folder');
      },
    );
  });

  group('overlapping operations', () {
    test('two New Folders at once get different names', () async {
      final a = svc.newFolder('p2');
      final b = svc.newFolder('p2');
      final names = {
        for (final r in [await a, await b]) folder(r.newIds.single)['name'],
      };
      expect(names, {'untitled folder', 'untitled folder (2)'});
    });

    test('two renames to the same free name at once: one is refused', () async {
      final a = svc.rename('a', 'z.mp4');
      final b = svc.rename('b', 'Z.MP4');
      await a;
      await expectLater(b, throwsA(isA<FileOpException>()));
      // The lock is released after a refusal.
      expect(await (await svc.rename('b', 'y.mp4')).settled, isTrue);
    });

    test('a conflict counts the conflicts left, not the items left', () async {
      addFile('x', 'a.mp4', 'p2');
      addFile('c', 'c.mp4', 'sub');
      await svc.move(
        ['a', 'b', 'c'],
        'p2',
        onConflict: answer(ConflictAction.keepBoth),
      );
      expect(asked.single.remaining, 0);
    });
  });

  group('trash and restore', () {
    test('a folder trash or restore forces the next sync to be full', () async {
      expect(await (await svc.trash(['a'])).settled, isTrue);
      expect(meta('last_full_sync'), '123');
      expect(svc.undoLabel, 'Move to Trash');
      expect(await (await svc.trash(['p2'])).settled, isTrue);
      expect(meta('last_full_sync'), '0');
      upsertMeta(db, {'last_full_sync': '456'});
      expect(await (await svc.restore(['p2'])).settled, isTrue);
      expect(meta('last_full_sync'), '0');
      expect(drive.items['p2']!.trashed, isFalse);
      final again = await svc.restore(['p2']);
      expect((again.batchId, again.skipped), (null, 1));
    });

    test('evenIfLive restores on Drive what the index shows as live', () async {
      // A trash that reached Drive but did not settle here.
      drive.items['a']!.trashed = true;
      expect(file('a')['trashed'], 0);
      final op = await svc.restore(['a'], undoable: false, evenIfLive: true);
      expect(await op.settled, isTrue);
      expect(drive.items['a']!.trashed, isFalse);
      expect(file('a')['trashed'], 0);
    });

    test('star skips files already starred', () async {
      expect(await (await svc.star(['a'], true)).settled, isTrue);
      expect(drive.items['a']!.starred, isTrue);
      final r = await svc.star(['a', 'b'], true);
      expect((r.applied, r.skipped), (1, 1));
      expect(svc.undoLabel, 'Star');
    });
  });

  group('ordering and failures', () {
    test('a batch on the same file waits for the unsettled one', () async {
      drive.failNext(500);
      final first = await svc.rename('a', 'one.mp4');
      await until(() => centre.live.single.state == TaskState.retrying);
      expect(centre.live.single.state, TaskState.retrying);
      expect(svc.pendingIds, {'a'});

      final second = svc.rename('a', 'two.mp4');
      final other = await svc.rename('b', 'free.mp4'); // other file: no wait
      await pumpEventQueue();
      expect(ops(), 2); // the second rename of `a` is not recorded yet
      expect(file('a')['name'], 'one.mp4');

      await advance(const Duration(minutes: 10));
      expect(await first.settled, isTrue);
      expect(await (await second).settled, isTrue);
      expect(await other.settled, isTrue);
      final names = patchedNames();
      expect(names.lastIndexOf('one.mp4'), lessThan(names.indexOf('two.mp4')));
      expect(drive.items['a']!.name, 'two.mp4');

      await svc.undo();
      await until(() => svc.pendingIds.isEmpty);
      expect(drive.items['a']!.name, 'one.mp4');
    });

    test('exhausted retries revert every remaining op', () async {
      drive.failNext(500, times: maxTaskAttempts);
      final r = await svc.trash(['a', 'b']);
      expect(file('a')['trashed'], 1);
      for (var i = 0; i < maxTaskAttempts - 1; i++) {
        await until(() => timers.any((t) => t.active));
        await advance(const Duration(minutes: 10));
      }
      expect(await r.settled, isFalse);
      expect(file('a')['trashed'], 0);
      expect(file('b')['trashed'], 0);
      expect(drive.items['b']!.trashed, isFalse);
      expect(centre.live.single.state, TaskState.failed);
      expect(messages.single, contains('a.mp4'));
      expect(svc.pendingIds, isEmpty);
    });

    test('a refused op reverts, and later ops on that file too', () async {
      addFile('x', 'a.mp4', 'p2');
      drive.failNext(403, reason: 'insufficientFilePermissions');
      final r = await svc.move(
        ['a'],
        'p2',
        onConflict: answer(ConflictAction.keepBoth),
      );
      expect(await r.settled, isFalse);
      expect(file('a'), containsPair('name', 'a.mp4'));
      expect(file('a'), containsPair('parent_id', 'p1'));
      expect(drive.items['a']!.parents, ['p1']);
      expect(messages.single, contains('“a.mp4”'));
    });

    test('cancel while backing off reverts', () async {
      drive.failNext(500);
      final r = await svc.trash(['a']);
      await until(() => centre.live.single.state == TaskState.retrying);
      final t = centre.live.single;
      expect(t.state, TaskState.retrying);
      centre.cancel(t.id);
      expect(await r.settled, isFalse);
      expect(file('a')['trashed'], 0);
      expect(drive.items['a']!.trashed, isFalse);
    });

    test(
      'cancel while running keeps what landed and reverts the rest',
      () async {
        gate.hold = Completer();
        final r = await svc.trash(['a', 'b']);
        await pumpEventQueue();
        final t = centre.live.single;
        expect(t.state, TaskState.running);
        centre.cancel(t.id);
        gate.hold!.complete();
        gate.hold = null;
        expect(await r.settled, isFalse);
        expect(drive.items['a']!.trashed, isTrue);
        expect(file('a')['trashed'], 1);
        expect(drive.items['b']!.trashed, isFalse);
        expect(file('b')['trashed'], 0);
      },
    );

    test('pause while running keeps the ops; resume finishes them', () async {
      gate.hold = Completer();
      final r = await svc.trash(['a', 'b']);
      await pumpEventQueue();
      final t = centre.live.single;
      centre.pause(t.id);
      gate.hold!.complete();
      gate.hold = null;
      await until(() => t.state == TaskState.paused);
      expect(t.state, TaskState.paused);
      expect(file('b')['trashed'], 1);
      centre.resume(t.id);
      expect(await r.settled, isTrue);
      expect(drive.items['b']!.trashed, isTrue);
    });
  });

  group('undo and redo', () {
    test('chains, labels, and a new batch clears redo', () async {
      expect(await (await svc.rename('a', 'x.mp4')).settled, isTrue);
      await svc.undo();
      await until(() => svc.pendingIds.isEmpty);
      expect(drive.items['a']!.name, 'a.mp4');
      expect(
        (svc.canUndo, svc.canRedo, svc.redoLabel),
        (false, true, 'Rename'),
      );

      await svc.redo();
      await until(() => svc.pendingIds.isEmpty);
      expect(drive.items['a']!.name, 'x.mp4');
      expect(file('a')['name'], 'x.mp4');
      expect(svc.undoLabel, 'Rename');

      await svc.undo();
      await until(() => svc.pendingIds.isEmpty);
      expect(drive.items['a']!.name, 'a.mp4');

      expect(await (await svc.trash(['b'])).settled, isTrue);
      expect(svc.canRedo, isFalse);
      expect(svc.undoLabel, 'Move to Trash');
    });
  });

  group('launch recovery', () {
    test(
      'holds ids, then re-runs requeued and replayed ops by batch',
      () async {
        final [rename, move] = j.recordBatch('old', [
          (
            kind: OpKind.rename,
            fileId: 'a',
            before: {'name': 'a.mp4'},
            after: {'name': 'r.mp4'},
          ),
          (
            kind: OpKind.move,
            fileId: 'b',
            before: {'parent_id': 'p1'},
            after: {'parent_id': 'p2'},
          ),
        ]);
        j.applyLocal(rename); // replay; the move stays pending: requeue
        upsertFiles(db, [
          {'id': 'zz', 'name': 'zz.mp4', 'parent_id': 'p1'},
        ]);
        j.record(
          OpKind.trash,
          'zz',
          before: {'trashed': 0},
          after: {'trashed': 1},
          batchId: 'gone',
        );
        final star = j.record(
          OpKind.star,
          'sub',
          before: {'starred': 0},
          after: {'starred': 1},
          batchId: 'two',
        );
        // A folder trash that reached Drive before the crash.
        final folderTrash = j.record(
          OpKind.trash,
          'p2',
          before: {'trashed': 0},
          after: {'trashed': 1},
          batchId: 'folder',
        );
        j.applyLocal(folderTrash);
        drive.items['p2']!.trashed = true;
        build();
        expect(svc.pendingIds, containsAll(['a', 'b', 'zz']));

        final waiting = svc.rename('a', 'new.mp4');
        await pumpEventQueue();
        expect(ops(), 5); // held until recovery settles batch `old`

        await svc.recoverAtLaunch();
        final byBatch = {
          for (final t in seen)
            if (t.kind == 'op') t.args['batchId']: t.args['ids'],
        };
        expect(byBatch, {
          'old': [rename, move],
          'two': [star],
        });
        expect(meta('last_full_sync'), '0');
        expect(messages.single, contains('1 change'));

        expect(await (await waiting).settled, isTrue);
        expect(drive.items['b']!.parents, ['p2']);
        expect(drive.items['a']!.name, 'new.mp4');
        final names = patchedNames();
        expect(names.indexOf('r.mp4'), lessThan(names.indexOf('new.mp4')));
      },
    );

    test('an offline probe backs off and retries', () async {
      j.record(
        OpKind.star,
        'a',
        before: {'starred': 0},
        after: {'starred': 1},
        batchId: 'old',
      );
      build();
      drive.failNext(0, times: 2); // both read attempts
      await svc.recoverAtLaunch();
      expect(svc.pendingIds, {'a'});
      expect(timers.where((t) => t.active).map((t) => t.due), [
        now.add(const Duration(seconds: 30)),
      ]);
      await advance(const Duration(seconds: 30));
      await until(() => svc.pendingIds.isEmpty);
      expect(drive.items['a']!.starred, isTrue);
      await svc.recoverAtLaunch(); // already done: no new probe
      expect(drive.log.where((r) => r.method == 'GET'), hasLength(3));
    });

    test('move replace recovers completed trash op and restores item if placement fails after restart', () async {
      // Batch where Op 1 (trash existing 'a' replacedBy 'b') finished before
      // crash, while Op 2 (move 'b' into p2) was still pending.
      final [trashId, moveId] = j.recordBatch('rep_batch', [
        (
          kind: OpKind.trash,
          fileId: 'a',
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
      drive.items['a']!.trashed = true;
      // 'b' disappeared on Drive before restart, so recovery fails Op 2 as gone.
      drive.items.remove('b');
      expect(moveId, greaterThan(trashId));

      build();
      await svc.recoverAtLaunch();
      await until(() => drive.items['a']!.trashed == false);
      expect(drive.items['a']!.trashed, isFalse);
    });

    test(
      'replace rollback does not treat missing placement ops as landed',
      () async {
        // Op 1 (trash 'a' replacedBy 'nonexistent') is done, Op 2 is an
        // unrelated pending op in the same batch (no placement op for 'nonexistent').
        final [trashId, _] = j.recordBatch('orphan_rep', [
          (
            kind: OpKind.trash,
            fileId: 'a',
            before: const {'trashed': 0},
            after: const {'trashed': 1, 'replacedBy': 'nonexistent'},
          ),
          (
            kind: OpKind.star,
            fileId: 'b',
            before: const {'starred': 0},
            after: const {'starred': 1},
          ),
        ]);
        j.complete(trashId);
        drive.items['a']!.trashed = true;

        build();
        await svc.recoverAtLaunch();
        await until(() => drive.items['a']!.trashed == false);
        expect(drive.items['a']!.trashed, isFalse);
      },
    );
  });

  group('destination revalidation', () {
    test(
      'a destination trashed during the conflict prompt is not moved into',
      () async {
        addFile('x', 'a.mp4', 'p2');
        await expectLater(
          svc.move(
            ['a'],
            'p2',
            onConflict: (_) async {
              db.execute("UPDATE folders SET trashed = 1 WHERE id = 'p2'");
              return const ConflictResolution(action: ConflictAction.keepBoth);
            },
          ),
          throwsA(isA<FileOpException>()),
        );
        expect(ops(), 0);
        expect(file('a')['parent_id'], 'p1');
        expect(drive.items['a']!.parents, ['p1']);
      },
    );
  });

  group('dispose', () {
    test('a prompt answered after dispose settles without notifying', () async {
      addFile('x', 'a.mp4', 'p2');
      final held = Completer<ConflictResolution?>();
      final pending = svc.move(['a'], 'p2', onConflict: (_) => held.future);
      await pumpEventQueue();
      svc.dispose();
      disposedInTest = true;
      held.complete(const ConflictResolution(action: ConflictAction.keepBoth));
      expect(await pending, isA<OpResult>());
      await pumpEventQueue();
    });
  });
}
