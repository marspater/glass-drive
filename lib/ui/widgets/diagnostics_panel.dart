import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/platform/network_path.dart';
import '../../data/network_watch.dart';
import '../../data/rclone_rc_client.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';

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
  } on Object {
    return '';
  }
}

/// Stands in when there is no network watch; built once, never in build().
final Listenable _noWatch = ValueNotifier<int>(0);

String _median(List<int> ms) => '${(ms.toList()..sort())[ms.length ~/ 2]} ms';

/// Network, remote, auth, mount health and config checks, plus the redacted
/// export. Remote tests (real Drive requests) run only on button press.
class DiagnosticsPanel extends StatefulWidget {
  const DiagnosticsPanel({
    super.key,
    required this.controller,
    required this.palette,
    this.readAppLog,
    this.exportDir,
    this.home,
  });

  final GalleryController controller;
  final DriveGlassPalette palette;

  /// Test seams: the app log reader, the export folder and the home path.
  final Future<String> Function()? readAppLog;
  final String? exportDir;
  final String? home;

  @override
  State<DiagnosticsPanel> createState() => _DiagnosticsPanelState();
}

class _DiagnosticsPanelState extends State<DiagnosticsPanel> {
  Map<String, Object?> _remote = const {'status': 'not tested'};
  Map<String, Object?> _auth = const {'status': 'not tested'};
  Map<String, Object?> _mount = const {'status': 'checking'};
  Map<String, Object?> _config = const {'status': 'checking'};
  var _testing = false;
  var _refreshing = false;
  var _disposed = false;

  GalleryController get _c => widget.controller;
  String get _home => widget.home ?? Platform.environment['HOME'] ?? '';

  @override
  void initState() {
    super.initState();
    unawaited(_refreshLocal());
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _set(VoidCallback f) {
    if (!_disposed) setState(f);
  }

  Map<String, Object?> _network() {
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
  Future<void> _refreshLocal() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      await _refreshLocalOnce();
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _refreshLocalOnce() async {
    _set(() => _config = _configCheck());
    final rc = _c.diagnostics?.rc;
    final mounted = _c.mountStatus?.mounted;
    if (rc == null) {
      _set(() => _mount = {'mounted': ?mounted, 'rc': 'not configured'});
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
        return 'errors ${s.errors}, last error '
            '${s.lastError.isEmpty ? 'none' : s.lastError}';
      });
    }
    _set(() => _mount = m);
  }

  Future<String> _try(Future<String> Function() f) async {
    try {
      return await f();
    } on RcException catch (e) {
      return 'error: ${e.message}';
    }
  }

  Map<String, Object?> _configCheck() {
    final path = _c.backendSettings.rcloneConfigPath;
    try {
      final st = File(path).statSync();
      if (st.type == FileSystemEntityType.notFound) {
        return {'status': 'rclone.conf not found'};
      }
      final mode = st.mode & 0x1ff; // permission bits
      return {
        'mode': mode.toRadixString(8),
        'warning': ?(mode == 0x180
            ? null
            : 'rclone.conf is not mode 600; it holds your Drive token '
                  '(run chmod 600 yourself, the app never changes it)'),
      };
    } on FileSystemException {
      return {'status': 'rclone.conf unreadable'};
    }
  }

  Future<void> _testRemote() async {
    final src = _c.diagnostics;
    final rc = src?.rc;
    if (rc == null || _testing) return;
    _set(() => _testing = true);
    final name = _c.backendSettings.remoteName.trim();
    final fs = '${name.isEmpty ? 'gdrive' : name}:';
    final times = <int>[];
    Map<String, Object?> remote;
    Map<String, Object?> auth = const {'tokenRefresh': 'skipped'};
    try {
      for (var i = 0; i < 3; i++) {
        final sw = Stopwatch()..start();
        await rc.about(fs, timeout: const Duration(seconds: 10));
        times.add(sw.elapsedMilliseconds);
      }
      remote = {'reachable': true, 'latency': _median(times), 'samples': 3};
    } on Object catch (e) {
      final f = classifyProbeError(e);
      remote = {'reachable': false, 'failure': f.name};
      if (f == ProbeFailure.auth) auth = {'rcloneError': 'auth'};
    }
    final refresh = src?.refreshToken;
    if (refresh != null && remote['failure'] != ProbeFailure.transport.name) {
      try {
        await refresh();
        auth = {...auth, 'tokenRefresh': 'ok'};
      } on Object catch (e) {
        auth = {
          ...auth,
          'tokenRefresh': 'failed',
          'failure': classifyProbeError(e).name,
        };
      }
    }
    _set(() {
      _remote = remote;
      _auth = auth.length == 1 && auth.containsKey('tokenRefresh')
          ? {'rcloneError': 'none', ...auth}
          : auth;
      _testing = false;
    });
  }

  Map<String, Object?> _summary() => {
    'network': _network(),
    'remote': _remote,
    'auth': _auth,
    'mount': _mount,
    'config': _config,
  };

  Future<void> _export() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Export diagnostics'),
        content: const Text(
          'Writes one text file to Downloads with the app log, the mount log '
          'and a summary. Tokens and secrets are removed and your home folder '
          'shows as ~. Drive file and folder names stay in, so check the file '
          'before sharing it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const Key('diagnostics_export_confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Export'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _c.refreshRecentMountLogs(maxLines: 200);
    final report = buildDiagnosticsReport(
      summary: _summary(),
      appLog: await (widget.readAppLog ?? _readAppLogTail)(),
      mountLog: _c.recentMountLogs,
      home: _home,
    );
    try {
      final dir = widget.exportDir ?? p.join(_home, 'Downloads');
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

  @override
  Widget build(BuildContext context) {
    final watch = _c.diagnostics?.watch;
    final canTest = _c.diagnostics?.rc != null && !_testing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The same recessed well as the command preview and the mount log.
        Container(
          margin: const EdgeInsets.only(bottom: GlassSpace.sm),
          padding: const EdgeInsets.fromLTRB(
            GlassSpace.md,
            GlassSpace.md,
            GlassSpace.md,
            GlassSpace.xs,
          ),
          decoration: BoxDecoration(
            color: widget.palette.wellSurface,
            borderRadius: BorderRadius.circular(GlassRadii.control),
            border: Border.all(color: widget.palette.hairlineBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListenableBuilder(
                listenable: watch ?? _noWatch,
                builder: (_, _) => _group('Network', _network()),
              ),
              _group('Remote', _remote),
              _group('Auth', _auth),
              _group('Mount health', _mount),
              _group('Config', _config),
            ],
          ),
        ),
        Wrap(
          spacing: 8,
          children: [
            GlassPill(
              key: const Key('diagnostics_test_remote'),
              chip: true,
              borderless: true,
              icon: Icons.network_check_rounded,
              label: _testing ? 'Testing…' : 'Test remote',
              onTap: canTest ? () => unawaited(_testRemote()) : null,
            ),
            GlassPill(
              key: const Key('diagnostics_refresh'),
              chip: true,
              borderless: true,
              icon: Icons.refresh_rounded,
              label: 'Refresh mount',
              onTap: () => unawaited(_refreshLocal()),
            ),
            GlassPill(
              key: const Key('diagnostics_export'),
              chip: true,
              borderless: true,
              icon: Icons.download_rounded,
              label: 'Export',
              onTap: () => unawaited(_export()),
            ),
          ],
        ),
      ],
    );
  }

  Widget _group(String title, Map<String, Object?> rows) {
    final pal = widget.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: GlassType.caption,
              fontWeight: FontWeight.w600,
              color: pal.textPrimary,
            ),
          ),
          for (final MapEntry(:key, :value) in rows.entries)
            SelectableText(
              '$key: $value',
              style: TextStyle(
                fontFamily: 'Menlo',
                fontSize: GlassType.caption,
                color: key == 'warning' ? pal.textPrimary : pal.textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}
