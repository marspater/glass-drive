import 'dart:async';
import 'dart:convert';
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

  static const int _maxPendingEntries = 2000;

  String? _logFilePath;
  bool _initialized = false;
  bool _dirEnsured = false;
  int _currentBytes = -1;
  final List<String> _pending = <String>[];
  Future<void>? _flushFuture;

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
    info('AppLogger', 'Glass Drive logger initialized');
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

  /// Waits until all queued log entries have been written to disk.
  Future<void> flush() async {
    while (true) {
      final active = _flushFuture;
      if (active != null) {
        await active;
        continue;
      }
      if (_pending.isEmpty) return;
      _scheduleFlush();
    }
  }

  void _write(
    String level,
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (_isFlutterTest) return;
    final ts = DateTime.now().toIso8601String();
    final buf = StringBuffer('[$ts] [$level] [$tag] ${redactSecrets(message)}');
    if (error != null) {
      buf.write(' | error=${redactAndCap('$error')}');
    }
    if (stackTrace != null) {
      buf.write('\n${redactSecrets('$stackTrace')}');
    }
    buf.writeln();
    if (_pending.length >= _maxPendingEntries) {
      _pending.removeAt(0);
    }
    _pending.add(buf.toString());
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_flushFuture != null || _pending.isEmpty) return;
    final future = _drainQueue();
    _flushFuture = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_flushFuture, future)) {
          _flushFuture = null;
        }
        if (_pending.isNotEmpty) {
          _scheduleFlush();
        }
      }),
    );
  }

  Future<void> _drainQueue() async {
    while (_pending.isNotEmpty) {
      final batch = List<String>.of(_pending);
      _pending.clear();
      try {
        final file = File(logFilePath);
        if (!_dirEnsured) {
          if (!await file.parent.exists()) {
            await file.parent.create(recursive: true);
          }
          _dirEnsured = true;
        }
        if (_currentBytes < 0) {
          _currentBytes = await file.exists() ? await file.length() : 0;
        }
        final chunk = StringBuffer();
        var chunkBytes = 0;
        for (final entry in batch) {
          final entryBytes = utf8.encode(entry).length;
          if (_currentBytes + chunkBytes + entryBytes > _maxLogBytes) {
            if (chunk.isNotEmpty) {
              await file.writeAsString(chunk.toString(), mode: FileMode.append);
              _currentBytes += chunkBytes;
              chunk.clear();
              chunkBytes = 0;
            }
            if (_currentBytes > 0 && await file.exists()) {
              await _rotateAsync(file);
            }
            _currentBytes = 0;
          }
          chunk.write(entry);
          chunkBytes += entryBytes;
        }
        if (chunk.isNotEmpty) {
          await file.writeAsString(chunk.toString(), mode: FileMode.append);
          _currentBytes += chunkBytes;
        }
      } on Object catch (e) {
        _dirEnsured = false;
        _currentBytes = -1;
        if (kDebugMode) {
          debugPrint('AppLogger: write failed: $e');
        }
      }
    }
  }

  /// Keeps one previous log as `<log>.1`.
  Future<void> _rotateAsync(File file) async {
    final backup = File('$logFilePath.1');
    if (await backup.exists()) await backup.delete();
    await file.rename(backup.path);
  }
}
