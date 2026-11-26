import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Structured file logger writing diagnostics to `~/Library/Logs/glass-drive.log`.
///
/// Safe no-op in widget/unit test environments.
class AppLogger {
  AppLogger._();

  static final AppLogger instance = AppLogger._();
  static const int _maxLogBytes = 5 * 1024 * 1024; // 5 MB

  String? _logFilePath;
  bool _initialized = false;

  bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST') ||
      kDebugMode && Platform.environment['GLASS_DRIVE_DISABLE_LOG'] == '1';

  String get logFilePath {
    if (_logFilePath != null) return _logFilePath!;
    final home = Platform.environment['HOME'] ?? '/tmp';
    _logFilePath = p.join(home, 'Library', 'Logs', 'glass-drive.log');
    return _logFilePath!;
  }

  void initialize() {
    if (_initialized || _isFlutterTest) return;
    _initialized = true;
    try {
      final file = File(logFilePath);
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      if (file.existsSync() && file.lengthSync() > _maxLogBytes) {
        final backup = File('$logFilePath.1');
        if (backup.existsSync()) {
          backup.deleteSync();
        }
        file.renameSync(backup.path);
      }
      info('AppLogger', 'Glass Drive logger initialized');
    } catch (_) {
      // Never crash app startup due to log directory permissions.
    }
  }

  void info(String tag, String message) => _write('INFO', tag, message);

  void warn(String tag, String message, [Object? error]) =>
      _write('WARN', tag, message, error: error);

  void error(
    String tag,
    String message, [
    Object? error,
    StackTrace? stackTrace,
  ]) =>
      _write('ERROR', tag, message, error: error, stackTrace: stackTrace);

  void _write(
    String level,
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (_isFlutterTest) return;
    try {
      final ts = DateTime.now().toIso8601String();
      final buf = StringBuffer('[$ts] [$level] [$tag] $message');
      if (error != null) {
        buf.write(' | error=$error');
      }
      if (stackTrace != null) {
        buf.write('\n$stackTrace');
      }
      buf.writeln();
      final file = File(logFilePath);
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      file.writeAsStringSync(buf.toString(), mode: FileMode.append, flush: false);
    } catch (_) {
      // Swallow logging I/O failures.
    }
  }
}
