import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/tasks/task_models.dart';
import 'drive_rate_gate.dart';
import 'task_store.dart';

/// Message on a task that was running when the app quit and could not be
/// reattached.
const interruptedMessage = 'Interrupted, Resume restarts the file';

/// Runs at most this many times, then the task is `failed`.
const maxTaskAttempts = 5;

/// Error shown on a task held back by a network failure.
const waitingForNetwork = 'Waiting for network';

/// Queues, schedules and persists background work.
///
/// [live] holds every non-terminal task plus `failed` ones (until [retry],
/// [cancel] or [clearFinished]); `done` and `cancelled` tasks leave [live] at
/// once and remain only in [history] if persistent.
class TaskCentre extends ChangeNotifier {
  TaskCentre({
    required List<TaskRunner> runners,
    this._store,
    this._rateGate,
    DateTime Function()? now,
    math.Random? random,
    TimerFactory? timer,
  }) : _runners = {for (final r in runners) r.kind: r},
       _now = now ?? DateTime.now,
       _random = random ?? math.Random(),
       _timer = timer ?? Timer.new {
    for (final c in TaskClass.values) {
      _queues[c] = SplayTreeSet(_compare);
      _running[c] = 0;
    }
  }

  static const scrollSettle = Duration(milliseconds: 250);
  static const scrollHoldMax = Duration(seconds: 10);

  /// Coalescing window for [TaskContext.progress] notifications. State changes
  /// still notify immediately.
  static const progressCoalesce = Duration(milliseconds: 100);

  /// How long a stopped run waits for its runner's cancel before it settles
  /// anyway. Above two rc requests (`job/status`, `job/stop`) at the client's
  /// 5 s timeout.
  static const stopWait = Duration(seconds: 12);
  static final _serveOrder = [...TaskClass.values]
    ..sort((a, b) => a.rank.compareTo(b.rank));

  final Map<String, TaskRunner> _runners;
  final TaskStore? _store;
  final DriveRateGate? _rateGate;
  final DateTime Function() _now;
  final math.Random _random;
  final TimerFactory _timer;

  final _all = <int, TaskRecord>{};
  final _byKey = <String, TaskRecord>{};
  final _seq = <int, int>{};
  final _queues = <TaskClass, SplayTreeSet<TaskRecord>>{};
  final _running = <TaskClass, int>{};
  final _runs = <int, _Run>{};
  var _nextSeq = 0;
  var _nextLocalId = -1;
  var _queuePaused = false;
  var _transfersHeld = false;
  var _scrolling = false;
  var _onBattery = false;
  var _transferCap = TaskClass.transfer.cap;
  var _offline = false;
  // In memory only: auto re-run of network failures does not survive a
  // relaunch.
  final _networkFailed = <int>{};
  // Network failures charged an attempt while the probe they triggered has
  // not answered, counted per task (it can fail again before the verdict);
  // refunded only if it confirms offline.
  final _unconfirmed = <int, int>{};

  /// Set by the network monitor; called after each network-tagged failure.
  /// While it is set, such a failure uses up an attempt only if the probe
  /// does not confirm offline (or right away when already offline).
  void Function()? onNetworkError;
  Timer? _wakeTimer;
  Timer? _scrollTimer;
  Timer? _progressTimer;
  var _disposed = false;
  var _pumping = false;
  var _repump = false;

  List<TaskRecord>? _liveCache;
  var _batchDepth = 0;
  var _batchDirty = false;
  var _flushing = false;

  /// Cached until a task is added or forgotten, so callers can read it on
  /// every notification without copying.
  List<TaskRecord> get live => _liveCache ??= List.unmodifiable(_all.values);
  bool get queuePaused => _queuePaused;
  bool get offline => _offline;

  /// Terminal persistent tasks, newest first.
  Future<List<TaskRecord>> history({int limit = 100}) async =>
      _store?.history(limit: limit) ?? const [];

  /// Loads non-terminal rows from the DB, prunes old terminal rows, and sends
  /// rows left `running` through [TaskRunner.reattach]. Call once at launch.
  Future<void> restore() async {
    final store = _store;
    if (store == null) return;
    store.prune(_now());
    for (final t in store.loadLive()) {
      if (_disposed) return;
      if (_all.containsKey(t.id)) continue;
      _seq[t.id] = _nextSeq++;
      _all[t.id] = t;
      _liveCache = null;
      _byKey.putIfAbsent(t.key, () => t);
      switch (t.state) {
        case TaskState.queued || TaskState.retrying:
          _queues[t.cls]!.add(t);
        case TaskState.running:
          await _reattach(t);
        case TaskState.paused ||
            TaskState.done ||
            TaskState.failed ||
            TaskState.cancelled:
          break; // paused stays paused
      }
    }
    // Restore retryable failed tasks into Needs attention without running them,
    // so downloads and network-failed uploads remain retryable after restart.
    for (final t in store.loadFailed()) {
      if (_disposed) return;
      if (!t.canRetry || _all.containsKey(t.id)) continue;
      _seq[t.id] = _nextSeq++;
      _all[t.id] = t;
      _liveCache = null;
    }
    // Cleaned up while a runner was still answering its reattach.
    if (_disposed) return;
    _changed();
    _pump();
  }

  /// Adds work. A live task with the same [key] is returned instead, raised to
  /// the higher class (by [TaskClass.rank]) and priority. A running task keeps
  /// its class.
  TaskRecord enqueue(
    String kind, {
    required String key,
    required TaskClass cls,
    int priority = 0,
    Map<String, Object?> args = const {},
    bool persistent = true,
  }) {
    final existing = _byKey[key];
    if (existing != null) {
      _promote(existing, cls, priority);
      return existing;
    }
    final now = _now();
    final t = TaskRecord(
      kind: kind,
      key: key,
      cls: cls,
      priority: priority,
      args: args,
      persistent: persistent,
      createdAt: now,
      updatedAt: now,
    );
    final store = _store;
    t.id = persistent && store != null ? store.insert(t) : _nextLocalId--;
    _seq[t.id] = _nextSeq++;
    _all[t.id] = t;
    _liveCache = null;
    _byKey[key] = t;
    _queues[cls]!.add(t);
    _changed();
    _pump();
    return t;
  }

  /// Runs [body] (typically many [enqueue] calls) and notifies and pumps
  /// once at the end instead of per task.
  void batch(void Function() body) {
    _batchDepth++;
    try {
      body();
    } finally {
      if (_batchDepth == 1 && _batchDirty) {
        _batchDirty = false;
        _flushing = true; // starts inside this pump notify once, below
        _pump();
        _flushing = false;
        _batchDirty = false;
        _batchDepth--;
        _changed();
      } else {
        _batchDepth--;
      }
    }
  }

  /// Completes once each run [ids] had at the call has settled. Stops
  /// nothing itself: a run nobody stopped is awaited until it ends; a stopped
  /// one settles when its runner let go or, unless it is [StopAwaited],
  /// [stopWait] ran out. A task requeued
  /// as it settles can start a new run at once unless [holdTransfers] holds it.
  Future<void> whenStopped(Iterable<int> ids) =>
      Future.wait([for (final id in ids) ?_runs[id]?.settled.future]);

  void cancel(int id) {
    final t = _all[id];
    if (t == null) return;
    final run = _runs[id];
    if (run != null) {
      _stop(t, run, TaskState.cancelled);
      return;
    }
    _queues[t.cls]!.remove(t);
    _finish(t, TaskState.cancelled, null);
    _changed();
  }

  /// Pauses a queued or retrying task, or stops a running one (it becomes
  /// `paused` once its run settles). False when this call paused nothing,
  /// e.g. its run is already stopping for an earlier pause or a cancel.
  bool pause(int id) {
    final t = _all[id];
    if (t == null) return false;
    final run = _runs[id];
    if (run != null) {
      if (run.stopAs == null) {
        _stop(t, run, TaskState.paused);
        return true;
      }
      if (run.stopAs != TaskState.queued) return false;
      run.stopAs = TaskState.paused; // undoes a resume while settling
      return true;
    }
    if (t.state != TaskState.queued && t.state != TaskState.retrying) {
      return false;
    }
    _queues[t.cls]!.remove(t);
    t
      ..state = TaskState.paused
      ..notBefore = null;
    _persist(t);
    _changed();
    return true;
  }

  /// Requeues a paused task with a fresh attempt budget.
  void resume(int id) {
    final t = _all[id];
    if (t == null) return;
    final run = _runs[id];
    if (run != null) {
      // Still settling from a pause: requeue when it settles, never run twice.
      if (run.stopAs == TaskState.paused) run.stopAs = TaskState.queued;
      return;
    }
    if (t.state == TaskState.paused) _requeue(t);
  }

  /// Requeues a failed (or paused) task with a fresh attempt budget.
  ///
  /// Returns `true` when the task was actually requeued.
  bool retry(int id) {
    final t = _all[id];
    if (t == null || _runs.containsKey(id)) return false;
    if (t.state != TaskState.failed && t.state != TaskState.paused) {
      return false;
    }
    final other = _byKey[t.key];
    if (other != null && other != t) return false; // newer task owns the key
    _byKey[t.key] = t;
    _requeue(t);
    return true;
  }

  /// Returns persisted failed tasks of [kind] not currently tracked in memory.
  List<TaskRecord> persistedFailed({String? kind, int limit = 200}) {
    final store = _store;
    if (store == null) return const <TaskRecord>[];
    return [
      for (final t in store.loadFailed(kind: kind, limit: limit))
        if (!_all.containsKey(t.id)) t,
    ];
  }

  /// Tracks a persisted failed task in memory so recovery can retry, resolve,
  /// or mark it non-retryable.
  void adoptFailed(TaskRecord t) {
    if (t.state != TaskState.failed || _all.containsKey(t.id)) return;
    _all[t.id] = t;
    _liveCache = null;
    _seq[t.id] = _nextSeq++;
  }

  /// Marks a failed task as resolved (`done`).
  ///
  /// Returns `true` when task [id] was `failed` with no active run and was
  /// transitioned to `done` after reconciliation confirmed it already succeeded.
  bool resolveFailed(int id) {
    final t = _all[id];
    if (t == null || _runs.containsKey(id) || t.state != TaskState.failed) {
      return false;
    }
    _finish(t, TaskState.done, null);
    _changed();
    return true;
  }

  /// Marks a failed task non-retryable and persists that state.
  ///
  /// Optionally replaces task [id]'s failure message with [error]. Returns
  /// `true` if the task changed.
  bool markNonRetryable(int id, {String? error}) {
    final t = _all[id];
    if (t == null || _runs.containsKey(id) || t.state != TaskState.failed) {
      return false;
    }
    final nextError = error ?? t.error;
    if (!t.canRetry && nextError == t.error) return false;
    t
      ..canRetry = false
      ..error = nextError;
    _persist(t);
    _changed();
    return true;
  }

  /// Requeues every retryable failed task matching [where].
  ///
  /// Returns the number of tasks actually requeued. When [where] is `null`,
  /// every retryable failed task with no active run is attempted.
  int retryAllRetryable({bool Function(TaskRecord t)? where}) {
    final targets = [
      for (final t in _all.values)
        if (t.state == TaskState.failed &&
            t.canRetry &&
            !_runs.containsKey(t.id) &&
            (where == null || where(t)))
          t.id,
    ];
    if (targets.isEmpty) return 0;
    var requeued = 0;
    batch(() {
      for (final id in targets) {
        if (retry(id)) requeued++;
      }
    });
    return requeued;
  }

  /// Holds new Transfer, Metadata and Maintenance starts. Interactive work
  /// and running tasks are unaffected.
  void pauseQueue() {
    _queuePaused = true;
    _changed();
  }

  void resumeQueue() {
    _queuePaused = false;
    _changed();
    _pump();
  }

  /// Holds new Transfer starts while rclone is going down, apart from the
  /// user's [pauseQueue]. Held tasks stay queued and start on release.
  void holdTransfers(bool v) {
    if (_transfersHeld == v) return;
    _transfersHeld = v;
    if (!v) _pump();
  }

  /// Maintenance gets no new starts while scrolling, and resumes
  /// [scrollSettle] after the scroll ends.
  void setScrolling(bool v) {
    _scrollTimer?.cancel();
    _scrollTimer = null;
    if (v) {
      _scrolling = true;
      // A scroll area closed mid-scroll never reports its end.
      _scrollTimer = _timer(scrollHoldMax, () => setScrolling(false));
    } else if (_scrolling) {
      _scrollTimer = _timer(scrollSettle, () {
        _scrollTimer = null;
        _scrolling = false;
        _pump();
      });
    }
  }

  /// Maintenance cap drops to 1 on battery.
  void setOnBattery(bool v) {
    if (_onBattery == v) return;
    _onBattery = v;
    _pump();
  }

  /// Transfer slots, from `maxConcurrentDownloads` (clamped to 1-4). Lowering
  /// it never stops a running transfer; new ones wait for a free slot.
  void setTransferCap(int n) {
    final cap = n.clamp(1, 4);
    if (_transferCap == cap) return;
    _transferCap = cap;
    _pump();
  }

  /// From the network monitor. Offline holds new starts in every class but
  /// Interactive and never touches the user's [pauseQueue], and refunds the
  /// attempt of network failures awaiting this verdict. `false` keeps those
  /// charged (the network was fine, so the file is at fault): tasks waiting
  /// for the network become ready and, when it was offline, tasks that failed
  /// on the network run again (only then, or a file that always fails on the
  /// network would loop forever).
  void setOffline(bool v) {
    if (v) {
      final refunded = _unconfirmed.isNotEmpty;
      for (final MapEntry(key: id, value: n) in _unconfirmed.entries) {
        final t = _all[id];
        if (t == null || t.state == TaskState.failed) continue;
        t.attempts = math.max(0, t.attempts - n);
        if (t.state == TaskState.retrying) t.error = waitingForNetwork;
        _persist(t);
      }
      _unconfirmed.clear();
      if (_offline && !refunded) return;
      _offline = true;
      _changed();
      return;
    }
    final wasOffline = _offline;
    _offline = false;
    _unconfirmed.clear();
    for (final q in _queues.values) {
      for (final t in q) {
        if (t.error != waitingForNetwork) continue;
        t
          ..error = null
          ..notBefore = null;
        _persist(t);
      }
    }
    if (wasOffline) {
      final failed = [..._networkFailed];
      _networkFailed.clear();
      failed.forEach(retry);
    }
    _changed();
    _pump();
  }

  /// Stops a running task and queues it again with a fresh attempt budget,
  /// such as a transfer stalled by a network change.
  void restartRunning(int id) {
    final t = _all[id], run = _runs[id];
    if (t == null || run == null || run.stopAs != null) return;
    _stop(t, run, TaskState.queued);
  }

  /// Deletes finished history rows (of one [kind], or all), never a failed
  /// task still in [live].
  void clearHistory({String? kind}) => _store?.clearHistory(
    kind: kind,
    keep: [
      for (final t in _all.values)
        if (t.persistent) t.id,
    ],
  );

  /// Drops failed tasks from [live] and terminal rows from the DB.
  void clearFinished() {
    _all.values.where((t) => t.state.isTerminal).toList().forEach(_forget);
    _store?.clearFinished();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _wakeTimer?.cancel();
    _scrollTimer?.cancel();
    _progressTimer?.cancel();
    _progressTimer = null;
    for (final run in _runs.values) {
      run.deadline?.cancel();
    }
    super.dispose();
  }

  int _compare(TaskRecord a, TaskRecord b) {
    final p = b.priority.compareTo(a.priority);
    return p != 0 ? p : _seq[a.id]!.compareTo(_seq[b.id]!);
  }

  int _cap(TaskClass c) => switch (c) {
    TaskClass.interactive => c.cap,
    _ when _queuePaused || _offline => 0,
    TaskClass.transfer when _transfersHeld => 0,
    TaskClass.maintenance when _scrolling => 0,
    TaskClass.maintenance when _onBattery => 1,
    TaskClass.transfer => _transferCap,
    _ => c.cap,
  };

  void _promote(TaskRecord t, TaskClass cls, int priority) {
    final queue = _queues[t.cls]!;
    final queued = queue.contains(t);
    final newCls = _runs.containsKey(t.id) || cls.rank >= t.cls.rank
        ? t.cls
        : cls;
    final newPriority = math.max(t.priority, priority);
    if (newCls == t.cls && newPriority == t.priority) return;
    if (queued) queue.remove(t);
    t
      ..cls = newCls
      ..priority = newPriority;
    if (queued) _queues[newCls]!.add(t);
    _persist(t);
    _changed();
    _pump();
  }

  void _requeue(TaskRecord t) {
    _networkFailed.remove(t.id);
    _unconfirmed.remove(t.id);
    t
      ..state = TaskState.queued
      ..attempts = 0
      ..notBefore = null
      ..error = null
      ..canRetry = true;
    _queues[t.cls]!.add(t);
    _persist(t);
    _changed();
    _pump();
  }

  void _pump() {
    if (_disposed) return;
    if (_batchDepth > 0 && !_flushing) {
      _batchDirty = true;
      return;
    }
    // Listeners run synchronously from _start and may pump again; defer that
    // to this loop so no task starts twice and no cap is exceeded.
    if (_pumping) {
      _repump = true;
      return;
    }
    _pumping = true;
    try {
      do {
        _repump = false;
        _pumpOnce();
      } while (_repump && !_disposed);
    } finally {
      _pumping = false;
    }
  }

  void _pumpOnce() {
    _wakeTimer?.cancel();
    _wakeTimer = null;
    final now = _now();
    DateTime? wake;
    for (final cls in _serveOrder) {
      final cap = _cap(cls);
      final ready = <TaskRecord>[];
      for (final t in _queues[cls]!) {
        if (_running[cls]! + ready.length >= cap) break;
        final nb = t.notBefore;
        if (nb == null || !nb.isAfter(now)) {
          ready.add(t);
        } else if (wake == null || nb.isBefore(wake)) {
          wake = nb;
        }
      }
      for (final t in ready) {
        // A listener may have paused or cancelled it meanwhile.
        if (!_queues[cls]!.remove(t)) continue;
        _start(t);
      }
    }
    if (wake != null) _wakeTimer = _timer(wake.difference(now), _pump);
  }

  void _start(TaskRecord t) {
    final runner = _runners[t.kind];
    if (runner == null) {
      _finish(t, TaskState.failed, 'No runner for "${t.kind}"');
      _changed();
      return;
    }
    t
      ..attempts += 1
      ..state = TaskState.running
      ..notBefore = null
      ..error = null
      ..canRetry = true; // a new run may fail in a way Retry can follow
    _persist(t);
    _launch(t, runner);
    _changed();
  }

  void _launch(TaskRecord t, TaskRunner runner) {
    final run = _Run(t.cls);
    _runs[t.id] = run;
    _running[run.cls] = _running[run.cls]! + 1;
    unawaited(_drive(t, runner, run));
  }

  Future<void> _drive(TaskRecord t, TaskRunner runner, _Run run) async {
    TaskError? failure;
    var ok = false;
    try {
      await Future.sync(() => runner.run(t, _Context(this, t, run)));
      ok = true;
    } on TaskError catch (e) {
      failure = e;
    } catch (e) {
      failure = TaskError('$e');
    }
    // Still registered while waiting, so pause/cancel/resume keep settling.
    // [_stop] owns the deadline: it runs from the moment the stop was asked,
    // not from the moment the runner let go, and settles an abandoned run.
    final stopping = run.stopping;
    if (stopping != null) {
      await Future.any<void>([stopping, run.settled.future]);
    }
    if (run.abandoned) return; // a stopped run nobody waits for any more
    run.deadline?.cancel();
    run.deadline = null;
    _runs.remove(t.id);
    _running[run.cls] = _running[run.cls]! - 1;
    if (_disposed) {
      run.settled.complete();
      return;
    }

    final stopAs = run.stopAs;
    if (ok) {
      _finish(t, TaskState.done, null);
    } else if (stopAs == TaskState.queued) {
      _requeue(t);
    } else if (stopAs != null) {
      if (stopAs == TaskState.paused) {
        t.state = TaskState.paused;
        _persist(t);
      } else {
        _finish(t, stopAs, null);
      }
    } else {
      final f = failure!;
      final monitored = f.network && onNetworkError != null;
      final waiting = monitored && _offline;
      if (waiting) t.attempts -= 1; // not the task's fault
      if (monitored && !waiting) {
        _unconfirmed.update(t.id, (n) => n + 1, ifAbsent: () => 1);
      }
      if ((f.retryable || f.rateLimited || f.network) &&
          t.attempts < maxTaskAttempts) {
        final delay = retryDelay(math.max(1, t.attempts));
        if (f.rateLimited) _rateGate?.coolDown(delay);
        t
          ..state = TaskState.retrying
          ..error = waiting ? waitingForNetwork : f.message
          ..notBefore = _now().add(delay);
        _persist(t);
        _queues[t.cls]!.add(t);
      } else {
        t.canRetry = f.canRetry;
        _finish(t, TaskState.failed, f.message);
        if (f.network) _networkFailed.add(t.id);
      }
      if (f.network) onNetworkError?.call();
    }
    // After the state is final, as [whenStopped] promises.
    run.settled.complete();
    _changed();
    _pump();
  }

  /// Delay after the [attempts]th failed run:
  /// `min(300 s, 2 s * 2^(attempts - 1)) * (0.5 + random)`.
  @visibleForTesting
  Duration retryDelay(int attempts) {
    final baseMs = math.min(300000, 2000 * math.pow(2, attempts - 1));
    return Duration(
      milliseconds: (baseMs * (0.5 + _random.nextDouble())).round(),
    );
  }

  void _stop(TaskRecord t, _Run run, TaskState as) {
    run.stopAs = as;
    final runner = _runners[t.kind];
    // One cancel per run: a cancel after a pause only changes the end state.
    if (runner != null) {
      run.stopping ??= runner.cancel(t).catchError((Object e, StackTrace st) {
        AppLogger.instance.error(
          'TaskCentre',
          'Failed to cancel task ${t.id} (${t.kind})',
          e,
          st,
        );
      });
    }
    // The deadline runs from the stop, not from the runner's last step: a
    // runner stuck in a native call with no deadline of its own would
    // otherwise hold [whenStopped] open for as long as it likes.
    if (runner is! StopAwaited) {
      run.deadline ??= _timer(stopWait, () => _abandon(t, run));
    }
    _changed();
  }

  /// [stopWait] passed with the runner still going: settle the run anyway, so
  /// whoever waits for the stop gets an answer. The runner may return later;
  /// by then this run no longer belongs to the task, and [_drive] changes
  /// nothing on its behalf.
  void _abandon(TaskRecord t, _Run run) {
    if (run.abandoned || run.settled.isCompleted) return;
    run
      ..abandoned = true
      ..deadline = null;
    AppLogger.instance.warn(
      'TaskCentre',
      'Task ${t.id} (${t.kind}) settled before its stop was confirmed',
    );
    if (_runs[t.id] == run) {
      _runs.remove(t.id);
      _running[run.cls] = _running[run.cls]! - 1;
      if (!_disposed) {
        // A cancel needs no more work; anything else stays paused, as its
        // runner cannot be trusted to have let go of the file.
        if (run.stopAs == TaskState.cancelled) {
          _finish(t, TaskState.cancelled, null);
        } else {
          t
            ..state = TaskState.paused
            ..notBefore = null;
          t.error ??= interruptedMessage;
          _persist(t);
        }
        _changed();
        _pump();
      }
    }
    run.settled.complete();
  }

  Future<void> _reattach(TaskRecord t) async {
    final runner = _runners[t.kind];
    TaskState s;
    try {
      s = runner == null ? TaskState.paused : await runner.reattach(t);
    } catch (e) {
      AppLogger.instance.warn(
        'TaskCentre',
        'Failed to reattach task ${t.id} (${t.kind})',
        e,
      );
      s = TaskState.paused;
    }
    if (_disposed) return;
    // Cancelled, cleared or re-enqueued while the runner answered: its answer
    // is about a task that is no longer this one, so nothing may launch.
    if (!identical(_all[t.id], t) || t.state.isTerminal) return;
    switch (s) {
      case TaskState.running:
        _launch(t, runner!); // resumes polling; not a new attempt
      case TaskState.queued || TaskState.retrying:
        _requeue(t);
      case TaskState.paused:
        t
          ..state = TaskState.paused
          ..error ??= interruptedMessage;
        _persist(t);
      case TaskState.done || TaskState.failed || TaskState.cancelled:
        _finish(t, s, t.error);
    }
  }

  void _finish(TaskRecord t, TaskState state, String? error) {
    t
      ..state = state
      ..error = error
      ..notBefore = null;
    if (state == TaskState.done) t.progress = 1;
    if (_byKey[t.key] == t) _byKey.remove(t.key);
    if (state != TaskState.failed) _forget(t);
    _persist(t);
  }

  void _forget(TaskRecord t) {
    _networkFailed.remove(t.id);
    _unconfirmed.remove(t.id);
    _all.remove(t.id);
    _liveCache = null;
    _seq.remove(t.id);
  }

  void _persist(TaskRecord t) {
    t.updatedAt = _now();
    try {
      if (t.persistent) _store?.update(t);
    } on SqliteException catch (e) {
      // shortcut: a failed write (busy after retries) leaves the DB row stale
      // until the next state change; better than stranding the task in memory.
      AppLogger.instance.warn(
        'TaskCentre',
        'Failed to persist task ${t.id} (${t.kind})',
        e,
      );
    }
  }

  void _progressChanged() {
    if (_disposed) return;
    if (_batchDepth > 0) {
      _batchDirty = true;
      return;
    }
    _progressTimer ??= _timer(progressCoalesce, () {
      _progressTimer = null;
      _changed();
    });
  }

  void _changed() {
    if (_batchDepth > 0) {
      _batchDirty = true;
    } else if (!_disposed) {
      _progressTimer?.cancel();
      _progressTimer = null;
      notifyListeners();
    }
  }
}

class _Run {
  _Run(this.cls);
  final TaskClass cls;

  /// Fires [TaskCentre.stopWait] after the stop was asked for and settles the
  /// run if its runner has not let go by then.
  Timer? deadline;

  /// The deadline passed: the run settled without its runner. Whatever the
  /// runner does later changes nothing.
  var abandoned = false;

  /// Set once a stop was requested: the state to take when the run settles
  /// without success (`queued` means resume was asked during a pause).
  TaskState? stopAs;

  /// The runner's cancel, awaited before the run settles.
  Future<void>? stopping;

  /// Completes when the run has settled and its task has left `running`.
  final settled = Completer<void>();
}

class _Context implements TaskContext {
  _Context(this._centre, this._t, this._run);
  final TaskCentre _centre;
  final TaskRecord _t;
  final _Run _run;

  @override
  bool get isCancelled => _run.stopAs != null;

  /// A run the centre gave up on holds a context its task has moved past: a
  /// late runner must not write over a newer run's progress or resume data.
  bool get _forgotten => _run.abandoned;

  @override
  void progress(double fraction) {
    if (_forgotten) return;
    if (_t.progress == fraction) return;
    _t.progress = fraction;
    _centre._progressChanged();
  }

  @override
  void saveResume(Map<String, Object?> resume) {
    if (_forgotten) return;
    _t.resume = Map.of(resume);
    _centre._persist(_t);
  }
}
