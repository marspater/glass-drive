import 'dart:collection';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/drive_rate_gate.dart';
import 'package:drive_glass/data/task_centre.dart';
// fake_async ships with flutter_test but is not listed in dev_dependencies.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

final _t0 = DateTime.utc(2026);

/// Drive that answers 429 when a write would make more than 2 writes in the
/// last second, i.e. in the half-open window (now - 1 s, now].
class FakeDrive {
  FakeDrive(this.now);
  final DateTime Function() now;
  final _writes = Queue<int>(); // microseconds since epoch
  var accepted = 0;
  var rejected = 0;

  void write() {
    final t = now().microsecondsSinceEpoch;
    while (_writes.isNotEmpty && _writes.first <= t - 1000000) {
      _writes.removeFirst();
    }
    if (_writes.length >= 2) {
      rejected++;
      throw const TaskError('429 rateLimitExceeded', rateLimited: true);
    }
    _writes.addLast(t);
    accepted++;
  }
}

/// Runs 500 write tasks over Interactive and Maintenance slots (6 at once).
({int accepted, int rejected, int completed, int live}) _run500({
  required bool gated,
}) {
  late ({int accepted, int rejected, int completed, int live}) result;
  fakeAsync((async) {
    DateTime now() => _t0.add(async.elapsed);
    final drive = FakeDrive(now);
    final gate = DriveRateGate(now: now);
    final runner = FakeRunner('write', (t, ctx) async {
      if (gated) await gate.acquire(write: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      drive.write();
    });
    final centre = TaskCentre(
      runners: [runner],
      rateGate: gate,
      now: now,
      random: SeqRandom([0.5]),
    );
    for (var i = 0; i < 500; i++) {
      centre.enqueue(
        'write',
        key: 'op:$i',
        cls: i.isEven ? TaskClass.interactive : TaskClass.maintenance,
        persistent: false,
      );
    }
    async.elapse(const Duration(minutes: 10));
    result = (
      accepted: drive.accepted,
      rejected: drive.rejected,
      completed: runner.completed,
      live: centre.live.length,
    );
    centre.dispose();
  });
  return result;
}

void main() {
  test('500 write tasks through the gate produce zero 429s', () {
    final r = _run500(gated: true);
    expect(r.rejected, 0);
    expect(r.accepted, 500);
    expect(r.completed, 500);
    expect(r.live, 0);
  });

  test('without the gate the same load does get 429s (fake is strict)', () {
    expect(_run500(gated: false).rejected, greaterThan(0));
  });

  test('writes: 2 per 1 s window; reads: 10 per 2 s window', () {
    fakeAsync((async) {
      final gate = DriveRateGate(now: () => _t0.add(async.elapsed));
      final writes = <Duration>[];
      final reads = <Duration>[];
      for (var i = 0; i < 4; i++) {
        gate
            .acquire(write: true)
            .then((_) => writes.add(async.elapsed))
            .ignore();
      }
      for (var i = 0; i < 11; i++) {
        gate.acquire().then((_) => reads.add(async.elapsed)).ignore();
      }
      async.elapse(const Duration(seconds: 3));
      expect(writes, const [
        Duration.zero,
        Duration.zero,
        Duration(seconds: 1),
        Duration(seconds: 1),
      ]);
      expect(reads.take(10), everyElement(Duration.zero));
      expect(reads.last, const Duration(seconds: 2));
    });
  });

  test('coolDown holds reads and writes', () {
    fakeAsync((async) {
      final gate = DriveRateGate(now: () => _t0.add(async.elapsed));
      gate.coolDown(const Duration(seconds: 5));
      Duration? at;
      gate.acquire().then((_) => at = async.elapsed).ignore();
      async.elapse(const Duration(seconds: 6));
      expect(at, const Duration(seconds: 5));
    });
  });
}
