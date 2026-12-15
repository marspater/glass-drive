import 'dart:async';
import 'dart:math' as math;

import 'package:drive_glass/core/tasks/task_models.dart';

/// Runner whose runs block until the test completes or fails them, or that
/// runs [body] when set. Tracks concurrency per class.
class FakeRunner implements TaskRunner {
  FakeRunner([this.kind = 'fake', this.body]);

  @override
  final String kind;
  Future<void> Function(TaskRecord t, TaskContext ctx)? body;

  final pending = <int, Completer<void>>{};
  final started = <int>[];
  final cancelled = <int>[];
  final running = <TaskClass, int>{};
  final maxRunning = <TaskClass, int>{};
  final reattachResults = <int, TaskState>{};
  var completed = 0;

  @override
  Future<void> run(TaskRecord t, TaskContext ctx) async {
    final c = t.cls;
    started.add(t.id);
    running[c] = (running[c] ?? 0) + 1;
    maxRunning[c] = math.max(maxRunning[c] ?? 0, running[c]!);
    try {
      final b = body;
      if (b != null) {
        await b(t, ctx);
      } else {
        final done = Completer<void>();
        pending[t.id] = done;
        await done.future;
      }
      completed++;
    } finally {
      running[c] = running[c]! - 1;
    }
  }

  @override
  Future<void> cancel(TaskRecord t) async {
    cancelled.add(t.id);
    pending.remove(t.id)?.completeError(const TaskError('stopped'));
  }

  /// When set, [reattach] waits for it before answering.
  Completer<void>? reattachHold;

  @override
  Future<TaskState> reattach(TaskRecord t) async {
    final hold = reattachHold;
    if (hold != null) await hold.future;
    return reattachResults[t.id] ?? TaskState.paused;
  }

  void complete(int id) => pending.remove(id)!.complete();
  void fail(int id, TaskError e) => pending.remove(id)!.completeError(e);
  int runningIn(TaskClass c) => running[c] ?? 0;
}

/// Returns the given values in turn from [nextDouble].
class SeqRandom implements math.Random {
  SeqRandom(this.values);
  final List<double> values;
  var _i = 0;

  @override
  double nextDouble() => values[_i++ % values.length];
  @override
  int nextInt(int max) => (nextDouble() * max).floor();
  @override
  bool nextBool() => nextDouble() >= 0.5;
}
