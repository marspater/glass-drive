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
const _aMp4 = 'a.mp4';
const _xMp4 = 'x.mp4';
const _parentId = 'parent_id';
const _inMyDrive = 'in_my_drive';
const _trashed = 'trashed';
const _m2sub = 'm2sub';
const _photos = 'Photos';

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

late Directory _tmp;
late FakeDrive _drive;
late DriveApiClient _api;
late Database _db;
late OperationJournal _j;
late TaskCentre _centre;
late FileOperationsService _svc;
late DateTime _now;
late List<_ManualTimer> _timers;
late List<String> _messages;
// Each matching Drive request gets one 503 before FakeDrive sees it.
late List<bool Function(http.Request)> _blipOnce;

Timer _timer(Duration d, void Function() cb) {
  final t = _ManualTimer(_now.add(d), cb);
  _timers.add(t);
  return t;
}

Future<void> _advance(Duration d) async {
  _now = _now.add(d);
  for (final t in _timers.toList()) {
    if (t.active && !t.due.isAfter(_now)) {
      t.active = false;
      t.callback();
    }
  }
  await pumpEventQueue();
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await pumpEventQueue();
  }
  expect(done(), isTrue);
}

void _build() {
  final runner = FileOpRunner();
  _centre = TaskCentre(runners: [runner], now: () => _now, timer: _timer);
  _svc = FileOperationsService(
    db: _db,
    journal: _j,
    drive: _api,
    tasks: _centre,
    runner: runner,
    onIndexChanged: () {},
    kickSync: () async => true,
    onMessage: _messages.add,
    timer: _timer,
  );
}

void _setUp() {
  _tmp = Directory.systemTemp.createTempSync('dg_fileops_audit_');
  _now = DateTime(2026, 3, 2);
  _timers = [];
  _messages = [];
  _blipOnce = [];
  _drive = FakeDrive()
    ..items['p1'] = FakeItem(name: 'P1', mimeType: _folderMime)
    ..items['p2'] = FakeItem(name: 'P2', mimeType: _folderMime)
    ..items['a'] = FakeItem(name: _aMp4, parents: ['p1'])
    ..items['b'] = FakeItem(name: 'b.mp4', parents: ['p1']);
  final client = MockClient((req) async {
    final hit = _blipOnce.indexWhere((f) => f(req));
    if (hit >= 0) {
      _blipOnce.removeAt(hit);
      return http.Response(
        '{"error":{"code":503,"message":"busy","errors":[]}}',
        503,
        headers: {'content-type': 'application/json'},
      );
    }
    final copy = http.Request(req.method, req.url)
      ..headers.addAll(req.headers)
      ..bodyBytes = req.bodyBytes;
    return http.Response.fromStream(await _drive.client.send(copy));
  });
  _api = DriveApiClient(
    tokens: _drive.tokens(_tmp),
    gate: _OpenGate(),
    client: client,
  );
  _db = openLibraryDatabase(p.join(_tmp.path, 'library.db'));
  ensureLibrarySchema(_db);
  upsertMeta(_db, {'root_id': 'root'});
  upsertFolders(_db, [
    for (final id in ['p1', 'p2'])
      {
        'id': id,
        'name': id.toUpperCase(),
        _parentId: 'root',
        'rel_path': id.toUpperCase(),
        _inMyDrive: 1,
      },
  ]);
  upsertFiles(_db, [
    for (final id in ['a', 'b'])
      {'id': id, 'name': '$id.mp4', _parentId: 'p1', _inMyDrive: 1},
  ]);
  _j = OperationJournal(_db);
  _build();
}

void _tearDown() {
  // Nothing is ever deleted on Drive: only trash.
  expect(_drive.log.where((r) => r.method == 'DELETE'), isEmpty);
  _svc.dispose();
  _centre.dispose();
  _api.close();
  _db.close();
  _tmp.deleteSync(recursive: true);
}

Map<String, Object?> _file(String id) => Map.of(
  _db.select('SELECT name, trashed FROM files WHERE id = ?', [id]).single,
);
int _ops() => _j.maxId();
void _addFile(String id, String name, String? parent) {
  _drive.items[id] = FakeItem(name: name, parents: [?parent]);
  upsertFiles(_db, [
    {'id': id, 'name': name, _parentId: parent, _inMyDrive: 1},
  ]);
}

Future<ConflictResolution?> _replace(NameConflict _) async =>
    const ConflictResolution(action: ConflictAction.replace);

void _putBackTests() {
  test('a Replace put-back that hits a blip is retried, as one op', () async {
    _addFile('x', _aMp4, 'p2');
    _drive.items.remove('a'); // the move is refused, so x must come back
    _blipOnce.add(
      (r) => r.method == 'PATCH' && r.body.contains('"trashed":false'),
    );
    final r = await _svc.move(['a'], 'p2', onConflict: _replace);
    expect(await r.settled, isFalse);
    await _until(() => _timers.any((t) => t.active));
    await _advance(const Duration(minutes: 10));
    await _until(() => _drive.items['x']!.trashed == false);
    await _until(() => _svc.pendingIds.isEmpty);
    expect(_file('x')[_trashed], 0);
    expect(
      _db
          .select("SELECT state FROM operations WHERE kind = 'restore'")
          .map((row) => row['state']),
      [OpState.done.db],
    );
    expect(_messages, isNot(contains(contains('Check the Trash'))));
  });

  test('recovery replays a Replace put-back however old it is', () async {
    final id = _j.record(
      OpKind.restore,
      'a',
      before: const {_trashed: 1},
      after: const {_trashed: 0, 'restoreOf': 1},
      batchId: 'put-back',
    );
    _j.applyLocal(id);
    _db.execute(
      'UPDATE operations SET created_at = created_at - ? WHERE id = ?',
      [const Duration(days: 2).inSeconds, id],
    );
    final report = await _j.recover(
      _Probe({
        'a': const DriveItemState(
          name: _aMp4,
          parents: ['p1'],
          trashed: true,
          starred: false,
        ),
      }),
    );
    expect(report.replay, [id]);
    expect(_j.get(id).state, OpState.appliedLocal);
  });
}

void _retryTests() {
  test('a refused undo keeps its entry for the next Undo', () async {
    final r = await _svc.rename('a', _xMp4);
    expect(await r.settled, isTrue);
    _drive.failNext(403, reason: 'insufficientFilePermissions');
    expect(await _svc.undoBatchIfLatest(r.batchId!), isFalse);
    expect(
      (_svc.canUndo, _svc.undoLabel, _svc.latestUndoBatchId, _svc.canRedo),
      (true, 'Rename', r.batchId, false),
    );
    expect(await _svc.undoBatchIfLatest(r.batchId!), isTrue);
    expect(_drive.items['a']!.name, _aMp4);
  });

  test(
    'Retry of a failed op task fails again, never reports it saved',
    () async {
      _drive.failNext(500, times: maxTaskAttempts);
      final r = await _svc.trash(['a']);
      for (var i = 0; i < maxTaskAttempts - 1; i++) {
        await _until(() => _timers.any((t) => t.active));
        await _advance(const Duration(minutes: 10));
      }
      expect(await r.settled, isFalse);
      final t = _centre.live.single;
      expect(t.state, TaskState.failed);
      _centre.retry(t.id);
      await pumpEventQueue();
      expect(_centre.live.single.state, TaskState.failed);
      expect(_drive.items['a']!.trashed, isFalse);
    },
  );
}

void _namingTests() {
  test('a move into a folder Drive does not have yet waits for it, '
      'without holding up other changes', () async {
    _blipOnce.add((r) => r.method == 'POST' && r.url.path.endsWith('/files'));
    final f = await _svc.newFolder('p2');
    final folderId = f.newIds.single;
    await _until(() => _centre.live.single.state == TaskState.retrying);

    final moving = _svc.move(['a'], folderId);
    await pumpEventQueue();
    expect(_ops(), 1); // not recorded until the folder is on Drive
    var renamed = false;
    unawaited(_svc.rename('b', 'free.mp4').then((_) => renamed = true));
    await pumpEventQueue();
    expect(renamed, isTrue);

    await _advance(const Duration(minutes: 10));
    expect(await (await moving).settled, isTrue);
    expect(_drive.items['a']!.parents, [folderId]);
    final log = [for (final r in _drive.log) '${r.method} ${r.url.path}'];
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
      _addFile('s1', _xMp4, null);
      _addFile('s2', 'y.mp4', null);
      final r = await _svc.rename('s2', _xMp4);
      expect(await r.settled, isTrue);
      expect(_drive.items['s2']!.name, _xMp4);
    },
  );

  test(
    'old settled ops of a held batch outlive recovery, so Replace puts back',
    () async {
      _addFile('x', 'b.mp4', 'p2');
      final [trashId, moveId] = _j.recordBatch('rep', [
        (
          kind: OpKind.trash,
          fileId: 'x',
          before: const {_trashed: 0},
          after: const {_trashed: 1, 'replacedBy': 'b'},
        ),
        (
          kind: OpKind.move,
          fileId: 'b',
          before: const {_parentId: 'p1'},
          after: const {_parentId: 'p2'},
        ),
      ]);
      _j.complete(trashId);
      _drive.items['x']!.trashed = true;
      _drive.items.remove('b'); // recovery fails the move as gone
      final old =
          DateTime.now()
              .subtract(const Duration(days: 31))
              .millisecondsSinceEpoch ~/
          1000;
      _db.execute(
        'UPDATE operations SET created_at = ?, finished_at = ? WHERE id = ?',
        [old, old, trashId],
      );
      _db.execute('UPDATE operations SET created_at = ? WHERE id = ?', [
        old,
        moveId,
      ]);
      _svc.dispose();
      _centre.dispose();
      _build();
      expect(_svc.pendingIds, {'b', 'x'}); // x may be put back
      await _svc.recoverAtLaunch();
      await _until(() => _drive.items['x']!.trashed == false);
      await _until(() => _svc.pendingIds.isEmpty);
    },
  );
}

void _addFolder(String id, String name, String parent) {
  _drive.items[id] = FakeItem(
    name: name,
    mimeType: _folderMime,
    parents: [parent],
  );
  upsertFolders(_db, [
    {'id': id, 'name': name, _parentId: parent, 'rel_path': id, _inMyDrive: 1},
  ]);
}

ConflictAction _answerFor(String? incomingId) => switch (incomingId) {
  'm1sub' => ConflictAction.replace,
  _m2sub => ConflictAction.skip,
  _ => ConflictAction.merge,
};

void _visitConflicts(
  List<NameConflict> conflicts,
  List<String> listed,
  Map<String, ConflictResolution> answers,
) {
  for (final c in conflicts) {
    listed.add('${c.incomingId} vs ${c.existingId}');
    answers[c.id] = ConflictResolution(action: _answerFor(c.incomingId));
    _visitConflicts(c.children, listed, answers);
  }
}

Future<void> _nestedRivalAskedAgain() async {
  _addFolder('e', _photos, 'p2');
  _addFolder('esub', 'Sub', 'e');
  _addFolder('m1', _photos, 'p1');
  _addFolder('m1sub', 'Sub', 'm1');
  _addFolder('m2', _photos, 'root');
  _addFolder(_m2sub, 'Sub', 'm2');
  _addFile('f', 'f.txt', _m2sub);
  final reviews = <List<String>>[];
  final r = await _svc.moveBatch(
    ['m1', 'm2'],
    'p2',
    onBatchConflict: (roots) async {
      final listed = <String>[];
      final answers = <String, ConflictResolution>{};
      _visitConflicts(roots, listed, answers);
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
  expect(_drive.items[_m2sub]!.trashed, isFalse);
  expect(_drive.items['f']!.parents, [_m2sub]);
}

void _nestedFolderTests() {
  test(
    'a nested folder whose reviewed rival was replaced is asked again',
    _nestedRivalAskedAgain,
  );
}

void main() {
  setUp(_setUp);
  tearDown(_tearDown);
  _putBackTests();
  _retryTests();
  _namingTests();
  _nestedFolderTests();
}
