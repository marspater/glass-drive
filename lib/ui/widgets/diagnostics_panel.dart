import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../state/diagnostics_state.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';
import '../../core/platform/glass_environment.dart';

export '../state/diagnostics_state.dart'
    show buildDiagnosticsReport, readLogTail;

/// How a diagnostics value reads at a glance.
enum DiagnosticTone { good, warn, bad, neutral }

/// Green for a healthy value, red for a failure, amber for "not known yet"
/// or a warning; everything else stays neutral.
@visibleForTesting
DiagnosticTone diagnosticTone(String key, Object? value) {
  final v = '$value';
  if (key == 'warning') return DiagnosticTone.warn;
  if (key == 'failure' || v.startsWith('error:') || v == 'failed') {
    return DiagnosticTone.bad;
  }
  switch (key) {
    case 'reachable' || 'mounted' || 'rcAvailable':
      return value == true ? DiagnosticTone.good : DiagnosticTone.bad;
    case 'watch':
      return switch (v) {
        'online' => DiagnosticTone.good,
        'offline' => DiagnosticTone.bad,
        _ => DiagnosticTone.warn,
      };
    case 'rcloneError':
      return v == 'none' ? DiagnosticTone.good : DiagnosticTone.bad;
    case 'tokenRefresh':
      return switch (v) {
        'ok' => DiagnosticTone.good,
        'skipped' => DiagnosticTone.warn,
        _ => DiagnosticTone.bad,
      };
    case 'core/stats':
      if (v.startsWith('errors 0,')) return DiagnosticTone.good;
      // A cancelled operation (macOS rewriting a `._` sidecar mid-upload) is
      // not a failure, and the counter keeps it until rclone restarts.
      return v.endsWith('context canceled') && !v.contains(' (fatal),')
          ? DiagnosticTone.warn
          : DiagnosticTone.bad;
    case 'rclone.conf':
      return v.startsWith('private') ? DiagnosticTone.good : DiagnosticTone.bad;
    case 'status':
      return v.contains('not found') || v.contains('unreadable')
          ? DiagnosticTone.bad
          : DiagnosticTone.warn;
    case 'rc':
      return DiagnosticTone.warn;
  }
  return DiagnosticTone.neutral;
}

/// Stands in when there is no network watch; built once, never in build().
final Listenable _noWatch = Listenable.merge(const <Listenable>[]);

/// Network, remote, auth, mount health and config checks, plus the redacted
/// export. The remote test (three small Drive requests and a token refresh)
/// runs once when the panel opens, and again on button press.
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
  late final DiagnosticsState _model;

  GalleryController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _model = DiagnosticsState(
      widget.controller,
      readAppLog: widget.readAppLog,
      exportDir: widget.exportDir,
      home: widget.home,
    );
  }

  @override
  void dispose() {
    _model.dispose();
    super.dispose();
  }

  Future<void> _export() async {
    final ok = await showGeneralDialog<bool>(
      context: context,
      barrierColor: Colors.transparent,
      transitionDuration: GlassEnvironment.motionOf(context).surface,
      pageBuilder: (ctx, _, _) => GlassModalScrim(
        semanticLabel: 'Export diagnostics confirmation',
        onDismiss: () => Navigator.of(ctx).pop(false),
        child: _ExportConfirmDialog(
          hostBridge: _c.hostBridge,
          palette: widget.palette,
          onCancel: () => Navigator.of(ctx).pop(false),
          onConfirm: () => Navigator.of(ctx).pop(true),
        ),
      ),
      transitionBuilder: (ctx, animation, _, child) {
        if (MotionScope.isReduced(ctx)) return child;
        final isEntering = animation.status != AnimationStatus.reverse;
        final fade = animation.drive(
          CurveTween(
            curve: isEntering ? GlassMotion.surfaceFade : GlassMotion.exit,
          ),
        );
        final scale = animation.drive(
          Tween<double>(
            begin: isEntering ? GlassMotion.enterScale : 0.94,
            end: 1.0,
          ).chain(
            CurveTween(
              curve: isEntering ? GlassMotion.springSoft : GlassMotion.exit,
            ),
          ),
        );
        return FadeTransition(
          opacity: fade,
          child: ScaleTransition(scale: scale, child: child),
        );
      },
    );
    if (ok != true || !mounted) return;
    await _model.export();
  }

  @override
  Widget build(BuildContext context) {
    final watch = _c.diagnostics?.watch;
    return ListenableBuilder(
      listenable: _model,
      builder: (context, _) => _content(watch),
    );
  }

  Widget _content(Listenable? watch) {
    final canTest = _c.diagnostics?.rc != null && !_model.testing;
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
            border: Border.all(
              color: widget.palette.hairlineBorder,
              width: GlassEnvironment.hairlineOf(context),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListenableBuilder(
                listenable: watch ?? _noWatch,
                builder: (_, _) => _group('Network', _model.network()),
              ),
              _group('Remote', _model.remote),
              _group('Auth', _model.auth),
              _group('Mount health', _model.mount),
              _group('Config', _model.config),
            ],
          ),
        ),
        Wrap(
          spacing: GlassSpace.sm,
          runSpacing: GlassSpace.xs,
          children: [
            GlassPill(
              key: const Key('diagnostics_test_remote'),
              chip: true,
              borderless: true,
              action: true,
              icon: Icons.network_check_rounded,
              label: _model.testing ? 'Testing…' : 'Test remote',
              onTap: canTest ? () => unawaited(_model.testRemote()) : null,
            ),
            GlassSpinRefreshPill(
              key: const Key('diagnostics_refresh'),
              chip: true,
              borderless: true,
              busy: _model.refreshing,
              label: _model.refreshing ? 'Refreshing…' : 'Refresh mount',
              onTap: _model.refreshing
                  ? null
                  : () => unawaited(_model.refreshLocal(announce: true)),
            ),
            GlassPill(
              key: const Key('diagnostics_export'),
              chip: true,
              borderless: true,
              action: true,
              icon: Icons.download_rounded,
              label: 'Export',
              onTap: () => unawaited(_export()),
            ),
          ],
        ),
      ],
    );
  }

  Widget _toneGlyph(DiagnosticTone tone, DriveGlassPalette pal) {
    return switch (tone) {
      DiagnosticTone.good => Icon(
        Icons.check_circle_outline_rounded,
        size: GlassControl.iconMicro,
        color: pal.statusGreen,
        semanticLabel: 'OK',
      ),
      DiagnosticTone.warn => Icon(
        Icons.warning_amber_rounded,
        size: GlassControl.iconMicro,
        color: pal.statusAmber,
        semanticLabel: 'Warning',
      ),
      DiagnosticTone.bad => Icon(
        Icons.error_outline_rounded,
        size: GlassControl.iconMicro,
        color: pal.statusRed,
        semanticLabel: 'Error',
      ),
      DiagnosticTone.neutral => ExcludeSemantics(
        child: SizedBox(
          width: 12,
          child: Center(
            child: Text('·', style: GlassText.mono(color: pal.textTertiary)),
          ),
        ),
      ),
    };
  }

  Widget _group(String title, Map<String, Object?> rows) {
    final pal = widget.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: GlassSpace.smPlus),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              title,
              style: GlassText.captionStrong(color: pal.textPrimary),
            ),
          ),
          const SizedBox(height: GlassSpace.xxs),
          for (final MapEntry(:key, :value) in rows.entries)
            Builder(
              builder: (_) {
                final tone = diagnosticTone(key, value);
                return Padding(
                  padding: const EdgeInsets.only(bottom: GlassSpace.xxs),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.only(top: GlassSpace.xxs),
                        child: _toneGlyph(tone, pal),
                      ),
                      const SizedBox(width: GlassSpace.xsPlus),
                      Expanded(
                        child: StaticTextSemantics(
                          text: '$key: $value',
                          child: SelectableText.rich(
                            TextSpan(
                              text: '$key: ',
                              children: <InlineSpan>[
                                TextSpan(
                                  text: '$value',
                                  style: GlassText.mono(
                                    color: switch (tone) {
                                      DiagnosticTone.good => pal.statusGreen,
                                      DiagnosticTone.warn => pal.statusAmber,
                                      DiagnosticTone.bad => pal.statusRed,
                                      DiagnosticTone.neutral => pal.textPrimary,
                                    },
                                  ),
                                ),
                              ],
                            ),
                            style: GlassText.mono(color: pal.textSecondary),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

/// Glass confirmation for the diagnostics export; Esc cancels, explicit button
/// activation exports.
class _ExportConfirmDialog extends StatelessWidget {
  const _ExportConfirmDialog({
    required this.hostBridge,
    required this.palette,
    required this.onCancel,
    required this.onConfirm,
  });

  final HostPlatformBridge hostBridge;
  final DriveGlassPalette palette;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: GlassSurface(
          key: const Key('diagnostics_export_dialog'),
          hostBridge: hostBridge,
          variant: GlassVariant.inspector,
          elevated: true,
          child: Padding(
            padding: const EdgeInsets.all(GlassSpace.lgPlus),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(
                    'Export diagnostics',
                    style: GlassText.title(color: palette.textPrimary),
                  ),
                ),
                const SizedBox(height: GlassSpace.sm),
                Text(
                  'Writes one text file to Downloads with the app log, the '
                  'mount log and a summary. Tokens and secrets are removed '
                  'and your home folder shows as ~. Drive file and folder '
                  'names stay in, so check the file before sharing it.',
                  style: GlassText.callout(
                    color: palette.textSecondary,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: GlassSpace.lg),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    GlassPill(
                      key: const Key('diagnostics_export_cancel'),
                      label: 'Cancel',
                      borderless: true,
                      action: true,
                      onTap: onCancel,
                    ),
                    const SizedBox(width: GlassSpace.sm),
                    GlassPill(
                      key: const Key('diagnostics_export_confirm'),
                      label: 'Export',
                      prominent: true,
                      onTap: onConfirm,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
