import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

const String _redacted = '[redacted]';
const int _maxErrorChars = 500;

final List<(RegExp, String Function(Match))> _redactions = [
  // rclone.conf `token = {...}` line (whole JSON value).
  (
    RegExp(r'^(\s*token\s*=\s*).*$', multiLine: true),
    (m) => '${m[1]}$_redacted',
  ),
  (
    RegExp(
      r'(Authorization\s*[:=]\s*Bearer\s+)[^\s"\x27,]+',
      caseSensitive: false,
    ),
    (m) => '${m[1]}$_redacted',
  ),
  // JSON ("k": "v"), escaped JSON (\"k\": \"v\") and form (k=v) shapes.
  (
    RegExp(
      r'''((?:access_token|refresh_token|id_token|client_secret|client_id)\\?["\x27]?\s*[:=]\s*\\?["\x27]?)[^"\x27\\&\s,}]+''',
      caseSensitive: false,
    ),
    (m) => '${m[1]}$_redacted',
  ),
  (RegExp(r'ya29\.[\w.-]+'), (_) => _redacted),
  (RegExp(r'1//[\w.-]+'), (_) => _redacted),
];

/// Strips OAuth secrets from [input] so it is safe to write to disk.
String redactSecrets(String input) {
  var out = input;
  for (final (re, fn) in _redactions) {
    out = out.replaceAllMapped(re, fn);
  }
  return out;
}

/// Redacts [input] and caps it at 500 chars (for logged error bodies).
String redactAndCap(String input) {
  final r = redactSecrets(input);
  return r.length > _maxErrorChars ? '${r.substring(0, _maxErrorChars)}…' : r;
}

/// Structured file logger writing diagnostics to `~/Library/Logs/glass-drive.log`.
///
/// Safe no-op in widget/unit test environments.
class AppLogger {
  AppLogger._() : _maxLogBytes = 5 * 1024 * 1024, _inTest = false;

  /// A logger that writes to [path] even under `flutter test`.
  @visibleForTesting
  AppLogger.at(String path, {required int maxBytes})
    : _logFilePath = path,
      _maxLogBytes = maxBytes,
      _inTest = true;

  static final AppLogger instance = AppLogger._();
  final int _maxLogBytes;
  final bool _inTest;

  String? _logFilePath;
  bool _initialized = false;

  bool get _isFlutterTest =>
      !_inTest &&
      (Platform.environment.containsKey('FLUTTER_TEST') ||
          kDebugMode && Platform.environment['GLASS_DRIVE_DISABLE_LOG'] == '1');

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
      if (file.existsSync() && file.lengthSync() > _maxLogBytes) _rotate(file);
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
  ]) => _write('ERROR', tag, message, error: error, stackTrace: stackTrace);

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
      final buf = StringBuffer(
        '[$ts] [$level] [$tag] ${redactSecrets(message)}',
      );
      if (error != null) {
        buf.write(' | error=${redactAndCap('$error')}');
      }
      if (stackTrace != null) {
        buf.write('\n${redactSecrets('$stackTrace')}');
      }
      buf.writeln();
      final file = File(logFilePath);
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      if (file.existsSync() &&
          file.lengthSync() + buf.length > _maxLogBytes) {
        _rotate(file);
      }
      file.writeAsStringSync(buf.toString(), mode: FileMode.append);
    } catch (_) {
      // Swallow logging I/O failures.
    }
  }

  /// Keeps one previous log as `<log>.1`.
  void _rotate(File file) {
    final backup = File('$logFilePath.1');
    if (backup.existsSync()) backup.deleteSync();
    file.renameSync(backup.path);
  }
}
