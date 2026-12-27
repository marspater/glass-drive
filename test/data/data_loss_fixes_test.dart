import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_api_client.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/index_writer.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/app_bootstrap.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../ui/fakes.dart';
import 'fake_drive.dart';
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

  for (final gone in [true, false]) {
    test('a merge whose target a sync ${gone ? 'removed' : 'trashed'} during '
        'a later question moves the folder itself', () async {
      fx.addFolder('e', kPhotos, 'p2');
      fx.addFolder('m', kPhotos, 'p1');
      fx.addFile('eg', 'g.txt', 'e');
      fx.addFile('mg', 'g.txt', 'm');
      fx.addFile('mh', 'h.txt', 'm');
      final moving = await fx.svc.move(
        ['m'],
        'p2',
        onConflict: (c) async {
          if (c.name != 'g.txt') return _merge;
          if (gone) {
            fx.drive.items
              ..remove('e')
              ..remove('eg');
            fx.db
              ..execute("DELETE FROM files WHERE id = 'eg'")
              ..execute("DELETE FROM folders WHERE id = 'e'");
          } else {
            fx.drive.items['e']!.trashed = true;
            fx.db.execute("UPDATE folders SET trashed = 1 WHERE id = 'e'");
          }
          return _keepBoth;
        },
      );
      await fx.settleAll();
      expect(await moving.settled, isTrue);
      expect(fx.drive.items['m']!.parents, ['p2']);
      expect(fx.drive.items['mh']!.parents, ['m']);
    });
  }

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

/// P1/a.mp4 on Drive and in the index.
void _twin(String id, {bool trashed = false}) {
  fx.drive.items[id] = FakeItem(name: kAMp4, parents: ['p1'], trashed: trashed);
  upsertFiles(fx.db, [
    {
      'id': id,
      'name': kAMp4,
      kParentId: 'p1',
      'rel_path': 'P1/a.mp4',
      kInMyDrive: 1,
      kTrashed: trashed ? 1 : 0,
    },
  ]);
}

/// An app over the fixture's index and Drive, with its own services: the
/// controller disposes what it is given.
Future<(GalleryController, TaskCentre)> _app() async {
  fx.drive.items['a']!.name = 'other.mp4'; // or it is a third [_twin]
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
  // Without rclone, a download that is not refused waits for a retry.
  Future<void> ended(TaskRecord t) => fx.until(
    () => t.state == TaskState.failed || t.state == TaskState.retrying,
  );

  Future<TaskRecord> download(
    GalleryController c,
    TaskCentre centre,
    String id,
  ) async {
    await c.startDownload(_file(id));
    final t = centre.live.singleWhere((t) => t.args['fileId'] == id);
    await ended(t);
    return t;
  }

  test('a file that shares its path with another is not downloaded', () async {
    final (c, centre) = await _app();
    _twin('d1');
    _twin('t1', trashed: true);
    // One live and one trashed file at a path are told apart.
    final alone = await download(c, centre, 'd1');
    expect(alone.error, isNot(sharedPathMessage));

    centre.cancel(alone.id);
    _twin('d2');
    for (final id in ['d1', 'd2']) {
      final t = await download(c, centre, id);
      expect((t.state, t.error), (TaskState.failed, sharedPathMessage));
    }
  });

  // The message asks for a rename; made in Drive on the web, it is not in the
  // index yet, and either file may be the renamed one.
  for (final (fromPanel, renamed) in [
    (true, 'd1'),
    (true, 'd2'),
    (false, 'd1'),
    (false, 'd2'),
  ]) {
    test('Retry from the ${fromPanel ? 'task panel' : 'transfer list'} sees '
        '${renamed == 'd1' ? 'the file' : 'its twin'} renamed on Drive before '
        'the next sync', () async {
      final (c, centre) = await _app();
      _twin('d1');
      _twin('d2');
      final t = await download(c, centre, 'd1');
      expect(t.error, sharedPathMessage);

      fx.drive.items[renamed]!.name = 'c.mp4';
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
      await ended(t);
      expect(t.error, isNot(sharedPathMessage));
      final name = renamed == 'd1' ? 'c.mp4' : kAMp4;
      expect((t.args['name'], t.args['relPath']), (name, 'P1/$name'));
    });
  }

  // Drive tells before the next sync, whoever took the name.
  for (final (what, name) in [
    ('its twin was renamed to its name', kAMp4),
    ('both were renamed to one name', "it's c.mp4"),
  ]) {
    test('a download is refused when $what on Drive', () async {
      final (c, centre) = await _app();
      _twin('d1');
      _twin('d2');
      fx.db.execute(
        "UPDATE files SET name = 'b.mp4', rel_path = 'P1/b.mp4' "
        "WHERE id = 'd2'",
      );
      for (final id in ['d1', 'd2']) {
        fx.drive.items[id]!.name = name;
      }
      final t = await download(c, centre, 'd1');
      expect((t.state, t.error), (TaskState.failed, sharedPathMessage));
    });
  }

  test('only a file rclone could mistake for it is a namesake', () async {
    Future<bool> ask() => fx.api.hasNamesake(
      'd1',
      folderId: 'p1',
      leaf: "it's x\uFF0Fy.mp4",
      trashed: false,
    );
    fx.drive.maxPageSize = 1;
    fx.drive.items
      ..['d1'] = FakeItem(name: "it's x/y.mp4", parents: ['p1'])
      ..['d2'] = FakeItem(name: "IT'S x/y.mp4", parents: ['p1'])
      ..['d3'] = FakeItem(name: "it's x/y.mp4", parents: ['p2'])
      ..['d4'] = FakeItem(name: "it's x/y.mp4", parents: ['p1'], trashed: true);
    expect(await ask(), isFalse);
    expect(
      fx.drive.log.last.url.queryParameters['q'],
      "'p1' in parents and trashed = false "
      "and mimeType != '$kFolderMime' and name = 'it\\'s x/y.mp4'",
    );
    // A folder of that name is never what a file download fetches.
    fx.drive.items['d5'] = FakeItem(
      name: "it's x/y.mp4",
      parents: ['p1'],
      mimeType: kFolderMime,
    );
    expect(await ask(), isFalse);
    fx.drive.items['d4']!.trashed = false;
    expect(await ask(), isTrue);
  });

  test('a download follows a file moved and trashed on Drive', () async {
    final (c, centre) = await _app();
    _twin('d1');
    fx.drive.items['d1']!
      ..parents = ['p2']
      ..trashed = true;
    final t = await download(c, centre, 'd1');
    expect((t.args['relPath'], t.args['trashed']), ('P2/a.mp4', true));
  });

  test('a download names its folder by id: a renamed one still has its old '
      'path in the index', () async {
    final (c, centre) = await _app();
    _twin('d1');
    fx.drive.items['p1']!.name = 'Renamed';
    final t = await download(c, centre, 'd1');
    expect(t.args['folderId'], 'p1');
  });

  test('a download follows a file into a folder not synced yet', () async {
    final (c, centre) = await _app();
    _twin('d1');
    // A file at the root shares the bare name, not the place.
    fx.drive.items['r1'] = FakeItem(name: kAMp4);
    upsertFiles(fx.db, [
      {
        'id': 'r1',
        'name': kAMp4,
        kParentId: 'root',
        'rel_path': kAMp4,
        kInMyDrive: 1,
        kTrashed: 0,
      },
    ]);
    fx.drive.items['d1']!.parents = ['new'];
    final t = await download(c, centre, 'd1');
    expect(t.error, isNot(sharedPathMessage));
    expect((t.args['folderId'], t.args['relPath']), ('new', kAMp4));
  });

  test('a file gone from Drive is not fetched by its old path', () async {
    final (c, centre) = await _app();
    _twin('d1');
    fx.drive.items.remove('d1');
    final t = await download(c, centre, 'd1');
    expect(
      (t.state, t.error),
      (TaskState.failed, 'This item is no longer on Google Drive.'),
    );
  });

  test('the index decides when Drive does not answer', () async {
    final (c, centre) = await _app();
    _twin('d1');
    _twin('d2');
    fx.drive.failNext(403, reason: 'insufficientFilePermissions', times: 2);
    final t = await download(c, centre, 'd1');
    expect(t.error, sharedPathMessage);
  });

  test('Retry of a cancelled download of a trashed file still looks in the '
      'Trash', () async {
    final (c, centre) = await _app();
    centre.holdTransfers(true);
    _twin('t1', trashed: true);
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

/// An original an upload Replace moved to the Trash.
void _replaced(String id) => _twin(id, trashed: true);

void _rollbackTests() {
  for (final indexed in [false, true]) {
    test('a rollback passes over an original gone from Drive, '
        '${indexed ? 'still' : 'no longer'} in the index', () async {
      if (indexed) {
        _replaced('gone');
        fx.drive.items.remove('gone');
      }
      _replaced('x');
      await restoreReplaced(fx.svc, fx.api, ['gone', 'x']);
      expect(fx.drive.items['x']!.trashed, isFalse);
    });
  }

  test('a rollback still owes an original Drive has but refused', () async {
    _replaced('t1');
    _replaced('x');
    fx.hook(
      (r) => r.method == 'PATCH' && r.url.path.endsWith('/t1'),
      refusedResponse,
    );
    await expectLater(
      restoreReplaced(fx.svc, fx.api, ['t1', 'x']),
      throwsStateError,
    );
    expect(fx.drive.items['t1']!.trashed, isTrue);
    expect(fx.drive.items['x']!.trashed, isFalse);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useFileOpsFixture('dg_data_loss_');
  _stopTests();
  _trashedDestinationTests();
  _replanTests();
  _appTests();
  _rollbackTests();
}
