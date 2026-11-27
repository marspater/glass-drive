import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../core/tasks/task_models.dart';
import '../../data/task_centre.dart';
import '../../data/transfer_runner.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'floating_hud.dart';
import 'glass_controls.dart';

/// Thumbnail work is shown as one aggregated row, never one row per file.
bool isThumbnailTask(TaskRecord t) => t.key.startsWith('thumb:');

const int _historyRows = 100;

bool _isActive(TaskRecord t) =>
    t.state == TaskState.running ||
    t.state == TaskState.queued ||
    t.state == TaskState.retrying;

/// Paused with a reason (interrupted at quit) needs the user; paused without
/// one was paused on purpose and just waits in the queue.
bool _needsAttention(TaskRecord t) =>
    t.state == TaskState.failed ||
    (t.state == TaskState.paused && t.error != null);

String _titleOf(TaskRecord t) => switch (t.args['name']) {
  final String name => name,
  _ => t.key,
};

/// Full task list: Running, Queued, Needs attention and History.
class TaskPanel extends StatefulWidget {
  const TaskPanel({
    super.key,
    required this.controller,
    required this.hostBridge,
    required this.onClose,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final VoidCallback onClose;

  @override
  State<TaskPanel> createState() => _TaskPanelState();
}

class _TaskPanelState extends State<TaskPanel> {
  List<TaskRecord> _history = const <TaskRecord>[];
  String _signature = '';

  TaskCentre get _centre => widget.controller.taskCentre;

  @override
  void initState() {
    super.initState();
    _centre.addListener(_onCentreChanged);
    unawaited(_loadHistory());
  }

  @override
  void dispose() {
    _centre.removeListener(_onCentreChanged);
    super.dispose();
  }

  String _liveSignature() =>
      _centre.live.map((t) => '${t.id}:${t.state.index}').join(',');

  // Progress ticks notify too; only reload history when a task changed state.
  void _onCentreChanged() {
    if (_liveSignature() != _signature) unawaited(_loadHistory());
  }

  Future<void> _loadHistory() async {
    _signature = _liveSignature();
    final rows = await _centre.history();
    if (mounted) setState(() => _history = rows);
  }

  void _clearHistory() {
    _centre.clearHistory();
    unawaited(_loadHistory());
  }

  /// Where a finished download landed.
  String _downloadPath(TaskRecord t) => p.join(
    t.args['dir']! as String,
    (t.resume['dst'] as String?) ?? t.args['name']! as String,
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _centre,
    builder: (context, _) => _buildPanel(context),
  );

  Widget _buildPanel(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final live = _centre.live;
    final thumbs = live.where(isThumbnailTask).toList();
    final others = live.where((t) => !isThumbnailTask(t)).toList();
    final running = others.where((t) => t.state == TaskState.running).toList();
    final queued = others
        .where(
          (t) =>
              t.state == TaskState.queued ||
              t.state == TaskState.retrying ||
              (t.state == TaskState.paused && t.error == null),
        )
        .toList();
    final attention = others.where(_needsAttention).toList();
    final thumbsActive = thumbs.where(_isActive).toList();
    final thumbsRunning = thumbsActive.any((t) => t.state == TaskState.running);
    final thumbsFailed = thumbs
        .where((t) => t.state == TaskState.failed)
        .toList();
    final liveIds = live.map((t) => t.id).toSet();
    // A failed persistent task is in both live and history; list it once.
    final history = _history
        .where((t) => !liveIds.contains(t.id))
        .take(_historyRows)
        .toList();
    final empty =
        running.isEmpty &&
        queued.isEmpty &&
        attention.isEmpty &&
        thumbsActive.isEmpty &&
        thumbsFailed.isEmpty &&
        history.isEmpty;

    final thumbRow = thumbsActive.isEmpty
        ? null
        : _TaskRow(
            key: const Key('task_thumbnails_row'),
            title: 'Thumbnails',
            subtitle: '${thumbsActive.length} remaining',
            icon: Icons.photo_library_rounded,
            palette: palette,
          );

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560),
      child: GlassSurface(
        key: const Key('task_panel'),
        hostBridge: widget.hostBridge,
        variant: GlassVariant.popover,
        elevated: true,
        child: Padding(
          padding: const EdgeInsets.all(GlassSpace.lgPlus),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      'Tasks',
                      style: TextStyle(
                        fontFamily: DriveGlassTheme.displayFont,
                        fontSize: GlassType.title,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  GlassPressable(
                    key: const Key('task_panel_close'),
                    tooltip: 'Close',
                    onTap: widget.onClose,
                    builder: (context, _, _) => Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: palette.textTertiary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: GlassSpace.md),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (empty)
                        Padding(
                          padding: const EdgeInsets.all(GlassSpace.xl),
                          child: Center(
                            child: Text(
                              'No tasks',
                              key: const Key('task_panel_empty'),
                              style: TextStyle(
                                fontSize: GlassType.body,
                                color: palette.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      if (running.isNotEmpty || thumbsRunning)
                        _Section(
                          key: const Key('task_section_running'),
                          title: 'Running',
                          count: running.length + (thumbsRunning ? 1 : 0),
                          palette: palette,
                          children: <Widget>[
                            for (final t in running) _taskRow(t, palette),
                            if (thumbsRunning) ?thumbRow,
                          ],
                        ),
                      if (queued.isNotEmpty ||
                          (thumbsActive.isNotEmpty && !thumbsRunning))
                        _Section(
                          key: const Key('task_section_queued'),
                          title: 'Queued',
                          count:
                              queued.length +
                              (thumbsActive.isNotEmpty && !thumbsRunning
                                  ? 1
                                  : 0),
                          palette: palette,
                          trailing: GlassPill(
                            key: _centre.queuePaused
                                ? const Key('task_panel_resume_all')
                                : const Key('task_panel_pause_all'),
                            chip: true,
                            label: _centre.queuePaused
                                ? 'Resume all'
                                : 'Pause all',
                            onTap: _centre.queuePaused
                                ? _centre.resumeQueue
                                : _centre.pauseQueue,
                          ),
                          children: <Widget>[
                            for (final t in queued) _taskRow(t, palette),
                            if (!thumbsRunning) ?thumbRow,
                          ],
                        ),
                      if (attention.isNotEmpty || thumbsFailed.isNotEmpty)
                        _Section(
                          key: const Key('task_section_attention'),
                          title: 'Needs attention',
                          count:
                              attention.length +
                              (thumbsFailed.isNotEmpty ? 1 : 0),
                          palette: palette,
                          children: <Widget>[
                            for (final t in attention) _taskRow(t, palette),
                            if (thumbsFailed.isNotEmpty)
                              _TaskRow(
                                key: const Key('task_thumbnails_failed_row'),
                                title: 'Thumbnails',
                                subtitle: '${thumbsFailed.length} failed',
                                icon: Icons.error_rounded,
                                iconColor: palette.statusRed,
                                palette: palette,
                                actions: <Widget>[
                                  GlassPill(
                                    key: const Key('task_thumbnails_retry'),
                                    chip: true,
                                    label: 'Retry',
                                    onTap: () => thumbsFailed
                                        .map((t) => t.id)
                                        .forEach(_centre.retry),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      if (history.isNotEmpty)
                        _Section(
                          key: const Key('task_section_history'),
                          title: 'History',
                          count: history.length,
                          palette: palette,
                          trailing: GlassPill(
                            key: const Key('task_panel_clear_history'),
                            chip: true,
                            label: 'Clear',
                            onTap: _clearHistory,
                          ),
                          children: <Widget>[
                            for (final t in history)
                              _TaskRow(
                                key: Key('task_history_${t.id}'),
                                title: _titleOf(t),
                                subtitle: switch (t.state) {
                                  TaskState.done => 'Done',
                                  TaskState.cancelled => 'Cancelled',
                                  _ => t.error ?? 'Failed',
                                },
                                icon: switch (t.state) {
                                  TaskState.done => Icons.check_circle_rounded,
                                  TaskState.cancelled =>
                                    Icons.remove_circle_rounded,
                                  _ => Icons.error_rounded,
                                },
                                iconColor: switch (t.state) {
                                  TaskState.done => palette.statusGreen,
                                  TaskState.failed => palette.statusRed,
                                  _ => palette.textTertiary,
                                },
                                palette: palette,
                                actions: <Widget>[
                                  if (t.state == TaskState.done &&
                                      t.kind == TransferRunner.kindName)
                                    GlassPill(
                                      key: Key('task_reveal_${t.id}'),
                                      chip: true,
                                      label: 'Show in Finder',
                                      onTap: () => unawaited(
                                        widget.hostBridge.revealInFinder(
                                          _downloadPath(t),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _taskRow(TaskRecord t, DriveGlassPalette palette) {
    final pr = widget.controller.progressOf(t);
    final isRunning = t.state == TaskState.running;
    final isPaused = t.state == TaskState.paused;
    final attention = _needsAttention(t);
    final subtitle = <String>[
      if (isRunning && pr != null && pr.total > 0)
        '${formatBytes(pr.bytes)} / ${formatBytes(pr.total)}'
      else if (isRunning)
        'Running'
      else if (attention)
        t.error ?? 'Failed'
      else if (isPaused)
        'Paused'
      else if (t.state == TaskState.retrying)
        'Retrying'
      else
        'Queued',
      if (isRunning && (pr?.speed ?? 0) > 0) formatSpeed(pr!.speed),
    ].join(' · ');
    final fraction = pr != null && pr.total > 0
        ? pr.bytes / pr.total
        : t.progress;

    return _TaskRow(
      key: Key('task_row_${t.id}'),
      title: _titleOf(t),
      subtitle: subtitle,
      icon: switch (t.kind) {
        TransferRunner.kindName => Icons.download_rounded,
        TransferRunner.uploadKind => Icons.upload_rounded,
        _ => Icons.sync_rounded,
      },
      iconColor: attention ? palette.statusRed : null,
      palette: palette,
      progress: isRunning ? (fraction ?? 0) : null,
      showProgress: isRunning,
      actions: <Widget>[
        if (attention)
          GlassPill(
            key: Key(isPaused ? 'task_resume_${t.id}' : 'task_retry_${t.id}'),
            chip: true,
            label: isPaused ? 'Resume' : 'Retry',
            onTap: () => isPaused ? _centre.resume(t.id) : _centre.retry(t.id),
          )
        else if (isPaused)
          _IconAction(
            key: Key('task_resume_${t.id}'),
            icon: Icons.play_arrow_rounded,
            tooltip: 'Resume',
            palette: palette,
            onTap: () => _centre.resume(t.id),
          )
        else if (t.state == TaskState.queued || t.state == TaskState.retrying)
          _IconAction(
            key: Key('task_pause_${t.id}'),
            icon: Icons.pause_rounded,
            tooltip: 'Pause',
            palette: palette,
            onTap: () => _centre.pause(t.id),
          ),
        _IconAction(
          key: Key('task_cancel_${t.id}'),
          icon: Icons.cancel_rounded,
          tooltip: 'Cancel',
          palette: palette,
          onTap: () => _centre.cancel(t.id),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    super.key,
    required this.title,
    required this.count,
    required this.palette,
    required this.children,
    this.trailing,
  });

  final String title;
  final int count;
  final DriveGlassPalette palette;
  final List<Widget> children;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: GlassSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '${title.toUpperCase()} · $count',
                style: TextStyle(
                  fontSize: GlassType.caption,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.7,
                  color: palette.textTertiary,
                ),
              ),
              const Spacer(),
              ?trailing,
            ],
          ),
          for (final c in children) ...<Widget>[
            const SizedBox(height: GlassSpace.sm),
            c,
          ],
        ],
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.palette,
    this.iconColor,
    this.actions = const <Widget>[],
    this.progress,
    this.showProgress = false,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color? iconColor;
  final DriveGlassPalette palette;
  final List<Widget> actions;
  final double? progress;
  final bool showProgress;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.smPlus,
        vertical: GlassSpace.sm,
      ),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.control),
        border: Border.all(color: palette.hairlineBorder, width: 0.65),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 15, color: iconColor ?? palette.accent),
              const SizedBox(width: GlassSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: GlassType.callout,
                        fontWeight: FontWeight.w500,
                        color: palette.textPrimary,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontSize: GlassType.caption,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              for (final a in actions) ...<Widget>[
                const SizedBox(width: GlassSpace.sm),
                a,
              ],
            ],
          ),
          if (showProgress) ...<Widget>[
            const SizedBox(height: GlassSpace.xsPlus),
            SheenProgressBar(
              progress: progress,
              color: palette.accent,
              trackColor: palette.controlHoverSurface,
              height: 4,
            ),
          ],
        ],
      ),
    );
  }
}

class _IconAction extends StatelessWidget {
  const _IconAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GlassPressable(
      tooltip: tooltip,
      onTap: onTap,
      builder: (context, _, _) =>
          Icon(icon, size: 16, color: palette.textTertiary),
    );
  }
}
