import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../core/tasks/task_models.dart';
import '../../data/transfer_runner.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';
import 'task_panel.dart';

export 'glass_controls.dart' show SheenProgressBar;

/// Corner radius of a row card inside the HUD, concentric with its surface.
final double _hudRowRadius = GlassRadii.inner(
  GlassRadii.hud,
  GlassSpace.smPlus,
);

/// Most task rows the compact view lists; the rest live in the task panel.
const int hudMaxRows = 3;

/// Floating bottom-right Liquid Glass HUD pill (`GlassVariant.hud`).
///
/// Compact task view: live [SyncStatus] progress (auto-dismissed on
/// completion), a count header with one aggregate progress strip (when it adds to the job strips), and at most
/// [hudMaxRows] rows for running downloads and ones that need attention.
/// Background maintenance (thumbnails) alone never raises it; "All tasks"
/// opens the full task panel.
class FloatingHud extends StatefulWidget {
  const FloatingHud({
    super.key,
    required this.controller,
    required this.hostBridge,
    required this.onOpenTaskPanel,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final VoidCallback onOpenTaskPanel;

  @override
  State<FloatingHud> createState() => _FloatingHudState();
}

class _FloatingHudState extends State<FloatingHud> {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller.taskCentre,
    builder: (context, _) => _buildHud(context),
  );

  Widget _buildHud(BuildContext context) {
    final controller = widget.controller;
    final reduced = MotionScope.isReduced(context);
    final live = controller.taskCentre.live;
    final byFile = <String, TaskRecord>{
      for (final t in live)
        if (GalleryController.isTransferTask(t))
          GalleryController.transferKey(t): t,
    };
    final jobs = controller.downloads;
    final attention = <DownloadJob>[
      for (final j in jobs)
        if (j.state == DownloadState.error ||
            j.state == DownloadState.cancelled)
          j,
    ];
    final running = <DownloadJob>[
      for (final j in jobs)
        if (j.state == DownloadState.downloading &&
            (byFile[j.id]?.state ?? TaskState.running) == TaskState.running)
          j,
    ];
    final rows = <DownloadJob>[...attention, ...running].take(hudMaxRows);
    final active = byFile.values
        .where(
          (t) =>
              t.state == TaskState.running ||
              t.state == TaskState.queued ||
              t.state == TaskState.retrying,
        )
        .toList();
    bool hidden(DownloadJob j) {
      final t = byFile[j.id];
      return t != null && controller.isHudDismissed(t);
    }

    // What Clear removes: cancelled, failed or interrupted rows. A row the
    // user paused stays until they resume or cancel it.
    final clearable = attention.where((j) {
      final t = byFile[j.id];
      return t == null ||
          t.state == TaskState.failed ||
          (t.state == TaskState.paused && t.error != null);
    });
    // Closed transfers keep running; new work or a failure brings it back.
    final visible =
        controller.showSyncInHud ||
        attention.any((j) => !hidden(j)) ||
        active.any((t) => !controller.isHudDismissed(t));

    return AnimatedSwitcher(
      duration: reduced ? Duration.zero : GlassMotion.surface,
      reverseDuration: reduced ? Duration.zero : GlassMotion.base,
      transitionBuilder: (child, animation) {
        if (reduced) return child;
        final opacity = CurvedAnimation(
          parent: animation,
          curve: GlassMotion.surfaceFade,
          reverseCurve: GlassMotion.exit,
        );
        final slide =
            Tween<Offset>(
              begin: const Offset(0, GlassMotion.hudSlideOffset),
              end: Offset.zero,
            ).animate(
              CurvedAnimation(
                parent: animation,
                curve: GlassMotion.spring,
                reverseCurve: GlassMotion.exit,
              ),
            );
        final scale = Tween<double>(begin: GlassMotion.enterScale, end: 1.0)
            .animate(
              CurvedAnimation(
                parent: animation,
                curve: GlassMotion.spring,
                reverseCurve: GlassMotion.exit,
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
              hostBridge: widget.hostBridge,
              rows: rows.toList(),
              byFile: byFile,
              live: live,
              active: active,
              canClear: clearable.isNotEmpty,
              onClear: controller.clearFinishedTasks,
              onClose: controller.dismissHud,
              onOpenTaskPanel: widget.onOpenTaskPanel,
            )
          : const SizedBox.shrink(key: ValueKey<String>('floating_hud_hidden')),
    );
  }
}

class _FloatingHudCard extends StatelessWidget {
  const _FloatingHudCard({
    super.key,
    required this.controller,
    required this.hostBridge,
    required this.rows,
    required this.byFile,
    required this.live,
    required this.active,
    required this.canClear,
    required this.onClear,
    required this.onClose,
    required this.onOpenTaskPanel,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final List<DownloadJob> rows;
  final Map<String, TaskRecord> byFile;
  final List<TaskRecord> live;
  final List<TaskRecord> active;

  /// Something finished or failed is listed: Clear removes all of it.
  final bool canClear;
  final VoidCallback onClear;
  final VoidCallback onClose;
  final VoidCallback onOpenTaskPanel;

  /// Bytes over bytes of every running or queued download, or null while no
  /// size is known.
  double? _aggregateProgress() {
    var done = 0.0;
    var total = 0.0;
    for (final t in active) {
      final size = ((t.args['size'] as int?) ?? 0).toDouble();
      final pr = controller.progressOf(t);
      total += (pr?.total ?? size).toDouble();
      done += pr?.bytes.toDouble() ?? (t.progress ?? 0) * size;
    }
    return total > 0 ? done / total : null;
  }

  String _header() {
    final running = active.where((t) => t.state == TaskState.running);
    final downloading = running.where((t) => t.kind == TransferRunner.kindName);
    final uploading = running.where((t) => t.kind == TransferRunner.uploadKind);
    final queued = live.where(
      (t) =>
          !isThumbnailTask(t) &&
          (t.state == TaskState.queued || t.state == TaskState.retrying),
    );
    final thumbs = live.where(
      (t) =>
          isThumbnailTask(t) &&
          (t.state == TaskState.queued ||
              t.state == TaskState.running ||
              t.state == TaskState.retrying),
    );
    final parts = <String>[
      if (uploading.isNotEmpty) '${uploading.length} uploading',
      if (downloading.isNotEmpty) '${downloading.length} downloading',
      if (queued.isNotEmpty) '${queued.length} queued',
      if (thumbs.isNotEmpty) '${thumbs.length} thumbnails',
    ];
    return parts.isEmpty ? 'Transfers' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final showSync = controller.showSyncInHud;
    final showTasks = rows.isNotEmpty || active.isNotEmpty;
    final aggregate = active.isEmpty ? null : _aggregateProgress();
    // One download already shows its own strip; an overall one would only
    // repeat it.
    final soleJobShown =
        active.length == 1 &&
        rows.any(
          (j) =>
              j.state == DownloadState.downloading &&
              byFile[j.id]?.id == active.single.id,
        );
    final showAggregate = active.isNotEmpty && !soleJobShown;
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (canClear)
          GlassPill(
            key: const Key('hud_clear_downloads_button'),
            chip: true,
            borderless: true,
            action: true,
            label: 'Clear',
            tint: palette.accentText,
            onTap: onClear,
          ),
        const SizedBox(width: GlassSpace.xs),
        GlassPill(
          key: const Key('hud_open_task_panel'),
          chip: true,
          action: true,
          label: 'All tasks',
          onTap: onOpenTaskPanel,
        ),
        const SizedBox(width: GlassSpace.xs),
        GlassPill(
          key: const Key('hud_close_button'),
          icon: Icons.close_rounded,
          chip: true,
          borderless: true,
          action: true,
          tooltip: 'Close and clear finished',
          onTap: onClose,
        ),
      ],
    );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Activity',
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: GlassControl.hudMaxWidth),
        child: GlassSurface(
          key: const Key('floating_hud_surface'),
          hostBridge: hostBridge,
          variant: GlassVariant.hud,
          elevated: true,
          child: Padding(
            padding: const EdgeInsets.all(GlassSpace.md),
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
                if (showSync && showTasks)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: GlassSpace.smPlus,
                    ),
                    child: Divider(
                      height: 1,
                      thickness: GlassControl.hairline,
                      color: palette.hairlineBorder,
                    ),
                  ),
                if (showTasks) ...<Widget>[
                  Row(
                    children: <Widget>[
                      ExcludeSemantics(
                        child: Icon(
                          Icons.download_for_offline_rounded,
                          size: GlassControl.iconBody,
                          color: palette.accentText,
                        ),
                      ),
                      const SizedBox(width: GlassSpace.xsPlus),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            _header(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GlassText.captionStrong(
                              color: palette.textPrimary,
                              tabular: true,
                            ),
                          ),
                        ),
                      ),
                      actions,
                    ],
                  ),
                  if (showAggregate) ...<Widget>[
                    const SizedBox(height: GlassSpace.sm),
                    // Not live: each job announces itself.
                    GlassProgressStrip(
                      key: const Key('hud_aggregate_progress'),
                      visible: true,
                      label: 'Overall progress',
                      progress: aggregate,
                      icon: Icons.downloading_rounded,
                      liveMessage: '',
                      radius: _hudRowRadius,
                    ),
                  ],
                  for (final job in rows) ...<Widget>[
                    const SizedBox(height: GlassSpace.sm),
                    _DownloadJobRow(
                      job: job,
                      task: byFile[job.id],
                      palette: palette,
                      onCancel: () =>
                          unawaited(controller.cancelDownload(job.id)),
                      onRetry: () => unawaited(controller.retryDownload(job)),
                      onResume: () {
                        final t = byFile[job.id];
                        if (t != null) controller.taskCentre.resume(t.id);
                      },
                    ),
                  ],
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
        : (isDone ? palette.statusGreen : palette.accentText);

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

    final messageText = ExcludeSemantics(
      child: Text(
        message,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: GlassText.caption(color: palette.textSecondary),
      ),
    );

    if (status.running) {
      // The strip is the live region and carries the determinate bar.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          GlassProgressStrip(
            key: const Key('hud_sync_progress'),
            visible: true,
            label: headline,
            detail: status.totalToFetch > 0
                ? '${formatIntWithCommas(status.fetched + status.failed)} / ${formatIntWithCommas(status.totalToFetch)}'
                : null,
            progress: status.totalToFetch > 0 ? status.progress : null,
            radius: _hudRowRadius,
          ),
          const SizedBox(height: GlassSpace.xsPlus),
          messageText,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            ExcludeSemantics(
              child: Icon(
                isError
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_rounded,
                size: GlassControl.iconLarge,
                color: color,
              ),
            ),
            const SizedBox(width: GlassSpace.sm),
            Expanded(
              // The sync line: one live node reads the outcome and its detail.
              child: Semantics(
                key: const Key('hud_sync_line'),
                liveRegion: true,
                label: message == headline ? headline : '$headline. $message',
                excludeSemantics: true,
                child: Text(
                  headline,
                  style: GlassText.calloutStrong(color: palette.textPrimary),
                ),
              ),
            ),
            if (isOauthExpired)
              Padding(
                padding: const EdgeInsets.only(right: GlassSpace.xs),
                child: GlassPill(
                  chip: true,
                  borderless: true,
                  action: true,
                  label: 'Reconnect',
                  tint: palette.accentText,
                  onTap: onReconnectOauth,
                ),
              )
            else if (isError)
              Padding(
                padding: const EdgeInsets.only(right: GlassSpace.xs),
                child: GlassPill(
                  chip: true,
                  borderless: true,
                  action: true,
                  label: 'Retry',
                  tint: palette.accentText,
                  onTap: onRetry,
                ),
              ),
            GlassPill(
              key: const Key('hud_dismiss_sync_button'),
              icon: Icons.close_rounded,
              chip: true,
              borderless: true,
              action: true,
              tooltip: 'Dismiss',
              onTap: onDismiss,
            ),
          ],
        ),
        const SizedBox(height: GlassSpace.xsPlus),
        messageText,
      ],
    );
  }
}

class _DownloadJobRow extends StatelessWidget {
  const _DownloadJobRow({
    required this.job,
    required this.task,
    required this.palette,
    required this.onCancel,
    required this.onRetry,
    required this.onResume,
  });

  final DownloadJob job;
  final TaskRecord? task;
  final DriveGlassPalette palette;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final isDownloading = job.state == DownloadState.downloading;
    final isError = job.state == DownloadState.error;
    final isPaused = task?.state == TaskState.paused;
    final eta = formatEta(job.etaSeconds);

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

    final subtitleText = subtitle.isEmpty
        ? null
        : Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GlassText.caption(
              color: isError ? palette.statusRed : palette.textSecondary,
              tabular: true,
            ),
          );

    final cancel = GlassPill(
      key: Key('hud_cancel_download_${job.id}'),
      icon: Icons.cancel_rounded,
      chip: true,
      borderless: true,
      action: true,
      tooltip: 'Cancel download',
      onTap: onCancel,
    );

    if (isDownloading) {
      // Name, percentage and bar on the shared strip; bytes, speed and ETA
      // stay on their own line so the strip's detail never squeezes the name.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          GlassProgressStrip(
            key: Key('hud_job_progress_${job.id}'),
            visible: true,
            label: job.name,
            progress: job.progress,
            icon: Icons.downloading_rounded,
            trailing: cancel,
            liveMessage: 'Downloading ${job.name}',
            radius: _hudRowRadius,
          ),
          if (subtitleText != null) ...<Widget>[
            const SizedBox(height: GlassSpace.xs),
            // Bytes, speed and ETA stay readable but never live: they tick.
            Semantics(
              label: '${job.name}: $subtitle',
              excludeSemantics: true,
              child: subtitleText,
            ),
          ],
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.smPlus,
        vertical: GlassSpace.sm,
      ),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(_hudRowRadius),
        border: Border.all(
          color: palette.hairlineBorder,
          width: GlassControl.hairline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (isError) ...<Widget>[
                ExcludeSemantics(
                  child: Icon(
                    Icons.error_outline_rounded,
                    size: GlassControl.iconSmall,
                    color: palette.statusRed,
                  ),
                ),
                const SizedBox(width: GlassSpace.xs),
              ],
              Expanded(
                child: Text(
                  job.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.callout(
                    color: palette.textPrimary,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: GlassSpace.sm),
              GlassPill(
                key: isPaused
                    ? Key('hud_resume_download_${job.id}')
                    : Key('hud_retry_download_${job.id}'),
                chip: true,
                action: true,
                label: isPaused ? 'Resume' : 'Retry',
                onTap: isPaused ? onResume : onRetry,
              ),
              if (isError) ...<Widget>[
                const SizedBox(width: GlassSpace.xs),
                cancel,
              ],
            ],
          ),
          if (subtitleText != null) ...<Widget>[
            const SizedBox(height: GlassSpace.xs),
            // A failure is announced as it lands; other states are static.
            isError
                ? Semantics(
                    liveRegion: true,
                    label: '${job.name}: $subtitle',
                    excludeSemantics: true,
                    child: subtitleText,
                  )
                : subtitleText,
          ],
        ],
      ),
    );
  }
}
