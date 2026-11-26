import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';

enum _SettingsTab {
  mountAndPaths('Mount & Paths', Icons.dns_rounded),
  vfsCache('VFS Streaming Cache', Icons.storage_rounded),
  transfersAndSync('Transfers & Sync', Icons.bolt_rounded),
  commandAndLogs('Command & Logs', Icons.terminal_rounded);

  const _SettingsTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Liquid Glass 4-tab Settings sheet (`GlassVariant.popover`) for Glass Drive.
///
/// Exposes every [RcloneBackendSettings] parameter with inline validation,
/// live Mac free disk space, segmented storage footprint, confirmation-gated
/// VFS cache clearing, **Reset to Defaults**, **Apply & Remount** (with
/// automatic rollback feedback), and collapsible Command Preview + rclone logs.
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.controller,
    required this.hostBridge,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  _SettingsTab _activeTab = _SettingsTab.mountAndPaths;
  late RcloneBackendSettings _draft;
  bool _dirty = false;
  bool _confirmingClearCache = false;
  bool _commandPreviewExpanded = true;

  bool _remountCompleted = false;
  bool _clearCacheCompleted = false;
  bool _applyCompleted = false;

  Timer? _remountFeedbackTimer;
  Timer? _clearFeedbackTimer;
  Timer? _applyFeedbackTimer;

  late final TextEditingController _remoteNameCtrl;
  late final TextEditingController _mountHostCtrl;
  late final TextEditingController _mountDirCtrl;
  late final TextEditingController _downloadsDirCtrl;
  late final TextEditingController _rcloneBinCtrl;
  late final TextEditingController _rcloneConfCtrl;
  late final TextEditingController _playerAppCtrl;
  late final TextEditingController _vfsMaxAgeCtrl;
  late final TextEditingController _vfsMaxSizeCtrl;
  late final TextEditingController _vfsMinFreeCtrl;
  late final TextEditingController _vfsChunkSizeCtrl;
  late final TextEditingController _vfsChunkLimitCtrl;
  late final TextEditingController _vfsReadAheadCtrl;
  late final TextEditingController _bufferSizeCtrl;
  late final TextEditingController _dirCacheTimeCtrl;
  late final TextEditingController _pollIntervalCtrl;
  late final TextEditingController _bwLimitCtrl;

  @override
  void initState() {
    super.initState();
    _draft = widget.controller.backendSettings;
    _remoteNameCtrl = TextEditingController(text: _draft.remoteName);
    _mountHostCtrl = TextEditingController(text: _draft.mountHost);
    _mountDirCtrl = TextEditingController(text: _draft.mountDir);
    _downloadsDirCtrl = TextEditingController(text: _draft.downloadsDir);
    _rcloneBinCtrl = TextEditingController(text: _draft.rcloneBinaryPath);
    _rcloneConfCtrl = TextEditingController(text: _draft.rcloneConfigPath);
    _playerAppCtrl = TextEditingController(text: _draft.preferredPlayerApp);
    _vfsMaxAgeCtrl = TextEditingController(text: _draft.vfsCacheMaxAge);
    _vfsMaxSizeCtrl = TextEditingController(text: _draft.vfsCacheMaxSize);
    _vfsMinFreeCtrl = TextEditingController(text: _draft.vfsCacheMinFreeSpace);
    _vfsChunkSizeCtrl = TextEditingController(text: _draft.vfsReadChunkSize);
    _vfsChunkLimitCtrl =
        TextEditingController(text: _draft.vfsReadChunkSizeLimit);
    _vfsReadAheadCtrl = TextEditingController(text: _draft.vfsReadAhead);
    _bufferSizeCtrl = TextEditingController(text: _draft.bufferSize);
    _dirCacheTimeCtrl = TextEditingController(text: _draft.dirCacheTime);
    _pollIntervalCtrl = TextEditingController(text: _draft.pollInterval);
    _bwLimitCtrl = TextEditingController(text: _draft.bwLimit);

    widget.controller.addListener(_syncFromController);
  }

  @override
  void didUpdateWidget(covariant SettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncFromController);
      widget.controller.addListener(_syncFromController);
      _syncFromController();
    }
  }

  void _syncFromController() {
    if (_dirty) return;
    final latest = widget.controller.backendSettings;
    _loadDraftIntoFields(latest);
  }

  void _loadDraftIntoFields(RcloneBackendSettings next) {
    _draft = next;
    _setText(_remoteNameCtrl, next.remoteName);
    _setText(_mountHostCtrl, next.mountHost);
    _setText(_mountDirCtrl, next.mountDir);
    _setText(_downloadsDirCtrl, next.downloadsDir);
    _setText(_rcloneBinCtrl, next.rcloneBinaryPath);
    _setText(_rcloneConfCtrl, next.rcloneConfigPath);
    _setText(_playerAppCtrl, next.preferredPlayerApp);
    _setText(_vfsMaxAgeCtrl, next.vfsCacheMaxAge);
    _setText(_vfsMaxSizeCtrl, next.vfsCacheMaxSize);
    _setText(_vfsMinFreeCtrl, next.vfsCacheMinFreeSpace);
    _setText(_vfsChunkSizeCtrl, next.vfsReadChunkSize);
    _setText(_vfsChunkLimitCtrl, next.vfsReadChunkSizeLimit);
    _setText(_vfsReadAheadCtrl, next.vfsReadAhead);
    _setText(_bufferSizeCtrl, next.bufferSize);
    _setText(_dirCacheTimeCtrl, next.dirCacheTime);
    _setText(_pollIntervalCtrl, next.pollInterval);
    _setText(_bwLimitCtrl, next.bwLimit);
    if (mounted) setState(() {});
  }

  void _setText(TextEditingController ctrl, String value) {
    if (ctrl.text != value) {
      ctrl.text = value;
    }
  }

  void _updateDraft(RcloneBackendSettings next) {
    setState(() {
      _draft = next;
      _dirty = true;
      _applyCompleted = false;
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromController);
    _remountFeedbackTimer?.cancel();
    _clearFeedbackTimer?.cancel();
    _applyFeedbackTimer?.cancel();
    _remoteNameCtrl.dispose();
    _mountHostCtrl.dispose();
    _mountDirCtrl.dispose();
    _downloadsDirCtrl.dispose();
    _rcloneBinCtrl.dispose();
    _rcloneConfCtrl.dispose();
    _playerAppCtrl.dispose();
    _vfsMaxAgeCtrl.dispose();
    _vfsMaxSizeCtrl.dispose();
    _vfsMinFreeCtrl.dispose();
    _vfsChunkSizeCtrl.dispose();
    _vfsChunkLimitCtrl.dispose();
    _vfsReadAheadCtrl.dispose();
    _bufferSizeCtrl.dispose();
    _dirCacheTimeCtrl.dispose();
    _pollIntervalCtrl.dispose();
    _bwLimitCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleRemount() async {
    await widget.controller.startOrRestartMount();
    if (!mounted) return;
    if (widget.controller.mountStatus?.mounted ?? false) {
      _remountFeedbackTimer?.cancel();
      setState(() => _remountCompleted = true);
      _remountFeedbackTimer = Timer(const Duration(milliseconds: 1800), () {
        if (mounted) setState(() => _remountCompleted = false);
      });
    }
  }

  Future<void> _handleConfirmClearCache() async {
    setState(() => _confirmingClearCache = false);
    await widget.controller.clearVfsStreamingCache();
    if (!mounted) return;
    _clearFeedbackTimer?.cancel();
    setState(() => _clearCacheCompleted = true);
    _clearFeedbackTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _clearCacheCompleted = false);
    });
  }

  Future<void> _handleApplyAndRemount() async {
    final result = await widget.controller.applyBackendSettingsAndRemount(_draft);
    if (!mounted || result == null) return;
    if (result.success) {
      _applyFeedbackTimer?.cancel();
      setState(() {
        _dirty = false;
        _applyCompleted = true;
      });
      _applyFeedbackTimer = Timer(const Duration(milliseconds: 1800), () {
        if (mounted) setState(() => _applyCompleted = false);
      });
    }
  }

  Future<void> _handleResetDefaults() async {
    final defaults = await widget.controller.resetBackendSettingsToDefaults();
    if (!mounted || defaults == null) return;
    setState(() {
      _dirty = false;
      _applyCompleted = false;
    });
    _loadDraftIntoFields(defaults);
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final controller = widget.controller;
    final mount = controller.mountStatus;
    final stats = controller.stats;
    final borderRadius = BorderRadius.circular(GlassRadii.popover);
    final validationError = _draft.validate();
    final applyResult = controller.lastApplyResult;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 740, maxHeight: 740),
      child: widget.hostBridge.buildGlassSurface(
        variant: GlassVariant.popover,
        borderRadius: borderRadius,
        child: SpecularGlassFrame(
          key: const Key('settings_sheet_surface'),
          palette: palette,
          borderRadius: borderRadius,
          elevated: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Top header
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 15, 14, 10),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: palette.accentBorder.withValues(alpha: 0.45),
                          width: 0.75,
                        ),
                      ),
                      child: Icon(
                        Icons.tune_rounded,
                        size: 16,
                        color: palette.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Glass Drive Settings',
                            style: TextStyle(
                              fontFamily: DriveGlassTheme.displayFont,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.3,
                              color: palette.textPrimary,
                            ),
                          ),
                          Text(
                            'rclone NFS backend, VFS streaming cache, transfers, and diagnostics',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: palette.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Tooltip(
                      message: 'Refresh diagnostics',
                      child: IconButton(
                        onPressed: () {
                          unawaited(controller.refreshMountStatus());
                          unawaited(controller.refreshStats());
                          unawaited(controller.refreshRecentMountLogs());
                        },
                        icon: Icon(
                          Icons.refresh_rounded,
                          size: 16,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                    Tooltip(
                      message: 'Close (Esc)',
                      child: IconButton(
                        key: const Key('settings_close_button'),
                        onPressed: controller.closeSettings,
                        icon: Icon(
                          Icons.cancel_rounded,
                          size: 19,
                          color: palette.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Segmented Tab Bar
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                child: Container(
                  key: const Key('settings_tab_bar'),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: palette.controlSurface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.hairlineBorder, width: 0.75),
                  ),
                  child: Row(
                    children: <Widget>[
                      for (final tab in _SettingsTab.values)
                        Expanded(
                          child: _SettingsTabPill(
                            key: Key('settings_tab_${tab.name}'),
                            tab: tab,
                            active: _activeTab == tab,
                            palette: palette,
                            onTap: () {
                              setState(() => _activeTab = tab);
                              if (tab == _SettingsTab.commandAndLogs) {
                                unawaited(controller.refreshRecentMountLogs());
                              }
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Divider(
                height: 1,
                thickness: 0.75,
                color: palette.hairlineBorder,
              ),
              // Tab body
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(18),
                  child: switch (_activeTab) {
                    _SettingsTab.mountAndPaths => _buildMountAndPathsTab(
                        palette: palette,
                        mount: mount,
                        controller: controller,
                      ),
                    _SettingsTab.vfsCache => _buildVfsCacheTab(
                        palette: palette,
                        mount: mount,
                        stats: stats,
                        controller: controller,
                      ),
                    _SettingsTab.transfersAndSync =>
                      _buildTransfersAndSyncTab(palette: palette),
                    _SettingsTab.commandAndLogs => _buildCommandAndLogsTab(
                        palette: palette,
                        controller: controller,
                      ),
                  },
                ),
              ),
              Divider(
                height: 1,
                thickness: 0.75,
                color: palette.hairlineBorder,
              ),
              // Persistent validation / rollback & Apply / Reset footer
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (validationError != null) ...<Widget>[
                      _InlineNoticeBanner(
                        key: const Key('settings_validation_error'),
                        message: validationError,
                        color: palette.statusRed,
                        icon: Icons.error_outline_rounded,
                      ),
                      const SizedBox(height: 10),
                    ] else if (applyResult != null &&
                        applyResult.rolledBack) ...<Widget>[
                      _InlineNoticeBanner(
                        key: const Key('settings_rollback_banner'),
                        message: applyResult.error ??
                            'Remount failed — automatically rolled back to previous working mount script.',
                        color: palette.statusAmber,
                        icon: Icons.restore_rounded,
                      ),
                      const SizedBox(height: 10),
                    ],
                    Row(
                      children: <Widget>[
                        OutlinedButton.icon(
                          key: const Key('settings_reset_defaults_button'),
                          onPressed: controller.isResettingSettings ||
                                  controller.isApplyingSettings
                              ? null
                              : () => unawaited(_handleResetDefaults()),
                          icon: const Icon(Icons.restart_alt_rounded, size: 15),
                          label: Text(
                            controller.isResettingSettings
                                ? 'Resetting…'
                                : 'Reset to Defaults',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          key: const Key('settings_apply_remount_button'),
                          onPressed: validationError != null ||
                                  controller.isApplyingSettings
                              ? null
                              : () => unawaited(_handleApplyAndRemount()),
                          style: FilledButton.styleFrom(
                            backgroundColor: _applyCompleted
                                ? palette.statusGreen
                                : palette.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 11,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          icon: controller.isApplyingSettings
                              ? const SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Icon(
                                  _applyCompleted
                                      ? Icons.check_rounded
                                      : Icons.save_rounded,
                                  size: 15,
                                ),
                          label: Text(
                            controller.isApplyingSettings
                                ? 'Applying & Remounting…'
                                : (_applyCompleted
                                    ? 'Applied'
                                    : 'Apply & Remount'),
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMountAndPathsTab({
    required DriveGlassPalette palette,
    required MountStatus? mount,
    required GalleryController controller,
  }) {
    final isMounted = mount?.mounted ?? false;
    final remotes = controller.availableRemotes.contains(_draft.remoteName)
        ? controller.availableRemotes
        : <String>[_draft.remoteName, ...controller.availableRemotes];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SettingsSectionCard(
          title: 'RcloneDrive Mount Status',
          palette: palette,
          trailing: _StatusBadge(
            label: isMounted ? 'Mounted' : 'Offline',
            color: isMounted ? palette.statusGreen : palette.statusAmber,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _KeyValueRow(
                label: 'Mount Point',
                value:
                    mount?.mountDir ?? controller.libraryService.mountDirPath,
                palette: palette,
              ),
              const SizedBox(height: 5),
              _KeyValueRow(
                label: 'Active Host',
                value: mount?.mountHost ?? _draft.mountHost,
                palette: palette,
              ),
              const SizedBox(height: 5),
              _KeyValueRow(
                label: 'LaunchAgent',
                value: (mount?.launchAgentLoaded ?? false)
                    ? 'Loaded (com.marspater.rclone-gdrive)'
                    : 'Not Loaded',
                palette: palette,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  _StatusBadge(
                    label: (mount?.rcloneBinaryExists ?? true)
                        ? 'rclone binary OK'
                        : 'rclone binary missing',
                    color: (mount?.rcloneBinaryExists ?? true)
                        ? palette.statusGreen
                        : palette.statusRed,
                  ),
                  _StatusBadge(
                    label: (mount?.rcloneConfigExists ?? true)
                        ? 'rclone.conf OK'
                        : 'rclone.conf missing',
                    color: (mount?.rcloneConfigExists ?? true)
                        ? palette.statusGreen
                        : palette.statusRed,
                  ),
                ],
              ),
              if (mount?.error != null && mount!.error!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                _InlineNoticeBanner(
                  message: mount.error!,
                  color: palette.statusRed,
                  icon: Icons.warning_amber_rounded,
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  FilledButton.icon(
                    key: const Key('settings_remount_button'),
                    onPressed: controller.isMountBusy
                        ? null
                        : () => unawaited(_handleRemount()),
                    style: FilledButton.styleFrom(
                      backgroundColor: _remountCompleted
                          ? palette.statusGreen
                          : palette.accent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: controller.isMountBusy
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Icon(
                            _remountCompleted
                                ? Icons.check_rounded
                                : (isMounted
                                    ? Icons.refresh_rounded
                                    : Icons.play_arrow_rounded),
                            size: 16,
                          ),
                    label: Text(
                      controller.isMountBusy
                          ? 'Working…'
                          : (_remountCompleted
                              ? 'Remounted'
                              : (isMounted
                                  ? 'Restart / Remount'
                                  : 'Start Mount')),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _SettingsSectionCard(
          title: 'Remote, Mount Host & Paths',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        _FieldLabel('rclone Remote', palette),
                        const SizedBox(height: 5),
                        DropdownButtonFormField<String>(
                          key: const Key('settings_remote_dropdown'),
                          initialValue: _draft.remoteName,
                          isExpanded: true,
                          decoration: _fieldDecoration(palette),
                          dropdownColor: palette.cardSurface,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.textPrimary,
                          ),
                          items: remotes
                              .map(
                                (r) => DropdownMenuItem<String>(
                                  value: r,
                                  child: Text('$r:'),
                                ),
                              )
                              .toList(growable: false),
                          onChanged: (value) {
                            if (value == null) return;
                            _setText(_remoteNameCtrl, value);
                            _updateDraft(_draft.copyWith(remoteName: value));
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: _LabeledTextField(
                      fieldKey: const Key('settings_mount_host_field'),
                      label: 'MOUNT_HOST',
                      controller: _mountHostCtrl,
                      hintText: 'totally-homework.localhost',
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(mountHost: v.trim()),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Mount Directory',
                      controller: _mountDirCtrl,
                      palette: palette,
                      onChanged: (v) =>
                          _updateDraft(_draft.copyWith(mountDir: v.trim())),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Downloads Directory',
                      controller: _downloadsDirCtrl,
                      palette: palette,
                      onChanged: (v) =>
                          _updateDraft(_draft.copyWith(downloadsDir: v.trim())),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _LabeledTextField(
                      label: 'rclone Binary Path',
                      controller: _rcloneBinCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(rcloneBinaryPath: v.trim()),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _LabeledTextField(
                      label: 'rclone.conf Path',
                      controller: _rcloneConfCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(rcloneConfigPath: v.trim()),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _SettingsSectionCard(
          title: 'Preferred Video Player',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  for (final preset in const <(String, String)>[
                    ('IINA', '/Applications/IINA.app'),
                    ('VLC', '/Applications/VLC.app'),
                    ('QuickTime', '/System/Applications/QuickTime Player.app'),
                    ('System Default', ''),
                  ])
                    _ChoicePill(
                      label: preset.$1,
                      active: _draft.preferredPlayerApp == preset.$2,
                      palette: palette,
                      onTap: () {
                        _setText(_playerAppCtrl, preset.$2);
                        _updateDraft(
                          _draft.copyWith(preferredPlayerApp: preset.$2),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 10),
              _LabeledTextField(
                fieldKey: const Key('settings_player_app_field'),
                label: 'Custom Player .app Path (blank = system default)',
                controller: _playerAppCtrl,
                hintText: '/Applications/IINA.app',
                palette: palette,
                onChanged: (v) => _updateDraft(
                  _draft.copyWith(preferredPlayerApp: v.trim()),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildVfsCacheTab({
    required DriveGlassPalette palette,
    required MountStatus? mount,
    required LibraryStats? stats,
    required GalleryController controller,
  }) {
    final thumbBytes = stats?.thumbDiskBytes ?? 0;
    final vfsBytes = mount?.vfsCacheBytes ?? 0;
    final freeDiskBytes = mount?.freeDiskBytes ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SegmentedStorageBar(
          key: const Key('settings_storage_comparison_bar'),
          permanentThumbBytes: thumbBytes,
          vfsStreamingBytes: vfsBytes,
          freeDiskBytes: freeDiskBytes,
          palette: palette,
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: _SettingsSectionCard(
                title: 'Permanent Thumbnail Store',
                palette: palette,
                trailing: _StatusBadge(
                  label: 'Protected',
                  color: palette.statusGreen,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      formatBytes(thumbBytes),
                      key: const Key('settings_thumb_store_size'),
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontFamily: DriveGlassTheme.displayFont,
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.5,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${formatIntWithCommas(stats?.thumbsOk ?? 0)} / ${formatIntWithCommas(stats?.totalVideos ?? 0)} videos cached permanently',
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontSize: 11.5,
                        color: palette.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Last sync: ${formatIsoDateTime(stats?.lastSync)}',
                      style: TextStyle(
                        fontSize: 11,
                        color: palette.textTertiary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Never touched by VFS cache clearing.',
                      style: TextStyle(
                        fontSize: 11,
                        color: palette.statusGreen,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _SettingsSectionCard(
                title: 'VFS Streaming Cache',
                palette: palette,
                trailing: _StatusBadge(
                  label: mount?.vfsCachePolicy ?? '${_draft.vfsCacheMaxAge} sliding',
                  color: palette.accent,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      formatBytes(vfsBytes),
                      key: const Key('settings_vfs_cache_size'),
                      style: DriveGlassTheme.tabularStyle.copyWith(
                        fontFamily: DriveGlassTheme.displayFont,
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.5,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Policy: ${mount?.vfsCachePolicy ?? '${_draft.vfsCacheMaxAge} sliding'}',
                      key: const Key('settings_vfs_policy_label'),
                      style: TextStyle(
                        fontSize: 11,
                        color: palette.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    if (!_confirmingClearCache)
                      OutlinedButton.icon(
                        key: const Key('settings_clear_vfs_button'),
                        onPressed: controller.isClearingCache
                            ? null
                            : () =>
                                setState(() => _confirmingClearCache = true),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _clearCacheCompleted
                              ? palette.statusGreen
                              : palette.statusRed,
                          side: BorderSide(
                            color: (_clearCacheCompleted
                                    ? palette.statusGreen
                                    : palette.statusRed)
                                .withValues(alpha: 0.48),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9),
                          ),
                        ),
                        icon: Icon(
                          _clearCacheCompleted
                              ? Icons.check_rounded
                              : Icons.delete_outline_rounded,
                          size: 15,
                        ),
                        label: Text(
                          controller.isClearingCache
                              ? 'Clearing…'
                              : (_clearCacheCompleted
                                  ? 'Cache Cleared'
                                  : 'Clear Streaming Cache'),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: palette.statusRed.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: palette.statusRed.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              'Delete temporary VFS chunks? Permanent thumbnails are untouched.',
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                FilledButton(
                                  key: const Key(
                                    'settings_confirm_clear_vfs_button',
                                  ),
                                  onPressed: controller.isClearingCache
                                      ? null
                                      : () =>
                                          unawaited(_handleConfirmClearCache()),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: palette.statusRed,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: const Text(
                                    'Confirm Clear',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: () => setState(
                                    () => _confirmingClearCache = false,
                                  ),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 6,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: Text(
                                    'Cancel',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _SettingsSectionCard(
          title: 'VFS Cache & Streaming Tuning',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _FieldLabel('VFS Cache Mode (--vfs-cache-mode)', palette),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  for (final mode in const <String>[
                    'full',
                    'writes',
                    'minimal',
                    'off',
                  ])
                    _ChoicePill(
                      key: Key('settings_vfs_mode_$mode'),
                      label: mode,
                      active: _draft.vfsCacheMode == mode,
                      palette: palette,
                      onTap: () =>
                          _updateDraft(_draft.copyWith(vfsCacheMode: mode)),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _LabeledTextField(
                      fieldKey: const Key('settings_vfs_max_age_field'),
                      label: 'Max Age (e.g. 24h)',
                      controller: _vfsMaxAgeCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(vfsCacheMaxAge: v.trim()),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _LabeledTextField(
                      fieldKey: const Key('settings_vfs_max_size_field'),
                      label: 'Max Cache Size (e.g. 4G)',
                      controller: _vfsMaxSizeCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(vfsCacheMaxSize: v.trim()),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Min Free Space (e.g. 10G)',
                      controller: _vfsMinFreeCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(vfsCacheMinFreeSpace: v.trim()),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Read Chunk Size',
                      controller: _vfsChunkSizeCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(vfsReadChunkSize: v.trim()),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Read Chunk Limit',
                      controller: _vfsChunkLimitCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(vfsReadChunkSizeLimit: v.trim()),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Read Ahead',
                      controller: _vfsReadAheadCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(vfsReadAhead: v.trim()),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Buffer Size',
                      controller: _bufferSizeCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(bufferSize: v.trim()),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Dir Cache Time',
                      controller: _dirCacheTimeCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(dirCacheTime: v.trim()),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _LabeledTextField(
                      label: 'Poll Interval',
                      controller: _pollIntervalCtrl,
                      palette: palette,
                      onChanged: (v) => _updateDraft(
                        _draft.copyWith(pollInterval: v.trim()),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _SettingsSwitchRow(
                title: 'Read-Only Mount (--read-only)',
                subtitle: 'Prevent accidental writes or deletes on mounted Drive',
                value: _draft.readOnly,
                palette: palette,
                onChanged: (v) => _updateDraft(_draft.copyWith(readOnly: v)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTransfersAndSyncTab({required DriveGlassPalette palette}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SettingsSectionCard(
          title: 'Multi-Stream Downloads & Concurrency',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _IntSliderRow(
                label: 'Multi-Thread Download Streams',
                value: _draft.multiThreadStreams,
                min: 1,
                max: 16,
                suffix: 'streams',
                palette: palette,
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(multiThreadStreams: v)),
              ),
              const SizedBox(height: 10),
              _IntSliderRow(
                label: 'Max Concurrent Downloads',
                value: _draft.maxConcurrentDownloads,
                min: 1,
                max: 4,
                suffix: 'jobs',
                palette: palette,
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(maxConcurrentDownloads: v)),
              ),
              const SizedBox(height: 10),
              _IntSliderRow(
                label: 'Thumbnail Sync Concurrency',
                value: _draft.thumbSyncConcurrency,
                min: 4,
                max: 24,
                suffix: 'workers',
                palette: palette,
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(thumbSyncConcurrency: v)),
              ),
              const SizedBox(height: 12),
              _LabeledTextField(
                fieldKey: const Key('settings_bwlimit_field'),
                label: 'Bandwidth Limit (--bwlimit, blank = unlimited)',
                controller: _bwLimitCtrl,
                hintText: 'e.g. 50M',
                palette: palette,
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(bwLimit: v.trim())),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _SettingsSectionCard(
          title: 'Startup Behavior',
          palette: palette,
          child: _SettingsSwitchRow(
            title: 'Auto-Sync Library on Launch',
            subtitle:
                'Run incremental metadata & missing thumbnail sync automatically at startup',
            value: _draft.autoSyncOnLaunch,
            palette: palette,
            onChanged: (v) =>
                _updateDraft(_draft.copyWith(autoSyncOnLaunch: v)),
          ),
        ),
      ],
    );
  }

  Widget _buildCommandAndLogsTab({
    required DriveGlassPalette palette,
    required GalleryController controller,
  }) {
    final preview = _draft.buildServeNfsCommandPreview();
    final logs = controller.recentMountLogs;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SettingsSectionCard(
          title: 'Generated rclone Command Preview',
          palette: palette,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextButton.icon(
                onPressed: () {
                  unawaited(widget.hostBridge.copyToClipboard(preview));
                  controller.showToast('Copied rclone command preview');
                },
                icon: const Icon(Icons.content_copy_rounded, size: 13),
                label: const Text('Copy', style: TextStyle(fontSize: 11.5)),
              ),
              IconButton(
                onPressed: () => setState(
                  () => _commandPreviewExpanded = !_commandPreviewExpanded,
                ),
                icon: Icon(
                  _commandPreviewExpanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 18,
                  color: palette.textSecondary,
                ),
              ),
            ],
          ),
          child: _commandPreviewExpanded
              ? Container(
                  key: const Key('settings_command_preview'),
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: palette.isDark
                        ? p3Color(0.04, 0.048, 0.068)
                        : p3Color(0.92, 0.935, 0.96),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: palette.hairlineBorder),
                  ),
                  child: SelectableText(
                    preview,
                    style: TextStyle(
                      fontFamily: 'Menlo',
                      fontSize: 11,
                      height: 1.4,
                      color: palette.textPrimary,
                    ),
                  ),
                )
              : Text(
                  'Collapsed — click expand to inspect generated rclone flags.',
                  style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
                ),
        ),
        const SizedBox(height: 12),
        _SettingsSectionCard(
          title: 'Recent rclone Mount Logs',
          palette: palette,
          trailing: TextButton.icon(
            onPressed: controller.isLoadingLogs
                ? null
                : () => unawaited(controller.refreshRecentMountLogs()),
            icon: const Icon(Icons.refresh_rounded, size: 13),
            label: Text(
              controller.isLoadingLogs ? 'Loading…' : 'Refresh',
              style: const TextStyle(fontSize: 11.5),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Container(
                key: const Key('settings_mount_logs'),
                constraints: const BoxConstraints(maxHeight: 200),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: palette.isDark
                      ? p3Color(0.04, 0.048, 0.068)
                      : p3Color(0.92, 0.935, 0.96),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.hairlineBorder),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    logs.isNotEmpty
                        ? logs
                        : 'No recent mount log lines recorded yet.',
                    style: TextStyle(
                      fontFamily: 'Menlo',
                      fontSize: 10.5,
                      height: 1.4,
                      color: logs.isNotEmpty
                          ? palette.textSecondary
                          : palette.textTertiary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'App diagnostics log: ~/Library/Logs/glass-drive.log',
                style: TextStyle(fontSize: 11, color: palette.textTertiary),
              ),
            ],
          ),
        ),
      ],
    );
  }

  InputDecoration _fieldDecoration(
    DriveGlassPalette palette, {
    String? hintText,
  }) {
    final srgbFill =
        palette.controlSurface.withValues(colorSpace: ColorSpace.sRGB);
    final srgbBorder =
        palette.hairlineBorder.withValues(colorSpace: ColorSpace.sRGB);
    final srgbAccentBorder =
        palette.accentBorder.withValues(colorSpace: ColorSpace.sRGB);
    return InputDecoration(
      isDense: true,
      hintText: hintText,
      hintStyle: TextStyle(color: palette.textTertiary, fontSize: 12),
      filled: true,
      fillColor: srgbFill,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: BorderSide(color: srgbBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: BorderSide(color: srgbBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: BorderSide(color: srgbAccentBorder, width: 1.2),
      ),
    );
  }
}

class _SettingsTabPill extends StatelessWidget {
  const _SettingsTabPill({
    super.key,
    required this.tab,
    required this.active,
    required this.palette,
    required this.onTap,
  });

  final _SettingsTab tab;
  final bool active;
  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: active ? palette.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: active
                  ? palette.accentBorder.withValues(alpha: 0.5)
                  : Colors.transparent,
              width: 0.75,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                tab.icon,
                size: 13.5,
                color: active ? palette.accent : palette.textSecondary,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  tab.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: active ? palette.textPrimary : palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChoicePill extends StatelessWidget {
  const _ChoicePill({
    super.key,
    required this.label,
    required this.active,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool active;
  final DriveGlassPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            color: active ? palette.accent : palette.controlSurface,
            borderRadius: BorderRadius.circular(GlassRadii.pill),
            border: Border.all(
              color: active ? palette.accent : palette.hairlineBorder,
              width: 0.8,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? Colors.white : palette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _LabeledTextField extends StatelessWidget {
  const _LabeledTextField({
    this.fieldKey,
    required this.label,
    required this.controller,
    required this.palette,
    required this.onChanged,
    this.hintText,
  });

  final Key? fieldKey;
  final String label;
  final TextEditingController controller;
  final DriveGlassPalette palette;
  final ValueChanged<String> onChanged;
  final String? hintText;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _FieldLabel(label, palette),
        const SizedBox(height: 5),
        TextField(
          key: fieldKey,
          controller: controller,
          onChanged: onChanged,
          style: TextStyle(fontSize: 12.5, color: palette.textPrimary),
          decoration: InputDecoration(
            isDense: true,
            hintText: hintText,
            hintStyle: TextStyle(color: palette.textTertiary, fontSize: 12),
            filled: true,
            fillColor:
                palette.controlSurface.withValues(colorSpace: ColorSpace.sRGB),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: BorderSide(
                color: palette.hairlineBorder
                    .withValues(colorSpace: ColorSpace.sRGB),
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: BorderSide(
                color: palette.hairlineBorder
                    .withValues(colorSpace: ColorSpace.sRGB),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(9),
              borderSide: BorderSide(
                color: palette.accentBorder
                    .withValues(colorSpace: ColorSpace.sRGB),
                width: 1.2,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text, this.palette);

  final String text;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w500,
        color: palette.textSecondary,
      ),
    );
  }
}

class _IntSliderRow extends StatelessWidget {
  const _IntSliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.suffix,
    required this.palette,
    required this.onChanged,
  });

  final String label;
  final int value;
  final int min;
  final int max;
  final String suffix;
  final DriveGlassPalette palette;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: palette.textPrimary,
                ),
              ),
            ),
            Text(
              '$value $suffix',
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: palette.accent,
              ),
            ),
          ],
        ),
        Slider(
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: max - min,
          value: value.clamp(min, max).toDouble(),
          onChanged: (v) => onChanged(v.round()),
        ),
      ],
    );
  }
}

class _SettingsSwitchRow extends StatelessWidget {
  const _SettingsSwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.palette,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final DriveGlassPalette palette;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(fontSize: 11, color: palette.textSecondary),
              ),
            ],
          ),
        ),
        Switch(
          value: value,
          activeThumbColor: Colors.white,
          activeTrackColor: palette.accent,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _InlineNoticeBanner extends StatelessWidget {
  const _InlineNoticeBanner({
    super.key,
    required this.message,
    required this.color,
    required this.icon,
  });

  final String message;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.40)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 11.5, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// Visual segmented comparison bar contrasting Permanent Thumbnail Store
/// (protected, emerald green) against Temporary VFS Streaming Cache (accent)
/// plus live Mac free disk space.
class _SegmentedStorageBar extends StatelessWidget {
  const _SegmentedStorageBar({
    super.key,
    required this.permanentThumbBytes,
    required this.vfsStreamingBytes,
    required this.freeDiskBytes,
    required this.palette,
  });

  final int permanentThumbBytes;
  final int vfsStreamingBytes;
  final int freeDiskBytes;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final total = permanentThumbBytes + vfsStreamingBytes;
    final permRatio = total > 0 ? permanentThumbBytes / total : 0.0;
    final vfsRatio = total > 0 ? vfsStreamingBytes / total : 0.0;

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.hairlineBorder, width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                'Local Disk Footprint',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
              const Spacer(),
              if (freeDiskBytes > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Text(
                    '${formatBytes(freeDiskBytes)} free on Mac',
                    key: const Key('settings_free_disk_space'),
                    style: DriveGlassTheme.tabularStyle.copyWith(
                      fontSize: 11,
                      color: palette.textTertiary,
                    ),
                  ),
                ),
              Text(
                formatBytes(total),
                style: DriveGlassTheme.tabularStyle.copyWith(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: palette.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: SizedBox(
              height: 9,
              child: DecoratedBox(
                decoration: BoxDecoration(color: palette.controlHoverSurface),
                child: total <= 0
                    ? const SizedBox.shrink()
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final width = constraints.maxWidth;
                          final permWidth = permanentThumbBytes > 0
                              ? math.max(6.0, width * permRatio)
                              : 0.0;
                          final vfsWidth = vfsStreamingBytes > 0
                              ? math.max(
                                  6.0,
                                  math.min(
                                    width - permWidth,
                                    width * vfsRatio,
                                  ),
                                )
                              : 0.0;
                          return Row(
                            children: <Widget>[
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOutCubic,
                                width: permWidth.clamp(0.0, width),
                                color: palette.statusGreen,
                              ),
                              if (permWidth > 0 && vfsWidth > 0)
                                const SizedBox(width: 2),
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOutCubic,
                                width: math.max(
                                  0.0,
                                  math.min(
                                    vfsWidth,
                                    width - permWidth - (permWidth > 0 ? 2 : 0),
                                  ),
                                ),
                                color: palette.accent,
                              ),
                            ],
                          );
                        },
                      ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: <Widget>[
              _StorageLegendItem(
                color: palette.statusGreen,
                label: 'Permanent Thumbs',
                value: formatBytes(permanentThumbBytes),
                palette: palette,
              ),
              _StorageLegendItem(
                color: palette.accent,
                label: 'VFS Streaming Cache',
                value: formatBytes(vfsStreamingBytes),
                palette: palette,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StorageLegendItem extends StatelessWidget {
  const _StorageLegendItem({
    required this.color,
    required this.label,
    required this.value,
    required this.palette,
  });

  final Color color;
  final String label;
  final String value;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          '$label · ',
          style: TextStyle(fontSize: 11, color: palette.textSecondary),
        ),
        Text(
          value,
          style: DriveGlassTheme.tabularStyle.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: palette.textPrimary,
          ),
        ),
      ],
    );
  }
}

class _SettingsSectionCard extends StatelessWidget {
  const _SettingsSectionCard({
    required this.title,
    required this.palette,
    required this.child,
    this.trailing,
  });

  final String title;
  final DriveGlassPalette palette;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.hairlineBorder, width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.65),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _KeyValueRow extends StatelessWidget {
  const _KeyValueRow({
    required this.label,
    required this.value,
    required this.palette,
  });

  final String label;
  final String value;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 96,
          child: Text(
            label,
            style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
          ),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: palette.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}
