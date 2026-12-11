import 'dart:io';

import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'fake_drive.dart';

class _OpenGate extends DriveRateGate {
  @override
  Future<void> acquire({bool write = false}) async {}
}

/// Undo of a two-file rename where one inverse lands on Drive and the other
/// is refused: the history must keep both directions usable.
void main() {
  late Directory tmp;
  late FakeDrive drive;
  late DriveApiClient api;
  late Database db;
  late TaskCentre centre;
  late FileOperationsService svc;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dg_undo_partial_');
    drive = FakeDrive()
      ..items['a'] = FakeItem(name: 'a.mp4')
      ..items['b'] = FakeItem(name: 'b.mp4');
    api = DriveApiClient(
      tokens: drive.tokens(tmp),
      gate: _OpenGate(),
      client: drive.client,
    );
    db = openLibraryDatabase(p.join(tmp.path, 'library.db'));
    ensureLibrarySchema(db);
    upsertMeta(db, {'root_id': 'root'});
    upsertFiles(db, [
      for (final id in ['a', 'b'])
        {'id': id, 'name': '$id.mp4', 'parent_id': 'root', 'in_my_drive': 1},
    ]);
    final runner = FileOpRunner();
    centre = TaskCentre(runners: [runner]);
    svc = FileOperationsService(
      db: db,
      journal: OperationJournal(db),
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

  /// (Drive name, index name) of a and b; they must always agree.
  List<String> names() => [
    for (final id in ['a', 'b'])
      () {
        final local =
            db.select('SELECT name FROM files WHERE id = ?', [
                  id,
                ]).single['name']
                as String;
        expect(drive.items[id]!.name, local, reason: 'Drive vs index for $id');
        return local;
      }(),
  ];

  Future<void> settle() async {
    for (var i = 0; i < 50 && svc.pendingIds.isNotEmpty; i++) {
      await pumpEventQueue();
    }
    expect(svc.pendingIds, isEmpty);
  }

  /// Renames both, then undoes with b's inverse refused (it runs first:
  /// inverses go newest first), so only a is undone.
  Future<void> partialUndo() async {
    final r = await svc.renameAll({'a': 'x.mp4', 'b': 'y.mp4'});
    expect(await r.settled, isTrue);
    drive.failNext(403, reason: 'insufficientFilePermissions');
    expect(await svc.undoBatchIfLatest(r.batchId!), isFalse);
    expect(names(), ['a.mp4', 'y.mp4']);
  }

  test('a partly failed undo leaves Redo for what it undid', () async {
    await partialUndo();
    expect((svc.canUndo, svc.canRedo), (true, true));

    await svc.redo(); // a only: b was never undone
    await settle();
    expect(names(), ['x.mp4', 'y.mp4']);

    await svc.undo(); // the redo of a
    await settle();
    expect(names(), ['a.mp4', 'y.mp4']);

    await svc.undo(); // the rest of the rename: b
    await settle();
    expect(names(), ['a.mp4', 'b.mp4']);
    expect(svc.canUndo, isFalse);

    await svc.redo();
    await settle();
    await svc.redo();
    await settle();
    expect(names(), ['x.mp4', 'y.mp4']);
    expect(svc.canRedo, isFalse);
  });

  test('retrying a partly failed undo leaves one Redo for both', () async {
    await partialUndo();
    await svc.undo(); // b only: a is already undone
    await settle();
    expect(names(), ['a.mp4', 'b.mp4']);
    expect(svc.canUndo, isFalse);

    await svc.redo();
    await settle();
    expect(names(), ['x.mp4', 'y.mp4']);
    expect(svc.canRedo, isFalse, reason: 'no empty Redo left behind');
  });

  test('a refused retry keeps the Redo of the earlier partial undo', () async {
    await partialUndo();
    drive.failNext(403, reason: 'insufficientFilePermissions');
    await svc.undo();
    await settle();
    expect(names(), ['a.mp4', 'y.mp4']);
    expect((svc.canUndo, svc.canRedo), (true, true));

    await svc.redo();
    await settle();
    expect(names(), ['x.mp4', 'y.mp4']);
  });

  test('a partly failed redo leaves Undo for what it redid', () async {
    final r = await svc.renameAll({'a': 'x.mp4', 'b': 'y.mp4'});
    expect(await r.settled, isTrue);
    await svc.undo();
    await settle();
    expect(names(), ['a.mp4', 'b.mp4']);
    drive.failNext(403, reason: 'insufficientFilePermissions');
    await svc.redo(); // a refused (newest inverse runs first), b redone
    await settle();
    expect(names(), ['a.mp4', 'y.mp4']);
    expect((svc.canUndo, svc.canRedo), (true, true));

    await svc.redo(); // the rest: a
    await settle();
    expect(names(), ['x.mp4', 'y.mp4']);
    expect(svc.canRedo, isFalse);
    await svc.undo();
    await settle();
    expect(names(), ['a.mp4', 'b.mp4']);
    expect(svc.canUndo, isFalse);
  });

  test('no empty Redo after the undone item was redone elsewhere', () async {
    await partialUndo();
    await svc.redo(); // a back to x
    await settle();
    await svc.undo(); // a to a again, through the redo's own entry
    await settle();
    drive.failNext(403, reason: 'insufficientFilePermissions');
    await svc.undo(); // b refused again
    await settle();
    expect(names(), ['a.mp4', 'y.mp4']);
    // One Redo (for a); the refused retry must not add an empty one.
    await svc.redo();
    await settle();
    expect(names(), ['x.mp4', 'y.mp4']);
    expect(svc.canRedo, isFalse);
  });

  test('a failed undo goes back below a change committed meanwhile', () async {
    drive.items['c'] = FakeItem(name: 'c.mp4');
    upsertFiles(db, [
      {'id': 'c', 'name': 'c.mp4', 'parent_id': 'root', 'in_my_drive': 1},
    ]);
    expect(await (await svc.rename('a', 'x.mp4')).settled, isTrue);
    expect(await (await svc.rename('b', 'y.mp4')).settled, isTrue);
    drive.failNext(403, reason: 'insufficientFilePermissions');
    final undoB = svc.undo(); // refused: b's rename stays owed
    final undoA = svc.undo();
    final c = await svc.rename('c', 'z.mp4');
    await Future.wait([undoB, undoA]);
    expect(await c.settled, isTrue);
    await settle();
    expect(svc.latestUndoBatchId, c.batchId, reason: 'newest change on top');

    await svc.undo(); // c
    await settle();
    await svc.undo(); // b, retried
    await settle();
    expect(drive.items['b']!.name, 'b.mp4');
  });
}
