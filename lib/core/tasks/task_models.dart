import 'dart:async';

/// Creates a one-shot timer; injected so tests can run on a fake clock.
typedef TimerFactory = Timer Function(Duration delay, void Function() callback);

/// Scheduling class of a task. Each class has its own concurrency slots.
enum TaskClass {
  interactive(4),
  transfer(2),
  metadata(1),
  maintenance(2);

  const TaskClass(this.cap);

  /// Maximum tasks of this class running at once (before battery, scroll and
  /// queue-pause limits).
  final int cap;

  /// Serving order and promotion rank: lower is served first and wins when a
  /// duplicate enqueue promotes a task.
  int get rank => switch (this) {
    interactive => 0,
    metadata => 1,
    transfer => 2,
    maintenance => 3,
  };
}

enum TaskState {
  queued,
  running,
  paused,
  retrying,
  done,
  failed,
  cancelled;

  bool get isTerminal => this == done || this == failed || this == cancelled;
}

/// One unit of background work. Mutated only by the task centre.
class TaskRecord {
  TaskRecord({
    required this.kind,
    required this.key,
    required this.cls,
    required this.createdAt,
    this.priority = 0,
    this.args = const {},
    this.persistent = true,
    this.state = TaskState.queued,
    this.attempts = 0,
    this.notBefore,
    this.error,
    this.resume = const {},
    this.progress,
    this.updatedAt,
  });

  /// Row id in `tasks` for persistent tasks; negative for in-memory ones.
  late final int id;
  final String kind;

  /// Dedupe key, such as `download:<fileId>`.
  final String key;
  TaskClass cls;
  int priority;
  final Map<String, Object?> args;
  final bool persistent;
  TaskState state;

  /// Runs started so far, including the current one.
  int attempts;

  /// Earliest time a retrying task may start again.
  DateTime? notBefore;
  String? error;

  /// Whether a manual Retry can do more work after the last failure.
  bool canRetry = true;

  /// Runner-owned recovery data, such as `{executeId, jobId, group}`.
  Map<String, Object?> resume;
  double? progress;
  final DateTime createdAt;
  DateTime? updatedAt;

  @override
  String toString() => 'TaskRecord($id $kind $key ${cls.name} ${state.name})';
}

/// Thrown by a runner to report how a run failed.
class TaskError implements Exception {
  const TaskError(
    this.message, {
    this.retryable = false,
    this.rateLimited = false,
    this.network = false,
    this.canRetry = true,
  });

  final String message;
  final bool retryable;

  /// False when a manual Retry could do no more work; it is not offered.
  final bool canRetry;

  /// A transport failure (VPN drop, no route, timeout). Implies retryable.
  final bool network;

  /// Drive answered 429 or a rate-limit 403. Implies retryable.
  final bool rateLimited;

  @override
  String toString() => 'TaskError: $message';
}

const _transportErrors = [
  'no such host',
  'dial tcp',
  'i/o timeout',
  'unreachable',
  'no route',
  'connection reset',
  'connection refused',
  'tls handshake',
  'context deadline',
  'unexpected eof',
  'broken pipe',
];

/// True when an rclone or socket error [message] reads like a lost network
/// rather than a problem with the file or the account.
bool isNetworkError(String message) {
  final m = message.toLowerCase();
  return _transportErrors.any(m.contains);
}

/// What a running task can see and report.
abstract interface class TaskContext {
  /// True once cancel or pause was requested; the runner should stop soon.
  bool get isCancelled;

  /// Fraction 0..1, kept in memory only.
  void progress(double fraction);

  /// Replaces [TaskRecord.resume] and writes it to the DB now.
  void saveResume(Map<String, Object?> resume);
}

abstract class TaskRunner {
  /// The [TaskRecord.kind] this runner executes.
  String get kind;

  /// Does the work. Returns normally on success; throws [TaskError] (or
  /// anything else, treated as non-retryable) on failure. Also called again
  /// after [reattach] returns [TaskState.running], with [TaskRecord.resume]
  /// still set, to resume polling an existing job.
  Future<void> run(TaskRecord t, TaskContext ctx);

  /// Asks a running [run] to stop; [run] should then settle promptly.
  Future<void> cancel(TaskRecord t);

  /// Launch recovery for a row left `running`. Return [TaskState.running] to
  /// keep it running (then [run] is called), `queued` to restart it, `paused`
  /// (optionally setting [TaskRecord.error]), or a terminal state.
  Future<TaskState> reattach(TaskRecord t);
}

/// A runner whose calls all end by themselves and whose outcome must be heard:
/// a stopped run settles only once [run] returns, however long that takes.
abstract interface class StopAwaited implements TaskRunner {}
