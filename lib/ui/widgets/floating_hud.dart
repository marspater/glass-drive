import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';

/// Floating bottom-right Liquid Glass HUD pill (`GlassVariant.hud`).
///
/// Animates in/out with a spring slide-up + fade + scale transition, renders
/// live incremental [SyncStatus] progress (auto-dismissed after 4s on
/// completion) and active/recent multi-stream [DownloadJob]s with a subtle
/// moving sheen progress bar, MB/s speed, ETA, Cancel, Reveal, and Retry
/// actions on failed downloads.
class FloatingHud extends StatelessWidget {
  const FloatingHud({
    super.key,
    required this.controller,
    required this.hostBridge,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  @override
  Widget build(BuildContext context) {
    final visible = controller.showHud;

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 240),
      reverseDuration: const Duration(milliseconds: 180),
      transitionBuilder: (child, animation) {
        final opacity = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOut,
          reverseCurve: Curves.easeIn,
        );
        final slide = Tween<Offset>(
          begin: const Offset(0, 0.16),
          end: Offset.zero,
        ).animate(
          CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        );
        final scale = Tween<double>(begin: 0.94, end: 1.0).animate(
          CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutBack,
            reverseCurve: Curves.easeInCubic,
          ),
        );
        return FadeTransition(
          opacity: opacity,
          child: SlideTransition(
            position: slide,
            child: ScaleTransition(
              scale: scale,
              alignment: Alignment.bottomRight,
              child: child,
            ),
          ),
        );
      },
      child: visible
          ? _FloatingHudCard(
              key: const ValueKey<String>('floating_hud_visible'),
              controller: controller,
              hostBridge: hostBridge,
            )
          : const SizedBox.shrink(
              key: ValueKey<String>('floating_hud_hidden'),
            ),
    );
  }
}

class _FloatingHudCard extends StatelessWidget {
  const _FloatingHudCard({
    super.key,
    required this.controller,
    required this.hostBridge,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final borderRadius = BorderRadius.circular(GlassRadii.hud);
    final showSync = controller.showSyncInHud;
    final downloads = controller.downloads;
    final hasFinishedDownloads =
        downloads.any((d) => d.state != DownloadState.downloading);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 384, minWidth: 286),
      child: hostBridge.buildGlassSurface(
        variant: GlassVariant.hud,
        borderRadius: borderRadius,
        child: SpecularGlassFrame(
          key: const Key('floating_hud_surface'),
          palette: palette,
          borderRadius: borderRadius,
          elevated: true,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (showSync)
                  _SyncHudSection(
                    status: controller.syncStatus,
                    palette: palette,
                    onRetry: () =>
                        unawaited(controller.triggerSync(retryFailed: true)),
                    onReconnectOauth: () =>
                        unawaited(controller.openOauthRecoveryTerminal()),
                    onDismiss: controller.dismissSyncBanner,
                  ),
                if (showSync && downloads.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Divider(
                      height: 1,
                      thickness: 0.75,
                      color: palette.hairlineBorder,
                    ),
                  ),
                if (downloads.isNotEmpty) ...<Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.download_for_offline_rounded,
                        size: 15,
                        color: palette.accent,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Downloads → ~/Downloads',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: palette.textPrimary,
                          ),
                        ),
                      ),
                      if (hasFinishedDownloads)
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            key: const Key('hud_clear_downloads_button'),
                            onTap: controller.clearFinishedDownloads,
                            child: Text(
                              'Clear Finished',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                color: palette.accent,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 210),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          for (var i = 0; i < downloads.length; i++) ...<Widget>[
                            if (i > 0) const SizedBox(height: 8),
                            _DownloadJobRow(
                              job: downloads[i],
                              palette: palette,
                              onCancel: () => unawaited(
                                controller.cancelDownload(downloads[i].id),
                              ),
                              onRetry: () => unawaited(
                                controller.retryDownload(downloads[i]),
                              ),
                              onReveal: () => unawaited(
                                controller.revealDownloadInFinder(downloads[i]),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SyncHudSection extends StatelessWidget {
  const _SyncHudSection({
    required this.status,
    required this.palette,
    required this.onRetry,
    required this.onReconnectOauth,
    required this.onDismiss,
  });

  final SyncStatus status;
  final DriveGlassPalette palette;
  final VoidCallback onRetry;
  final VoidCallback onReconnectOauth;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final isError = status.phase == SyncPhase.error;
    final isOauthExpired =
        isError && status.errorKind == SyncErrorKind.oauthExpired;
    final isDone = !status.running && status.phase == SyncPhase.done;
    final color = isError
        ? palette.statusRed
        : (isDone ? palette.statusGreen : palette.accent);

    final headline = status.running
        ? (status.phase == SyncPhase.listing
            ? 'Scanning Google Drive…'
            : 'Syncing Thumbnails')
        : (isOauthExpired
            ? 'Google Drive Session Expired'
            : (isError ? 'Sync Failed' : 'Library Up to Date'));

    final message = status.error?.isNotEmpty == true
        ? status.error!
        : (status.message.isNotEmpty ? status.message : headline);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            if (status.running)
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.accent,
                ),
              )
            else
              Icon(
                isError
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_rounded,
                size: 16,
                color: color,
              ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                headline,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
            ),
            if (status.running && status.totalToFetch > 0)
              Text(
                '${formatIntWithCommas(status.fetched + status.failed)} / ${formatIntWithCommas(status.totalToFetch)}',
                style: DriveGlassTheme.tabularStyle.copyWith(
                  fontSize: 11,
                  color: palette.textSecondary,
                ),
              ),
            if (!status.running) ...<Widget>[
              if (isOauthExpired)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: onReconnectOauth,
                      child: Text(
                        'Reconnect',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: palette.accent,
                        ),
                      ),
                    ),
                  ),
                )
              else if (isError)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: onRetry,
                      child: Text(
                        'Retry',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: palette.accent,
                        ),
                      ),
                    ),
                  ),
                ),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const Key('hud_dismiss_sync_button'),
                  onTap: onDismiss,
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: palette.textTertiary,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 5),
        Text(
          message,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            color: palette.textSecondary,
          ),
        ),
        if (status.running) ...<Widget>[
          const SizedBox(height: 7),
          _SheenProgressBar(
            progress: status.totalToFetch > 0 ? status.progress : null,
            color: palette.accent,
            trackColor: palette.controlHoverSurface,
          ),
        ],
      ],
    );
  }
}

class _DownloadJobRow extends StatelessWidget {
  const _DownloadJobRow({
    required this.job,
    required this.palette,
    required this.onCancel,
    required this.onRetry,
    required this.onReveal,
  });

  final DownloadJob job;
  final DriveGlassPalette palette;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final VoidCallback onReveal;

  @override
  Widget build(BuildContext context) {
    final isDownloading = job.state == DownloadState.downloading;
    final isDone = job.state == DownloadState.done;
    final isError = job.state == DownloadState.error;
    final isRetryable =
        job.state == DownloadState.error || job.state == DownloadState.cancelled;
    final eta = formatEta(job.etaSeconds);
    final pct = job.progress != null ? '${(job.progress! * 100).round()}%' : '';

    final subtitle = switch (job.state) {
      DownloadState.downloading => <String>[
          if (job.totalBytes > 0)
            '${formatBytes(job.bytesTransferred)} / ${formatBytes(job.totalBytes)}'
          else if (job.bytesTransferred > 0)
            formatBytes(job.bytesTransferred),
          if (job.speedBytesPerSec > 0) formatSpeed(job.speedBytesPerSec),
          if (eta.isNotEmpty) 'ETA $eta',
        ].join(' · '),
      DownloadState.done => 'Saved to ~/Downloads',
      DownloadState.cancelled => 'Cancelled',
      DownloadState.error => job.error ?? 'Download failed',
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.hairlineBorder, width: 0.65),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  job.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (isDownloading && pct.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    pct,
                    style: DriveGlassTheme.tabularStyle.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: palette.accent,
                    ),
                  ),
                ),
              if (isDownloading)
                Tooltip(
                  message: 'Cancel download',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: Key('hud_cancel_download_${job.id}'),
                      onTap: onCancel,
                      child: Icon(
                        Icons.cancel_rounded,
                        size: 16,
                        color: palette.textTertiary,
                      ),
                    ),
                  ),
                )
              else if (isDone)
                Tooltip(
                  message: 'Reveal in Finder',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      onTap: onReveal,
                      child: Icon(
                        Icons.check_circle_rounded,
                        size: 16,
                        color: palette.statusGreen,
                      ),
                    ),
                  ),
                )
              else if (isRetryable) ...<Widget>[
                Tooltip(
                  message: 'Retry download',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: Key('hud_retry_download_${job.id}'),
                      onTap: onRetry,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: palette.accentSoft,
                          borderRadius: BorderRadius.circular(GlassRadii.pill),
                          border: Border.all(
                            color: palette.accentBorder,
                            width: 0.7,
                          ),
                        ),
                        child: Text(
                          'Retry',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  isError ? Icons.error_rounded : Icons.remove_circle_rounded,
                  size: 15,
                  color: isError ? palette.statusRed : palette.textTertiary,
                ),
              ],
            ],
          ),
          if (isDownloading) ...<Widget>[
            const SizedBox(height: 5),
            _SheenProgressBar(
              progress: job.progress,
              color: palette.accent,
              trackColor: palette.controlHoverSurface,
              height: 4,
            ),
          ],
          if (subtitle.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontSize: 10.5,
                color: isError ? palette.statusRed : palette.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Smooth animated progress bar with a moving translucent sheen during active
/// downloads or incremental thumbnail sync.
class _SheenProgressBar extends StatefulWidget {
  const _SheenProgressBar({
    required this.progress,
    required this.color,
    required this.trackColor,
    this.height = 4.5,
  });

  final double? progress;
  final Color color;
  final Color trackColor;
  final double height;

  @override
  State<_SheenProgressBar> createState() => _SheenProgressBarState();
}

class _SheenProgressBarState extends State<_SheenProgressBar>
    with SingleTickerProviderStateMixin {
  AnimationController? _sheenController;

  @override
  void initState() {
    super.initState();
    if (isAmbientMotionEnabled) {
      _sheenController = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1450),
      );
      unawaited(_sheenController!.repeat());
    }
  }

  @override
  void dispose() {
    _sheenController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final progress = widget.progress;
    final controller = _sheenController;

    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: SizedBox(
        height: widget.height,
        child: DecoratedBox(
          decoration: BoxDecoration(color: widget.trackColor),
          child: progress == null
              ? LinearProgressIndicator(
                  minHeight: widget.height,
                  backgroundColor: Colors.transparent,
                  valueColor: AlwaysStoppedAnimation<Color>(widget.color),
                )
              : TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: progress.clamp(0.0, 1.0)),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  builder: (context, value, _) {
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: value,
                        heightFactor: 1.0,
                        child: controller == null
                            ? ColoredBox(color: widget.color)
                            : AnimatedBuilder(
                                animation: controller,
                                builder: (context, _) {
                                  final x = -1.2 + (controller.value * 2.4);
                                  return DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: widget.color,
                                      gradient: LinearGradient(
                                        begin: Alignment(x - 0.45, 0),
                                        end: Alignment(x + 0.45, 0),
                                        colors: <Color>[
                                          widget.color,
                                          Color.lerp(
                                            widget.color,
                                            Colors.white,
                                            0.42,
                                          )!,
                                          widget.color,
                                        ],
                                        stops: const <double>[0.0, 0.5, 1.0],
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}
