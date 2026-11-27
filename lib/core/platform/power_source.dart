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

  /// Polls now and every [interval]; calls [onChange] when the state changes.
  void start(void Function(bool onBattery) onChange) {
    _timer?.cancel();
    Future<void> poll() async {
      final String out;
      try {
        out = await _read();
      } on Object {
        return; // pmset missing or failed: keep the last known state.
      }
      final v = parsePmsetOnBattery(out);
      if (v == null || v == _last || _timer == null) return;
      _last = v;
      onChange(v);
    }

    _timer = Timer.periodic(interval, (_) => unawaited(poll()));
    unawaited(poll());
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }

  static Future<String> _runPmset() async =>
      (await Process.run('/usr/bin/pmset', ['-g', 'batt'])).stdout as String;
}
