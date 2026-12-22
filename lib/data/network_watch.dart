import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/logging/app_logger.dart';
import '../core/platform/network_path.dart';
import '../core/tasks/task_models.dart';
import '../core/platform/rclone_rc_client.dart';
import 'task_centre.dart';
import 'transfer_runner.dart';

enum NetworkState { online, checking, offline, authError }

/// What a failed probe or token refresh says about the network. [skipped]:
/// the probe could not run (rclone down), so it says nothing.
enum ProbeFailure { transport, auth, other, skipped }

/// Thrown by a probe that cannot test the network, such as a dead rc socket.
class ProbeSkipped implements Exception {
  const ProbeSkipped();
}

ProbeFailure classifyProbeError(Object e) => switch (e) {
  ProbeSkipped() => ProbeFailure.skipped,
  // Status 0 is the rc socket timing out or failing; a dead socket is
  // filtered out before the probe.
  TimeoutException() || RcException(status: 0) => ProbeFailure.transport,
  RcException(status: 401) => ProbeFailure.auth,
  _ => _classifyProbeMessage('$e'),
};

ProbeFailure _classifyProbeMessage(String m) {
  if (isNetworkError(m)) return ProbeFailure.transport;
  if (m.contains('invalid_grant') || RegExp(r'\b401\b').hasMatch(m)) {
    return ProbeFailure.auth;
  }
  return ProbeFailure.other;
}

/// Watches the network path and pauses transfers only once a real request
/// confirms the network is gone, then resumes them when it is back.
class NetworkWatch extends ChangeNotifier {
  NetworkWatch({
    required Stream<NetworkPath> paths,
    required this._probe,
    required TaskCentre tasks,
    required this._progressOf,
    this._refreshToken,
    this._pollPath,
    this._onOnline,
    TimerFactory? timer,
    math.Random? random,
    DateTime Function()? now,
  }) : _tasks = tasks,
       _timer = timer ?? Timer.new,
       _random = random ?? math.Random(),
       _now = now ?? DateTime.now {
    _sub = paths.listen(
      _onPath,
      onError: (Object e, StackTrace st) {
        AppLogger.instance.warn('NetworkWatch', 'Network path stream error', e);
      },
    );
    tasks.onNetworkError = _onTaskNetworkError;
  }

  static const probeTimeout = Duration(seconds: 10);
  static const failureDelay = Duration(seconds: 2);
  static const minProbeGap = Duration(seconds: 5);
  static const stallCheck = Duration(seconds: 20);
  static const backoff = [5, 10, 20, 40, 60];

  final Future<void> Function() _probe;
  final TaskCentre _tasks;
  final TransferProgress? Function(int taskId) _progressOf;
  final Future<void> Function()? _refreshToken;
  final void Function()? _pollPath;
  final VoidCallback? _onOnline;
  final TimerFactory _timer;
  final math.Random _random;
  final DateTime Function() _now;
  late final StreamSubscription<NetworkPath> _sub;

  var _state = NetworkState.online;
  NetworkPath? _path;
  DateTime? _lastProbe;
  Timer? _probeTimer;
  Timer? _stallTimer;
  var _probing = false;
  var _again = false;
  var _taskAgain = false;
  var _step = 0;
  var _disposed = false;
  var _probeGen = 0;

  NetworkState get state => _state;
  NetworkPath? get path => _path;
  DateTime? get lastProbe => _lastProbe;

  void _onPath(NetworkPath p) {
    if (_disposed) return;
    final first = _path == null;
    _path = p;
    notifyListeners();
    if (first && p.reachable) return; // launch state, nothing changed
    _step = 0;
    _scheduleStallCheck();
    _probeIn(Duration.zero);
  }

  void _onTaskNetworkError() {
    if (_disposed) return;
    _pollPath?.call();
    if (_probing) {
      _taskAgain = true; // it may have failed after the probe's request
      return;
    }
    if (_probeTimer != null) return;
    final last = _lastProbe;
    var wait = failureDelay;
    if (last != null) {
      final gap = minProbeGap - _now().difference(last);
      if (gap > wait) wait = gap;
    }
    _probeIn(wait);
  }

  void _probeIn(Duration d) {
    _probeTimer?.cancel();
    _probeTimer = _timer(d, () {
      _probeTimer = null;
      unawaited(_run());
    });
  }

  Future<void> _run() async {
    if (_disposed) return;
    if (_probing) {
      _again = true; // a path change while probing: probe again after
      return;
    }
    _probing = true;
    final before = _state;
    if (_state != NetworkState.offline) _set(NetworkState.checking);
    _lastProbe = _now();
    ProbeFailure? failure;
    try {
      await _probe().timeout(probeTimeout);
    } on Object catch (e) {
      failure = classifyProbeError(e);
    }
    try {
      if (_disposed) return;
      switch (failure) {
        case ProbeFailure.transport:
          _probeGen++;
          _tasks.setOffline(true);
          _set(NetworkState.offline);
          _probeAfterBackoff();
        case ProbeFailure.skipped:
          // No verdict: keep the queue as it is. Offline must look again, as
          // nothing runs to report a failure that would trigger a probe.
          // A late auth rejection that landed while this probe was skipped is
          // a verdict of its own, so restoring the earlier state must not
          // wipe it.
          if (_state != NetworkState.authError) _set(before);
          if (before == NetworkState.offline) _probeAfterBackoff();
        case ProbeFailure.auth:
          _probeGen++;
          _tasks.setOffline(false);
          _set(NetworkState.authError);
        case null || ProbeFailure.other:
          _step = 0;
          _tasks.setOffline(false);
          final gen = ++_probeGen;
          final next = await _tokenState(gen);
          if (_disposed) return;
          _set(next);
          if (next == NetworkState.online && before != NetworkState.online) {
            _onOnline?.call();
          }
      }
    } finally {
      // Whatever a verdict does, the next probe must be able to run.
      _probing = false;
    }
    // A task failure during the probe must not cut short an armed backoff.
    final again = _again || (_taskAgain && _probeTimer == null);
    _again = _taskAgain = false;
    if (again && !_disposed) _probeIn(Duration.zero);
  }

  void _probeAfterBackoff() {
    final s = backoff[math.min(_step++, backoff.length - 1)];
    _probeIn(
      Duration(
        milliseconds: (s * 1000 * (0.8 + 0.4 * _random.nextDouble())).round(),
      ),
    );
  }

  /// Online, unless the app's own token refresh fails with a clear auth error
  /// (anything else, such as a DNS blip, is left to the next probe).
  Future<NetworkState> _tokenState(int gen) async {
    final Future<void>? refresh;
    try {
      refresh = _refreshToken?.call();
    } on Object catch (e) {
      // A callback that throws before returning its future still counts.
      return classifyProbeError(e) == ProbeFailure.auth
          ? NetworkState.authError
          : NetworkState.online;
    }
    try {
      // A hung refresh would leave _probing set and end all later probes.
      await refresh?.timeout(probeTimeout);
    } on TimeoutException {
      // The real refresh may take longer: a late auth rejection still counts,
      // unless a newer probe has given its own verdict since (a skipped probe
      // gives none, so it leaves the rejection pending).
      if (refresh case final pending?) {
        unawaited(
          pending.then<void>(
            (_) {},
            onError: (Object e) {
              if (_disposed || gen != _probeGen) return;
              if (classifyProbeError(e) == ProbeFailure.auth) {
                _set(NetworkState.authError);
              }
            },
          ),
        );
      }
    } on Object catch (e) {
      if (classifyProbeError(e) == ProbeFailure.auth) {
        return NetworkState.authError;
      }
    }
    return NetworkState.online;
  }

  /// Restarts transfers whose bytes did not move in the [stallCheck] after a
  /// path change: an open connection can hang for rclone's whole --timeout.
  /// Transfers at 0 bytes are skipped: rclone may still be listing or
  /// checking, and a restart would only start that over.
  // shortcut: a folder copy back in a checking pass after some bytes can
  // still be restarted; use core/stats `transferring` if that shows up.
  void _scheduleStallCheck() {
    final before = {
      for (final t in _tasks.live)
        if (t.state == TaskState.running) _runOf(t): _progressOf(t.id)?.bytes,
    }..removeWhere((_, b) => b == null || b == 0);
    _stallTimer?.cancel();
    _stallTimer = _timer(stallCheck, () {
      _stallTimer = null;
      if (_disposed) return;
      final runs = {
        for (final t in _tasks.live)
          if (t.state == TaskState.running) _runOf(t),
      };
      for (final MapEntry(key: run, value: bytes) in before.entries) {
        // A retry of the same task started over: not the run that stalled.
        if (!runs.contains(run)) continue;
        final now = _progressOf(run.$1)?.bytes;
        if (now != null && now == bytes) _tasks.restartRunning(run.$1);
      }
    });
  }

  /// One run of a task: a retry bumps attempts, and an rc run gets a new job.
  static (int, int, Object?, Object?) _runOf(TaskRecord t) =>
      (t.id, t.attempts, t.resume['executeId'], t.resume['jobId']);

  void _set(NetworkState s) {
    if (_state == s) return;
    _state = s;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _probeTimer?.cancel();
    _stallTimer?.cancel();
    unawaited(_sub.cancel());
    if (_tasks.onNetworkError == _onTaskNetworkError) {
      _tasks.onNetworkError = null;
    }
    super.dispose();
  }
}
