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

http.Response _error(int code, [String? reason]) => http.Response(
  '{"error":{"code":$code,"message":"fake $code","errors":'
  '[${reason == null ? '' : '{"reason":"$reason"}'}]}}',
  code,
  headers: {'content-type': 'application/json'},
);

http.Response _busy() => _error(503);
http.Response _refused() => _error(403, 'insufficientFilePermissions');

const _aMp4 = 'a.mp4';
const _bMp4 = 'b.mp4';
const _parentId = 'parent_id';
const _inMyDrive = 'in_my_drive';
const _trashed = 'trashed';
const _notTrashed = '"trashed":false';
const _photos = 'Photos';
const _msub = 'msub';
const _fTxt = 'f.txt';
const _filesPath = '/files';

late Directory _tmp;
late FakeDrive _drive;
late DriveApiClient _api;
late Database _db;
late OperationJournal _j;
late TaskCentre _centre;
late FileOperationsService _svc;
late DateTime _now;
late List<_ManualTimer> _timers;
// The first matching Drive request gets the answer instead of FakeDrive.
late List<(bool Function(http.Request), Future<http.Response> Function())>
_once;

void _hook(bool Function(http.Request) when, http.Response Function() answer) =>
    _once.add((when, () async => answer()));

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

/// Lets every retry run until no op task is left unfinished.
Future<void> _settleAll() async {
  for (var i = 0; i < 20; i++) {
    await pumpEventQueue();
    if (_svc.pendingIds.isEmpty &&
        _centre.live.every((t) => t.state.isTerminal)) {
      return;
    }
    await _advance(const Duration(minutes: 10));
  }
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
    timer: _timer,
  );
}

void _setUp() {
  _tmp = Directory.systemTemp.createTempSync('dg_fileops_round3_');
  _now = DateTime(2026, 3, 2);
  _timers = [];
  _once = [];
  _drive = FakeDrive()
    ..items['p1'] = FakeItem(name: 'P1', mimeType: _folderMime)
    ..items['p2'] = FakeItem(name: 'P2', mimeType: _folderMime)
    ..items['a'] = FakeItem(name: _aMp4, parents: ['p1'])
    ..items['b'] = FakeItem(name: _bMp4, parents: ['p1']);
  final client = MockClient((req) async {
    if (req.url.host != 'oauth2.googleapis.com') {
      final hit = _once.indexWhere((h) => h.$1(req));
      if (hit >= 0) return _once.removeAt(hit).$2();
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

void _addFile(String id, String name, String parent) {
  _drive.items[id] = FakeItem(name: name, parents: [parent]);
  upsertFiles(_db, [
    {'id': id, 'name': name, _parentId: parent, _inMyDrive: 1},
  ]);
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

int _trashedLocally(String id) =>
    _db.select('SELECT trashed FROM files WHERE id = ?', [id]).single[_trashed]
        as int;

bool _patches(http.Request r, String id, String body) =>
    r.method == 'PATCH' &&
    r.url.path.endsWith('/files/$id') &&
    r.body.contains(body);

bool _moves(http.Request r, String id) =>
    _patches(r, id, '') && r.url.queryParameters.containsKey('addParents');

Future<ConflictResolution?> _replace(NameConflict _) async =>
    const ConflictResolution(action: ConflictAction.replace);
Future<ConflictResolution?> _merge(NameConflict _) async =>
    const ConflictResolution(action: ConflictAction.merge);

List<TaskRecord> _restores() => [
  for (final t in _centre.live)
    if (t.args['name'] == 'Restore') t,
];

void _undoRedoTests() {
  test('a redo refused after a newer change tells listeners that Undo '
      'changed', () async {
    final r = await _svc.rename('a', 'x.mp4');
    expect(await r.settled, isTrue);
    _hook((r) => _patches(r, 'a', '"name":"x.mp4"'), _refused);
    Object? seen;
    _svc.addListener(
      () => seen = (_svc.canUndo, _svc.undoLabel, _svc.latestUndoBatchId),
    );
    await _svc.undo(); // its Drive call is still in flight
    unawaited(_svc.redo()); // waits for the undo to settle
    await _svc.star(['b'], true); // a newer change: Redo is cleared
    await _settleAll();
    expect(_drive.items['a']!.name, _aMp4);
    expect(seen, (_svc.canUndo, _svc.undoLabel, _svc.latestUndoBatchId));
    expect(_svc.undoLabel, 'Star');
  });
}

void _putBackTests() {
  test('a refused put-back fails its Restore task', () async {
    _addFile('x', _aMp4, 'p2');
    _hook((r) => _moves(r, 'a'), _refused);
    _hook((r) => _patches(r, 'x', _notTrashed), _refused);
    final r = await _svc.move(['a'], 'p2', onConflict: _replace);
    expect(await r.settled, isFalse);
    await _settleAll();
    expect(_drive.items['x']!.trashed, isTrue);
    expect(_restores().map((t) => (t.state, t.canRetry)), [
      (TaskState.failed, true),
    ]);
  });

  test('a late Retry of a refused put-back leaves alone an item the user '
      'restored and trashed again since', () async {
    _addFile('x', _aMp4, 'p2');
    _hook((r) => _moves(r, 'a'), _refused);
    _hook((r) => _patches(r, 'x', _notTrashed), _refused);
    await _svc.move(['a'], 'p2', onConflict: _replace);
    await _settleAll();
    final putBack = _restores().single;
    expect(await (await _svc.restore(['x'])).settled, isTrue);
    expect(await (await _svc.trash(['x'])).settled, isTrue);
    _centre.retry(putBack.id);
    await _settleAll();
    expect(_drive.items['x']!.trashed, isTrue);
    expect((putBack.state, putBack.canRetry), (TaskState.failed, false));
  });

  test('a failed op task with nothing left to run offers no Retry', () async {
    _drive.failNext(500, times: maxTaskAttempts);
    final r = await _svc.trash(['a']);
    await _settleAll();
    expect(await r.settled, isFalse);
    final t = _centre.live.single;
    expect((t.state, t.canRetry), (TaskState.failed, false));
  });

  test('Retry of a refused put-back puts the original back, without running '
      'the exhausted placement again', () async {
    _addFile('x', _aMp4, 'p2');
    for (var i = 0; i < maxTaskAttempts; i++) {
      _hook((r) => _moves(r, 'a'), _busy);
    }
    _hook((r) => _patches(r, 'x', _notTrashed), _refused);
    final r = await _svc.move(['a'], 'p2', onConflict: _replace);
    await _settleAll();
    expect(await r.settled, isFalse);
    expect(_drive.items['x']!.trashed, isTrue);
    final placements = _drive.log.where((r) => _patches(r, 'a', '')).length;
    expect(placements, 0); // every placement attempt got the 503

    // The Replace itself has nothing left to run; its put-back does.
    final replaced = _centre.live.singleWhere((t) => t.args['name'] == 'Move');
    expect((replaced.state, replaced.canRetry), (TaskState.failed, false));
    final putBack = _restores().single;
    expect((putBack.state, putBack.canRetry), (TaskState.failed, true));
    _centre.retry(putBack.id);
    await _settleAll();
    expect(
      _restores(),
      isEmpty,
    ); // handed over to a fresh put-back, which landed
    expect(replaced.state, TaskState.failed);
    expect(_drive.items['x']!.trashed, isFalse);
    expect(_trashedLocally('x'), 0);
    expect(_drive.items['a']!.parents, ['p1']);
    expect(_drive.log.where((r) => _patches(r, 'a', '')).length, placements);
  });
}

void _newFolderTests() {
  test('a merge into a New Folder not on Drive yet waits for it before '
      'taking the names lock', () async {
    _addFolder('e', _photos, 'p2');
    _addFolder('m', _photos, 'p1');
    _addFolder(_msub, 'Sub', 'm');
    _addFile('f', _fTxt, _msub);
    _hook((r) => r.method == 'POST' && r.url.path.endsWith(_filesPath), _busy);
    final folder = (await _svc.newFolder('e', name: 'Sub')).newIds.single;
    await _until(() => _centre.live.single.state == TaskState.retrying);

    final moving = _svc.move(['m'], 'p2', onConflict: _merge);
    await pumpEventQueue();
    var renamed = false;
    unawaited(_svc.rename('b', 'free.mp4').then((_) => renamed = true));
    await pumpEventQueue();
    expect(renamed, isTrue);

    await _advance(const Duration(minutes: 10));
    expect(await (await moving).settled, isTrue);
    expect(_drive.items['f']!.parents, [folder]);
  });

  test('a merge that waited for a New Folder Drive then refused moves the '
      'items next to it, not into it', () async {
    _addFolder('e', _photos, 'p2');
    _addFolder('m', _photos, 'p1');
    _addFolder(_msub, 'Sub', 'm');
    _addFile('f', _fTxt, _msub);
    _hook((r) => r.method == 'POST' && r.url.path.endsWith(_filesPath), _busy);
    _hook(
      (r) => r.method == 'POST' && r.url.path.endsWith(_filesPath),
      _refused,
    );
    final folder = (await _svc.newFolder('e', name: 'Sub')).newIds.single;
    await _until(() => _centre.live.single.state == TaskState.retrying);

    final moving = _svc.move(['m'], 'p2', onConflict: _merge);
    await _advance(const Duration(minutes: 10));
    expect(await (await moving).settled, isTrue);
    expect(_drive.items['f']!.parents, [_msub]);
    expect(_drive.items[_msub]!.parents, ['e']);
    expect(
      _db.select(
        "SELECT 1 FROM operations WHERE json_extract(payload, "
        "'\$.after.parent_id') = ?",
        [folder],
      ),
      isEmpty,
    );
  });

  test('a merge never puts items in a New Folder that Drive refused while '
      'the merge waited for it', () async {
    _addFolder('e', _photos, 'p2');
    _addFolder('m', _photos, 'p1');
    _addFolder(_msub, 'Sub', 'm');
    _addFile('f', _fTxt, _msub);
    _addFile('y', _bMp4, 'p2');
    // Holds the names lock with a review left open.
    final review = Completer<ConflictBatchResolution?>();
    final holding = _svc.moveBatch(
      ['b'],
      'p2',
      onBatchConflict: (_) => review.future,
    );
    await pumpEventQueue();
    final made = _svc.newFolder('e', name: 'Sub');
    await _until(
      () => _drive.log.any((r) => r.url.path.endsWith('generateIds')),
    );
    await pumpEventQueue();
    final post = Completer<http.Response>();
    _once.add((
      (r) => r.method == 'POST' && r.url.path.endsWith(_filesPath),
      () => post.future,
    ));
    // Asked before the folder exists, planned once it does.
    final merging = _svc.move(['m'], 'p2', onConflict: _merge);
    review.complete(const ConflictBatchResolution(cancelled: true));
    await holding;
    final folder = (await made).newIds.single;
    await pumpEventQueue();
    post.complete(_refused());
    Object? outcome;
    try {
      outcome = await (await merging).settled;
    } on FileOpException catch (e) {
      outcome = e;
    }
    await _settleAll();
    expect(outcome, isA<FileOpException>());
    expect(_drive.items['f']!.parents, [_msub]);
    expect(
      _db.select(
        "SELECT 1 FROM operations WHERE json_extract(payload, "
        "'\$.after.parent_id') = ?",
        [folder],
      ),
      isEmpty,
    );
  });
}

void _recoveryTests() {
  test('launch recovery holds a replaced item, so an explicit Restore never '
      'undoes a newer Trash', () async {
    _addFile('x', _bMp4, 'p2');
    final [trashId, _] = _j.recordBatch('rep', [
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
    _svc.dispose();
    _centre.dispose();
    _build();
    final probe = Completer<http.Response>();
    _once.add((
      (r) => r.method == 'GET' && r.url.path.endsWith('/files/b'),
      () => probe.future,
    ));
    final recovering = _svc.recoverAtLaunch();
    await pumpEventQueue();
    // The user restores x; its first Drive call gets a 503.
    _hook((r) => _patches(r, 'x', _notTrashed), _busy);
    final restoring = _svc.restore(['x']);
    await pumpEventQueue();
    probe.complete(_error(404, 'notFound'));
    await recovering;
    await _until(() => _trashedLocally('x') == 0);
    // Then trashes it again before that Restore retried.
    final trashing = _svc.trash(['x']);
    await _settleAll();
    await restoring;
    await trashing;
    await _settleAll();
    expect(_drive.items['x']!.trashed, isTrue);
    expect(_trashedLocally('x'), 1);
  });
}

void main() {
  setUp(_setUp);
  tearDown(_tearDown);
  _undoRedoTests();
  _putBackTests();
  _newFolderTests();
  _recoveryTests();
}
