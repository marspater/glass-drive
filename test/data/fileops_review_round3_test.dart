import 'dart:async';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/fileops_harness.dart';

const _notTrashed = '"trashed":false';
const _msub = 'msub';
const _fTxt = 'f.txt';
const _filesPath = '/files';

int _trashedLocally(String id) =>
    fx.db.select('SELECT trashed FROM files WHERE id = ?', [
          id,
        ]).single[kTrashed]
        as int;

bool _patches(http.Request r, String id, String body) =>
    r.method == 'PATCH' &&
    r.url.path.endsWith('/files/$id') &&
    r.body.contains(body);

bool _moves(http.Request r, String id) =>
    _patches(r, id, '') && r.url.queryParameters.containsKey('addParents');

List<TaskRecord> _restores() => [
  for (final t in fx.centre.live)
    if (t.args['name'] == 'Restore') t,
];

/// e and m both hold Photos; m holds Sub, which holds f.txt.
void _seedMergeTree() {
  fx.addFolder('e', kPhotos, 'p2');
  fx.addFolder('m', kPhotos, 'p1');
  fx.addFolder(_msub, 'Sub', 'm');
  fx.addFile('f', _fTxt, _msub);
}

void _hookNewFolderPost(http.Response Function() answer) => fx.hook(
  (r) => r.method == 'POST' && r.url.path.endsWith(_filesPath),
  answer,
);

/// Drive refuses both the move of a and the put-back of x.
void _hookRefusedPutBack() {
  fx.hook((r) => _moves(r, 'a'), refusedResponse);
  fx.hook((r) => _patches(r, 'x', _notTrashed), refusedResponse);
}

void _undoRedoTests() {
  test('a redo refused after a newer change tells listeners that Undo '
      'changed', () async {
    final r = await fx.svc.rename('a', 'x.mp4');
    expect(await r.settled, isTrue);
    fx.hook((r) => _patches(r, 'a', '"name":"x.mp4"'), refusedResponse);
    Object? seen;
    fx.svc.addListener(
      () => seen = (fx.svc.canUndo, fx.svc.undoLabel, fx.svc.latestUndoBatchId),
    );
    await fx.svc.undo(); // its Drive call is still in flight
    unawaited(fx.svc.redo()); // waits for the undo to settle
    await fx.svc.star(['b'], true); // a newer change: Redo is cleared
    await fx.settleAll();
    expect(fx.drive.items['a']!.name, kAMp4);
    expect(seen, (fx.svc.canUndo, fx.svc.undoLabel, fx.svc.latestUndoBatchId));
    expect(fx.svc.undoLabel, 'Star');
  });
}

void _putBackTests() {
  test('a refused put-back fails its Restore task', () async {
    fx.addFile('x', kAMp4, 'p2');
    _hookRefusedPutBack();
    final r = await fx.svc.move(['a'], 'p2', onConflict: replaceConflict);
    expect(await r.settled, isFalse);
    await fx.settleAll();
    expect(fx.drive.items['x']!.trashed, isTrue);
    expect(_restores().map((t) => (t.state, t.canRetry)), [
      (TaskState.failed, true),
    ]);
  });

  test('a late Retry of a refused put-back leaves alone an item the user '
      'restored and trashed again since', () async {
    fx.addFile('x', kAMp4, 'p2');
    _hookRefusedPutBack();
    await fx.svc.move(['a'], 'p2', onConflict: replaceConflict);
    await fx.settleAll();
    final putBack = _restores().single;
    expect(await (await fx.svc.restore(['x'])).settled, isTrue);
    expect(await (await fx.svc.trash(['x'])).settled, isTrue);
    fx.centre.retry(putBack.id);
    await fx.settleAll();
    expect(fx.drive.items['x']!.trashed, isTrue);
    expect((putBack.state, putBack.canRetry), (TaskState.failed, false));
  });

  test('Retry of a refused put-back does not restore the original a later '
      'Replace trashed', () async {
    fx.addFile('x', kAMp4, 'p2');
    fx.addFile('b', kAMp4, 'p1'); // b collides with a once a is in p2
    // Both Replacements are chosen, then Drive refuses b's move and the
    // automatic put-back of a.
    fx.hook((r) => _moves(r, 'b'), refusedResponse);
    fx.hook((r) => _patches(r, 'a', _notTrashed), refusedResponse);
    final r = await fx.svc.moveBatch(
      ['a', 'b'],
      'p2',
      onBatchConflict: (_) async => const ConflictBatchResolution(
        fileDefault: ConflictResolution(action: ConflictAction.replace),
      ),
    );
    await fx.settleAll();
    expect(await r.settled, isFalse);
    expect(fx.drive.items['x']!.trashed, isTrue);
    expect(fx.drive.items['a']!.trashed, isTrue);

    for (final t in [
      for (final t in fx.centre.live)
        if (t.state == TaskState.failed && t.canRetry) t,
    ]) {
      fx.centre.retry(t.id);
      await fx.settleAll();
    }
    // a is owed back: its replacement never landed. x is not — a took its
    // place, and a Restore is not a placement.
    expect(fx.drive.items['a']!.trashed, isFalse);
    expect(fx.drive.items['x']!.trashed, isTrue);
    expect(_trashedLocally('x'), 1);
  });

  test('a failed op task with nothing left to run offers no Retry', () async {
    fx.drive.failNext(500, times: maxTaskAttempts);
    final r = await fx.svc.trash(['a']);
    await fx.settleAll();
    expect(await r.settled, isFalse);
    final t = fx.centre.live.single;
    expect((t.state, t.canRetry), (TaskState.failed, false));
  });

  test('Retry of a refused put-back puts the original back, without running '
      'the exhausted placement again', () async {
    fx.addFile('x', kAMp4, 'p2');
    for (var i = 0; i < maxTaskAttempts; i++) {
      fx.hook((r) => _moves(r, 'a'), busyResponse);
    }
    fx.hook((r) => _patches(r, 'x', _notTrashed), refusedResponse);
    final r = await fx.svc.move(['a'], 'p2', onConflict: replaceConflict);
    await fx.settleAll();
    expect(await r.settled, isFalse);
    expect(fx.drive.items['x']!.trashed, isTrue);
    final placements = fx.drive.log.where((r) => _patches(r, 'a', '')).length;
    expect(placements, 0); // every placement attempt got the 503

    // The Replace itself has nothing left to run; its put-back does.
    final replaced = fx.centre.live.singleWhere(
      (t) => t.args['name'] == 'Move',
    );
    expect((replaced.state, replaced.canRetry), (TaskState.failed, false));
    final putBack = _restores().single;
    expect((putBack.state, putBack.canRetry), (TaskState.failed, true));
    fx.centre.retry(putBack.id);
    await fx.settleAll();
    expect(
      _restores(),
      isEmpty,
    ); // handed over to a fresh put-back, which landed
    expect(replaced.state, TaskState.failed);
    expect(fx.drive.items['x']!.trashed, isFalse);
    expect(_trashedLocally('x'), 0);
    expect(fx.drive.items['a']!.parents, ['p1']);
    expect(fx.drive.log.where((r) => _patches(r, 'a', '')).length, placements);
  });
}

void _newFolderTests() {
  test('a merge into a New Folder not on Drive yet waits for it before '
      'taking the names lock', () async {
    _seedMergeTree();
    _hookNewFolderPost(busyResponse);
    final folder = (await fx.svc.newFolder('e', name: 'Sub')).newIds.single;
    await fx.until(() => fx.centre.live.single.state == TaskState.retrying);

    await fx.expectRenameLandsWhileMoveWaits(
      () => fx.svc.move(['m'], 'p2', onConflict: mergeConflict),
    );
    expect(fx.drive.items['f']!.parents, [folder]);
  });

  test('a merge that waited for a New Folder Drive then refused moves the '
      'items next to it, not into it', () async {
    _seedMergeTree();
    _hookNewFolderPost(busyResponse);
    _hookNewFolderPost(refusedResponse);
    final folder = (await fx.svc.newFolder('e', name: 'Sub')).newIds.single;
    await fx.until(() => fx.centre.live.single.state == TaskState.retrying);

    final moving = fx.svc.move(['m'], 'p2', onConflict: mergeConflict);
    await fx.advance(const Duration(minutes: 10));
    expect(await (await moving).settled, isTrue);
    expect(fx.drive.items['f']!.parents, [_msub]);
    expect(fx.drive.items[_msub]!.parents, ['e']);
    expect(
      fx.db.select(
        "SELECT 1 FROM operations WHERE json_extract(payload, "
        "'\$.after.parent_id') = ?",
        [folder],
      ),
      isEmpty,
    );
  });

  test('a reviewed merge whose New Folder Drive refused while the merge '
      'waited for it moves the items next to it, never into it', () async {
    _seedMergeTree();
    _hookNewFolderPost(busyResponse);
    _hookNewFolderPost(refusedResponse);
    final folder = (await fx.svc.newFolder('e', name: 'Sub')).newIds.single;
    await fx.until(
      () =>
          fx.centre.live
              .singleWhere((t) => t.args['name'] == 'New Folder')
              .state ==
          TaskState.retrying,
    );

    final merging = fx.svc.moveBatch(
      ['m'],
      'p2',
      onBatchConflict: (_) async => const ConflictBatchResolution(
        folderDefault: ConflictResolution(action: ConflictAction.merge),
      ),
    );
    await fx.advance(const Duration(minutes: 10));
    expect(await (await merging).settled, isTrue);
    await fx.settleAll();
    // Beside the folder Drive refused, never inside it.
    expect(fx.drive.items['f']!.parents, [_msub]);
    expect(fx.drive.items[_msub]!.parents, ['e']);
    expect(
      fx.db.select(
        "SELECT 1 FROM operations WHERE json_extract(payload, "
        "'\$.after.parent_id') = ?",
        [folder],
      ),
      isEmpty,
    );
  });

  test('Keep Both is asked for while a New Folder under the destination is '
      'still on its way', () async {
    _seedMergeTree();
    final post = Completer<http.Response>();
    fx.once.add((
      (r) => r.method == 'POST' && r.url.path.endsWith(_filesPath),
      () => post.future,
    ));
    // The creation is applied locally and stuck on its POST: unsettled.
    unawaited(fx.svc.newFolder('e', name: 'Sub'));
    await fx.until(
      () => fx.db
          .select(
            "SELECT 1 FROM folders WHERE name = 'Sub' AND parent_id = 'e'",
          )
          .isNotEmpty,
    );
    await fx.until(
      () => fx.centre.live.any((t) => t.state == TaskState.running),
    );
    expect(fx.svc.pendingIds, isNotEmpty);

    var asked = 0;
    Future<ConflictResolution?> keepBoth(NameConflict _) async {
      asked++;
      return const ConflictResolution(action: ConflictAction.keepBoth);
    }

    final moving = fx.svc.move(['m'], 'p2', onConflict: keepBoth);
    await pumpEventQueue();
    // The dialog cannot wait for a folder this answer never enters.
    expect(asked, 1);
    post.complete(http.Response('{}', 200));
    await fx.settleAll();
    expect(await (await moving).settled, isTrue);
  });
}

void _recoveryTests() {
  test('launch recovery holds a replaced item, so an explicit Restore never '
      'undoes a newer Trash', () async {
    fx.recordReplacedBatch();
    fx.rebuild();
    final probe = Completer<http.Response>();
    fx.once.add((
      (r) => r.method == 'GET' && r.url.path.endsWith('/files/b'),
      () => probe.future,
    ));
    final recovering = fx.svc.recoverAtLaunch();
    await pumpEventQueue();
    // The user restores x; its first Drive call gets a 503.
    fx.hook((r) => _patches(r, 'x', _notTrashed), busyResponse);
    final restoring = fx.svc.restore(['x']);
    await pumpEventQueue();
    probe.complete(driveError(404, 'notFound'));
    await recovering;
    await fx.until(() => _trashedLocally('x') == 0);
    // Then trashes it again before that Restore retried.
    final trashing = fx.svc.trash(['x']);
    await fx.settleAll();
    await restoring;
    await trashing;
    await fx.settleAll();
    expect(fx.drive.items['x']!.trashed, isTrue);
    expect(_trashedLocally('x'), 1);
  });
}

void main() {
  useFileOpsFixture('dg_fileops_round3_');
  _undoRedoTests();
  _putBackTests();
  _newFolderTests();
  _recoveryTests();
}
