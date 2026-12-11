import 'dart:async';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/data/operation_journal.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fileops_harness.dart';

const _xMp4 = 'x.mp4';
const _m2sub = 'm2sub';

/// What Drive shows, for recovery run on the journal alone.
class _Probe implements DriveItemProbe {
  _Probe(this.items);
  final Map<String, DriveItemState> items;
  @override
  Future<DriveItemState?> get(String fileId) async => items[fileId];
}

Map<String, Object?> _file(String id) => Map.of(
  fx.db.select('SELECT name, trashed FROM files WHERE id = ?', [id]).single,
);
int _ops() => fx.j.maxId();
void _putBackTests() {
  test('a Replace put-back that hits a blip is retried, as one op', () async {
    fx.addFile('x', kAMp4, 'p2');
    fx.drive.items.remove('a'); // the move is refused, so x must come back
    fx.hook(
      (r) => r.method == 'PATCH' && r.body.contains('"trashed":false'),
      busyResponse,
    );
    final r = await fx.svc.move(['a'], 'p2', onConflict: replaceConflict);
    expect(await r.settled, isFalse);
    await fx.until(() => fx.timers.any((t) => t.active));
    await fx.advance(const Duration(minutes: 10));
    await fx.until(() => fx.drive.items['x']!.trashed == false);
    await fx.until(() => fx.svc.pendingIds.isEmpty);
    expect(_file('x')[kTrashed], 0);
    expect(
      fx.db
          .select("SELECT state FROM operations WHERE kind = 'restore'")
          .map((row) => row['state']),
      [OpState.done.db],
    );
    expect(fx.messages, isNot(contains(contains('Check the Trash'))));
  });

  test('recovery replays a Replace put-back however old it is', () async {
    final id = fx.j.record(
      OpKind.restore,
      'a',
      before: const {kTrashed: 1},
      after: const {kTrashed: 0, 'restoreOf': 1},
      batchId: 'put-back',
    );
    fx.j.applyLocal(id);
    fx.db.execute(
      'UPDATE operations SET created_at = created_at - ? WHERE id = ?',
      [const Duration(days: 2).inSeconds, id],
    );
    final report = await fx.j.recover(
      _Probe({
        'a': const DriveItemState(
          name: kAMp4,
          parents: ['p1'],
          trashed: true,
          starred: false,
        ),
      }),
    );
    expect(report.replay, [id]);
    expect(fx.j.get(id).state, OpState.appliedLocal);
  });
}

void _retryTests() {
  test('a refused undo keeps its entry for the next Undo', () async {
    final r = await fx.svc.rename('a', _xMp4);
    expect(await r.settled, isTrue);
    fx.drive.failNext(403, reason: 'insufficientFilePermissions');
    expect(await fx.svc.undoBatchIfLatest(r.batchId!), isFalse);
    expect(
      (
        fx.svc.canUndo,
        fx.svc.undoLabel,
        fx.svc.latestUndoBatchId,
        fx.svc.canRedo,
      ),
      (true, 'Rename', r.batchId, false),
    );
    expect(await fx.svc.undoBatchIfLatest(r.batchId!), isTrue);
    expect(fx.drive.items['a']!.name, kAMp4);
  });

  test(
    'Retry of a failed op task fails again, never reports it saved',
    () async {
      fx.drive.failNext(500, times: maxTaskAttempts);
      final r = await fx.svc.trash(['a']);
      for (var i = 0; i < maxTaskAttempts - 1; i++) {
        await fx.until(() => fx.timers.any((t) => t.active));
        await fx.advance(const Duration(minutes: 10));
      }
      expect(await r.settled, isFalse);
      final t = fx.centre.live.single;
      expect(t.state, TaskState.failed);
      fx.centre.retry(t.id);
      await pumpEventQueue();
      expect(fx.centre.live.single.state, TaskState.failed);
      expect(fx.drive.items['a']!.trashed, isFalse);
    },
  );
}

void _namingTests() {
  test('a move into a folder Drive does not have yet waits for it, '
      'without holding up other changes', () async {
    fx.hook(
      (r) => r.method == 'POST' && r.url.path.endsWith('/files'),
      busyResponse,
    );
    final f = await fx.svc.newFolder('p2');
    final folderId = f.newIds.single;
    await fx.until(() => fx.centre.live.single.state == TaskState.retrying);

    final moving = fx.svc.move(['a'], folderId);
    await pumpEventQueue();
    expect(_ops(), 1); // not recorded until the folder is on Drive
    var renamed = false;
    unawaited(fx.svc.rename('b', 'free.mp4').then((_) => renamed = true));
    await pumpEventQueue();
    expect(renamed, isTrue);

    await fx.advance(const Duration(minutes: 10));
    expect(await (await moving).settled, isTrue);
    expect(fx.drive.items['a']!.parents, [folderId]);
    final log = [for (final r in fx.drive.log) '${r.method} ${r.url.path}'];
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
      fx.addFile('s1', _xMp4, null);
      fx.addFile('s2', 'y.mp4', null);
      final r = await fx.svc.rename('s2', _xMp4);
      expect(await r.settled, isTrue);
      expect(fx.drive.items['s2']!.name, _xMp4);
    },
  );

  test(
    'old settled ops of a held batch outlive recovery, so Replace puts back',
    () async {
      final (trashId, moveId) = fx.recordReplacedBatch();
      final old =
          DateTime.now()
              .subtract(const Duration(days: 31))
              .millisecondsSinceEpoch ~/
          1000;
      fx.db.execute(
        'UPDATE operations SET created_at = ?, finished_at = ? WHERE id = ?',
        [old, old, trashId],
      );
      fx.db.execute('UPDATE operations SET created_at = ? WHERE id = ?', [
        old,
        moveId,
      ]);
      fx.rebuild();
      expect(fx.svc.pendingIds, {'b', 'x'}); // x may be put back
      await fx.svc.recoverAtLaunch();
      await fx.until(() => fx.drive.items['x']!.trashed == false);
      await fx.until(() => fx.svc.pendingIds.isEmpty);
    },
  );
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
  fx.addFolder('e', kPhotos, 'p2');
  fx.addFolder('esub', 'Sub', 'e');
  fx.addFolder('m1', kPhotos, 'p1');
  fx.addFolder('m1sub', 'Sub', 'm1');
  fx.addFolder('m2', kPhotos, 'root');
  fx.addFolder(_m2sub, 'Sub', 'm2');
  fx.addFile('f', 'f.txt', _m2sub);
  final reviews = <List<String>>[];
  final r = await fx.svc.moveBatch(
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
  expect(fx.drive.items[_m2sub]!.trashed, isFalse);
  expect(fx.drive.items['f']!.parents, [_m2sub]);
}

void _nestedFolderTests() {
  test(
    'a nested folder whose reviewed rival was replaced is asked again',
    _nestedRivalAskedAgain,
  );
}

void main() {
  useFileOpsFixture('dg_fileops_audit_');
  _putBackTests();
  _retryTests();
  _namingTests();
  _nestedFolderTests();
}
