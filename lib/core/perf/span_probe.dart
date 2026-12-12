import 'dart:io';

/// Wall-clock attribution for UI-isolate work, compiled out unless the build
/// asks for it with `--dart-define=GD_PERF_SPANS=true`.
///
/// A [Span] covers one unit of app-side work on the isolate that paints. The
/// totals answer "which method is the isolate busy in" with numbers, not with
/// a guess: `tool/perf/probe_main.dart` dumps them next to the frame timings.
abstract final class SpanProbe {
  static const bool enabled = bool.fromEnvironment('GD_PERF_SPANS');

  static final Map<String, _Totals> _totals = <String, _Totals>{};

  /// Starts a span when the build asks for them, otherwise returns null and
  /// costs one branch.
  static Span? begin(String name) => enabled ? _Totals.of(name).begin() : null;

  /// Counts an event that has no span of its own.
  static void count(String name) {
    if (!enabled) return;
    _Totals.of(name).add(0);
  }

  /// Totals per span name: calls, total and worst milliseconds, and how many
  /// calls ran longer than a frame budget.
  static Map<String, Object?> dump() => <String, Object?>{
    for (final entry in _totals.entries)
      entry.key: <String, Object?>{
        'calls': entry.value.calls,
        'total_ms': entry.value.totalUs / 1000,
        'max_ms': entry.value.maxUs / 1000,
        'over_4ms': entry.value.over4ms,
        'over_16ms': entry.value.over16ms,
      },
  };

  static void reset() => _totals.clear();
}

/// One measured piece of work. [end] is idempotent; dropping a span records
/// nothing, so an early return must call it.
final class Span {
  Span._(this._totals, this._clock);

  final _Totals _totals;
  final Stopwatch _clock;
  bool _done = false;

  void end() {
    if (_done) return;
    _done = true;
    _clock.stop();
    _totals.add(_clock.elapsedMicroseconds);
  }
}

final class _Totals {
  _Totals();

  static _Totals of(String name) => SpanProbe._totals[name] ??= _Totals();

  int calls = 0;
  int totalUs = 0;
  int maxUs = 0;
  int over4ms = 0;
  int over16ms = 0;

  Span begin() => Span._(this, Stopwatch()..start());

  void add(int us) {
    calls++;
    totalUs += us;
    if (us > maxUs) maxUs = us;
    if (us > 4000) over4ms++;
    if (us > 16000) over16ms++;
  }
}

/// Bundle path of the running app, for activating its own window.
String? get runningBundlePath {
  final exe = Platform.resolvedExecutable;
  final marker = exe.indexOf('.app/Contents/MacOS/');
  return marker < 0 ? null : exe.substring(0, marker + 4);
}
