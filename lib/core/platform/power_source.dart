import 'dart:async';
import 'dart:io';

/// True on battery, false on AC, null if `pmset -g batt` output is unknown.
bool? parsePmsetOnBattery(String output) {
  if (output.contains("'Battery Power'")) return true;
  if (output.contains("'AC Power'")) return false;
  return null;
}

/// Polls `pmset -g batt` (default every 60 s) and reports battery changes.
class PowerSource {
  PowerSource({
    Future<String> Function()? readPmset,
    this.interval = const Duration(seconds: 60),
  }) : _read = readPmset ?? _runPmset;

  final Future<String> Function() _read;
  final Duration interval;
  Timer? _timer;
  bool? _last;
  void Function(bool onBattery)? _onChange;
  bool _started = false;
  bool _disposed = false;
  bool _windowActive = true;

  /// Polls now and every [interval]; calls [onChange] when the state changes.
  void start(void Function(bool onBattery) onChange) {
    _onChange = onChange;
    _started = true;
    _timer?.cancel();
    _timer = null;
    if (_windowActive) {
      _startTimerAndPoll();
    }
  }

  /// Gates periodic polling on window activity.
  ///
  /// When [active] becomes `false`, periodic polling is paused. When [active]
  /// becomes `true` after having started, polling resumes with an immediate
  /// refresh.
  void setWindowActive(bool active) {
    if (_windowActive == active) return;
    _windowActive = active;
    if (!_started || _disposed) return;
    if (!active) {
      _timer?.cancel();
      _timer = null;
    } else {
      _startTimerAndPoll();
    }
  }

  void _startTimerAndPoll() {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  Future<void> _poll() async {
    final String out;
    try {
      out = await _read();
    } on Object {
      return; // pmset missing or failed: keep the last known state.
    }
    final v = parsePmsetOnBattery(out);
    if (v == null || v == _last || !_started || _disposed) return;
    _last = v;
    _onChange?.call(v);
  }

  void dispose() {
    _disposed = true;
    _started = false;
    _onChange = null;
    _timer?.cancel();
    _timer = null;
  }

  static Future<String> _runPmset() async =>
      (await Process.run('/usr/bin/pmset', ['-g', 'batt'])).stdout as String;
}
