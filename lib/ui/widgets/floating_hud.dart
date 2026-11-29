import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../core/tasks/task_models.dart';
import '../../data/transfer_runner.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'task_panel.dart';
import '../utils/formatters.dart';

/// Most task rows the compact view lists; the rest live in the task panel.
const int hudMaxRows = 3;

/// Floating bottom-right Liquid Glass HUD pill (`GlassVariant.hud`).
///
/// Compact task view: live [SyncStatus] progress (auto-dismissed on
/// completion), a count header with one aggregate progress bar, and at most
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
  /// Cancelled rows the user cleared from the HUD. UI-only: it never touches
  /// the task centre, so paused downloads are never cancelled by Clear.
  final Set<String> _cleared = <String>{};

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller.taskCentre,
    builder: (context, _) => _buildHud(),
  );

  Widget _buildHud() {
    final controller = widget.controller;
    final live = controller.taskCentre.live;
    final byFile = <String, TaskRecord>{
      for (final t in live)
        if (GalleryController.isTransferTask(t))
          GalleryController.transferKey(t): t,
    };
    final jobs = controller.downloads;
    _cleared.retainAll(<String>{
      for (final j in jobs)
        if (j.state == DownloadState.cancelled) j.id,
    });

    final attention = <DownloadJob>[
      for (final j in jobs)
        if (j.state == DownloadState.error ||
            (j.state == DownloadState.cancelled && !_cleared.contains(j.id)))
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
    final visible =
        controller.showSyncInHud || rows.isNotEmpty || active.isNotEmpty;

    return AnimatedSwitcher(
      duration: GlassMotion.surface,
      reverseDuration: GlassMotion.base,
      transitionBuilder: (child, animation) {
        final opacity = CurvedAnimation(
          parent: animation,
          curve: GlassMotion.surfaceFade,
          reverseCurve: GlassMotion.exit,
        );
        final slide =
            Tween<Offset>(
              begin: const Offset(0, 0.22),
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
              clearable: attention
                  .where((j) => j.state == DownloadState.cancelled)
                  .map((j) => j.id)
                  .toList(),
              onClear: (ids) => setState(() => _cleared.addAll(ids)),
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
    required this.clearable,
    required this.onClear,
    required this.onOpenTaskPanel,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final List<DownloadJob> rows;
  final Map<String, TaskRecord> byFile;
  final List<TaskRecord> live;
  final List<TaskRecord> active;
  final List<String> clearable;
  final ValueChanged<List<String>> onClear;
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

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 384),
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
                    Icon(
                      Icons.download_for_offline_rounded,
                      size: 15,
                      color: palette.accent,
                    ),
                    const SizedBox(width: GlassSpace.xsPlus),
                    Expanded(
                      child: Text(
                        _header(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: GlassType.caption,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                    ),
                    if (clearable.isNotEmpty)
                      GlassPressable(
                        key: const Key('hud_clear_downloads_button'),
                        onTap: () => onClear(clearable),
                        builder: (context, _, _) => Text(
                          'Clear',
                          style: TextStyle(
                            fontSize: GlassType.caption,
                            fontWeight: FontWeight.w500,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    const SizedBox(width: GlassSpace.sm),
                    GlassPill(
                      key: const Key('hud_open_task_panel'),
                      chip: true,
                      label: 'All tasks',
                      onTap: onOpenTaskPanel,
                    ),
                  ],
                ),
                if (active.isNotEmpty) ...<Widget>[
                  const SizedBox(height: GlassSpace.sm),
                  SheenProgressBar(
                    progress: _aggregateProgress(),
                    color: palette.accent,
                    trackColor: palette.controlHoverSurface,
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
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(),
              )
            else
              Icon(
                isError
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_rounded,
                size: 16,
                color: color,
              ),
            const SizedBox(width: GlassSpace.sm),
            Expanded(
              child: Text(
                headline,
                style: TextStyle(
                  fontSize: GlassType.callout,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
            ),
            if (status.running && status.totalToFetch > 0)
              Text(
                '${formatIntWithCommas(status.fetched + status.failed)} / ${formatIntWithCommas(status.totalToFetch)}',
                style: DriveGlassTheme.tabularStyle.copyWith(
                  fontSize: GlassType.caption,
                  color: palette.textSecondary,
                ),
              ),
            if (!status.running) ...<Widget>[
              if (isOauthExpired)
                Padding(
                  padding: const EdgeInsets.only(right: GlassSpace.sm),
                  child: GlassPressable(
                    onTap: onReconnectOauth,
                    builder: (context, _, _) => Text(
                      'Reconnect',
                      style: TextStyle(
                        fontSize: GlassType.caption,
                        fontWeight: FontWeight.w600,
                        color: palette.accent,
                      ),
                    ),
                  ),
                )
              else if (isError)
                Padding(
                  padding: const EdgeInsets.only(right: GlassSpace.sm),
                  child: GlassPressable(
                    onTap: onRetry,
                    builder: (context, _, _) => Text(
                      'Retry',
                      style: TextStyle(
                        fontSize: GlassType.caption,
                        fontWeight: FontWeight.w600,
                        color: palette.accent,
                      ),
                    ),
                  ),
                ),
              GlassPill(
                key: const Key('hud_dismiss_sync_button'),
                icon: Icons.close_rounded,
                chip: true,
                borderless: true,
                tooltip: 'Dismiss',
                onTap: onDismiss,
              ),
            ],
          ],
        ),
        const SizedBox(height: GlassSpace.xsPlus),
        Text(
          message,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: GlassType.caption,
            color: palette.textSecondary,
          ),
        ),
        if (status.running) ...<Widget>[
          const SizedBox(height: GlassSpace.sm),
          SheenProgressBar(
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
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.smPlus,
        vertical: GlassSpace.sm,
      ),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.control),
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
              Expanded(
                child: Text(
                  job.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: GlassType.callout,
                    fontWeight: FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: GlassSpace.sm),
              if (isDownloading && pct.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: GlassSpace.xsPlus),
                  child: Text(
                    pct,
                    style: DriveGlassTheme.tabularStyle.copyWith(
                      fontSize: GlassType.caption,
                      fontWeight: FontWeight.w600,
                      color: palette.accent,
                    ),
                  ),
                ),
              if (!isDownloading)
                GlassPill(
                  key: isPaused
                      ? Key('hud_resume_download_${job.id}')
                      : Key('hud_retry_download_${job.id}'),
                  chip: true,
                  label: isPaused ? 'Resume' : 'Retry',
                  onTap: isPaused ? onResume : onRetry,
                ),
              if (isDownloading || isError) ...<Widget>[
                if (!isDownloading) const SizedBox(width: GlassSpace.xsPlus),
                Tooltip(
                  message: 'Cancel download',
                  child: GlassPressable(
                    key: Key('hud_cancel_download_${job.id}'),
                    onTap: onCancel,
                    builder: (context, _, _) => Icon(
                      Icons.cancel_rounded,
                      size: 16,
                      color: palette.textTertiary,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (isDownloading) ...<Widget>[
            const SizedBox(height: GlassSpace.xsPlus),
            SheenProgressBar(
              progress: job.progress,
              color: palette.accent,
              trackColor: palette.controlHoverSurface,
              height: 4,
            ),
          ],
          if (subtitle.isNotEmpty) ...<Widget>[
            const SizedBox(height: GlassSpace.xs),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontSize: GlassType.caption,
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
class SheenProgressBar extends StatefulWidget {
  const SheenProgressBar({
    super.key,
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
  State<SheenProgressBar> createState() => _SheenProgressBarState();
}

class _SheenProgressBarState extends State<SheenProgressBar>
    with SingleTickerProviderStateMixin {
  AnimationController? _sheenController;

  @override
  void initState() {
    super.initState();
    _syncSheen();
  }

  @override
  void didUpdateWidget(covariant SheenProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSheen();
  }

  /// The sheen ticks only while a determinate bar is still filling.
  void _syncSheen() {
    final p = widget.progress;
    final active = isAmbientMotionEnabled && p != null && p < 1;
    if (active) {
      _sheenController ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1450),
      );
      if (!_sheenController!.isAnimating) {
        unawaited(_sheenController!.repeat());
      }
    } else {
      _sheenController?.stop();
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
    final controller = (_sheenController?.isAnimating ?? false)
        ? _sheenController
        : null;

    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(GlassRadii.pill),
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
                    duration: GlassMotion.slow,
                    curve: GlassMotion.standard,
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
                                              GlassMedia.onMedia,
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
      ),
    );
  }
}
