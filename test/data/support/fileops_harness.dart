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
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../fake_drive.dart';

const kFolderMime = 'application/vnd.google-apps.folder';
const kAMp4 = 'a.mp4';
const kParentId = 'parent_id';
const kInMyDrive = 'in_my_drive';
const kTrashed = 'trashed';
const kPhotos = 'Photos';

class OpenGate extends DriveRateGate {
  @override
  Future<void> acquire({bool write = false}) async {}
}

class ManualTimer implements Timer {
  ManualTimer(this.due, this.callback);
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

http.Response driveError(int code, [String? reason]) => http.Response(
  '{"error":{"code":$code,"message":"fake $code","errors":'
  '[${reason == null ? '' : '{"reason":"$reason"}'}]}}',
  code,
  headers: {'content-type': 'application/json'},
);

http.Response busyResponse() => driveError(503);
http.Response refusedResponse() =>
    driveError(403, 'insufficientFilePermissions');

Future<ConflictResolution?> replaceConflict(NameConflict _) async =>
    const ConflictResolution(action: ConflictAction.replace);
Future<ConflictResolution?> mergeConflict(NameConflict _) async =>
    const ConflictResolution(action: ConflictAction.merge);

/// The set-up both file-operation suites run on: a [FakeDrive] with p1 and
/// p2 folders and a.mp4 and b.mp4 in p1, mirrored in the index, a journal, a
/// task centre and the service, all on a clock and timers the test drives.
class FileOpsFixture {
  late Directory tmp;
  late FakeDrive drive;
  late DriveApiClient api;
  late Database db;
  late OperationJournal j;
  late TaskCentre centre;
  late FileOperationsService svc;
  late DateTime now;
  late List<ManualTimer> timers;
  late List<String> messages;
  // The first matching Drive request gets the answer instead of FakeDrive.
  late List<(bool Function(http.Request), Future<http.Response> Function())>
  once;

  void hook(
    bool Function(http.Request) when,
    http.Response Function() answer,
  ) => once.add((when, () async => answer()));

  Timer timer(Duration d, void Function() cb) {
    final t = ManualTimer(now.add(d), cb);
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

  /// Starts [move] while a folder is held off Drive, proves a rename queued
  /// meanwhile lands instead of waiting behind it, then lets the move finish.
  /// [whileWaiting] runs before the rename, for what each caller asserts
  /// about the move that has not been recorded yet.
  Future<void> expectRenameLandsWhileMoveWaits(
    Future<OpResult> Function() move, {
    void Function()? whileWaiting,
  }) async {
    final moving = move();
    await pumpEventQueue();
    whileWaiting?.call();
    var renamed = false;
    unawaited(svc.rename('b', 'free.mp4').then((_) => renamed = true));
    await pumpEventQueue();
    expect(renamed, isTrue);
    await advance(const Duration(minutes: 10));
    expect(await (await moving).settled, isTrue);
  }

  /// Lets every retry run until no op task is left unfinished.
  Future<void> settleAll() async {
    for (var i = 0; i < 20; i++) {
      await pumpEventQueue();
      if (svc.pendingIds.isEmpty &&
          centre.live.every((t) => t.state.isTerminal)) {
        return;
      }
      await advance(const Duration(minutes: 10));
    }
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

  /// Restarts the service and centre over the same index, journal and Drive.
  void rebuild() {
    svc.dispose();
    centre.dispose();
    build();
  }

  /// x, in p2, was trashed to make room for b, whose move to p2 then went
  /// missing on Drive: recovery fails that move as gone.
  (int trashId, int moveId) recordReplacedBatch() {
    addFile('x', 'b.mp4', 'p2');
    final [trashId, moveId] = j.recordBatch('rep', [
      (
        kind: OpKind.trash,
        fileId: 'x',
        before: const {kTrashed: 0},
        after: const {kTrashed: 1, 'replacedBy': 'b'},
      ),
      (
        kind: OpKind.move,
        fileId: 'b',
        before: const {kParentId: 'p1'},
        after: const {kParentId: 'p2'},
      ),
    ]);
    j.complete(trashId);
    drive.items['x']!.trashed = true;
    drive.items.remove('b');
    return (trashId, moveId);
  }

  void init(String tempPrefix) {
    tmp = Directory.systemTemp.createTempSync(tempPrefix);
    now = DateTime(2026, 3, 2);
    timers = [];
    messages = [];
    once = [];
    drive = FakeDrive()
      ..items['p1'] = FakeItem(name: 'P1', mimeType: kFolderMime)
      ..items['p2'] = FakeItem(name: 'P2', mimeType: kFolderMime)
      ..items['a'] = FakeItem(name: kAMp4, parents: ['p1'])
      ..items['b'] = FakeItem(name: 'b.mp4', parents: ['p1']);
    final client = MockClient((req) async {
      if (req.url.host != 'oauth2.googleapis.com') {
        final hit = once.indexWhere((h) => h.$1(req));
        if (hit >= 0) return once.removeAt(hit).$2();
      }
      final copy = http.Request(req.method, req.url)
        ..headers.addAll(req.headers)
        ..bodyBytes = req.bodyBytes;
      return http.Response.fromStream(await drive.client.send(copy));
    });
    api = DriveApiClient(
      tokens: drive.tokens(tmp),
      gate: OpenGate(),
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
          kParentId: 'root',
          'rel_path': id.toUpperCase(),
          kInMyDrive: 1,
        },
    ]);
    upsertFiles(db, [
      for (final id in ['a', 'b'])
        {'id': id, 'name': '$id.mp4', kParentId: 'p1', kInMyDrive: 1},
    ]);
    j = OperationJournal(db);
    build();
  }

  void close() {
    // Nothing is ever deleted on Drive: only trash.
    expect(drive.log.where((r) => r.method == 'DELETE'), isEmpty);
    svc.dispose();
    centre.dispose();
    api.close();
    db.close();
    tmp.deleteSync(recursive: true);
  }

  void addFile(String id, String name, String? parent) {
    drive.items[id] = FakeItem(name: name, parents: [?parent]);
    upsertFiles(db, [
      {'id': id, 'name': name, kParentId: parent, kInMyDrive: 1},
    ]);
  }

  void addFolder(String id, String name, String parent) {
    drive.items[id] = FakeItem(
      name: name,
      mimeType: kFolderMime,
      parents: [parent],
    );
    upsertFolders(db, [
      {
        'id': id,
        'name': name,
        kParentId: parent,
        'rel_path': id,
        kInMyDrive: 1,
      },
    ]);
  }
}

/// The fixture of the running test, built by [useFileOpsFixture].
late FileOpsFixture fx;

/// Registers a fresh [FileOpsFixture] before each test and closes it after.
void useFileOpsFixture(String tempPrefix) {
  setUp(() => (fx = FileOpsFixture()).init(tempPrefix));
  tearDown(() => fx.close());
}
