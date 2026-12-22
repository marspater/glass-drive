import 'dart:async';

import 'package:drive_glass/core/platform/power_source.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/task_store.dart';
// fake_async ships with flutter_test but is not listed in dev_dependencies.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fakes.dart';

final _t0 = DateTime.utc(2026);

/// Runs [body] on a fake clock with a centre wired to it.
void _withCentre(
  void Function(FakeAsync async, TaskCentre centre, FakeRunner runner) body, {
  TaskStore? store,
  DriveRateGate? gate,
  List<double> random = const [0.5],
}) {
  fakeAsync((async) {
    final runner = FakeRunner();
    final centre = TaskCentre(
      runners: [runner],
      store: store,
      rateGate: gate,
      now: () => _t0.add(async.elapsed),
      random: SeqRandom(random),
    );
    body(async, centre, runner);
    centre.dispose();
  });
}

TaskRecord _add(
  TaskCentre c,
  String key,
  TaskClass cls, {
  int priority = 0,
  bool persistent = false,
}) => c.enqueue(
  'fake',
  key: key,
  cls: cls,
  priority: priority,
  persistent: persistent,
);

Database _db() {
  final db = sqlite3.openInMemory();
  runLibraryMigrations(db);
  return db;
}

void main() {
  test('an Interactive task overtakes 500 queued Maintenance tasks', () {
    _withCentre((async, centre, runner) {
      for (var i = 0; i < 500; i++) {
        _add(centre, 'thumb:$i', TaskClass.maintenance);
      }
      async.flushMicrotasks();
      expect(runner.started, hasLength(2));

      final visible = _add(centre, 'thumb:visible', TaskClass.interactive);
      async.flushMicrotasks();
      expect(runner.started.last, visible.id);

      // A queued Maintenance task promoted by a visible thumbnail starts too.
      final promoted = _add(centre, 'thumb:400', TaskClass.interactive);
      async.flushMicrotasks();
      expect(promoted.cls, TaskClass.interactive);
      expect(runner.started.last, promoted.id);
      expect(runner.runningIn(TaskClass.maintenance), 2);
    });
  });

  test('per-class caps 4/2/1/2 are reached and never exceeded', () {
    _withCentre((async, centre, runner) {
      var n = 0;
      runner.body = (t, ctx) =>
          Future<void>.delayed(Duration(milliseconds: 100 + (n++ * 37) % 400));
      for (final cls in TaskClass.values) {
        for (var i = 0; i < 30; i++) {
          _add(centre, '${cls.name}:$i', cls);
        }
      }
      async.elapse(const Duration(minutes: 2));
      expect(runner.completed, 120);
      for (final cls in TaskClass.values) {
        expect(runner.maxRunning[cls], cls.cap, reason: cls.name);
      }
    });
  });

  test('Maintenance cap is 1 on battery', () {
    _withCentre((async, centre, runner) {
      centre.setOnBattery(true);
      for (var i = 0; i < 5; i++) {
        _add(centre, 'm$i', TaskClass.maintenance);
      }
      async.flushMicrotasks();
      expect(runner.runningIn(TaskClass.maintenance), 1);
      centre.setOnBattery(false);
      async.flushMicrotasks();
      expect(runner.runningIn(TaskClass.maintenance), 2);
    });
  });

  test(
    'Maintenance gets 0 new starts while scrolling, resumes 250 ms after',
    () {
      _withCentre((async, centre, runner) {
        final first = _add(centre, 'm0', TaskClass.maintenance);
        async.flushMicrotasks();
        centre.setScrolling(true);
        for (var i = 1; i < 5; i++) {
          _add(centre, 'm$i', TaskClass.maintenance);
        }
        final interactive = _add(centre, 'i0', TaskClass.interactive);
        async.flushMicrotasks();
        // A task already running keeps running; Interactive still starts.
        expect(runner.started, [first.id, interactive.id]);

        runner.complete(first.id);
        async.flushMicrotasks();
        expect(runner.runningIn(TaskClass.maintenance), 0);

        centre.setScrolling(false);
        async.elapse(const Duration(milliseconds: 249));
        expect(runner.runningIn(TaskClass.maintenance), 0);
        // A new scroll before the settle time restarts the wait.
        centre.setScrolling(true);
        centre.setScrolling(false);
        async.elapse(const Duration(milliseconds: 249));
        expect(runner.runningIn(TaskClass.maintenance), 0);
        async.elapse(const Duration(milliseconds: 1));
        expect(runner.runningIn(TaskClass.maintenance), 2);
      });
    },
  );

  test('dedupe by key returns the live task, promoted', () {
    _withCentre((async, centre, runner) {
      centre.pauseQueue(); // keep the Maintenance task queued
      final a = _add(centre, 'thumb:1', TaskClass.maintenance, priority: 1);
      final b = _add(centre, 'thumb:1', TaskClass.transfer, priority: 5);
      expect(identical(a, b), isTrue);
      expect(centre.live, hasLength(1));
      expect(a.cls, TaskClass.transfer);
      expect(a.priority, 5);
      // A lower class or priority never demotes.
      _add(centre, 'thumb:1', TaskClass.maintenance, priority: 2);
      expect((a.cls, a.priority), (TaskClass.transfer, 5));

      // Priority orders within a class.
      final low = _add(centre, 'x', TaskClass.metadata);
      final high = _add(centre, 'y', TaskClass.metadata, priority: 9);
      centre.resumeQueue();
      async.flushMicrotasks();
      expect(runner.started, contains(high.id));
      expect(runner.started, isNot(contains(low.id)));

      // A running task keeps its class (slot counts stay right).
      _add(centre, 'y', TaskClass.interactive, priority: 20);
      expect(high.cls, TaskClass.metadata);
      expect(high.priority, 20);
    });
  });

  test('retry backoff: jitter bounds, max 5 attempts, then failed', () {
    for (final (r, factor) in [(0.0, 0.5), (0.999, 1.499)]) {
      _withCentre(random: [r], (async, centre, runner) {
        final t = _add(centre, 'dl', TaskClass.transfer);
        final delays = <Duration>[];
        for (var attempt = 1; attempt <= 5; attempt++) {
          async.flushMicrotasks();
          expect(t.state, TaskState.running);
          expect(t.attempts, attempt);
          runner.fail(t.id, const TaskError('net', retryable: true));
          async.flushMicrotasks();
          if (attempt == 5) break;
          expect(t.state, TaskState.retrying);
          final d = t.notBefore!.difference(_t0.add(async.elapsed));
          delays.add(d);
          // Not started before notBefore.
          async.elapse(d - const Duration(milliseconds: 1));
          expect(t.state, TaskState.retrying);
          async.elapse(const Duration(milliseconds: 1));
        }
        expect(t.state, TaskState.failed);
        expect(t.error, 'net');
        expect(centre.live, [t]); // failed stays for "Needs attention"
        expect(delays, [
          for (final s in [2, 4, 8, 16])
            Duration(milliseconds: (s * 1000 * factor).round()),
        ]);
      });
    }
  });

  test('backoff is capped at 300 s and non-retryable errors fail at once', () {
    _withCentre(random: [0.999], (async, centre, runner) {
      expect(centre.retryDelay(20).inMilliseconds, (300000 * 1.499).round());
      final t = _add(centre, 'dl', TaskClass.transfer);
      async.flushMicrotasks();
      runner.fail(t.id, const TaskError('403 forbidden'));
      async.flushMicrotasks();
      expect((t.state, t.attempts), (TaskState.failed, 1));
      centre.retry(t.id);
      async.flushMicrotasks();
      expect((t.state, t.attempts), (TaskState.running, 1));
    });
  });

  test('a rate-limited error cools the rate gate down', () {
    fakeAsync((async) {
      DateTime now() => _t0.add(async.elapsed);
      final gate = DriveRateGate(now: now);
      final runner = FakeRunner();
      final centre = TaskCentre(
        runners: [runner],
        rateGate: gate,
        now: now,
        random: SeqRandom([0.5]),
      );
      final t = _add(centre, 'w', TaskClass.metadata);
      async.flushMicrotasks();
      runner.fail(t.id, const TaskError('429', rateLimited: true));
      async.flushMicrotasks();
      expect(t.state, TaskState.retrying);
      var granted = false;
      gate.acquire().then((_) => granted = true).ignore();
      async.elapse(const Duration(milliseconds: 1999));
      expect(granted, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      expect(granted, isTrue);
      centre.dispose();
    });
  });

  test('pause and resume queued work; queue-wide pause spares Interactive', () {
    _withCentre((async, centre, runner) {
      centre.pauseQueue();
      final tr = _add(centre, 'tr', TaskClass.transfer);
      final md = _add(centre, 'md', TaskClass.metadata);
      final mt = _add(centre, 'mt', TaskClass.maintenance);
      final ia = _add(centre, 'ia', TaskClass.interactive);
      async.flushMicrotasks();
      expect(runner.started, [ia.id]);

      centre.pause(tr.id);
      expect(tr.state, TaskState.paused);
      centre.resumeQueue();
      async.flushMicrotasks();
      expect(runner.started, unorderedEquals([ia.id, md.id, mt.id]));
      expect(tr.state, TaskState.paused);

      centre.resume(tr.id);
      async.flushMicrotasks();
      expect(tr.state, TaskState.running);

      // Pausing a running task stops it; a resume while it settles does not
      // start a second run.
      centre.pause(tr.id);
      expect(runner.cancelled, [tr.id]);
      centre.resume(tr.id);
      async.flushMicrotasks();
      expect(runner.started.where((id) => id == tr.id), hasLength(2));
      expect(tr.state, TaskState.running);
      expect(tr.attempts, 1);
    });
  });

  test('pause, resume, pause on a settling run ends paused', () {
    _withCentre((async, centre, runner) {
      final tr = _add(centre, 'tr', TaskClass.transfer);
      async.flushMicrotasks();
      expect(tr.state, TaskState.running);
      centre.pause(tr.id);
      centre.resume(tr.id);
      centre.pause(tr.id);
      async.flushMicrotasks();
      expect(tr.state, TaskState.paused);
      expect(runner.started, [tr.id]);
    });
  });

  test('holdTransfers holds Transfer starts only, even a resume that '
      'requeues a settling run, and leaves the user pause alone', () {
    _withCentre((async, centre, runner) {
      final tr = _add(centre, 'tr', TaskClass.transfer);
      async.flushMicrotasks();
      centre.holdTransfers(true);
      expect(centre.pause(tr.id), isTrue);
      expect(centre.pause(tr.id), isFalse, reason: 'already stopping');
      centre.resume(tr.id);
      final waiting = _add(centre, 'w', TaskClass.transfer);
      final md = _add(centre, 'md', TaskClass.metadata);
      async.flushMicrotasks();
      expect(tr.state, TaskState.queued);
      expect(runner.started, [tr.id, md.id]);
      expect(centre.queuePaused, isFalse);

      centre.holdTransfers(false);
      async.flushMicrotasks();
      expect(runner.started, [tr.id, md.id, tr.id, waiting.id]);
    });
  });

  test('whenStopped completes only after the task left running', () {
    _withCentre((async, centre, runner) {
      final tr = _add(centre, 'tr', TaskClass.transfer);
      async.flushMicrotasks();
      expect(tr.state, TaskState.running);
      var settledState = TaskState.running;
      var done = false;
      unawaited(
        centre.whenStopped([tr.id]).then((_) {
          done = true;
          settledState = tr.state;
        }),
      );
      centre.pause(tr.id);
      async.flushMicrotasks();
      expect(done, isTrue);
      expect(settledState, TaskState.paused);
    });
  });

  test('a runner that never lets go still ends the stop wait at the deadline, '
      'and its late return changes nothing', () {
    fakeAsync((async) {
      final stuck = Completer<void>();
      TaskContext? stuckCtx;
      final runner = FakeRunner()
        ..body = (t, ctx) {
          stuckCtx = ctx;
          return stuck.future;
        };
      final centre = TaskCentre(
        runners: [runner],
        now: () => _t0.add(async.elapsed),
        random: SeqRandom([0.5]),
      );
      final t = centre.enqueue('fake', key: 'stuck', cls: TaskClass.transfer);
      async.flushMicrotasks();
      expect(t.state, TaskState.running);

      var stopped = false;
      unawaited(
        centre.whenStopped([t.id]).then((_) {
          stopped = true;
        }),
      );
      centre.pause(t.id);
      async.elapse(TaskCentre.stopWait - const Duration(milliseconds: 1));
      expect(stopped, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      expect(stopped, isTrue);
      expect(t.state, TaskState.paused);

      // The class slot is free, and the stray run no longer owns the task.
      final next = _add(centre, 'next', TaskClass.transfer);
      async.flushMicrotasks();
      expect(next.state, TaskState.running);
      // The stray run still holds its context, whose writes are now void.
      stuckCtx!.progress(0.9);
      stuckCtx!.saveResume(<String, Object?>{'part': 9});
      async.flushMicrotasks();
      expect(t.progress, isNot(0.9));
      expect(t.resume, isNot(contains('part')));

      stuck.complete();
      async.flushMicrotasks();
      expect(t.state, TaskState.paused);
      expect(centre.live.where((x) => x.id == t.id), [t]);

      centre.dispose();
    });
  });

  test('a new run clears canRetry left by an earlier failure', () {
    _withCentre((async, centre, runner) {
      final t = _add(centre, 'md', TaskClass.metadata);
      async.flushMicrotasks();
      runner.fail(t.id, const TaskError('refused', canRetry: false));
      async.flushMicrotasks();
      expect((t.state, t.canRetry), (TaskState.failed, false));
      centre.retry(t.id);
      async.flushMicrotasks();
      expect((t.state, t.canRetry), (TaskState.running, true));
    });
  });

  test('offline holds all but Interactive; the user pause is kept', () {
    _withCentre((async, centre, runner) {
      centre.setOffline(true);
      final tr = _add(centre, 'tr', TaskClass.transfer);
      final md = _add(centre, 'md', TaskClass.metadata);
      final ia = _add(centre, 'ia', TaskClass.interactive);
      async.flushMicrotasks();
      expect(runner.started, [ia.id]);

      centre.pauseQueue();
      centre.setOffline(false);
      async.flushMicrotasks();
      expect(runner.started, [ia.id]);
      expect(centre.queuePaused, isTrue);
      centre.resumeQueue();
      async.flushMicrotasks();
      expect(runner.started, unorderedEquals([ia.id, tr.id, md.id]));
    });
  });

  test('a network failure uses an attempt until offline is confirmed, then '
      'waits for free and runs again once online', () {
    _withCentre((async, centre, runner) {
      var reported = 0;
      centre.onNetworkError = () => reported++;
      final t = _add(centre, 'dl', TaskClass.transfer);
      async.flushMicrotasks();
      runner.fail(t.id, const TaskError('i/o timeout', network: true));
      async.flushMicrotasks();
      expect(
        (t.state, t.attempts, t.error),
        (TaskState.retrying, 1, 'i/o timeout'),
      );
      expect(reported, 1);
      // The probe confirms offline: refunded and held.
      centre.setOffline(true);
      expect((t.attempts, t.error), (0, waitingForNetwork));
      async.elapse(const Duration(minutes: 1));
      expect(t.state, TaskState.retrying);
      centre.setOffline(false);
      async.flushMicrotasks();
      expect((t.state, t.error), (TaskState.running, null));
      // Failing while already offline is free at once.
      centre.setOffline(true);
      runner.fail(t.id, const TaskError('i/o timeout', network: true));
      async.flushMicrotasks();
      expect((t.attempts, t.error), (0, waitingForNetwork));
    });
  });

  test('two network failures before one offline verdict are both refunded; '
      'an online verdict keeps both charged', () {
    for (final offline in [true, false]) {
      _withCentre((async, centre, runner) {
        centre.onNetworkError = () {};
        final t = _add(centre, 'dl', TaskClass.transfer);
        async.flushMicrotasks();
        runner.fail(t.id, const TaskError('i/o timeout', network: true));
        async.flushMicrotasks();
        async.elapse(t.notBefore!.difference(_t0.add(async.elapsed)));
        expect(t.state, TaskState.running); // retried before the verdict
        runner.fail(t.id, const TaskError('i/o timeout', network: true));
        async.flushMicrotasks();
        expect((t.state, t.attempts), (TaskState.retrying, 2));
        centre.setOffline(offline);
        expect(t.attempts, offline ? 0 : 2);
      });
    }
  });

  test('a slow network failure keeps using attempts while each probe says '
      'online, and ends failed', () {
    _withCentre((async, centre, runner) {
      centre.onNetworkError = () {};
      final t = _add(centre, 'dl', TaskClass.transfer);
      for (var i = 0; i < maxTaskAttempts; i++) {
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 90)); // dies 90 s in
        runner.fail(t.id, const TaskError('unexpected EOF', network: true));
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 3));
        centre.setOffline(false); // the probe found the network fine
        if (t.state == TaskState.retrying) {
          async.elapse(t.notBefore!.difference(_t0.add(async.elapsed)));
        }
      }
      expect((t.state, t.attempts), (TaskState.failed, maxTaskAttempts));
    });
  });

  test('after online was confirmed, network failures use attempts; the failed '
      'task re-runs when offline turns online', () {
    _withCentre((async, centre, runner) {
      centre.onNetworkError = () {};
      centre.setOffline(false);
      final t = _add(centre, 'dl', TaskClass.transfer);
      for (var i = 0; i < maxTaskAttempts; i++) {
        async.flushMicrotasks();
        runner.fail(t.id, const TaskError('dial tcp', network: true));
        async.flushMicrotasks();
        if (t.state == TaskState.retrying) {
          async.elapse(t.notBefore!.difference(_t0.add(async.elapsed)));
        }
      }
      expect((t.state, t.attempts), (TaskState.failed, maxTaskAttempts));
      centre.setOffline(false); // still online: no loop
      async.flushMicrotasks();
      expect(t.state, TaskState.failed);
      centre.setOffline(true);
      centre.setOffline(false);
      async.flushMicrotasks();
      expect((t.state, t.attempts), (TaskState.running, 1));
    });
  });

  test('with no network monitor a network failure still ends failed', () {
    _withCentre((async, centre, runner) {
      final t = _add(centre, 'dl', TaskClass.transfer);
      for (var i = 0; i < maxTaskAttempts; i++) {
        async.flushMicrotasks();
        runner.fail(t.id, const TaskError('dial tcp', network: true));
        async.flushMicrotasks();
        if (t.state == TaskState.retrying) {
          async.elapse(t.notBefore!.difference(_t0.add(async.elapsed)));
        }
      }
      expect(t.state, TaskState.failed);
    });
  });

  test('restartRunning stops a run and starts it again, fresh budget', () {
    _withCentre((async, centre, runner) {
      final t = _add(centre, 'dl', TaskClass.transfer);
      async.flushMicrotasks();
      centre.restartRunning(t.id);
      async.flushMicrotasks();
      expect(runner.cancelled, [t.id]);
      expect(runner.started, [t.id, t.id]);
      expect((t.state, t.attempts), (TaskState.running, 1));
    });
  });

  test('cancel queued and running tasks', () {
    _withCentre((async, centre, runner) {
      final a = _add(centre, 'a', TaskClass.metadata);
      final b = _add(centre, 'b', TaskClass.metadata);
      async.flushMicrotasks();
      expect(runner.started, [a.id]);

      centre.cancel(b.id);
      expect(b.state, TaskState.cancelled);

      centre.cancel(a.id);
      expect(runner.cancelled, [a.id]);
      async.flushMicrotasks();
      expect(a.state, TaskState.cancelled);
      expect(centre.live, isEmpty);
      // The key is free again.
      final again = _add(centre, 'a', TaskClass.metadata);
      expect(again.id, isNot(a.id));
    });
  });

  test('restore reloads live rows, reattaches running ones, prunes history', () {
    final db = _db();
    final store = TaskStore(db);
    late int keptRunning, interrupted, queued, paused, recentDone;
    _withCentre(store: store, (async, centre, runner) {
      final r1 = _add(centre, 'r1', TaskClass.transfer, persistent: true);
      final r2 = _add(centre, 'r2', TaskClass.transfer, persistent: true);
      final q = _add(centre, 'q', TaskClass.transfer, persistent: true);
      final p = _add(centre, 'p', TaskClass.transfer, persistent: true);
      final d = _add(centre, 'd', TaskClass.interactive, persistent: true);
      _add(centre, 'mem', TaskClass.maintenance); // not persistent
      centre.pause(p.id);
      async.flushMicrotasks();
      runner.complete(d.id);
      async.flushMicrotasks();
      (keptRunning, interrupted, queued, paused, recentDone) = (
        r1.id,
        r2.id,
        q.id,
        p.id,
        d.id,
      );
      // The app quits here with r1 and r2 running.
    });
    final day = const Duration(days: 1).inMilliseconds;
    final old = _t0.millisecondsSinceEpoch - 31 * day;
    db.execute(
      "INSERT INTO tasks(kind, state, payload, created_at, updated_at) "
      "VALUES ('fake', 'done', '{\"cls\":\"transfer\",\"key\":\"old\"}', ?, ?)",
      [old, old],
    );
    final oldId = db.lastInsertRowId;

    _withCentre(store: store, (async, centre, runner) {
      runner.reattachResults[keptRunning] = TaskState.running;
      centre.restore().ignore();
      async.flushMicrotasks();

      final byId = {for (final t in centre.live) t.id: t};
      expect(
        byId.keys,
        unorderedEquals([keptRunning, interrupted, queued, paused]),
      );
      expect(byId[keptRunning]!.state, TaskState.running);
      expect(byId[keptRunning]!.attempts, 1); // reattach is not a new attempt
      expect(byId[interrupted]!.state, TaskState.paused);
      expect(byId[interrupted]!.error, interruptedMessage);
      expect(byId[paused]!.state, TaskState.paused);
      // r1 holds one Transfer slot, so the queued row takes the other.
      expect(runner.started, [keptRunning, queued]);

      final ids = [for (final r in db.select('SELECT id FROM tasks')) r['id']];
      expect(ids, isNot(contains(oldId)));
      expect(ids, contains(recentDone));
      List<TaskRecord>? history;
      centre.history().then((h) => history = h).ignore();
      async.flushMicrotasks();
      expect(history!.map((t) => t.id), [recentDone]);
    });
    db.close();
  });

  for (final (name, cls, priority) in [
    ('Interactive', TaskClass.interactive, 0),
    ('priority-9 Transfer', TaskClass.transfer, 9),
  ]) {
    test('a listener enqueueing a $name task mid-pump keeps caps', () {
      _withCentre((async, centre, runner) {
        centre.pauseQueue();
        final a = _add(centre, 'a', TaskClass.transfer);
        _add(centre, 'b', TaskClass.transfer);
        var fired = false;
        centre.addListener(() {
          if (fired || a.state != TaskState.running) return;
          fired = true;
          _add(centre, 'c', cls, priority: priority);
        });
        centre.resumeQueue();
        async.flushMicrotasks();
        expect(fired, isTrue);
        expect(runner.maxRunning[TaskClass.transfer], 2);
        expect(runner.started.toSet(), hasLength(runner.started.length));
      });
    });
  }

  test('pmset output parses to battery state', () {
    expect(
      parsePmsetOnBattery(
        "Now drawing from 'Battery Power'\n -InternalBattery",
      ),
      isTrue,
    );
    expect(parsePmsetOnBattery("Now drawing from 'AC Power'\n"), isFalse);
    expect(parsePmsetOnBattery(''), isNull);
  });

  test('batch notifies once and 3,000 enqueues are fast; live is cached', () {
    _withCentre((async, centre, runner) {
      var n = 0;
      centre.addListener(() => n++);
      final sw = Stopwatch()..start();
      centre.batch(() {
        for (var i = 0; i < 3000; i++) {
          _add(centre, 'b$i', TaskClass.maintenance);
        }
      });
      sw.stop();
      expect(n, lessThanOrEqualTo(2));
      // x10 headroom: the suite runs files in parallel on a loaded machine.
      expect(sw.elapsedMilliseconds, lessThan(2000));
      expect(centre.live, hasLength(3000));
      expect(identical(centre.live, centre.live), isTrue);
    });
  });

  test('clearHistory deletes terminal rows of one kind, never live ones', () {
    final db = _db();
    final store = TaskStore(db);
    fakeAsync((async) {
      final a = FakeRunner('a'), b = FakeRunner('b');
      final centre = TaskCentre(runners: [a, b], store: store);
      TaskRecord add(String kind, String key) => centre.enqueue(
        kind,
        key: key,
        cls: kind == 'a' ? TaskClass.transfer : TaskClass.maintenance,
      );
      final done = add('a', 'd');
      final failed = add('a', 'f');
      final otherDone = add('b', 'o');
      async.flushMicrotasks();
      a.complete(done.id);
      a.fail(failed.id, const TaskError('boom'));
      b.complete(otherDone.id);
      async.flushMicrotasks();
      centre.clearHistory(kind: 'a');
      expect(
        store.history().map((t) => t.id),
        unorderedEquals([failed.id, otherDone.id]),
      );
      centre.clearHistory();
      expect(store.history().map((t) => t.id), [failed.id]);
      expect(centre.live, [failed]);
      centre.dispose();
    });
  });

  test('T-13: progress ticks coalesce while state changes notify at once', () {
    _withCentre((async, centre, runner) {
      TaskContext? ctx;
      final done = Completer<void>();
      runner.body = (t, c) {
        ctx = c;
        return done.future;
      };
      _add(centre, 'dl:1', TaskClass.transfer);
      async.flushMicrotasks();
      expect(ctx, isNotNull);

      var notifications = 0;
      centre.addListener(() => notifications++);

      // A burst of progress ticks within one window notifies once.
      for (var i = 1; i <= 20; i++) {
        ctx!.progress(i / 40);
      }
      expect(notifications, 0);
      async.elapse(TaskCentre.progressCoalesce);
      expect(notifications, 1);

      // Identical progress value does not schedule a notification.
      ctx!.progress(20 / 40);
      async.elapse(TaskCentre.progressCoalesce);
      expect(notifications, 1);

      // A state change cancels any pending progress timer and notifies at once.
      ctx!.progress(0.75);
      expect(notifications, 1);
      done.complete();
      async.flushMicrotasks();
      expect(notifications, 2);
      async.elapse(TaskCentre.progressCoalesce);
      expect(notifications, 2);
    });
  });

  test('restore that is disposed while a reattach answers starts nothing', () {
    final db = _db();
    final store = TaskStore(db);
    late int running;
    _withCentre(store: store, (async, centre, runner) {
      running = _add(centre, 'r', TaskClass.transfer, persistent: true).id;
      async.flushMicrotasks();
      expect(runner.started, [running]);
    });
    fakeAsync((async) {
      final runner = FakeRunner();
      final centre = TaskCentre(
        runners: [runner],
        store: store,
        now: () => _t0.add(async.elapsed),
      );
      final hold = Completer<void>();
      runner.reattachHold = hold;
      runner.reattachResults[running] = TaskState.running;
      centre.restore().ignore();
      async.flushMicrotasks();
      centre.dispose();
      hold.complete();
      async.flushMicrotasks();
      expect(runner.started, isEmpty);
    });
    db.close();
  });

  test('tasks queued behind a cancelled reattach still start', () {
    final db = _db();
    final store = TaskStore(db);
    late int running;
    _withCentre(store: store, (async, centre, runner) {
      running = _add(centre, 'r', TaskClass.transfer, persistent: true).id;
      async.flushMicrotasks();
      // A metadata task at the class cap keeps the next one queued, so the
      // restart below loads one running row, one paused row and one queued one.
      _add(centre, 'blocker', TaskClass.metadata, persistent: true);
      async.flushMicrotasks();
      _add(centre, 'q', TaskClass.metadata, persistent: true);
      async.flushMicrotasks();
    });
    fakeAsync((async) {
      final runner = FakeRunner();
      final centre = TaskCentre(
        runners: [runner],
        store: store,
        now: () => _t0.add(async.elapsed),
      );
      final hold = Completer<void>();
      runner.reattachHold = hold;
      runner.reattachResults[running] = TaskState.running;
      centre.restore().ignore();
      async.flushMicrotasks();

      centre.cancel(running);
      async.flushMicrotasks();
      hold.complete();
      async.flushMicrotasks();

      // The cancelled row's answer is dropped, and the row restore had not
      // reached yet still launches: dropping the answer must not skip the pump.
      expect(runner.started, isNot(contains(running)));
      expect(runner.started, hasLength(1));
      expect(centre.live.map((t) => t.key), contains('q'));
      centre.dispose();
    });
    db.close();
  });

  test('a task cancelled while its reattach answers never launches', () {
    final db = _db();
    final store = TaskStore(db);
    late int running;
    _withCentre(store: store, (async, centre, runner) {
      running = _add(centre, 'r', TaskClass.transfer, persistent: true).id;
      async.flushMicrotasks();
    });
    fakeAsync((async) {
      final runner = FakeRunner();
      final centre = TaskCentre(
        runners: [runner],
        store: store,
        now: () => _t0.add(async.elapsed),
      );
      final hold = Completer<void>();
      runner.reattachHold = hold;
      runner.reattachResults[running] = TaskState.running;
      centre.restore().ignore();
      async.flushMicrotasks();
      centre.cancel(running);
      async.flushMicrotasks();
      hold.complete();
      async.flushMicrotasks();
      expect(runner.started, isEmpty);
      expect(centre.live, isEmpty);
      centre.dispose();
    });
    db.close();
  });

  test('canRetry=false persists across restore and auto-fix skips it', () {
    final db = _db();
    final store = TaskStore(db);
    late int deadId, retryableId, resolvedId;
    _withCentre(store: store, (async, centre, runner) {
      deadId = _add(centre, 'dead', TaskClass.interactive, persistent: true).id;
      retryableId = _add(
        centre,
        'retryable',
        TaskClass.interactive,
        persistent: true,
      ).id;
      resolvedId = _add(
        centre,
        'resolved',
        TaskClass.interactive,
        persistent: true,
      ).id;
      async.flushMicrotasks();
      runner.fail(deadId, const TaskError('missing', canRetry: false));
      runner.fail(retryableId, const TaskError('temporary'));
      runner.fail(resolvedId, const TaskError('already done'));
      async.flushMicrotasks();
      expect(centre.resolveFailed(resolvedId), isTrue);
      expect(centre.markNonRetryable(deadId, error: 'gone locally'), isTrue);
      final liveById = {for (final t in centre.live) t.id: t};
      expect(liveById.containsKey(resolvedId), isFalse);
      expect(liveById[deadId]!.canRetry, isFalse);
      expect(liveById[deadId]!.error, 'gone locally');
      expect(liveById[retryableId]!.canRetry, isTrue);
      expect(centre.retryAllRetryable(), 1);
      async.flushMicrotasks();
      expect(liveById[retryableId]!.state, TaskState.running);
      expect(liveById[deadId]!.state, TaskState.failed);
    });
    final historyById = {for (final t in store.history()) t.id: t};
    expect(historyById[deadId]!.canRetry, isFalse);
    expect(historyById[deadId]!.error, 'gone locally');
    expect(historyById[resolvedId]!.state, TaskState.done);
    final liveReloaded = {for (final t in store.loadLive()) t.id: t};
    expect(liveReloaded[retryableId]!.state, TaskState.running);
    db.close();
  });

  test(
    'retry returns false and retryAllRetryable skips tasks superseded by key',
    () {
      _withCentre((async, centre, runner) {
        final first = _add(centre, 'dup', TaskClass.interactive);
        async.flushMicrotasks();
        runner.fail(first.id, const TaskError('boom'));
        async.flushMicrotasks();

        final replacement = _add(centre, 'dup', TaskClass.interactive);
        async.flushMicrotasks();
        expect(replacement.id, isNot(first.id));
        expect(centre.retry(first.id), isFalse);
        expect(centre.retryAllRetryable(), 0);
        expect(first.state, TaskState.failed);
      });
    },
  );

  test('restore keeps retryable failed tasks in live without auto-running', () {
    final db = _db();
    final store = TaskStore(db);
    final now = DateTime(2026);
    final retryableDownloadId = store.insert(
      TaskRecord(
        kind: 'download',
        key: 'dl:1',
        cls: TaskClass.transfer,
        createdAt: now,
        updatedAt: now,
        state: TaskState.failed,
        error: 'network timeout',
      )..canRetry = true,
    );
    final nonRetryableId = store.insert(
      TaskRecord(
        kind: 'download',
        key: 'dl:2',
        cls: TaskClass.transfer,
        createdAt: now,
        updatedAt: now,
        state: TaskState.failed,
        error: 'gone',
      )..canRetry = false,
    );

    fakeAsync((async) {
      final runner = FakeRunner('download');
      final centre = TaskCentre(
        runners: [runner],
        store: store,
        now: () => now,
      );
      centre.restore().ignore();
      async.flushMicrotasks();

      final liveById = {for (final t in centre.live) t.id: t};
      expect(liveById.containsKey(retryableDownloadId), isTrue);
      expect(liveById[retryableDownloadId]!.state, TaskState.failed);
      expect(liveById.containsKey(nonRetryableId), isFalse);
      expect(runner.started, isEmpty);

      expect(centre.retryAllRetryable(), 1);
      async.flushMicrotasks();
      expect(liveById[retryableDownloadId]!.state, TaskState.running);
      centre.dispose();
    });
    db.close();
  });
}
