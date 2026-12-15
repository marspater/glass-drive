import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/platform/network_path.dart';
import '../../data/network_watch.dart';
import '../../core/platform/rclone_rc_client.dart';
import 'gallery_controller.dart';

/// One redacted text file: summary JSON, app log, mount log. Secrets become
/// `[redacted]` and the home directory becomes `~`.
String buildDiagnosticsReport({
  required Map<String, Object?> summary,
  required String appLog,
  required String mountLog,
  required String home,
}) {
  final text = redactSecrets(
    [
      '== Summary ==',
      const JsonEncoder.withIndent('  ').convert(summary),
      '',
      '== App log ==',
      appLog,
      '',
      '== Mount log ==',
      mountLog,
    ].join('\n'),
  );
  return home.length > 1 ? text.replaceAll(home, '~') : text;
}

const _appLogTailBytes = 256 * 1024;

Future<String> _readAppLogTail() => readLogTail(AppLogger.instance.logFilePath);

/// The last 256 KB of [path] as text; empty when it cannot be read.
@visibleForTesting
Future<String> readLogTail(String path) async {
  try {
    final f = File(path);
    final len = await f.length();
    final start = len > _appLogTailBytes ? len - _appLogTailBytes : 0;
    // The tail can start inside a multi-byte character.
    return await f
        .openRead(start)
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
  } on Object catch (e) {
    AppLogger.instance.info(
      'DiagnosticsState',
      'Could not read log tail at $path: $e',
    );
    return '';
  }
}

String _median(List<int> ms) => '${(ms.toList()..sort())[ms.length ~/ 2]} ms';

/// What the diagnostics panel shows, and the rc, file and log I/O behind it.
/// The remote test (three small Drive requests and a token refresh) runs
/// when the panel opens, and again on request.
class DiagnosticsState extends ChangeNotifier {
  DiagnosticsState(
    this._c, {
    Future<String> Function()? readAppLog,
    this.exportDir,
    String? home,
  }) : _readAppLog = readAppLog ?? _readAppLogTail,
       _home = home ?? Platform.environment['HOME'] ?? '' {
    final local = refreshLocal();
    final Future<void> remoteProbe;
    if (_c.diagnostics?.rc == null) {
      remoteProbe = Future<void>.value();
      remote = auth = const {'status': 'not available: rc is not configured'};
    } else {
      // "Not tested" beside a working drive reads as a fault: just test.
      remoteProbe = testRemote();
    }
    ready = Future.wait<void>(<Future<void>>[local, remoteProbe]);
    unawaited(ready);
  }

  /// Settles once the open-time probes (local refresh, remote test) finish,
  /// so an export taken straight from the menu holds real values.
  late final Future<void> ready;

  final GalleryController _c;
  final Future<String> Function() _readAppLog;
  final String? exportDir;
  final String _home;
  bool _disposed = false;

  Map<String, Object?> remote = const {'status': 'testing…'};
  Map<String, Object?> auth = const {'status': 'testing…'};
  Map<String, Object?> mount = const {'status': 'checking'};
  Map<String, Object?> config = const {'status': 'checking'};
  bool testing = false;
  bool refreshing = false;

  void _set(VoidCallback f) {
    if (_disposed) return;
    f();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Map<String, Object?> network() {
    final watch = _c.diagnostics?.watch;
    if (watch == null) return const {'status': 'network watch not running'};
    final path = watch.path;
    return {
      'watch': watch.state.name,
      'reachable': ?path?.reachable,
      'interfaces': ?path?.interfaces,
      'vpn': ?(path == null ? null : hasVpn(path)),
      'lastProbe': ?watch.lastProbe?.toIso8601String(),
    };
  }

  /// Local rc calls and a file stat: no Drive request.
  Future<void> refreshLocal({bool announce = false}) async {
    if (refreshing) return;
    _set(() => refreshing = true);
    try {
      await _refreshLocalOnce();
      // The checks are local and instant, so say that they ran.
      if (announce && !_disposed) _c.showToast('Mount health refreshed');
    } finally {
      _set(() => refreshing = false);
    }
  }

  Future<void> _refreshLocalOnce() async {
    final cfg = await _configCheck();
    _set(() => config = cfg);
    final rc = _c.diagnostics?.rc;
    final mounted = _c.mountStatus?.mounted;
    if (rc == null) {
      _set(() => mount = {'mounted': ?mounted, 'rc': 'not configured'});
      return;
    }
    final m = <String, Object?>{
      'mounted': ?mounted,
      'rcAvailable': await rc.isAvailable(),
    };
    if (m['rcAvailable'] == true) {
      m['core/version'] = await _try(() async {
        final v = await rc.version();
        return '${v['version']} (${v['os']}/${v['arch']})';
      });
      m['vfs/stats'] = await _try(() async {
        final d = (await rc.vfsStats())['diskCache'];
        return d is Map
            ? 'uploads in progress ${d['uploadsInProgress'] ?? 0}, '
                  'queued ${d['uploadsQueued'] ?? 0}'
            : 'no disk cache';
      });
      m['core/stats'] = await _try(() async {
        final s = RcStats.fromJson(await rc.call('core/stats'));
        return 'errors ${s.errors}${s.fatalError ? ' (fatal)' : ''}, last error '
            '${s.lastError.isEmpty ? 'none' : s.lastError}';
      });
    }
    m['checked'] = DateTime.now().toIso8601String().substring(11, 19);
    _set(() => mount = m);
  }

  Future<String> _try(Future<String> Function() f) async {
    try {
      return await f();
    } on RcException catch (e) {
      return 'error: ${e.message}';
    }
  }

  Future<Map<String, Object?>> _configCheck() async {
    final path = _c.backendSettings.rcloneConfigPath;
    try {
      final st = await File(path).stat();
      if (st.type == FileSystemEntityType.notFound) {
        return {'status': 'rclone.conf not found'};
      }
      final mode = st.mode & 0x1ff; // permission bits
      final octal = mode.toRadixString(8);
      return {
        // 0x3f: any group or other permission bit.
        'rclone.conf': mode & 0x3f == 0
            ? 'private: only your account can read the Drive token '
                  '(mode $octal)'
            : 'readable by other accounts on this Mac (mode $octal)',
        'warning': ?(mode & 0x3f == 0
            ? null
            : 'rclone.conf is not mode 600; it holds your Drive token '
                  '(run chmod 600 yourself, the app never changes it)'),
      };
    } on FileSystemException catch (e) {
      AppLogger.instance.warn(
        'DiagnosticsState',
        'Failed to stat rclone.conf at $path',
        e,
      );
      return {'status': 'rclone.conf unreadable'};
    }
  }

  Future<void> testRemote() async {
    final src = _c.diagnostics;
    final rc = src?.rc;
    if (rc == null || testing) return;
    _set(() => testing = true);
    final name = _c.backendSettings.remoteName.trim();
    final fs = '${name.isEmpty ? 'gdrive' : name}:';
    final times = <int>[];
    Map<String, Object?> remoteResult;
    Map<String, Object?> authResult = const {'tokenRefresh': 'skipped'};
    try {
      for (var i = 0; i < 3; i++) {
        final sw = Stopwatch()..start();
        await rc.about(fs, timeout: const Duration(seconds: 10));
        times.add(sw.elapsedMilliseconds);
      }
      remoteResult = {
        'reachable': true,
        'latency': _median(times),
        'samples': 3,
      };
    } on Object catch (e) {
      final f = classifyProbeError(e);
      remoteResult = {'reachable': false, 'failure': f.name};
      if (f == ProbeFailure.auth) authResult = {'rcloneError': 'auth'};
    }
    final refresh = src?.refreshToken;
    if (refresh != null &&
        remoteResult['failure'] != ProbeFailure.transport.name) {
      try {
        await refresh();
        authResult = {...authResult, 'tokenRefresh': 'ok'};
      } on Object catch (e) {
        authResult = {
          ...authResult,
          'tokenRefresh': 'failed',
          'failure': classifyProbeError(e).name,
        };
      }
    }
    _set(() {
      remote = remoteResult;
      auth = authResult.length == 1 && authResult.containsKey('tokenRefresh')
          ? {'rcloneError': 'none', ...authResult}
          : authResult;
      testing = false;
    });
  }

  Map<String, Object?> _summary() => {
    'network': network(),
    'remote': remote,
    'auth': auth,
    'mount': mount,
    'config': config,
  };

  /// Writes the redacted report to the export folder and toasts the result.
  Future<void> export() async {
    await _c.refreshRecentMountLogs(maxLines: 200);
    final report = buildDiagnosticsReport(
      summary: _summary(),
      appLog: await _readAppLog(),
      mountLog: _c.recentMountLogs,
      home: _home,
    );
    try {
      final dir = exportDir ?? p.join(_home, 'Downloads');
      final stamp = DateTime.now().toIso8601String().replaceAll(
        RegExp(r'[:.]'),
        '-',
      );
      final file = File(p.join(dir, 'glass-drive-diagnostics-$stamp.txt'));
      await file.writeAsString(report);
      _c.showToast('Saved ${file.path.replaceFirst(_home, '~')}');
    } on FileSystemException catch (e) {
      _c.showToast('Export failed: ${e.message}');
    }
  }
}
