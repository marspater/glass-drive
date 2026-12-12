import 'dart:async';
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

const _aMp4 = 'a.mp4';
const _bMp4 = 'b.mp4';
const _xMp4 = 'x.mp4';
const _yMp4 = 'y.mp4';
const _refused = 'insufficientFilePermissions';

late Directory _tmp;
late FakeDrive _drive;
late DriveApiClient _api;
late Database _db;
late TaskCentre _centre;
late FileOperationsService _svc;

void _setUp() {
  _tmp = Directory.systemTemp.createTempSync('dg_undo_partial_');
  _drive = FakeDrive()
    ..items['a'] = FakeItem(name: _aMp4)
    ..items['b'] = FakeItem(name: _bMp4);
  _api = DriveApiClient(
    tokens: _drive.tokens(_tmp),
    gate: _OpenGate(),
    client: _drive.client,
  );
  _db = openLibraryDatabase(p.join(_tmp.path, 'library.db'));
  ensureLibrarySchema(_db);
  upsertMeta(_db, {'root_id': 'root'});
  upsertFiles(_db, [
    for (final id in ['a', 'b'])
      {'id': id, 'name': '$id.mp4', 'parent_id': 'root', 'in_my_drive': 1},
  ]);
  final runner = FileOpRunner();
  _centre = TaskCentre(runners: [runner]);
  _svc = FileOperationsService(
    db: _db,
    journal: OperationJournal(_db),
    drive: _api,
    tasks: _centre,
    runner: runner,
    onIndexChanged: () {},
    kickSync: () async => true,
  );
}

void _tearDown() {
  _svc.dispose();
  _centre.dispose();
  _api.close();
  _db.close();
  _tmp.deleteSync(recursive: true);
}

/// (Drive name, index name) of a and b; they must always agree.
List<String> _names() => [
  for (final id in ['a', 'b'])
    () {
      final local =
          _db.select('SELECT name FROM files WHERE id = ?', [id]).single['name']
              as String;
      expect(_drive.items[id]!.name, local, reason: 'Drive vs index for $id');
      return local;
    }(),
];

Future<void> _settle() async {
  for (var i = 0; i < 50 && _svc.pendingIds.isNotEmpty; i++) {
    await pumpEventQueue();
  }
  expect(_svc.pendingIds, isEmpty);
}

/// Renames both, then undoes with b's inverse refused (it runs first:
/// inverses go newest first), so only a is undone.
Future<void> _partialUndo() async {
  final r = await _svc.renameAll({'a': _xMp4, 'b': _yMp4});
  expect(await r.settled, isTrue);
  _drive.failNext(403, reason: _refused);
  expect(await _svc.undoBatchIfLatest(r.batchId!), isFalse);
  expect(_names(), [_aMp4, _yMp4]);
}

void _undoTests() {
  test('a partly failed undo leaves Redo for what it undid', () async {
    await _partialUndo();
    expect((_svc.canUndo, _svc.canRedo), (true, true));

    await _svc.redo(); // a only: b was never undone
    await _settle();
    expect(_names(), [_xMp4, _yMp4]);

    await _svc.undo(); // the redo of a
    await _settle();
    expect(_names(), [_aMp4, _yMp4]);

    await _svc.undo(); // the rest of the rename: b
    await _settle();
    expect(_names(), [_aMp4, _bMp4]);
    expect(_svc.canUndo, isFalse);

    await _svc.redo();
    await _settle();
    await _svc.redo();
    await _settle();
    expect(_names(), [_xMp4, _yMp4]);
    expect(_svc.canRedo, isFalse);
  });

  test('retrying a partly failed undo leaves one Redo for both', () async {
    await _partialUndo();
    await _svc.undo(); // b only: a is already undone
    await _settle();
    expect(_names(), [_aMp4, _bMp4]);
    expect(_svc.canUndo, isFalse);

    await _svc.redo();
    await _settle();
    expect(_names(), [_xMp4, _yMp4]);
    expect(_svc.canRedo, isFalse, reason: 'no empty Redo left behind');
  });

  test('a refused retry keeps the Redo of the earlier partial undo', () async {
    await _partialUndo();
    _drive.failNext(403, reason: _refused);
    await _svc.undo();
    await _settle();
    expect(_names(), [_aMp4, _yMp4]);
    expect((_svc.canUndo, _svc.canRedo), (true, true));

    await _svc.redo();
    await _settle();
    expect(_names(), [_xMp4, _yMp4]);
  });
}

void _overlapTests() {
  test('an undo never jumps ahead of a newer one still owed', () async {
    expect(await (await _svc.rename('a', _xMp4)).settled, isTrue);
    expect(await (await _svc.rename('a', _yMp4)).settled, isTrue);
    _drive.failNext(403, reason: _refused);
    unawaited(_svc.undo()); // y -> x: refused, kept for a retry
    unawaited(_svc.undo()); // x -> a: must wait for that one, not jump it
    await _settle();
    expect(_names(), [_yMp4, _bMp4]);

    await _svc.undo(); // y -> x, retried
    await _settle();
    expect(_names(), [_xMp4, _bMp4]);

    await _svc.undo(); // x -> a
    await _settle();
    expect(_names(), [_aMp4, _bMp4]);
    expect(_svc.canUndo, isFalse);
  });
}

void _redoTests() {
  test('a partly failed redo leaves Undo for what it redid', () async {
    final r = await _svc.renameAll({'a': _xMp4, 'b': _yMp4});
    expect(await r.settled, isTrue);
    await _svc.undo();
    await _settle();
    expect(_names(), [_aMp4, _bMp4]);
    _drive.failNext(403, reason: _refused);
    await _svc.redo(); // a refused (newest inverse runs first), b redone
    await _settle();
    expect(_names(), [_aMp4, _yMp4]);
    expect((_svc.canUndo, _svc.canRedo), (true, true));

    await _svc.redo(); // the rest: a
    await _settle();
    expect(_names(), [_xMp4, _yMp4]);
    expect(_svc.canRedo, isFalse);
    await _svc.undo();
    await _settle();
    expect(_names(), [_aMp4, _bMp4]);
    expect(_svc.canUndo, isFalse);
  });

  test('no empty Redo after the undone item was redone elsewhere', () async {
    await _partialUndo();
    await _svc.redo(); // a back to x
    await _settle();
    await _svc.undo(); // a to a again, through the redo's own entry
    await _settle();
    _drive.failNext(403, reason: _refused);
    await _svc.undo(); // b refused again
    await _settle();
    expect(_names(), [_aMp4, _yMp4]);
    // One Redo (for a); the refused retry must not add an empty one.
    await _svc.redo();
    await _settle();
    expect(_names(), [_xMp4, _yMp4]);
    expect(_svc.canRedo, isFalse);
  });

  test('a failed undo goes back below a change committed meanwhile', () async {
    _drive.items['c'] = FakeItem(name: 'c.mp4');
    upsertFiles(_db, [
      {'id': 'c', 'name': 'c.mp4', 'parent_id': 'root', 'in_my_drive': 1},
    ]);
    expect(await (await _svc.rename('a', _xMp4)).settled, isTrue);
    expect(await (await _svc.rename('b', _yMp4)).settled, isTrue);
    _drive.failNext(403, reason: _refused);
    final undoB = _svc.undo(); // refused: b's rename stays owed
    final undoA = _svc.undo();
    final c = await _svc.rename('c', 'z.mp4');
    await Future.wait([undoB, undoA]);
    expect(await c.settled, isTrue);
    await _settle();
    expect(_svc.latestUndoBatchId, c.batchId, reason: 'newest change on top');

    await _svc.undo(); // c
    await _settle();
    await _svc.undo(); // b, retried
    await _settle();
    expect(_drive.items['b']!.name, _bMp4);
  });
}

/// Undo of a two-file rename where one inverse lands on Drive and the other
/// is refused: the history must keep both directions usable.
void main() {
  setUp(_setUp);
  tearDown(_tearDown);
  _undoTests();
  _overlapTests();
  _redoTests();
}
