import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../ui/fakes.dart';
import 'support/fileops_harness.dart';

const _keepBoth = ConflictResolution(action: ConflictAction.keepBoth);
const _merge = ConflictResolution(action: ConflictAction.merge);
const _skip = ConflictResolution(action: ConflictAction.skip);

int _ops(String kind) =>
    fx.db.select('SELECT 1 FROM operations WHERE kind = ?', [kind]).length;

/// Holds Drive's New Folder POST back with a 503, then refuses it.
Future<void> _doomedFolder(String parent) async {
  for (final answer in [busyResponse, refusedResponse]) {
    fx.hook((r) => r.method == 'POST' && r.url.path.endsWith('/files'), answer);
  }
  await fx.svc.newFolder(parent, name: 'Sub');
  await fx.until(() => fx.centre.live.single.state == TaskState.retrying);
}

void _stopTests() {
  test('Stop during a slow Replace waits for the trash, then puts the '
      'original back', () async {
    fx.addFile('x', kAMp4, 'p2');
    var sent = false;
    final answer = Completer<void>();
    fx.once.add((
      (r) =>
          r.method == 'PATCH' &&
          r.url.path.endsWith('/files/x') &&
          (sent = true),
      () async {
        await answer.future;
        fx.drive.items['x']!.trashed = true;
        return http.Response('{}', 200);
      },
    ));
    final r = await fx.svc.move(['a'], 'p2', onConflict: replaceConflict);
    await fx.until(() => sent);
    fx.centre.cancel(fx.centre.live.single.id);
    await fx.advance(TaskCentre.stopWait * 2);
    answer.complete();
    await fx.settleAll();
    expect(await r.settled, isFalse);
    expect(fx.drive.items['x']!.trashed, isFalse);
    expect(fx.drive.items['a']!.parents, ['p1']);
  });
}

void _trashedDestinationTests() {
  Future<ConflictBatchResolution?> trashDestination(
    List<NameConflict> _,
  ) async {
    fx.db.execute("UPDATE folders SET trashed = 1 WHERE id = 'p2'");
    return const ConflictBatchResolution(fileDefault: _keepBoth);
  }

  final actions = <String, Future<OpResult> Function()>{
    'move': () =>
        fx.svc.moveBatch(['a'], 'p2', onBatchConflict: trashDestination),
    'copy': () => fx.svc.copyBatch(
      ['a'],
      destFolderId: 'p2',
      onBatchConflict: trashDestination,
    ),
    'blocking copy': () => fx.svc.copyBatch(
      ['a'],
      destFolderId: 'p2',
      onBatchConflict: trashDestination,
      nonBlocking: false,
    ),
  };
  for (final MapEntry(key: name, value: action) in actions.entries) {
    test('a $name answered after its destination was trashed puts nothing '
        'into it', () async {
      fx.addFile('x', kAMp4, 'p2');
      await expectLater(action(), throwsA(isA<FileOpException>()));
      expect(_ops('move') + _ops('copy'), 0);
    });
  }
}

void _replanTests() {
  test('a merge answered per item moves beside a New Folder Drive '
      'refused', () async {
    fx.addFolder('e', kPhotos, 'p2');
    fx.addFolder('s', 'Sub', 'p1');
    await _doomedFolder('e');
    final moving = fx.svc.move(['s'], 'e', onConflict: mergeConflict);
    await fx.advance(const Duration(minutes: 10));
    expect(await (await moving).settled, isTrue);
    expect(fx.drive.items['s']!.parents, ['e']);
  });

  test('planning again keeps every answer of the conflict review', () async {
    fx.addFolder('e', kPhotos, 'p2');
    fx.addFolder('m', kPhotos, 'p1');
    fx.addFolder('msub', 'Sub', 'm');
    fx.addFolder('mkeep', 'Keep', 'm');
    fx.addFolder('ekeep', 'Keep', 'e');
    fx.addFile('g', 'g.txt', 'mkeep');
    await _doomedFolder('e');
    var reviews = 0;
    var prompts = 0;
    final merging = fx.svc.moveBatch(
      ['m'],
      'p2',
      onConflict: (_) async {
        prompts++;
        return _merge;
      },
      onBatchConflict: (conflicts) async {
        reviews++;
        final keep = conflicts.single.children.singleWhere(
          (c) => c.name == 'Keep',
        );
        return ConflictBatchResolution(
          perConflict: {keep.id: _skip},
          folderDefault: _merge,
        );
      },
    );
    await fx.advance(const Duration(minutes: 10));
    expect(await (await merging).settled, isTrue);
    await fx.settleAll();
    expect((reviews, prompts), (1, 0));
    expect(fx.drive.items['mkeep']!.parents, ['m']);
    expect(fx.drive.items['mkeep']!.trashed, isFalse);
    expect(fx.drive.items['msub']!.parents, ['e']);
  });
}

DriveFile _file(String id, {bool trashed = false}) => DriveFile(
  id: id,
  name: kAMp4,
  parentId: 'p1',
  relPath: 'P1/a.mp4',
  inMyDrive: true,
  mimeType: 'video/mp4',
  size: 1,
  modifiedTime: '',
  durationMs: 0,
  width: 0,
  height: 0,
  thumbStatus: 'ok',
  lastOpened: 0,
  trashed: trashed,
);

void _indexFile(String id, {bool trashed = false}) => upsertFiles(fx.db, [
  {
    'id': id,
    'name': kAMp4,
    kParentId: 'p1',
    'rel_path': 'P1/a.mp4',
    kInMyDrive: 1,
    kTrashed: trashed ? 1 : 0,
  },
]);

/// An app over the fixture's index and Drive, with its own services: the
/// controller disposes what it is given.
Future<(GalleryController, TaskCentre)> _app() async {
  final downloads = TransferRunner();
  final centre = TaskCentre(runners: [downloads]);
  final opRunner = FileOpRunner();
  final opCentre = TaskCentre(runners: [opRunner]);
  final drive = DriveApiClient(
    tokens: fx.drive.tokens(fx.tmp),
    gate: OpenGate(),
    client: fx.drive.client,
  );
  final library = FakeDriveLibraryService();
  final host = FakeHostPlatformBridge();
  final ops = FileOperationsService(
    db: fx.db,
    journal: fx.j,
    drive: drive,
    tasks: opCentre,
    runner: opRunner,
    onIndexChanged: () {},
    kickSync: () async => true,
  );
  final c = GalleryController(
    libraryService: library,
    hostBridge: host,
    mountController: FakeMountController(),
    taskCentre: centre,
    transfers: downloads,
    createFileServices: () => (ops: ops, uploads: null, drive: drive),
  );
  await c.initialize();
  addTearDown(() async {
    c.dispose();
    centre.dispose();
    opCentre.dispose();
    await library.dispose();
    await host.dispose();
  });
  return (c, centre);
}

void _appTests() {
  test('a file that shares its path with another is not downloaded', () async {
    final (c, centre) = await _app();
    _indexFile('d1');
    _indexFile('t1', trashed: true);
    await c.startDownload(_file('d1'));
    // One live and one trashed file at a path are told apart.
    final accepted = centre.live.single;
    expect(accepted.args['fileId'], 'd1');

    _indexFile('d2');
    centre.cancel(accepted.id);
    await pumpEventQueue();
    centre.clearFinished();
    await c.startDownload(_file('d1'));
    expect(centre.live.where((t) => !t.state.isTerminal), isEmpty);
    expect(c.app.toasts.value.last.message, sharedPathMessage);

    // A queued or retried task is checked when it runs.
    final queued = centre.enqueue(
      TransferRunner.kindName,
      key: 'download:d2',
      cls: TaskClass.transfer,
      args: downloadArgs(_file('d2'), c.app.backendSettings),
    );
    await pumpEventQueue();
    expect((queued.state, queued.error), (TaskState.failed, sharedPathMessage));

    // Renamed as the message asks: the failed task takes the new path.
    fx.db.execute("UPDATE files SET rel_path = 'P1/c.mp4' WHERE id = 'd2'");
    centre.holdTransfers(true);
    await c.startDownload(_file('d2').copyWith(relPath: 'P1/c.mp4'));
    expect(
      (queued.state, queued.args['relPath']),
      (TaskState.queued, 'P1/c.mp4'),
    );
  });

  // The message asks for a rename; both Retry buttons must then follow it.
  for (final fromPanel in [true, false]) {
    test('Retry from the ${fromPanel ? 'task panel' : 'transfer list'} follows '
        'a refused file to its new place', () async {
      final (c, centre) = await _app();
      _indexFile('d1');
      _indexFile('d2');
      final t = centre.enqueue(
        TransferRunner.kindName,
        key: 'download:d1',
        cls: TaskClass.transfer,
        args: downloadArgs(_file('d1'), c.app.backendSettings),
      );
      await pumpEventQueue();
      expect(t.error, sharedPathMessage);

      fx.db.execute(
        "UPDATE files SET name = 'c.mp4', rel_path = 'P1/c.mp4', trashed = 1 "
        "WHERE id = 'd1'",
      );
      if (fromPanel) {
        centre.retry(t.id);
      } else {
        await c.retryDownload(
          DownloadJob(
            id: 'd1',
            name: kAMp4,
            relPath: 'P1/a.mp4',
            destPath: '',
            state: DownloadState.error,
            startedAt: DateTime(2026),
            totalBytes: 1,
          ),
        );
      }
      await pumpEventQueue();
      expect(t.error, isNot(sharedPathMessage));
      expect(
        (t.args['name'], t.args['relPath'], t.args['trashed']),
        ('c.mp4', 'P1/c.mp4', true),
      );
    });
  }

  test('Retry of a cancelled download of a trashed file still looks in the '
      'Trash', () async {
    final (c, centre) = await _app();
    centre.holdTransfers(true);
    _indexFile('t1', trashed: true);
    await c.startDownload(_file('t1', trashed: true));
    final first = centre.live.single;
    await pumpEventQueue();
    centre.cancel(first.id);
    await pumpEventQueue();
    await c.retryDownload(
      DownloadJob(
        id: 't1',
        name: kAMp4,
        relPath: 'P1/a.mp4',
        destPath: '',
        state: DownloadState.cancelled,
        startedAt: DateTime(2026),
        totalBytes: 1,
      ),
    );
    final again = centre.live.lastWhere((t) => t.id != first.id);
    expect(again.args['trashed'], isTrue);
  });

  test('a failed sharing reload keeps the people already listed', () async {
    final (c, _) = await _app();
    fx.drive.items['a']!.permissions.add({
      'id': 'perm1',
      'type': 'user',
      'role': 'reader',
      'emailAddress': 'someone@example.com',
    });
    expect((await c.sharePermissions('a')).single.id, 'perm1');
    fx.drive.items.remove('a');
    expect((await c.sharePermissions('a')).single.id, 'perm1');
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useFileOpsFixture('dg_data_loss_');
  _stopTests();
  _trashedDestinationTests();
  _replanTests();
  _appTests();
}
