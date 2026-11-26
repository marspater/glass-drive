import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';

/// Floating bottom-right Liquid Glass HUD pill (`GlassVariant.hud`).
///
/// Displays live incremental [SyncStatus] progress and active/recent
/// multi-stream [DownloadJob]s with speed (MB/s), ETA, and cancel controls.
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
    if (!controller.showHud) return const SizedBox.shrink();

    final palette = DriveGlassPalette.of(context);
    final borderRadius = BorderRadius.circular(GlassRadii.hud);
    final showSync = controller.showSyncInHud;
    final downloads = controller.downloads;
    final hasFinishedDownloads =
        downloads.any((d) => d.state != DownloadState.downloading);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380, minWidth: 280),
      child: hostBridge.buildGlassSurface(
        variant: GlassVariant.hud,
        borderRadius: borderRadius,
        child: DecoratedBox(
          key: const Key('floating_hud_surface'),
          decoration: glassChromeDecoration(
            palette: palette,
            borderRadius: borderRadius,
            elevated: true,
          ),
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
                    onRetry: () => controller.triggerSync(retryFailed: true),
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
                              onCancel: () =>
                                  controller.cancelDownload(downloads[i].id),
                              onReveal: () => controller
                                  .revealDownloadInFinder(downloads[i]),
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
    required this.onDismiss,
  });

  final SyncStatus status;
  final DriveGlassPalette palette;
  final VoidCallback onRetry;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final isError = status.phase == SyncPhase.error;
    final isDone = !status.running && status.phase == SyncPhase.done;
    final color = isError
        ? palette.statusRed
        : (isDone ? palette.statusGreen : palette.accent);

    final headline = status.running
        ? (status.phase == SyncPhase.listing
            ? 'Scanning Google Drive…'
            : 'Syncing Thumbnails')
        : (isError ? 'Sync Failed' : 'Library Up to Date');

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
              if (isError)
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
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              minHeight: 4,
              value: status.totalToFetch > 0 ? status.progress : null,
              backgroundColor: palette.controlHoverSurface,
              valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
            ),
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
    required this.onReveal,
  });

  final DownloadJob job;
  final DriveGlassPalette palette;
  final VoidCallback onCancel;
  final VoidCallback onReveal;

  @override
  Widget build(BuildContext context) {
    final isDownloading = job.state == DownloadState.downloading;
    final isDone = job.state == DownloadState.done;
    final isError = job.state == DownloadState.error;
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
        ].join(' • '),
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
              else
                Icon(
                  isError
                      ? Icons.error_rounded
                      : Icons.remove_circle_rounded,
                  size: 15,
                  color: isError ? palette.statusRed : palette.textTertiary,
                ),
            ],
          ),
          if (isDownloading) ...<Widget>[
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                minHeight: 3.5,
                value: job.progress,
                backgroundColor: palette.controlHoverSurface,
                valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
              ),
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
