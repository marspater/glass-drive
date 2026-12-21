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
import 'glass_controls.dart';
import '../../core/platform/glass_environment.dart';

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
  int _historyLoadSeq = 0;
  List<TaskRecord> _history = const <TaskRecord>[];
  String _signature = '';
  bool _isFixing = false;
  late bool _lastQueuePaused;
  late bool _lastOffline;
  String _statusAnnouncement = '';

  TaskCentre get _centre => widget.controller.taskCentre;

  @override
  void initState() {
    super.initState();
    _lastQueuePaused = _centre.queuePaused;
    _lastOffline = _centre.offline;
    _centre.addListener(_onCentreChanged);
    widget.controller.app.toasts.addListener(_onIssuesChanged);
    unawaited(_loadHistory());
  }

  @override
  void didUpdateWidget(covariant TaskPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.app.toasts.removeListener(_onIssuesChanged);
      oldWidget.controller.taskCentre.removeListener(_onCentreChanged);
      _lastQueuePaused = _centre.queuePaused;
      _lastOffline = _centre.offline;
      _centre.addListener(_onCentreChanged);
      widget.controller.app.toasts.addListener(_onIssuesChanged);
      unawaited(_loadHistory());
    }
  }

  @override
  void dispose() {
    widget.controller.app.toasts.removeListener(_onIssuesChanged);
    _centre.removeListener(_onCentreChanged);
    super.dispose();
  }

  // Failed writes never expire; the panel lists them while it is open.
  void _onIssuesChanged() {
    if (mounted) setState(() {});
  }

  String _liveSignature() =>
      _centre.live.map((t) => '${t.id}:${t.state.index}').join(',');

  // Progress ticks notify too; only reload history when a task changed state
  // and only announce discrete queue/network transitions.
  void _onCentreChanged() {
    if (_liveSignature() != _signature) unawaited(_loadHistory());
    final queuePaused = _centre.queuePaused;
    final offline = _centre.offline;
    final messages = <String>[];
    if (queuePaused != _lastQueuePaused) {
      _lastQueuePaused = queuePaused;
      messages.add(queuePaused ? 'Queue paused' : 'Queue resumed');
    }
    if (offline != _lastOffline) {
      _lastOffline = offline;
      final hasThumbs = _centre.live.any(
        (t) => isThumbnailTask(t) && _isActive(t),
      );
      messages.add(
        offline
            ? (hasThumbs
                  ? 'Thumbnails waiting for network'
                  : 'Waiting for network')
            : 'Back online',
      );
    }
    if (messages.isNotEmpty && mounted) {
      setState(() => _statusAnnouncement = messages.join('. '));
    }
  }

  Future<void> _loadHistory() async {
    final seq = ++_historyLoadSeq;
    _signature = _liveSignature();
    final rows = await _centre.history();
    if (mounted && seq == _historyLoadSeq) {
      setState(() => _history = rows);
    }
  }

  /// Clears everything over or waiting on the user (all of it, not only the
  /// rows listed) and closes the panel unless transfers are still listed.
  /// Background thumbnail work alone does not keep it open.
  Future<void> _clearAll() async {
    widget.controller.dismissIssueToasts();
    widget.controller.clearFinishedTasks();
    await _loadHistory();
    if (mounted && _centre.live.every(isThumbnailTask)) widget.onClose();
  }

  Future<void> _autoFix() async {
    if (_isFixing) return;
    setState(() => _isFixing = true);
    try {
      await widget.controller.autoFixTasks();
    } finally {
      if (mounted) setState(() => _isFixing = false);
    }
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
    final issues = widget.controller.app.toasts.value
        .where((t) => t.isError)
        .toList(growable: false);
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
    // Keep the aggregated Thumbnails row pinned in Running while the queue is
    // active (not paused/offline) so it never bounces between Running and
    // Queued between individual fetches or retry timers.
    final thumbsPausedOrOffline =
        _centre.queuePaused ||
        _centre.offline ||
        (thumbsActive.isNotEmpty &&
            thumbsActive.every((t) => t.state == TaskState.paused));
    final thumbsInRunning = thumbsActive.isNotEmpty && !thumbsPausedOrOffline;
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
        issues.isEmpty &&
        history.isEmpty;

    final thumbCount = thumbsActive.length;
    final thumbSubtitle = _centre.offline
        ? 'Waiting for network · $thumbCount remaining'
        : thumbsPausedOrOffline
        ? 'Paused · $thumbCount remaining'
        : '$thumbCount remaining';
    final thumbRow = thumbsActive.isEmpty
        ? null
        : _TaskRow(
            key: const Key('task_thumbnails_row'),
            title: 'Thumbnails',
            subtitle: thumbSubtitle,
            icon: Icons.photo_library_rounded,
            palette: palette,
          );
    final hasFixableTasks = attention.any(
      (t) =>
          t.state == TaskState.failed &&
          (t.canRetry || t.kind == TransferRunner.uploadKind),
    );
    final showPauseAll =
        running.isNotEmpty ||
        queued.isNotEmpty ||
        thumbsActive.isNotEmpty ||
        _centre.queuePaused;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: GlassSheet.tasks.width,
        maxHeight: GlassSheet.tasks.height,
      ),
      child: GlassSurface(
        key: const Key('task_panel'),
        hostBridge: widget.hostBridge,
        variant: GlassVariant.sheet,
        elevated: true,
        child: Padding(
          padding: const EdgeInsets.all(GlassSpace.lgPlus),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: GlassSpace.xs,
                runSpacing: GlassSpace.xs,
                children: <Widget>[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Flexible(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Tasks',
                            style: GlassText.title(color: palette.textPrimary),
                          ),
                        ),
                      ),
                      if (_statusAnnouncement.isNotEmpty)
                        Semantics(
                          key: const Key('task_panel_live_announcement'),
                          container: true,
                          liveRegion: true,
                          label: _statusAnnouncement,
                          child: const SizedBox(width: 1, height: 1),
                        ),
                    ],
                  ),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: GlassSpace.xs,
                    runSpacing: GlassSpace.xs,
                    children: <Widget>[
                      if (showPauseAll)
                        GlassPill(
                          key: const Key('task_panel_toggle_queue'),
                          chip: true,
                          action: true,
                          minHitTarget: GlassControl.minExpandedHitTarget,
                          label: _centre.queuePaused
                              ? 'Resume all'
                              : 'Pause all',
                          semanticHint: _centre.queuePaused
                              ? 'Releases held queued transfers and thumbnail work'
                              : 'Holds queued transfers and thumbnail work; running tasks finish',
                          onTap: _centre.queuePaused
                              ? _centre.resumeQueue
                              : _centre.pauseQueue,
                        ),
                      if (attention.isNotEmpty ||
                          thumbsFailed.isNotEmpty ||
                          issues.isNotEmpty ||
                          history.isNotEmpty)
                        GlassPill(
                          key: const Key('task_panel_clear_all'),
                          chip: true,
                          action: true,
                          minHitTarget: GlassControl.minExpandedHitTarget,
                          label: 'Clear all',
                          onTap: () => unawaited(_clearAll()),
                        ),
                      GlassPill(
                        key: const Key('task_panel_close'),
                        icon: Icons.close_rounded,
                        chip: true,
                        borderless: true,
                        action: true,
                        minHitTarget: GlassControl.minExpandedHitTarget,
                        tooltip: 'Close',
                        onTap: widget.onClose,
                      ),
                    ],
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
                              style: GlassText.body(
                                color: palette.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      if (running.isNotEmpty || thumbsInRunning)
                        _Section(
                          key: const Key('task_section_running'),
                          title: 'Running',
                          count: running.length + (thumbsInRunning ? 1 : 0),
                          palette: palette,
                          children: <Widget>[
                            for (final t in running) _taskRow(t, palette),
                            if (thumbsInRunning) ?thumbRow,
                          ],
                        ),
                      if (queued.isNotEmpty ||
                          (thumbsActive.isNotEmpty && !thumbsInRunning))
                        _Section(
                          key: const Key('task_section_queued'),
                          title: 'Queued',
                          count:
                              queued.length +
                              (thumbsActive.isNotEmpty && !thumbsInRunning
                                  ? 1
                                  : 0),
                          palette: palette,
                          children: <Widget>[
                            for (final t in queued) _taskRow(t, palette),
                            if (!thumbsInRunning) ?thumbRow,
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
                          trailing: attention.isNotEmpty
                              ? GlassPill(
                                  key: const Key('task_panel_fix_all'),
                                  chip: true,
                                  action: true,
                                  minHitTarget:
                                      GlassControl.minExpandedHitTarget,
                                  label: _isFixing ? 'Fixing…' : 'Fix all',
                                  semanticLabel: 'Fix all retryable tasks',
                                  semanticHint:
                                      'Reconciles failed uploads and retries '
                                      'retryable failures; skips thumbnails',
                                  onTap: (!_isFixing && hasFixableTasks)
                                      ? () => unawaited(_autoFix())
                                      : null,
                                )
                              : null,
                          children: <Widget>[
                            for (final t in attention) _taskRow(t, palette),
                            if (thumbsFailed.isNotEmpty)
                              _TaskRow(
                                key: const Key('task_thumbnails_failed_row'),
                                title: 'Thumbnails',
                                subtitle: '${thumbsFailed.length} failed',
                                icon: Icons.error_outline_rounded,
                                iconColor: palette.statusRed,
                                palette: palette,
                                actions: <Widget>[
                                  GlassPill(
                                    key: const Key('task_thumbnails_retry'),
                                    chip: true,
                                    action: true,
                                    minHitTarget:
                                        GlassControl.minExpandedHitTarget,
                                    label: 'Retry',
                                    semanticLabel: 'Retry failed thumbnails',
                                    onTap: () => thumbsFailed
                                        .map((t) => t.id)
                                        .forEach(_centre.retry),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      if (issues.isNotEmpty)
                        _Section(
                          key: const Key('task_section_issues'),
                          title: 'Issues',
                          count: issues.length,
                          palette: palette,
                          trailing: GlassPill(
                            key: const Key('task_issues_clear'),
                            chip: true,
                            action: true,
                            minHitTarget: GlassControl.minExpandedHitTarget,
                            label: 'Dismiss',
                            semanticLabel: 'Dismiss all issues',
                            onTap: widget.controller.dismissIssueToasts,
                          ),
                          children: <Widget>[
                            for (final issue in issues)
                              _TaskRow(
                                key: Key('task_issue_${issue.id}'),
                                title: issue.message,
                                titleMaxLines: 2,
                                subtitle: 'Failed',
                                icon: Icons.error_outline_rounded,
                                iconColor: palette.statusRed,
                                palette: palette,
                                actions: <Widget>[
                                  GlassPill(
                                    key: Key('task_issue_dismiss_${issue.id}'),
                                    chip: true,
                                    action: true,
                                    minHitTarget:
                                        GlassControl.minExpandedHitTarget,
                                    label: 'Dismiss',
                                    semanticLabel:
                                        'Dismiss issue: ${issue.message}',
                                    onTap: () => widget.controller.app
                                        .dismissToast(issue.id),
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
                                  _ => Icons.error_outline_rounded,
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
                                      action: true,
                                      minHitTarget:
                                          GlassControl.minExpandedHitTarget,
                                      label: 'Show in Finder',
                                      semanticLabel:
                                          'Show ${_titleOf(t)} in Finder',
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

    final title = _titleOf(t);
    final isFailed = t.state == TaskState.failed;
    return _TaskRow(
      key: Key('task_row_${t.id}'),
      title: title,
      subtitle: subtitle,
      icon: switch (t.kind) {
        TransferRunner.kindName => Icons.download_rounded,
        TransferRunner.uploadKind => Icons.upload_rounded,
        _ => Icons.sync_rounded,
      },
      iconColor: attention ? palette.statusRed : null,
      palette: palette,
      progress: isRunning ? fraction : null,
      showProgress: isRunning,
      actions: <Widget>[
        if (attention && (isPaused || t.canRetry))
          GlassPill(
            key: Key('task_primary_action_${t.id}'),
            chip: true,
            action: true,
            minHitTarget: GlassControl.minExpandedHitTarget,
            label: isPaused ? 'Resume' : 'Retry',
            semanticLabel: '${isPaused ? 'Resume' : 'Retry'} $title',
            onTap: () => isPaused ? _centre.resume(t.id) : _centre.retry(t.id),
          )
        else if (isPaused)
          GlassPill(
            key: Key('task_primary_action_${t.id}'),
            icon: Icons.play_arrow_rounded,
            chip: true,
            borderless: true,
            action: true,
            minHitTarget: GlassControl.minExpandedHitTarget,
            tooltip: 'Resume',
            semanticLabel: 'Resume $title',
            onTap: () => _centre.resume(t.id),
          )
        else if (t.state == TaskState.queued || t.state == TaskState.retrying)
          GlassPill(
            key: Key('task_primary_action_${t.id}'),
            icon: Icons.pause_rounded,
            chip: true,
            borderless: true,
            action: true,
            minHitTarget: GlassControl.minExpandedHitTarget,
            tooltip: 'Pause',
            semanticLabel: 'Pause $title',
            onTap: () => _centre.pause(t.id),
          ),
        _IconAction(
          key: Key('task_cancel_${t.id}'),
          icon: isFailed ? Icons.close_rounded : Icons.cancel_rounded,
          tooltip: isFailed ? 'Dismiss' : 'Cancel',
          semanticLabel: '${isFailed ? 'Dismiss' : 'Cancel'} $title',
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
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 28),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: GlassSpace.sm,
              runSpacing: GlassSpace.xs,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(
                    '${title.toUpperCase()} · $count',
                    semanticsLabel: '$title, $count',
                    style: GlassText.overline(
                      color: palette.textTertiary,
                      tabular: true,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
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
    this.titleMaxLines = 1,
    this.iconColor,
    this.actions = const <Widget>[],
    this.progress,
    this.showProgress = false,
  });

  final String title;
  final String subtitle;
  final int titleMaxLines;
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
        border: Border.all(
          color: palette.hairlineBorder,
          width: GlassEnvironment.hairlineOf(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(
                  icon,
                  size: GlassControl.iconBody,
                  color: iconColor ?? palette.accentText,
                ),
              ),
              const SizedBox(width: GlassSpace.sm),
              Expanded(
                child: MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        maxLines: titleMaxLines,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.callout(
                          weight: FontWeight.w500,
                          color: palette.textPrimary,
                        ),
                      ),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.caption(
                          color: palette.textSecondary,
                          tabular: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              for (final a in actions) ...<Widget>[
                const SizedBox(width: GlassSpace.xs),
                a,
              ],
            ],
          ),
          if (showProgress) ...<Widget>[
            const SizedBox(height: GlassSpace.xsPlus),
            Semantics(
              label: '$title progress',
              value: progress == null
                  ? 'In progress'
                  : '${(progress!.clamp(0.0, 1.0) * 100).round()}%',
              child: ExcludeSemantics(
                child: SheenProgressBar(
                  progress: progress,
                  color: palette.accentText,
                  trackColor: palette.cardInsetSurface,
                  height: 4,
                ),
              ),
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
    required this.onTap,
    this.semanticLabel,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    return GlassPill(
      icon: icon,
      chip: true,
      borderless: true,
      action: true,
      minHitTarget: GlassControl.minExpandedHitTarget,
      tooltip: tooltip,
      semanticLabel: semanticLabel,
      onTap: onTap,
    );
  }
}
