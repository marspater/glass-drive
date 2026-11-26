import 'dart:developer';
import 'dart:io';

import 'package:flutter/scheduler.dart';

import '../logging/app_logger.dart';

/// Startup and query timing marks for perf baselines.
///
/// Compiled out unless built with `--dart-define=GD_PERF=1`; then each mark
/// is a Timeline instant plus one AppLogger line with wall-clock epoch ms
/// (comparable with the launcher's clock) and current RSS.
abstract final class PerfMarks {
  static const bool enabled = String.fromEnvironment('GD_PERF') == '1';

  static void mark(String name, [String detail = '']) {
    if (!enabled) return;
    Timeline.instantSync(name);
    AppLogger.instance.info(
      'Perf',
      '$name epochMs=${DateTime.now().millisecondsSinceEpoch} '
          'rssMb=${ProcessInfo.currentRss >> 20} $detail',
    );
  }

  /// Marks [name] once the next frame has been built, laid out and painted.
  static void markAfterNextFrame(String name) {
    if (!enabled) return;
    SchedulerBinding.instance.addPostFrameCallback((_) => mark(name));
  }

  /// A running stopwatch when enabled, otherwise null.
  static Stopwatch? stopwatch() => enabled ? (Stopwatch()..start()) : null;
}
