import 'dart:async';
import 'dart:collection';

import '../core/tasks/task_models.dart';

/// Rate limit for the app's own Drive API calls. Task class caps limit
/// concurrency; this limits rate.
///
/// A sliding window, not a token bucket: a call is granted once the Nth most
/// recent grant is at least `window` old. Reads: 10 per 2 s (5/s, burst 10).
/// Writes: 2 per 1 s (2/s, burst 2), so no one-second span ever holds more
/// than 2 writes; a 2/s bucket with burst 2 would allow 3.
class DriveRateGate {
  DriveRateGate({DateTime Function()? now, TimerFactory? timer})
    : _now = now ?? DateTime.now,
      _timer = timer ?? Timer.new;

  final DateTime Function() _now;
  final TimerFactory _timer;
  final _reads = _Window(10, const Duration(seconds: 2));
  final _writes = _Window(2, const Duration(seconds: 1));
  DateTime _blockedUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// Completes when one call may be made. Waiters are served in order.
  Future<void> acquire({bool write = false}) {
    final w = write ? _writes : _reads;
    final f = w.tail.then((_) => _take(w));
    w.tail = f.catchError((Object _) {});
    return f;
  }

  /// Holds every call until [d] from now (after a rate-limit answer).
  void coolDown(Duration d) {
    final until = _now().add(d);
    if (until.isAfter(_blockedUntil)) _blockedUntil = until;
  }

  Future<void> _take(_Window w) async {
    while (true) {
      final now = _now();
      var wait = _blockedUntil.difference(now);
      if (wait <= Duration.zero && w.grants.length >= w.n) {
        wait = w.grants.first.add(w.window).difference(now);
      }
      if (wait <= Duration.zero) {
        w.grants.addLast(now);
        if (w.grants.length > w.n) w.grants.removeFirst();
        return;
      }
      final c = Completer<void>();
      _timer(wait, c.complete);
      await c.future;
    }
  }
}

class _Window {
  _Window(this.n, this.window);
  final int n;
  final Duration window;
  final grants = Queue<DateTime>();
  Future<void> tail = Future.value();
}
