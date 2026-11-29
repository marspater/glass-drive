import 'dart:io';

import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

class FakeProbe implements DriveItemProbe {
  final Map<String, DriveItemState> items = {};
  @override
  Future<DriveItemState?> get(String fileId) async => items[fileId];
}

DriveItemState remote({
  String name = 'a.mp4',
  List<String> parents = const ['p1'],
  bool trashed = false,
  bool starred = false,
}) => DriveItemState(
  name: name,
  parents: parents,
  trashed: trashed,
  starred: starred,
);

void main() {
  late Directory tmp;
  late String dbPath;
  late Database db;
  late OperationJournal j;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_journal_');
    dbPath = p.join(tmp.path, 'library.db');
    db = openLibraryDatabase(dbPath);
    ensureLibrarySchema(db);
    upsertFiles(db, [
      {'id': 'a', 'name': 'a.mp4', 'parent_id': 'p1', 'mime_type': 'video/mp4'},
      {'id': 'b', 'name': 'b.mp4', 'parent_id': 'p1', 'mime_type': 'video/mp4'},
    ]);
    j = OperationJournal(db);
  });
  tearDown(() {
    try {
      db.close();
    } catch (_) {}
    tmp.deleteSync(recursive: true);
  });

  Map<String, Object?> file(String id) {
    final rows = db.select(
      'SELECT name, parent_id, trashed, starred FROM files WHERE id = ?',
      [id],
    );
    return rows.isEmpty ? {} : Map.of(rows.single);
  }

  /// Simulates a crash: drop the connection, reopen the same file.
  void crash() {
    db.close();
    db = openLibraryDatabase(dbPath);
    j = OperationJournal(db);
  }

  void backdate(int id, Duration by) => db.execute(
    'UPDATE operations SET created_at = created_at - ? WHERE id = ?',
    [by.inSeconds, id],
  );

  test('rows this build cannot read are skipped, not fatal', () {
    final good = j.record(
      OpKind.rename,
      'a',
      before: {'name': 'a.mp4'},
      after: {'name': 'z.mp4'},
    );
    // A newer build's kind, a damaged payload, and a missing file id.
    for (final (kind, payload, fileId) in [
      ('archive', '{"before":{},"after":{}}', 'b'),
      ('rename', '{not json', 'b'),
      ('rename', '{"before":{},"after":{}}', null),
    ]) {
      db.execute(
        'INSERT INTO operations(created_at, kind, file_id, payload, state) '
        "VALUES (0, ?, ?, ?, 'pending')",
        [kind, fileId, payload],
      );
    }
    expect(j.unfinished().map((o) => o.id), [good]);
  });

  test('state machine: pending -> appliedLocal -> done, files row follows', () {
    final id = j.record(
      OpKind.rename,
      'a',
      before: {'name': 'a.mp4'},
      after: {'name': 'z.mp4'},
    );
    expect(j.get(id).state, OpState.pending);
    expect(file('a')['name'], 'a.mp4');

    j.applyLocal(id);
    expect(j.get(id).state, OpState.appliedLocal);
    expect(
      db
          .select('SELECT state FROM operations WHERE id = ?', [id])
          .single
          .columnAt(0),
      'applied_local',
    );
    expect(file('a')['name'], 'z.mp4');

    // Sync clobbers the row; complete re-applies after.
    db.execute("UPDATE files SET name = 'a.mp4' WHERE id = 'a'");
    j.complete(id);
    expect(j.get(id).state, OpState.done);
    expect(file('a')['name'], 'z.mp4');
    expect(() => j.applyLocal(id), throwsStateError);
  });

  test('revert restores before; fail leaves the row', () {
    final t = j.record(
      OpKind.trash,
      'a',
      before: {'trashed': 0},
      after: {'trashed': 1},
    );
    j.applyLocal(t);
    expect(file('a')['trashed'], 1);
    j.revert(t, 'forbidden');
    expect(j.get(t).state, OpState.reverted);
    expect(j.get(t).error, 'forbidden');
    expect(file('a')['trashed'], 0);

    final s = j.record(
      OpKind.star,
      'b',
      before: {'starred': false},
      after: {'starred': true},
    );
    j.applyLocal(s);
    j.fail(s, 'boom');
    expect(j.get(s).state, OpState.failed);
    expect(file('b')['starred'], 1);
    expect(j.unfinished(), isEmpty);
  });

  test('execute: success, retryable and non-retryable errors', () async {
    OpRow? seen;
    final ok = j.record(
      OpKind.move,
      'a',
      before: {'parent_id': 'p1'},
      after: {'parent_id': 'p2'},
    );
    expect(await j.execute(ok, (op) async => seen = op), OpState.done);
    expect(seen!.state, OpState.appliedLocal);
    expect(file('a')['parent_id'], 'p2');

    final retry = j.record(
      OpKind.rename,
      'b',
      before: {'name': 'b.mp4'},
      after: {'name': 'c.mp4'},
    );
    expect(
      await j.execute(
        retry,
        (_) async => throw OpExecutionError('429', retryable: true),
      ),
      OpState.appliedLocal,
    );
    expect(file('b')['name'], 'c.mp4');
    expect(
      await j.execute(
        retry,
        (_) async => throw OpExecutionError('403', retryable: false),
      ),
      OpState.reverted,
    );
    expect(file('b')['name'], 'b.mp4');
  });

  test('batch is one transaction; undoBatch inverts newest first', () async {
    final ids = j.recordBatch('B', [
      (
        kind: OpKind.rename,
        fileId: 'a',
        before: {'name': 'a.mp4'},
        after: {'name': 'x.mp4'},
      ),
      (
        kind: OpKind.move,
        fileId: 'a',
        before: {'parent_id': 'p1'},
        after: {'parent_id': 'p2'},
      ),
      (
        kind: OpKind.trash,
        fileId: 'b',
        before: {'trashed': 0},
        after: {'trashed': 1},
      ),
      (
        kind: OpKind.restore,
        fileId: 'b',
        before: {'trashed': 1},
        after: {'trashed': 0},
      ),
      (
        kind: OpKind.star,
        fileId: 'a',
        before: {'starred': 0},
        after: {'starred': 1},
      ),
      (
        kind: OpKind.copy,
        fileId: 'a',
        before: <String, Object?>{},
        after: {'newId': 'a2', 'name': 'a copy.mp4'},
      ),
    ]);
    expect(ids, hasLength(6));
    for (final id in ids) {
      j.applyLocal(id);
      j.complete(id);
    }
    expect(file('a2'), {
      'name': 'a copy.mp4',
      'parent_id': 'p2', // cloned from the moved source
      'trashed': 0,
      'starred': 0,
    });

    final undo = j.undoBatch('B');
    final inv = [for (final id in undo) j.get(id)];
    expect([for (final o in inv) o.undoOf], ids.reversed.toList());
    expect([for (final o in inv) o.batchId], everyElement('undo:B'));
    expect(
      [
        for (final o in inv) [o.kind, o.fileId, o.after],
      ],
      [
        [
          OpKind.trash,
          'a2',
          {'trashed': 1},
        ],
        [
          OpKind.star,
          'a',
          {'starred': 0},
        ],
        [
          OpKind.trash,
          'b',
          {'trashed': 1},
        ],
        [
          OpKind.restore,
          'b',
          {'trashed': 0},
        ],
        [
          OpKind.move,
          'a',
          {'parent_id': 'p1'},
        ],
        [
          OpKind.rename,
          'a',
          {'name': 'a.mp4'},
        ],
      ],
    );
    expect(inv[4].before, {'parent_id': 'p2'});
    expect(j.undoBatch('B'), isEmpty, reason: 'already undone');

    // A failed undo can be undone again; finished ops never reach Drive.
    j.revert(undo.first, 'forbidden');
    var called = false;
    expect(
      await j.execute(undo.first, (_) async => called = true),
      OpState.reverted,
    );
    expect(called, isFalse);
    final again = j.undoBatch('B');
    expect([for (final id in again) j.get(id).undoOf], [ids.last]);

    // A bad op rolls back the whole batch.
    final before = db
        .select('SELECT COUNT(*) FROM operations')
        .single
        .columnAt(0);
    expect(
      () => j.recordBatch('C', [
        (
          kind: OpKind.star,
          fileId: 'a',
          before: {'starred': 1},
          after: {'starred': 0},
        ),
        (kind: OpKind.copy, fileId: 'a', before: {}, after: {}),
      ]),
      throwsArgumentError,
    );
    expect(
      db.select('SELECT COUNT(*) FROM operations').single.columnAt(0),
      before,
    );
  });

  test('recover prunes terminal ops older than 30 days', () async {
    int done(String name) {
      final id = j.record(
        OpKind.rename,
        'a',
        before: {'name': 'a.mp4'},
        after: {'name': name},
      );
      j.complete(id);
      return id;
    }

    final old = done('old.mp4');
    final recent = done('new.mp4');
    final pending = j.record(
      OpKind.star,
      'b',
      before: {'starred': 0},
      after: {'starred': 1},
    );
    db.execute(
      'UPDATE operations SET created_at = created_at - ?1, '
      'finished_at = finished_at - ?1 WHERE id IN (?2, ?3)',
      [const Duration(days: 40).inSeconds, old, pending],
    );
    await j.recover(FakeProbe()..items['b'] = remote(name: 'b.mp4'));
    expect(
      db.select('SELECT id FROM operations ORDER BY id').map((r) => r['id']),
      [recent, pending],
    );
  });

  group('recover after a crash mid-move', () {
    late int pending, applied;
    final probe = FakeProbe();

    setUp(() {
      probe.items.clear();
      pending = j.record(
        OpKind.move,
        'a',
        before: {'parent_id': 'p1'},
        after: {'parent_id': 'p2'},
      );
      applied = j.record(
        OpKind.rename,
        'b',
        before: {'name': 'b.mp4'},
        after: {'name': 'n.mp4'},
      );
      j.applyLocal(applied);
      crash();
    });

    test('remote == after: done, after re-applied locally', () async {
      probe.items['a'] = remote(parents: ['p2']);
      probe.items['b'] = remote(name: 'n.mp4');
      db.execute("UPDATE files SET name = 'b.mp4' WHERE id = 'b'"); // sync
      final r = await j.recover(probe);
      expect(r.completed, [pending, applied]);
      expect(j.get(pending).state, OpState.done);
      expect(file('a')['parent_id'], 'p2');
      expect(file('b')['name'], 'n.mp4');
    });

    test('remote == before inside the window: requeue and replay', () async {
      probe.items['a'] = remote(parents: ['p1']);
      probe.items['b'] = remote(name: 'b.mp4');
      final r = await j.recover(probe);
      expect(r.requeued, [pending]);
      expect(r.replay, [applied]);
      expect(j.get(pending).state, OpState.pending);
      expect(j.get(applied).state, OpState.appliedLocal);
      expect(file('b')['name'], 'n.mp4');
    });

    test('remote == before outside the window: applied op reverted', () async {
      probe.items['a'] = remote(parents: ['p1']);
      probe.items['b'] = remote(name: 'b.mp4');
      backdate(applied, const Duration(hours: 25));
      final r = await j.recover(probe);
      expect(r.requeued, [pending]);
      expect(r.reverted, [applied]);
      expect(j.get(applied).state, OpState.reverted);
      expect(file('b')['name'], 'b.mp4');
    });

    test('neither: failed conflict, local row from remote', () async {
      probe.items['a'] = remote(parents: ['p9'], starred: true);
      probe.items['b'] = remote(name: 'other.mp4');
      final r = await j.recover(probe);
      expect(r.conflicts, [pending, applied]);
      expect(j.get(applied).error, 'conflict');
      expect(j.get(applied).state, OpState.failed);
      expect(file('a'), {
        'name': 'a.mp4',
        'parent_id': 'p9',
        'trashed': 0,
        'starred': 1,
      });
      expect(file('b')['name'], 'other.mp4');
    });

    test('404: failed gone', () async {
      final r = await j.recover(probe);
      expect(r.gone, [pending, applied]);
      expect(j.get(pending).error, 'gone');
      expect(j.unfinished(), isEmpty);
    });
  });

  test('copy recovery probes the pre-generated newId', () async {
    final probe = FakeProbe()..items['a'] = remote();
    final made = j.record(OpKind.copy, 'a', before: {}, after: {'newId': 'a2'});
    j.applyLocal(made);
    final notMade = j.record(
      OpKind.copy,
      'b',
      before: {},
      after: {'newId': 'b2'},
    );
    j.applyLocal(notMade);
    crash();
    probe.items['a2'] = remote(); // first copy landed before the crash
    probe.items['b'] = remote(name: 'b.mp4');

    final r = await j.recover(probe);
    expect(r.completed, [made]);
    expect(r.replay, [notMade]);
    expect(j.get(notMade).newId, 'b2', reason: 'replay reuses the same id');
    expect(file('a2')['name'], 'a.mp4');

    // Replay with the same id: executor sees b2, row is not duplicated.
    String? usedId;
    await j.execute(notMade, (op) async => usedId = op.newId);
    expect(usedId, 'b2');
    expect(
      db
          .select("SELECT COUNT(*) FROM files WHERE id = 'b2'")
          .single
          .columnAt(0),
      1,
    );

    // Source gone and copy absent: gone.
    final orphan = j.record(
      OpKind.copy,
      'zz',
      before: {},
      after: {'newId': 'zz2'},
    );
    expect((await j.recover(probe)).gone, [orphan]);
  });

  group('folders', () {
    setUp(() {
      upsertFolders(db, [
        {'id': 'p1', 'name': 'P1', 'rel_path': 'P1', 'in_my_drive': 1},
        {'id': 'p2', 'name': 'P2', 'rel_path': 'P1/P2', 'parent_id': 'p1'},
        {'id': 'sh', 'name': 'Shared', 'in_my_drive': 0, 'rel_path': ''},
      ]);
      db.execute("INSERT INTO meta(key, value) VALUES ('root_id', 'R')");
    });

    Map<String, Object?> folder(String id) {
      final rows = db.select(
        'SELECT name, parent_id, rel_path, in_my_drive, trashed '
        'FROM folders WHERE id = ?',
        [id],
      );
      return rows.isEmpty ? {} : Map.of(rows.single);
    }

    test('rename, move, trash update the folders row; revert restores', () {
      final ids = j.recordBatch('F', [
        (
          kind: OpKind.rename,
          fileId: 'p2',
          before: {'name': 'P2'},
          after: {'name': 'Q'},
        ),
        (
          kind: OpKind.move,
          fileId: 'p2',
          before: {'parent_id': 'p1'},
          after: {'parent_id': 'R'},
        ),
        (
          kind: OpKind.trash,
          fileId: 'p2',
          before: {'trashed': 0},
          after: {'trashed': 1},
        ),
      ]);
      ids.forEach(j.applyLocal);
      expect(folder('p2'), containsPair('name', 'Q'));
      expect(folder('p2'), containsPair('parent_id', 'R'));
      expect(folder('p2'), containsPair('trashed', 1));
      for (final id in ids.reversed) {
        j.revert(id, 'x');
      }
      expect(folder('p2'), {
        'name': 'P2',
        'parent_id': 'p1',
        'rel_path': 'P1/P2',
        'in_my_drive': 0,
        'trashed': 0,
      });
      expect(file('a')['name'], 'a.mp4', reason: 'files rows untouched');
    });

    test('createFolder places the row like sync; revert drops it', () {
      int make(String parent, String newId, String name) {
        final id = j.record(
          OpKind.createFolder,
          parent,
          before: {},
          after: {'newId': newId, 'name': name},
        );
        j.applyLocal(id);
        return id;
      }

      final inRoot = make('R', 'n1', 'a/b');
      make('p1', 'n2', 'Sub');
      make('sh', 'n3', 'X');
      expect(folder('n1'), {
        'name': 'a/b',
        'parent_id': 'R',
        'rel_path': 'a／b',
        'in_my_drive': 1,
        'trashed': 0,
      });
      expect(folder('n2')['rel_path'], 'P1/Sub');
      expect(folder('n3'), containsPair('in_my_drive', 0));
      expect(folder('n3'), containsPair('rel_path', ''));
      expect(folder('p1')['name'], 'P1', reason: 'parent untouched');

      j.complete(inRoot); // re-apply is a no-op, not a duplicate
      final last = j.record(
        OpKind.createFolder,
        'p1',
        before: {},
        after: {'newId': 'n4', 'name': 'Gone'},
      );
      j.applyLocal(last);
      j.revert(last, 'forbidden');
      expect(folder('n4'), isEmpty);
      expect(folder('p1'), isNotEmpty);
      expect(
        () => j.record(
          OpKind.createFolder,
          'p1',
          before: {},
          after: {'newId': 'n5'},
        ),
        throwsArgumentError,
      );
    });

    test('undo of createFolder trashes newId', () {
      final [id] = j.recordBatch('N', [
        (
          kind: OpKind.createFolder,
          fileId: 'p1',
          before: <String, Object?>{},
          after: {'newId': 'n1', 'name': 'New'},
        ),
      ]);
      j.applyLocal(id);
      j.complete(id);
      final [undo] = j.undoBatch('N');
      final u = j.get(undo);
      expect(
        [u.kind, u.fileId, u.after],
        [
          OpKind.trash,
          'n1',
          {'trashed': 1},
        ],
      );
      j.applyLocal(undo);
      expect(folder('n1')['trashed'], 1);
    });

    test('recovery probes newId; upTo skips newer ops; maxId', () async {
      expect(j.maxId(), 0);
      final made = j.record(
        OpKind.createFolder,
        'p1',
        before: {},
        after: {'newId': 'n1', 'name': 'New'},
      );
      final notMade = j.record(
        OpKind.createFolder,
        'p1',
        before: {},
        after: {'newId': 'n2', 'name': 'New 2'},
      );
      final upTo = j.maxId();
      expect(upTo, notMade);
      final later = j.record(
        OpKind.rename,
        'a',
        before: {'name': 'a.mp4'},
        after: {'name': 'q.mp4'},
      );
      crash();
      final probe = FakeProbe()
        ..items['n1'] = remote(name: 'New')
        ..items['p1'] = remote(name: 'P1');
      final r = await j.recover(probe, upTo: upTo);
      expect(r.completed, [made]);
      expect(r.requeued, [notMade]);
      expect(j.get(later).state, OpState.pending, reason: 'after upTo');
      expect(folder('n1')['name'], 'New');
    });

    group('folder trash carries its subtree', () {
      setUp(() {
        db.execute("UPDATE files SET trashed = 1 WHERE id = 'b'");
        upsertFolders(db, [
          {'id': 'twin', 'name': 'P1', 'rel_path': 'P1', 'in_my_drive': 1},
        ]);
        upsertFiles(db, [
          {'id': 'd', 'name': 'd.mp4', 'parent_id': 'p2'},
          {'id': 'c', 'name': 'c.mp4', 'parent_id': 'twin'},
        ]);
      });

      Map<String, Object?> trashed() => {
        for (final id in ['a', 'b', 'c', 'd']) id: file(id)['trashed'],
        'p2': folder('p2')['trashed'],
        'twin': folder('twin')['trashed'],
      };
      const allLive = {'a': 0, 'b': 1, 'c': 0, 'd': 0, 'p2': 0, 'twin': 0};

      test('trash flips the subtree; revert flips back only those', () {
        final id = j.record(
          OpKind.trash,
          'p1',
          before: {'trashed': 0},
          after: {'trashed': 1},
        );
        j.applyLocal(id);
        expect(trashed(), {...allLive, 'a': 1, 'd': 1, 'p2': 1});
        j.revert(id, 'x');
        expect(trashed(), allLive);
      });

      test('undo restores the subtree, not items trashed before', () async {
        final trash = j.recordBatch('T', [
          (
            kind: OpKind.trash,
            fileId: 'p1',
            before: {'trashed': 0},
            after: {'trashed': 1},
          ),
        ]).single;
        expect(await j.execute(trash, (_) async {}), OpState.done);
        expect(trashed(), {...allLive, 'a': 1, 'd': 1, 'p2': 1});

        final undo = j.undoBatch('T').single;
        j.applyLocal(undo);
        expect(trashed(), allLive);
        j.revert(undo, 'x');
        expect(trashed(), {...allLive, 'a': 1, 'd': 1, 'p2': 1});
      });

      test('a plain Restore brings back what the trash took', () async {
        final trash = j.record(
          OpKind.trash,
          'p1',
          before: {'trashed': 0},
          after: {'trashed': 1},
        );
        expect(await j.execute(trash, (_) async {}), OpState.done);
        final restore = j.record(
          OpKind.restore,
          'p1',
          before: {'trashed': 1},
          after: {'trashed': 0},
        );
        j.applyLocal(restore);
        expect(trashed(), allLive);
      });
    });

    test('matches: kind field, or existence for new items', () {
      final mv = j.get(
        j.record(
          OpKind.move,
          'a',
          before: {'parent_id': 'p1'},
          after: {'parent_id': 'p2'},
        ),
      );
      expect(OperationJournal.matches(mv, remote(parents: ['p2'])), isTrue);
      expect(
        OperationJournal.matches(mv, remote(parents: ['p1', 'p2'])),
        isFalse,
      );
      final cp = j.get(
        j.record(OpKind.copy, 'a', before: {}, after: {'newId': 'c'}),
      );
      expect(OperationJournal.matches(cp, remote()), isTrue);
    });
  });
}
