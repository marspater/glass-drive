import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_logger.dart';
import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'diagnostics_panel.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';
import '../../core/platform/glass_environment.dart';

enum _SettingsTab {
  mountAndPaths('Mount & Paths', Icons.dns_rounded),
  // Short enough for a quarter of the tab bar; the pane has the full name.
  vfsCache('Streaming Cache', Icons.storage_rounded),
  transfersAndSync('Transfers & Sync', Icons.bolt_rounded),
  commandAndLogs('Diagnostics', Icons.terminal_rounded);

  const _SettingsTab(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Liquid Glass 4-tab Settings sheet (`GlassVariant.sheet`) for Glass Drive.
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
  State<SettingsSheet> createState() => SettingsSheetState();
}

typedef _MountSnapshot = ({
  bool mounted,
  String mountDir,
  String mountHost,
  int vfsCacheBytes,
  String vfsCachePolicy,
  bool launchAgentLoaded,
  String? error,
  int freeDiskBytes,
  bool rcloneBinaryExists,
  bool rcloneConfigExists,
});

typedef _StatsSnapshot = ({
  int totalVideos,
  int thumbsOk,
  int thumbDiskBytes,
  String? lastSync,
});

typedef _ControllerSnapshot = ({
  RcloneBackendSettings backendSettings,
  _MountSnapshot? mount,
  _StatsSnapshot? stats,
  String recentMountLogs,
  MountApplyResult? lastApplyResult,
  bool isLoadingLogs,
  bool isMountBusy,
  bool isClearingCache,
  bool isUpdatingHost,
  bool isApplyingSettings,
  bool isResettingSettings,
  bool rcRemountNeeded,
  bool backendIdentityLocked,
  bool fixThumbnails,
  bool useGenericFolderArt,
  String availableRemotesKey,
  bool remountNeeded,
});

/// Public so the host can route Esc and scrim clicks through [requestClose].
class SettingsSheetState extends State<SettingsSheet> {
  _SettingsTab _activeTab = _SettingsTab.mountAndPaths;
  final PageStorageBucket _tabScrollPositions = PageStorageBucket();
  late RcloneBackendSettings _draft;
  bool _dirty = false;
  bool _confirmingDiscard = false;
  bool _confirmingClearCache = false;
  bool _commandPreviewExpanded = true;
  bool _advancedExpanded = false;

  String? _validationError;
  String? _mountDirAsyncError;
  bool _remountNeeded = false;
  List<String> _warnings = const <String>[];
  _ControllerSnapshot? _lastSnapshot;

  bool _remountCompleted = false;
  bool _clearCacheCompleted = false;
  bool _applyCompleted = false;

  Timer? _remountFeedbackTimer;
  Timer? _clearFeedbackTimer;
  Timer? _applyFeedbackTimer;
  Timer? _mountDirValidationTimer;
  int _mountDirValidationSeq = 0;
  bool _mountDirValidationPending = false;
  String? _lastAsyncValidatedMountDir;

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
  late final TextEditingController _driveChunkCtrl;
  late final TextEditingController _pacerCtrl;
  late final TextEditingController _timeoutCtrl;
  late final TextEditingController _conTimeoutCtrl;

  @override
  void initState() {
    super.initState();
    _draft = widget.controller.backendSettings;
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
    _vfsChunkLimitCtrl = TextEditingController(
      text: _draft.vfsReadChunkSizeLimit,
    );
    _vfsReadAheadCtrl = TextEditingController(text: _draft.vfsReadAhead);
    _bufferSizeCtrl = TextEditingController(text: _draft.bufferSize);
    _dirCacheTimeCtrl = TextEditingController(text: _draft.dirCacheTime);
    _pollIntervalCtrl = TextEditingController(text: _draft.pollInterval);
    _bwLimitCtrl = TextEditingController(text: _draft.bwLimit);
    _driveChunkCtrl = TextEditingController(text: _draft.driveChunkSize);
    _pacerCtrl = TextEditingController(text: _draft.drivePacerMinSleep);
    _timeoutCtrl = TextEditingController(text: _draft.timeout);
    _conTimeoutCtrl = TextEditingController(text: _draft.connectTimeout);

    _recomputeDerivedState();
    _lastAsyncValidatedMountDir = _draft.mountDir;
    _lastSnapshot = _captureSnapshot(widget.controller, _remountNeeded);
    widget.controller.addListener(_syncFromController);
  }

  @override
  void didUpdateWidget(covariant SettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncFromController);
      _mountDirValidationTimer?.cancel();
      _mountDirValidationTimer = null;
      _mountDirValidationSeq++;
      _mountDirValidationPending = false;
      _mountDirAsyncError = null;
      _lastAsyncValidatedMountDir = null;
      widget.controller.addListener(_syncFromController);
      _syncFromController(forceRecompute: true);
      if (!_mountDirValidationPending && _validationError == null) {
        _scheduleMountDirAsyncValidation(_draft.mountDir);
      }
    }
  }

  _ControllerSnapshot _captureSnapshot(
    GalleryController controller,
    bool remountNeeded,
  ) {
    final mount = controller.mountStatus;
    final stats = controller.stats;
    return (
      backendSettings: controller.backendSettings,
      mount: mount == null
          ? null
          : (
              mounted: mount.mounted,
              mountDir: mount.mountDir,
              mountHost: mount.mountHost,
              vfsCacheBytes: mount.vfsCacheBytes,
              vfsCachePolicy: mount.vfsCachePolicy,
              launchAgentLoaded: mount.launchAgentLoaded,
              error: mount.error,
              freeDiskBytes: mount.freeDiskBytes,
              rcloneBinaryExists: mount.rcloneBinaryExists,
              rcloneConfigExists: mount.rcloneConfigExists,
            ),
      stats: stats == null
          ? null
          : (
              totalVideos: stats.totalVideos,
              thumbsOk: stats.thumbsOk,
              thumbDiskBytes: stats.thumbDiskBytes,
              lastSync: stats.lastSync,
            ),
      recentMountLogs: controller.recentMountLogs,
      lastApplyResult: controller.lastApplyResult,
      isLoadingLogs: controller.isLoadingLogs,
      isMountBusy: controller.isMountBusy,
      isClearingCache: controller.isClearingCache,
      isUpdatingHost: controller.isUpdatingHost,
      isApplyingSettings: controller.isApplyingSettings,
      isResettingSettings: controller.isResettingSettings,
      rcRemountNeeded: controller.rcRemountNeeded,
      backendIdentityLocked: controller.backendIdentityLocked,
      fixThumbnails: controller.fixThumbnails,
      useGenericFolderArt: controller.useGenericFolderArt,
      availableRemotesKey: controller.availableRemotes.join('\u0000'),
      remountNeeded: remountNeeded,
    );
  }

  void _recomputeDerivedState() {
    _validationError = _draft.validate();
    _remountNeeded = widget.controller.settingsNeedRemount(_draft);
    _warnings = settingsWarnings(_draft);
  }

  void _scheduleMountDirAsyncValidation(String mountDir) {
    _mountDirValidationTimer?.cancel();
    _mountDirValidationTimer = null;
    final seq = ++_mountDirValidationSeq;
    _mountDirAsyncError = null;
    if (_validationError != null) {
      _mountDirValidationPending = false;
      // The result was just discarded, so this path counts as unchecked.
      _lastAsyncValidatedMountDir = null;
      return;
    }
    _mountDirValidationPending = true;
    _mountDirValidationTimer = Timer(const Duration(milliseconds: 250), () {
      unawaited(_runMountDirAsyncValidation(mountDir, seq));
    });
  }

  Future<void> _runMountDirAsyncValidation(String mountDir, int seq) async {
    _mountDirValidationTimer = null;
    String? error;
    try {
      error = await RcloneBackendSettings.mountDirErrorAsync(
        mountDir,
        requireHomeDir(),
        activeMountDir: widget.controller.mountStatus?.mounted == true
            ? widget.controller.mountStatus?.mountDir
            : null,
      );
    } on Object catch (e) {
      AppLogger.instance.warn(
        'SettingsSheet',
        'Async mount folder validation failed',
        e,
      );
      error = 'Could not verify mount folder: $e';
    }
    if (!mounted || seq != _mountDirValidationSeq) return;
    _lastAsyncValidatedMountDir = mountDir;
    if (_mountDirValidationPending || error != _mountDirAsyncError) {
      setState(() {
        _mountDirValidationPending = false;
        _mountDirAsyncError = error;
      });
    }
  }

  void _syncFromController({bool forceRecompute = false}) {
    final controller = widget.controller;
    final latest = controller.backendSettings;
    final shouldSyncDraft =
        !_dirty && !identical(latest, _lastSnapshot?.backendSettings);
    final prevMountDir = _draft.mountDir;
    final mountDirChanged = shouldSyncDraft && latest.mountDir != prevMountDir;

    if (shouldSyncDraft) {
      _draft = latest;
      _setDraftFields(latest);
    }

    final nextRemount = controller.settingsNeedRemount(_draft);
    final nextSnapshot = _captureSnapshot(controller, nextRemount);
    if (!forceRecompute && !shouldSyncDraft && nextSnapshot == _lastSnapshot) {
      return;
    }

    _lastSnapshot = nextSnapshot;
    if (mounted) {
      setState(() {
        if (shouldSyncDraft || forceRecompute) {
          _recomputeDerivedState();
        } else {
          _remountNeeded = nextRemount;
        }
        if (mountDirChanged) {
          _scheduleMountDirAsyncValidation(latest.mountDir);
        }
      });
    } else if (shouldSyncDraft || forceRecompute) {
      _recomputeDerivedState();
    } else {
      _remountNeeded = nextRemount;
    }
  }

  void _setDraftFields(RcloneBackendSettings next) {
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
    _setText(_driveChunkCtrl, next.driveChunkSize);
    _setText(_pacerCtrl, next.drivePacerMinSleep);
    _setText(_timeoutCtrl, next.timeout);
    _setText(_conTimeoutCtrl, next.connectTimeout);
  }

  void _setText(TextEditingController ctrl, String value) {
    if (ctrl.text != value) {
      ctrl.text = value;
    }
  }

  void _updateDraft(RcloneBackendSettings next) {
    final prevMountDir = _draft.mountDir;
    final mountDirChanged = next.mountDir != prevMountDir;
    final prevValidationError = _validationError;
    setState(() {
      _draft = next;
      _dirty = true;
      _applyCompleted = false;
      _recomputeDerivedState();
      if (mountDirChanged) {
        _scheduleMountDirAsyncValidation(next.mountDir);
      } else if (_validationError != null && _mountDirValidationPending) {
        _mountDirValidationTimer?.cancel();
        _mountDirValidationTimer = null;
        _mountDirValidationSeq++;
        _mountDirValidationPending = false;
      } else if (prevValidationError != null &&
          _validationError == null &&
          _draft.mountDir != _lastAsyncValidatedMountDir) {
        _scheduleMountDirAsyncValidation(_draft.mountDir);
      }
    });
    _lastSnapshot = _captureSnapshot(widget.controller, _remountNeeded);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromController);
    _remountFeedbackTimer?.cancel();
    _clearFeedbackTimer?.cancel();
    _applyFeedbackTimer?.cancel();
    _mountDirValidationTimer?.cancel();
    _mountDirValidationTimer = null;
    _mountDirValidationSeq++;
    _mountDirValidationPending = false;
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
    _driveChunkCtrl.dispose();
    _pacerCtrl.dispose();
    _timeoutCtrl.dispose();
    _conTimeoutCtrl.dispose();
    super.dispose();
  }

  /// Copies the preset's values into the draft; any later edit makes the
  /// picker show Custom, because the profile is matched, never stored.
  void _applyProfile(RcloneProfile p) {
    final next = p.applyTo(_draft);
    _setDraftFields(next);
    _updateDraft(next);
  }

  bool get _canRemount {
    final controller = widget.controller;
    return !controller.isMountBusy &&
        !controller.isApplyingSettings &&
        !controller.isResettingSettings &&
        !controller.isUpdatingHost;
  }

  Future<void> _handleRemount() async {
    if (!_canRemount) return;
    await widget.controller.startOrRestartMount();
    if (!mounted) return;
    if (widget.controller.mountStatus?.mounted ?? false) {
      _remountFeedbackTimer?.cancel();
      setState(() => _remountCompleted = true);
      _remountFeedbackTimer = Timer(GlassAmbientMotion.feedbackHold, () {
        if (mounted) setState(() => _remountCompleted = false);
      });
    }
  }

  Future<void> _handleConfirmClearCache() async {
    setState(() => _confirmingClearCache = false);
    final cleared = await widget.controller.clearVfsStreamingCache();
    if (!mounted || !cleared) return;
    _clearFeedbackTimer?.cancel();
    setState(() => _clearCacheCompleted = true);
    _clearFeedbackTimer = Timer(GlassAmbientMotion.feedbackHold, () {
      if (mounted) setState(() => _clearCacheCompleted = false);
    });
  }

  /// Closes Settings, or first asks inline when edits would be discarded.
  void requestClose() {
    if (_dirty) {
      setState(() => _confirmingDiscard = true);
    } else {
      widget.controller.closeSettings();
    }
  }

  Future<void> _handleApplyAndRemount() async {
    if (_validationError != null || _mountDirAsyncError != null) return;
    if (_mountDirValidationPending) {
      _mountDirValidationTimer?.cancel();
      _mountDirValidationTimer = null;
      final seq = ++_mountDirValidationSeq;
      await _runMountDirAsyncValidation(_draft.mountDir, seq);
      if (!mounted ||
          seq != _mountDirValidationSeq ||
          _validationError != null ||
          _mountDirAsyncError != null) {
        return;
      }
    }
    final sent = _draft;
    final result = await widget.controller.applyBackendSettingsAndRemount(sent);
    if (!mounted || result == null) return;
    if (result.success) {
      _applyFeedbackTimer?.cancel();
      setState(() {
        // Drafts are immutable, so identity means nothing was typed since.
        if (identical(_draft, sent)) {
          _dirty = false;
          _confirmingDiscard = false;
          _applyCompleted = true;
        }
      });
      _applyFeedbackTimer = Timer(GlassAmbientMotion.feedbackHold, () {
        if (mounted) setState(() => _applyCompleted = false);
      });
    }
  }

  /// Loads the defaults into the draft only; Apply persists and remounts.
  /// The Drive identity is kept: switching accounts live is refused.
  void _handleResetDefaults() {
    final current = widget.controller.backendSettings;
    final defaults = RcloneBackendSettings.defaults().copyWith(
      remoteName: current.remoteName,
      rcloneConfigPath: current.rcloneConfigPath,
    );
    _setDraftFields(defaults);
    _updateDraft(defaults);
  }

  void _selectTab(_SettingsTab tab) {
    if (_activeTab != tab) {
      setState(() => _activeTab = tab);
    }
    if (tab == _SettingsTab.commandAndLogs) {
      unawaited(widget.controller.refreshRecentMountLogs());
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    final controller = widget.controller;
    final mount = controller.mountStatus;
    final stats = controller.stats;
    final validationError = _validationError ?? _mountDirAsyncError;
    final applyResult = controller.lastApplyResult;
    final remount = _remountNeeded;
    final warnings = _warnings;

    return Semantics(
      container: true,
      label: 'Glass Drive Settings',
      child: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: GlassSheet.settings.width,
            maxHeight: GlassSheet.settings.height,
          ),
          child: GlassSurface(
            key: const Key('settings_sheet_surface'),
            hostBridge: widget.hostBridge,
            variant: GlassVariant.sheet,
            elevated: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // Top header
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    GlassSpace.lgPlus,
                    GlassSpace.lg,
                    GlassSpace.mdPlus,
                    GlassSpace.smPlus,
                  ),
                  child: Row(
                    children: <Widget>[
                      ExcludeSemantics(
                        child: Container(
                          width: GlassControl.previewButton,
                          height: GlassControl.previewButton,
                          decoration: BoxDecoration(
                            color: palette.accentSoft,
                            borderRadius: BorderRadius.circular(
                              GlassRadii.control,
                            ),
                            border: Border.all(
                              color: palette.accentBorder.withValues(
                                alpha: 0.45,
                              ),
                              width: GlassEnvironment.hairlineOf(context),
                            ),
                          ),
                          child: Icon(
                            Icons.tune_rounded,
                            size: GlassControl.iconLarge,
                            color: palette.accentText,
                          ),
                        ),
                      ),
                      const SizedBox(width: GlassSpace.smPlus),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Semantics(
                              header: true,
                              child: Text(
                                'Glass Drive Settings',
                                style: GlassText.headline(
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                            Text(
                              'Appearance, rclone NFS backend, VFS streaming cache, transfers, and diagnostics',
                              style: GlassText.caption(
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      GlassSpinRefreshPill(
                        key: const Key('settings_refresh_diagnostics_button'),
                        busy: controller.isLoadingLogs,
                        chip: true,
                        borderless: true,
                        tooltip: 'Refresh diagnostics',
                        semanticLabel: 'Refresh diagnostics',
                        onTap: () {
                          unawaited(controller.refreshMountStatus());
                          unawaited(controller.refreshStats());
                          unawaited(controller.refreshRecentMountLogs());
                        },
                      ),
                      const SizedBox(width: GlassSpace.xs),
                      GlassPill(
                        key: const Key('settings_close_button'),
                        icon: Icons.close_rounded,
                        chip: true,
                        borderless: true,
                        action: true,
                        tooltip: 'Close (Esc)',
                        semanticLabel: 'Close settings',
                        semanticHint: 'Shortcut Escape',
                        onTap: requestClose,
                      ),
                    ],
                  ),
                ),
                // Segmented tab bar with a sliding highlight and arrow keys.
                Semantics(
                  container: true,
                  label: 'Settings sections',
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      GlassSpace.lgPlus,
                      0,
                      GlassSpace.lgPlus,
                      GlassSpace.md,
                    ),
                    child: GlassSegmentedControl<_SettingsTab>(
                      key: const Key('settings_tab_bar'),
                      selected: _activeTab,
                      onChanged: _selectTab,
                      options: <GlassSegmentOption<_SettingsTab>>[
                        for (final tab in _SettingsTab.values)
                          GlassSegmentOption<_SettingsTab>(
                            key: Key('settings_tab_${tab.name}'),
                            value: tab,
                            icon: tab.icon,
                            label: tab.label,
                            semanticLabel: tab.label,
                          ),
                      ],
                    ),
                  ),
                ),
                const GlassDivider(),
                // Replace the body in a fixed viewport. Cross-fading panes
                // of different heights overlaps their translucent controls.
                Expanded(
                  child: PageStorage(
                    bucket: _tabScrollPositions,
                    child: SingleChildScrollView(
                      key: PageStorageKey<_SettingsTab>(_activeTab),
                      primary: false,
                      physics: const ClampingScrollPhysics(),
                      padding: const EdgeInsets.all(GlassSpace.lgPlus),
                      child: RepaintBoundary(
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
                            reduced: reduced,
                          ),
                          _SettingsTab.transfersAndSync =>
                            _buildTransfersAndSyncTab(palette: palette),
                          _SettingsTab.commandAndLogs =>
                            _buildCommandAndLogsTab(
                              palette: palette,
                              controller: controller,
                              reduced: reduced,
                            ),
                        },
                      ),
                    ),
                  ),
                ),
                const GlassDivider(),
                // Persistent validation / rollback & Apply / Reset footer
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    GlassSpace.lgPlus,
                    GlassSpace.md,
                    GlassSpace.lgPlus,
                    GlassSpace.mdPlus,
                  ),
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
                        const SizedBox(height: GlassSpace.smPlus),
                      ] else if (applyResult != null &&
                          applyResult.rolledBack) ...<Widget>[
                        _InlineNoticeBanner(
                          key: const Key('settings_rollback_banner'),
                          message: applyResult.error ?? 'Remount failed — automatically rolled back to previous working mount script.',
                          color: palette.statusAmber,
                          icon: Icons.restore_rounded,
                        ),
                        const SizedBox(height: GlassSpace.smPlus),
                      ],
                      for (final (i, w) in warnings.indexed) ...<Widget>[
                        _InlineNoticeBanner(
                          key: Key('settings_warning_$i'),
                          message: w,
                          color: palette.statusAmber,
                          icon: Icons.warning_amber_rounded,
                        ),
                        const SizedBox(height: GlassSpace.smPlus),
                      ],
                      AnimatedSize(
                        duration: GlassEnvironment.motionOf(context).base,
                        curve: GlassMotion.standard,
                        alignment: Alignment.topCenter,
                        child: _confirmingDiscard
                            ? Padding(
                                padding: const EdgeInsets.only(
                                  bottom: GlassSpace.smPlus,
                                ),
                                child: Row(
                                  key: const Key('settings_discard_bar'),
                                  children: <Widget>[
                                    Expanded(
                                      child: Semantics(
                                        container: true,
                                        liveRegion: true,
                                        child: Text(
                                          'Discard changes?',
                                          style: GlassText.calloutStrong(
                                            color: palette.statusAmber,
                                          ),
                                        ),
                                      ),
                                    ),
                                    GlassPill(
                                      key: const Key(
                                        'settings_keep_editing_button',
                                      ),
                                      label: 'Keep Editing',
                                      action: true,
                                      onTap: () => setState(
                                        () => _confirmingDiscard = false,
                                      ),
                                    ),
                                    const SizedBox(width: GlassSpace.sm),
                                    GlassPill(
                                      key: const Key('settings_discard_button'),
                                      prominent: true,
                                      tint: palette.statusRed,
                                      label: 'Discard',
                                      onTap: controller.closeSettings,
                                    ),
                                  ],
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                      Row(
                        children: <Widget>[
                          GlassPill(
                            key: const Key('settings_reset_defaults_button'),
                            action: true,
                            semanticLabel: 'Reset to Defaults',
                            onTap: controller.isApplyingSettings
                                ? null
                                : _handleResetDefaults,
                            icon: Icons.restart_alt_rounded,
                            label: 'Reset to Defaults',
                          ),
                          // One flexible slot takes all the free space, so the
                          // Apply button stays on the right edge; a Spacer
                          // beside a second flexible child left half unused.
                          if (remount &&
                              !controller.isApplyingSettings &&
                              !_applyCompleted) ...<Widget>[
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: Semantics(
                                  container: true,
                                  liveRegion: true,
                                  child: Container(
                                    key: const Key(
                                      'settings_remount_indicator',
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: GlassSpace.smPlus,
                                      vertical: GlassSpace.xs,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.statusAmber.withValues(
                                        alpha: 0.12,
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        GlassRadii.pill,
                                      ),
                                      border: Border.all(
                                        color: palette.statusAmber.withValues(
                                          alpha: 0.30,
                                        ),
                                        width: GlassEnvironment.hairlineOf(
                                          context,
                                        ),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        ExcludeSemantics(
                                          child: Icon(
                                            Icons.sync_rounded,
                                            size: GlassControl.iconMicro,
                                            color: palette.statusAmber,
                                          ),
                                        ),
                                        const SizedBox(
                                          width: GlassSpace.xsPlus,
                                        ),
                                        Flexible(
                                          child: Text(
                                            'Will remount Drive',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: GlassText.caption(
                                              color: palette.statusAmber,
                                              weight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: GlassSpace.smPlus),
                          ] else
                            const Spacer(),
                          GlassPill(
                            key: const Key('settings_apply_remount_button'),
                            prominent: true,
                            tint: _applyCompleted ? palette.statusGreen : null,
                            semanticLabel: controller.isApplyingSettings
                                ? 'Applying and remounting'
                                : (_applyCompleted
                                      ? 'Applied'
                                      : (remount
                                            ? 'Apply and Remount'
                                            : 'Apply')),
                            onTap:
                                validationError != null ||
                                    _mountDirValidationPending ||
                                    controller.isApplyingSettings
                                ? null
                                : () => unawaited(_handleApplyAndRemount()),
                            icon: controller.isApplyingSettings
                                ? null
                                : (_applyCompleted
                                      ? Icons.check_rounded
                                      : Icons.save_rounded),
                            label: controller.isApplyingSettings
                                ? null
                                : (_applyCompleted
                                      ? 'Applied'
                                      : (remount
                                            ? 'Apply & Remount'
                                            : 'Apply')),
                            child: controller.isApplyingSettings
                                ? _BusyLabel(
                                    palette: palette,
                                    label: remount
                                        ? 'Applying & Remounting…'
                                        : 'Applying…',
                                  )
                                : null,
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
      ),
    );
  }

  Widget _responsiveFieldsRow(
    List<Widget> children, {
    List<int>? flexes,
    double breakpoint = 460,
    double spacing = GlassSpace.smPlus,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < breakpoint) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (var i = 0; i < children.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(height: GlassSpace.smPlus),
                children[i],
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (var i = 0; i < children.length; i++) ...<Widget>[
              if (i > 0) SizedBox(width: spacing),
              Expanded(
                flex: flexes != null && i < flexes.length ? flexes[i] : 1,
                child: children[i],
              ),
            ],
          ],
        );
      },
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
    final identityLocked = controller.backendIdentityLocked;
    const lockedHelp = 'Fixed while file services are running.';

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
              const SizedBox(height: GlassSpace.xsPlus),
              _KeyValueRow(
                label: 'Active Host',
                value: mount?.mountHost ?? _draft.mountHost,
                palette: palette,
              ),
              const SizedBox(height: GlassSpace.xsPlus),
              _KeyValueRow(
                label: 'LaunchAgent',
                value: (mount?.launchAgentLoaded ?? false)
                    ? 'Loaded (com.marspater.rclone-gdrive)'
                    : 'Not Loaded',
                palette: palette,
              ),
              const SizedBox(height: GlassSpace.md),
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  key: const Key('settings_mount_status_action_row'),
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: GlassSpace.sm,
                  runSpacing: GlassSpace.sm,
                  children: <Widget>[
                    Wrap(
                      spacing: GlassSpace.sm,
                      runSpacing: GlassSpace.xsPlus,
                      crossAxisAlignment: WrapCrossAlignment.center,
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
                    Wrap(
                      spacing: GlassSpace.sm,
                      runSpacing: GlassSpace.xsPlus,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        GlassPill(
                          key: const Key('settings_remount_button'),
                          prominent: true,
                          tint: _remountCompleted ? palette.statusGreen : null,
                          onTap: _canRemount
                              ? () => unawaited(_handleRemount())
                              : null,
                          icon: controller.isMountBusy
                              ? null
                              : (_remountCompleted
                                    ? Icons.check_rounded
                                    : (isMounted
                                          ? Icons.refresh_rounded
                                          : Icons.play_arrow_rounded)),
                          label: controller.isMountBusy
                              ? null
                              : (_remountCompleted
                                    ? 'Remounted'
                                    : (isMounted
                                          ? 'Restart / Remount'
                                          : 'Mount')),
                          child: controller.isMountBusy
                              ? _BusyLabel(palette: palette, label: 'Working…')
                              : null,
                        ),
                        if (isMounted)
                          GlassPill(
                            key: const Key('settings_eject_button'),
                            action: true,
                            icon: Icons.eject_rounded,
                            label: 'Eject',
                            tooltip: 'Unmount and stay unmounted',
                            onTap: controller.isMountBusy
                                ? null
                                : () => unawaited(controller.ejectMount()),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (mount?.error != null && mount!.error!.isNotEmpty) ...<Widget>[
                const SizedBox(height: GlassSpace.sm),
                _InlineNoticeBanner(
                  message: mount.error!,
                  color: palette.statusRed,
                  icon: Icons.warning_amber_rounded,
                ),
              ],
              if (controller.rcRemountNeeded) ...<Widget>[
                const SizedBox(height: GlassSpace.sm),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    'Faster transfers need a remount: use Apply & Remount',
                    key: const Key('settings_rc_remount_notice'),
                    style: GlassText.caption(color: palette.textSecondary),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Appearance',
          palette: palette,
          child: ValueListenableBuilder<ThemeMode>(
            valueListenable: controller.themeModeNotifier,
            builder: (context, activeThemeMode, _) {
              return Semantics(
                container: true,
                label: 'Appearance theme mode',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      'Follow macOS Light/Dark appearance or force an explicit theme.',
                      style: GlassText.caption(color: palette.textSecondary),
                    ),
                    const SizedBox(height: GlassSpace.smPlus),
                    GlassSegmentedControl<ThemeMode>(
                      selected: activeThemeMode,
                      onChanged: (mode) =>
                          unawaited(controller.setThemeMode(mode)),
                      options: const <GlassSegmentOption<ThemeMode>>[
                        GlassSegmentOption<ThemeMode>(
                          key: Key('settings_theme_system'),
                          value: ThemeMode.system,
                          label: 'System',
                          icon: Icons.brightness_auto_rounded,
                          semanticLabel: 'System appearance',
                        ),
                        GlassSegmentOption<ThemeMode>(
                          key: Key('settings_theme_light'),
                          value: ThemeMode.light,
                          label: 'Light',
                          icon: Icons.light_mode_rounded,
                          semanticLabel: 'Light appearance',
                        ),
                        GlassSegmentOption<ThemeMode>(
                          key: Key('settings_theme_dark'),
                          value: ThemeMode.dark,
                          label: 'Dark',
                          icon: Icons.dark_mode_rounded,
                          semanticLabel: 'Dark appearance',
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Thumbnails',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _SettingsSwitchRow(
                key: const Key('settings_fix_thumbnails'),
                title: 'Fix thumbnails',
                subtitle:
                    'Check thumbnails in the background and replace black, '
                    'blurry or blank ones with a better frame from the video',
                value: controller.fixThumbnails,
                palette: palette,
                live: true,
                onChanged: controller.setFixThumbnails,
              ),
              const SizedBox(height: GlassSpace.smPlus),
              const GlassDivider(),
              const SizedBox(height: GlassSpace.smPlus),
              _SettingsSwitchRow(
                key: const Key('settings_generic_folder_art'),
                title: 'Generic folder artwork',
                subtitle:
                    'Use Liquid Glass prism artwork on all folders by default. '
                    'You can also choose per folder via right-click or File Details',
                value: controller.useGenericFolderArt,
                palette: palette,
                live: true,
                onChanged: controller.setUseGenericFolderArt,
              ),
            ],
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Remote, Mount Host & Paths',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _responsiveFieldsRow(
                <Widget>[
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      _FieldLabel('rclone Remote', palette),
                      const SizedBox(height: GlassSpace.xsPlus),
                      GlassDropdown<String>(
                        key: const Key('settings_remote_dropdown'),
                        hostBridge: widget.hostBridge,
                        semanticLabel: 'rclone Remote',
                        value: _draft.remoteName,
                        items: remotes
                            .map(
                              (r) => DropdownMenuItem<String>(
                                value: r,
                                child: Text('$r:'),
                              ),
                            )
                            .toList(growable: false),
                        onChanged: identityLocked
                            ? null
                            : (value) {
                                if (value == null) return;
                                _updateDraft(
                                  _draft.copyWith(remoteName: value),
                                );
                              },
                      ),
                      if (identityLocked) _HelpText(lockedHelp, palette),
                    ],
                  ),
                  _LabeledTextField(
                    fieldKey: const Key('settings_mount_host_field'),
                    label: 'MOUNT_HOST',
                    controller: _mountHostCtrl,
                    hintText: 'totally-homework.localhost',
                    palette: palette,
                    onChanged: (v) =>
                        _updateDraft(_draft.copyWith(mountHost: v.trim())),
                  ),
                ],
                flexes: const <int>[1, 2],
                spacing: GlassSpace.md,
              ),
              const SizedBox(height: GlassSpace.smPlus),
              _responsiveFieldsRow(<Widget>[
                _LabeledTextField(
                  label: 'Mount Directory',
                  controller: _mountDirCtrl,
                  palette: palette,
                  onChanged: (v) =>
                      _updateDraft(_draft.copyWith(mountDir: v.trim())),
                ),
                _LabeledTextField(
                  label: 'Downloads Directory',
                  controller: _downloadsDirCtrl,
                  palette: palette,
                  onChanged: (v) =>
                      _updateDraft(_draft.copyWith(downloadsDir: v.trim())),
                ),
              ], spacing: GlassSpace.md),
              const SizedBox(height: GlassSpace.smPlus),
              _responsiveFieldsRow(<Widget>[
                _LabeledTextField(
                  label: 'rclone Binary Path',
                  controller: _rcloneBinCtrl,
                  palette: palette,
                  onChanged: (v) =>
                      _updateDraft(_draft.copyWith(rcloneBinaryPath: v.trim())),
                ),
                _LabeledTextField(
                  label: 'rclone.conf Path',
                  controller: _rcloneConfCtrl,
                  palette: palette,
                  enabled: !identityLocked,
                  help: identityLocked ? lockedHelp : null,
                  onChanged: (v) =>
                      _updateDraft(_draft.copyWith(rcloneConfigPath: v.trim())),
                ),
              ], spacing: GlassSpace.md),
            ],
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Preferred Video Player',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: GlassSpace.sm,
                runSpacing: GlassSpace.xsPlus,
                children: <Widget>[
                  for (final preset in const <(String, String)>[
                    ('IINA', '/Applications/IINA.app'),
                    ('VLC', '/Applications/VLC.app'),
                    ('QuickTime', '/System/Applications/QuickTime Player.app'),
                    ('System Default', ''),
                  ])
                    GlassPill(
                      chip: true,
                      action: true,
                      label: preset.$1,
                      prominent: _draft.preferredPlayerApp == preset.$2,
                      selected: _draft.preferredPlayerApp == preset.$2,
                      onTap: () {
                        _setText(_playerAppCtrl, preset.$2);
                        _updateDraft(
                          _draft.copyWith(preferredPlayerApp: preset.$2),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: GlassSpace.smPlus),
              _LabeledTextField(
                fieldKey: const Key('settings_player_app_field'),
                label: 'Custom Player .app Path (blank = system default)',
                controller: _playerAppCtrl,
                hintText: '/Applications/IINA.app',
                palette: palette,
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(preferredPlayerApp: v.trim())),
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
    required bool reduced,
  }) {
    final thumbBytes = stats?.thumbDiskBytes ?? 0;
    final vfsBytes = mount?.vfsCacheBytes ?? 0;
    final freeDiskBytes = mount?.freeDiskBytes ?? 0;

    final profile = RcloneProfile.match(_draft);
    final permanentCard = _SettingsSectionCard(
      title: 'Permanent Thumbnail Store',
      palette: palette,
      trailing: _StatusBadge(label: 'Protected', color: palette.statusGreen),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            formatBytes(thumbBytes),
            key: const Key('settings_thumb_store_size'),
            style: GlassText.display(
              color: palette.textPrimary,
              weight: FontWeight.w600,
              tabular: true,
            ),
          ),
          const SizedBox(height: GlassSpace.xs),
          Text(
            '${formatIntWithCommas(stats?.thumbsOk ?? 0)} / ${formatIntWithCommas(stats?.totalVideos ?? 0)} videos cached permanently',
            style: GlassText.caption(
              color: palette.textSecondary,
              tabular: true,
            ),
          ),
          const SizedBox(height: GlassSpace.xs),
          Text(
            'Last sync: ${formatIsoDateTime(stats?.lastSync)}',
            style: GlassText.caption(
              color: palette.textTertiary,
              tabular: true,
            ),
          ),
          const SizedBox(height: GlassSpace.xsPlus),
          Text(
            'Never touched by VFS cache clearing.',
            style: GlassText.caption(color: palette.statusGreen),
          ),
        ],
      ),
    );
    final vfsCard = _SettingsSectionCard(
      title: 'VFS Streaming Cache',
      palette: palette,
      trailing: _StatusBadge(
        label: mount?.vfsCachePolicy ?? '${_draft.vfsCacheMaxAge} sliding',
        color: palette.accentText,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            formatBytes(vfsBytes),
            key: const Key('settings_vfs_cache_size'),
            style: GlassText.display(
              color: palette.textPrimary,
              weight: FontWeight.w600,
              tabular: true,
            ),
          ),
          const SizedBox(height: GlassSpace.xs),
          Text(
            'Policy: ${mount?.vfsCachePolicy ?? '${_draft.vfsCacheMaxAge} sliding'}',
            key: const Key('settings_vfs_policy_label'),
            style: GlassText.caption(
              color: palette.textSecondary,
              tabular: true,
            ),
          ),
          const SizedBox(height: GlassSpace.smPlus),
          AnimatedSize(
            duration: GlassEnvironment.motionOf(context).base,
            curve: GlassMotion.standard,
            alignment: Alignment.topLeft,
            child: !_confirmingClearCache
                ? GlassPill(
                    key: const Key('settings_clear_vfs_button'),
                    action: true,
                    tint: _clearCacheCompleted
                        ? palette.statusGreen
                        : palette.statusRed,
                    prominent: _clearCacheCompleted,
                    onTap: controller.isClearingCache
                        ? null
                        : () => setState(() => _confirmingClearCache = true),
                    icon: _clearCacheCompleted
                        ? Icons.check_rounded
                        : Icons.delete_outline_rounded,
                    label: controller.isClearingCache
                        ? 'Clearing…'
                        : (_clearCacheCompleted
                              ? 'Cache Cleared'
                              : 'Clear Streaming Cache'),
                  )
                : Semantics(
                    liveRegion: true,
                    child: Container(
                      padding: const EdgeInsets.all(GlassSpace.smPlus),
                      decoration: BoxDecoration(
                        color: palette.statusRed.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(GlassRadii.control),
                        border: Border.all(
                          color: palette.statusRed.withValues(alpha: 0.35),
                          width: GlassEnvironment.hairlineOf(context),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Delete temporary VFS chunks? Permanent thumbnails are untouched.',
                            style: GlassText.caption(
                              color: palette.textPrimary,
                            ),
                          ),
                          const SizedBox(height: GlassSpace.sm),
                          Wrap(
                            spacing: GlassSpace.sm,
                            runSpacing: GlassSpace.xsPlus,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: <Widget>[
                              GlassPill(
                                key: const Key(
                                  'settings_confirm_clear_vfs_button',
                                ),
                                chip: true,
                                prominent: true,
                                tint: palette.statusRed,
                                onTap: controller.isClearingCache
                                    ? null
                                    : () =>
                                          unawaited(_handleConfirmClearCache()),
                                label: 'Confirm Clear',
                              ),
                              GlassPill(
                                chip: true,
                                borderless: true,
                                action: true,
                                onTap: () => setState(
                                  () => _confirmingClearCache = false,
                                ),
                                label: 'Cancel',
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SettingsSectionCard(
          title: 'Profile',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: GlassSpace.sm,
                runSpacing: GlassSpace.xsPlus,
                children: <Widget>[
                  for (final p in RcloneProfile.values)
                    GlassPill(
                      key: Key('settings_profile_${p.name}'),
                      chip: true,
                      action: p != RcloneProfile.custom,
                      label: p.label,
                      prominent: profile == p,
                      selected: profile == p,
                      onTap: p == RcloneProfile.custom
                          ? null
                          : () => _applyProfile(p),
                    ),
                ],
              ),
              _HelpText(switch (profile) {
                RcloneProfile.balanced => 'Measured streaming defaults.',
                RcloneProfile.performance => 'Balanced streaming, more transfer slots and larger upload chunks.',
                RcloneProfile.lowResource =>
                  'Smaller cache, buffers and fewer parallel jobs.',
                RcloneProfile.limitedBandwidth => 'Caps bandwidth at 2M up, 8M down (also slows playback) and keeps cache longer.',
                RcloneProfile.custom =>
                  'Your own values. Pick a profile to replace them.',
              }, palette),
            ],
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        _SegmentedStorageBar(
          key: const Key('settings_storage_comparison_bar'),
          permanentThumbBytes: thumbBytes,
          vfsStreamingBytes: vfsBytes,
          freeDiskBytes: freeDiskBytes,
          palette: palette,
        ),
        const SizedBox(height: GlassSpace.md),
        _responsiveFieldsRow(
          <Widget>[permanentCard, vfsCard],
          breakpoint: 520,
          spacing: GlassSpace.md,
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Standard',
          palette: palette,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _FieldLabel('VFS Cache Mode (--vfs-cache-mode)', palette),
              const SizedBox(height: GlassSpace.xsPlus),
              Wrap(
                spacing: GlassSpace.sm,
                runSpacing: GlassSpace.xsPlus,
                children: <Widget>[
                  for (final mode in const <String>[
                    'full',
                    'writes',
                    'minimal',
                    'off',
                  ])
                    GlassPill(
                      key: Key('settings_vfs_mode_$mode'),
                      chip: true,
                      action: true,
                      label: mode,
                      prominent: _draft.vfsCacheMode == mode,
                      selected: _draft.vfsCacheMode == mode,
                      onTap: () =>
                          _updateDraft(_draft.copyWith(vfsCacheMode: mode)),
                    ),
                ],
              ),
              const SizedBox(height: GlassSpace.md),
              _responsiveFieldsRow(<Widget>[
                _LabeledTextField(
                  fieldKey: const Key('settings_vfs_max_age_field'),
                  label: 'Max Age (e.g. 24h)',
                  controller: _vfsMaxAgeCtrl,
                  palette: palette,
                  help: 'How long unused cached chunks stay on disk.',
                  onChanged: (v) =>
                      _updateDraft(_draft.copyWith(vfsCacheMaxAge: v.trim())),
                ),
                _LabeledTextField(
                  fieldKey: const Key('settings_vfs_max_size_field'),
                  label: 'Max Cache Size (e.g. 4G)',
                  controller: _vfsMaxSizeCtrl,
                  palette: palette,
                  help: 'Disk space the streaming cache may use.',
                  onChanged: (v) =>
                      _updateDraft(_draft.copyWith(vfsCacheMaxSize: v.trim())),
                ),
                _LabeledTextField(
                  label: 'Min Free Space (e.g. 10G)',
                  controller: _vfsMinFreeCtrl,
                  palette: palette,
                  help: 'The cache shrinks to keep this much disk free.',
                  onChanged: (v) => _updateDraft(
                    _draft.copyWith(vfsCacheMinFreeSpace: v.trim()),
                  ),
                ),
              ], breakpoint: 500),
              const SizedBox(height: GlassSpace.smPlus),
              _responsiveFieldsRow(<Widget>[
                _LabeledTextField(
                  label: 'Dir Cache Time',
                  controller: _dirCacheTimeCtrl,
                  palette: palette,
                  help: 'How long folder listings are trusted.',
                  onChanged: (v) =>
                      _updateDraft(_draft.copyWith(dirCacheTime: v.trim())),
                ),
                _LabeledTextField(
                  label: 'Poll Interval',
                  controller: _pollIntervalCtrl,
                  palette: palette,
                  help: 'How often Drive is asked for changes.',
                  onChanged: (v) =>
                      _updateDraft(_draft.copyWith(pollInterval: v.trim())),
                ),
              ]),
              const SizedBox(height: GlassSpace.smPlus),
              _SettingsSwitchRow(
                title: 'Read-Only Mount (--read-only)',
                subtitle:
                    'Prevent accidental writes or deletes on mounted Drive',
                value: _draft.readOnly,
                palette: palette,
                onChanged: (v) => _updateDraft(_draft.copyWith(readOnly: v)),
              ),
            ],
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Advanced',
          palette: palette,
          trailing: GlassPill(
            key: const Key('settings_advanced_toggle'),
            chip: true,
            borderless: true,
            action: true,
            toggled: _advancedExpanded,
            label: _advancedExpanded ? 'Hide' : 'Show',
            onTap: () => setState(() => _advancedExpanded = !_advancedExpanded),
          ),
          child: AnimatedSize(
            duration: GlassEnvironment.motionOf(context).base,
            curve: GlassMotion.standard,
            alignment: Alignment.topCenter,
            child: !_advancedExpanded
                ? _HelpText(
                    'Read, network, upload and logging tuning.',
                    palette,
                  )
                : _buildAdvanced(palette),
          ),
        ),
      ],
    );
  }

  Widget _buildAdvanced(DriveGlassPalette palette) {
    Widget text(
      String label,
      TextEditingController ctrl,
      String help,
      RcloneBackendSettings Function(String v) apply,
    ) => _LabeledTextField(
      label: label,
      controller: ctrl,
      palette: palette,
      help: help,
      onChanged: (v) => _updateDraft(apply(v.trim())),
    );
    Widget row(List<Widget> children) => _responsiveFieldsRow(
      children,
      breakpoint: children.length >= 3 ? 500 : 420,
    );
    const gap = SizedBox(height: GlassSpace.smPlus);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _FieldLabel('Read', palette),
        const SizedBox(height: GlassSpace.xsPlus),
        row(<Widget>[
          text(
            'Read Chunk Size',
            _vfsChunkSizeCtrl,
            'First read per open file; doubles up to the limit.',
            (v) => _draft.copyWith(vfsReadChunkSize: v),
          ),
          text(
            'Read Chunk Limit',
            _vfsChunkLimitCtrl,
            'Largest read chunk.',
            (v) => _draft.copyWith(vfsReadChunkSizeLimit: v),
          ),
        ]),
        gap,
        row(<Widget>[
          text(
            'Read Ahead',
            _vfsReadAheadCtrl,
            'Extra data fetched past each read.',
            (v) => _draft.copyWith(vfsReadAhead: v),
          ),
          text(
            'Buffer Size',
            _bufferSizeCtrl,
            'Memory buffer per open file.',
            (v) => _draft.copyWith(bufferSize: v),
          ),
        ]),
        gap,
        _IntSliderRow(
          label: 'Read Chunk Streams',
          value: _draft.vfsReadChunkStreams,
          min: 0,
          max: 16,
          suffix: 'streams',
          palette: palette,
          help: 'Parallel chunk readers; 0 reads in order (measured faster).',
          onChanged: (v) =>
              _updateDraft(_draft.copyWith(vfsReadChunkStreams: v)),
        ),
        const SizedBox(height: GlassSpace.md),
        _FieldLabel('Network', palette),
        const SizedBox(height: GlassSpace.xsPlus),
        row(<Widget>[
          text(
            'Timeout',
            _timeoutCtrl,
            'Idle time before a stalled connection is dropped.',
            (v) => _draft.copyWith(timeout: v),
          ),
          text(
            'Connect Timeout',
            _conTimeoutCtrl,
            'Time allowed to open a connection.',
            (v) => _draft.copyWith(connectTimeout: v),
          ),
          text(
            'Pacer Min Sleep',
            _pacerCtrl,
            'Minimum gap between Drive API calls.',
            (v) => _draft.copyWith(drivePacerMinSleep: v),
          ),
        ]),
        gap,
        _IntSliderRow(
          label: 'Retries',
          value: _draft.retries,
          min: 1,
          max: 10,
          suffix: 'tries',
          palette: palette,
          help: 'Retries of a whole failed operation.',
          onChanged: (v) => _updateDraft(_draft.copyWith(retries: v)),
        ),
        gap,
        _IntSliderRow(
          label: 'Low-Level Retries',
          value: _draft.lowLevelRetries,
          min: 1,
          max: 100,
          suffix: 'tries',
          palette: palette,
          help: 'Retries of a single HTTP request.',
          onChanged: (v) => _updateDraft(_draft.copyWith(lowLevelRetries: v)),
        ),
        gap,
        _IntSliderRow(
          label: 'Transactions per Second Limit',
          value: _draft.tpsLimit,
          min: 0,
          max: 100,
          suffix: 'tps',
          palette: palette,
          help: 'Drive API calls per second; 0 is unlimited.',
          onChanged: (v) => _updateDraft(_draft.copyWith(tpsLimit: v)),
        ),
        gap,
        _SettingsSwitchRow(
          title: 'HTTP/2 to Drive',
          subtitle: 'rclone keeps HTTP/2 off for Drive by default.',
          value: _draft.driveHttp2,
          palette: palette,
          onChanged: (v) => _updateDraft(_draft.copyWith(driveHttp2: v)),
        ),
        const SizedBox(height: GlassSpace.md),
        _FieldLabel('Upload & Logging', palette),
        const SizedBox(height: GlassSpace.xsPlus),
        text(
          'Upload Chunk Size',
          _driveChunkCtrl,
          'Memory used is chunk × concurrent transfers.',
          (v) => _draft.copyWith(driveChunkSize: v),
        ),
        gap,
        _FieldLabel('Log Level', palette, live: true),
        const SizedBox(height: GlassSpace.xsPlus),
        Wrap(
          spacing: GlassSpace.sm,
          runSpacing: GlassSpace.xsPlus,
          children: <Widget>[
            for (final level in const <String>[
              'DEBUG',
              'INFO',
              'NOTICE',
              'ERROR',
            ])
              GlassPill(
                key: Key('settings_log_level_$level'),
                chip: true,
                action: true,
                label: level,
                prominent: _draft.logLevel == level,
                selected: _draft.logLevel == level,
                onTap: () => _updateDraft(_draft.copyWith(logLevel: level)),
              ),
          ],
        ),
        _HelpText('Detail written to the mount log.', palette),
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
                live: true,
                help: 'Parallel streams per download; new transfers use it.',
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(multiThreadStreams: v)),
              ),
              const SizedBox(height: GlassSpace.smPlus),
              _IntSliderRow(
                label: 'Max Concurrent Downloads',
                value: _draft.maxConcurrentDownloads,
                min: 1,
                max: 4,
                suffix: 'jobs',
                palette: palette,
                live: true,
                help: 'Transfers running at once; lowering never stops one.',
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(maxConcurrentDownloads: v)),
              ),
              const SizedBox(height: GlassSpace.smPlus),
              _IntSliderRow(
                label: 'Thumbnail Sync Concurrency',
                value: _draft.thumbSyncConcurrency,
                min: 4,
                max: 24,
                suffix: 'workers',
                palette: palette,
                live: true,
                help: 'Parallel thumbnail downloads during a sync.',
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(thumbSyncConcurrency: v)),
              ),
              const SizedBox(height: GlassSpace.md),
              _LabeledTextField(
                fieldKey: const Key('settings_bwlimit_field'),
                label: 'Bandwidth Limit (--bwlimit, blank = unlimited)',
                controller: _bwLimitCtrl,
                hintText: 'e.g. 50M or 2M:8M',
                palette: palette,
                live: true,
                help: 'One rate or UP:DOWN; it also slows playback.',
                onChanged: (v) =>
                    _updateDraft(_draft.copyWith(bwLimit: v.trim())),
              ),
            ],
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Startup Behavior',
          palette: palette,
          child: _SettingsSwitchRow(
            title: 'Auto-Sync Library on Launch',
            subtitle: 'Run incremental metadata & missing thumbnail sync automatically at startup',
            value: _draft.autoSyncOnLaunch,
            palette: palette,
            live: true,
            onChanged: (v) =>
                _updateDraft(_draft.copyWith(autoSyncOnLaunch: v)),
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        // Applies at once: view options are not part of the Apply draft.
        _SettingsSectionCard(
          title: 'Display Density',
          palette: palette,
          child: ValueListenableBuilder<GlassDensity>(
            valueListenable: widget.controller.density,
            builder: (context, density, _) =>
                GlassSegmentedControl<GlassDensity>(
                  selected: density,
                  onChanged: widget.controller.setDensity,
                  options: <GlassSegmentOption<GlassDensity>>[
                    for (final d in GlassDensity.values)
                      GlassSegmentOption<GlassDensity>(
                        key: Key('settings_density_${d.name}'),
                        value: d,
                        label: switch (d) {
                          GlassDensity.comfortable => 'Comfortable',
                          GlassDensity.compact => 'Compact',
                        },
                      ),
                  ],
                ),
          ),
        ),
      ],
    );
  }

  Widget _buildCommandAndLogsTab({
    required DriveGlassPalette palette,
    required GalleryController controller,
    required bool reduced,
  }) {
    final preview = _draft.buildServeNfsCommandPreview();
    final logs = controller.recentMountLogs;
    final logText = logs.isNotEmpty
        ? logs
        : 'No recent mount log lines recorded yet.';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _SettingsSectionCard(
          title: 'Diagnostics',
          palette: palette,
          child: DiagnosticsPanel(controller: controller, palette: palette),
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Generated rclone Command Preview',
          palette: palette,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              GlassPill(
                chip: true,
                borderless: true,
                action: true,
                onTap: () {
                  unawaited(widget.hostBridge.copyToClipboard(preview));
                  controller.showToast('Copied rclone command preview');
                },
                icon: Icons.content_copy_rounded,
                label: 'Copy',
              ),
              const SizedBox(width: GlassSpace.xs),
              GlassPill(
                chip: true,
                borderless: true,
                action: true,
                toggled: _commandPreviewExpanded,
                tooltip: _commandPreviewExpanded
                    ? 'Collapse command preview'
                    : 'Expand command preview',
                semanticLabel: _commandPreviewExpanded
                    ? 'Collapse command preview'
                    : 'Expand command preview',
                icon: _commandPreviewExpanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                onTap: () => setState(
                  () => _commandPreviewExpanded = !_commandPreviewExpanded,
                ),
              ),
            ],
          ),
          child: AnimatedSize(
            duration: GlassEnvironment.motionOf(context).base,
            curve: GlassMotion.standard,
            alignment: Alignment.topCenter,
            child: _commandPreviewExpanded
                ? Container(
                    key: const Key('settings_command_preview'),
                    padding: const EdgeInsets.all(GlassSpace.md),
                    decoration: BoxDecoration(
                      color: palette.wellSurface,
                      borderRadius: BorderRadius.circular(GlassRadii.control),
                      border: Border.all(
                        color: palette.hairlineBorder,
                        width: GlassEnvironment.hairlineOf(context),
                      ),
                    ),
                    child: StaticTextSemantics(
                      text: preview,
                      child: SelectableText(
                        preview,
                        style: GlassText.mono(color: palette.textPrimary),
                      ),
                    ),
                  )
                : Text(
                    'Collapsed — click expand to inspect generated rclone flags.',
                    style: GlassText.caption(color: palette.textTertiary),
                  ),
          ),
        ),
        const SizedBox(height: GlassSpace.md),
        _SettingsSectionCard(
          title: 'Recent rclone Mount Logs',
          palette: palette,
          trailing: GlassSpinRefreshPill(
            chip: true,
            borderless: true,
            busy: controller.isLoadingLogs,
            onTap: controller.isLoadingLogs
                ? null
                : () => unawaited(controller.refreshRecentMountLogs()),
            label: controller.isLoadingLogs ? 'Loading…' : 'Refresh',
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Container(
                key: const Key('settings_mount_logs'),
                constraints: const BoxConstraints(
                  maxHeight: GlassSheet.shortListMaxHeight,
                ),
                padding: const EdgeInsets.all(GlassSpace.smPlus),
                decoration: BoxDecoration(
                  color: palette.wellSurface,
                  borderRadius: BorderRadius.circular(GlassRadii.control),
                  border: Border.all(
                    color: palette.hairlineBorder,
                    width: GlassEnvironment.hairlineOf(context),
                  ),
                ),
                child: SingleChildScrollView(
                  // Its own storage entry: without one it shares the tab
                  // body's and overwrites the body's saved offset.
                  key: const PageStorageKey<String>('settings_mount_logs'),
                  child: StaticTextSemantics(
                    text: logText,
                    child: SelectableText(
                      logText,
                      style: GlassText.mono(
                        color: logs.isNotEmpty
                            ? palette.textSecondary
                            : palette.textTertiary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: GlassSpace.sm),
              Text(
                'App diagnostics log: ~/Library/Logs/glass-drive.log',
                style: GlassText.caption(color: palette.textTertiary),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

final RegExp _sizeBytesRegex = RegExp(
  r'^(\d+(?:\.\d+)?)([KMGTP]?)$',
  caseSensitive: false,
);

/// Bytes in an rclone size (`8M`, `1.5G`, binary units; bare numbers are
/// KiB), or null.
int? _bytes(String s) {
  final m = _sizeBytesRegex.firstMatch(s.trim());
  if (m == null) return null;
  final unit = m[2]!.toUpperCase();
  final exp = unit.isEmpty ? 1 : 'KMGTP'.indexOf(unit) + 1;
  return (double.parse(m[1]!) * math.pow(1024, exp)).round();
}

/// Risky but valid choices: shown as warnings, never blocking Apply.
@visibleForTesting
List<String> settingsWarnings(RcloneBackendSettings d) {
  final chunk = _bytes(d.driveChunkSize);
  return <String>[
    if (d.vfsReadChunkStreams > 0)
      'Read chunk streams above 0 measured slower on seeks.',
    if (d.driveHttp2) 'HTTP/2 to Drive is off in rclone by default; turning it on is untested here.',
    if (chunk != null && chunk * d.maxConcurrentDownloads > 256 << 20)
      'Upload chunk × concurrent transfers uses more than 256M of memory.',
  ];
}

class _LabeledTextField extends StatelessWidget {
  const _LabeledTextField({
    this.fieldKey,
    required this.label,
    required this.controller,
    required this.palette,
    required this.onChanged,
    this.hintText,
    this.live,
    this.help,
    this.enabled = true,
  });

  final Key? fieldKey;
  final bool enabled;
  final String label;
  final TextEditingController controller;
  final DriveGlassPalette palette;
  final ValueChanged<String> onChanged;
  final String? hintText;

  /// Badge: true "Live", false "Remount", null none.
  final bool? live;

  /// One-line explanation under the field.
  final String? help;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _FieldLabel(label, palette, live: live),
        const SizedBox(height: GlassSpace.xsPlus),
        GlassFieldBox(
          child: Semantics(
            textField: true,
            label: label,
            child: TextField(
              key: fieldKey,
              controller: controller,
              enabled: enabled,
              onChanged: onChanged,
              cursorColor: palette.accent,
              style: GlassText.body(
                color: enabled
                    ? palette.textPrimary
                    : palette.textPrimary.withValues(
                        alpha:
                            palette.textPrimary.a *
                            GlassControl.disabledOpacity,
                      ),
              ),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: hintText,
                hintStyle: GlassText.callout(color: palette.textTertiary),
              ),
            ),
          ),
        ),
        if (help != null) _HelpText(help!, palette),
      ],
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text, this.palette, {this.live});

  final String text;
  final DriveGlassPalette palette;
  final bool? live;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      text,
      style: GlassText.caption(
        color: palette.textSecondary,
        weight: FontWeight.w500,
      ),
    );
    final l = live;
    if (l == null) return label;
    return Row(
      children: <Widget>[
        Flexible(child: label),
        const SizedBox(width: GlassSpace.xsPlus),
        _ApplyBadge(live: l, palette: palette),
      ],
    );
  }
}

/// "Live" (applied without a remount) or "Remount".
class _ApplyBadge extends StatelessWidget {
  const _ApplyBadge({required this.live, required this.palette});

  final bool live;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) => GlassBadge(
    label: live ? 'Live' : 'Remount',
    color: live ? palette.statusGreen : palette.statusAmber,
  );
}

class _HelpText extends StatelessWidget {
  const _HelpText(this.text, this.palette);

  final String text;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: GlassSpace.xxs),
    child: Text(text, style: GlassText.caption(color: palette.textTertiary)),
  );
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
    this.live,
    this.help,
  });

  final String label;
  final int value;
  final int min;
  final int max;
  final String suffix;
  final DriveGlassPalette palette;
  final ValueChanged<int> onChanged;
  final bool? live;
  final String? help;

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
                style: GlassText.callout(
                  color: palette.textPrimary,
                  weight: FontWeight.w500,
                ),
              ),
            ),
            if (live != null) ...<Widget>[
              _ApplyBadge(live: live!, palette: palette),
              const SizedBox(width: GlassSpace.sm),
            ],
            Text(
              '$value $suffix',
              style: GlassText.captionStrong(
                color: palette.accentText,
                tabular: true,
              ),
            ),
          ],
        ),
        GlassSlider(
          semanticLabel: label,
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: max - min,
          value: value.clamp(min, max).toDouble(),
          semanticFormatterCallback: (v) => '${v.round()} $suffix',
          onChanged: (v) => onChanged(v.round()),
        ),
        if (help != null) _HelpText(help!, palette),
      ],
    );
  }
}

class _SettingsSwitchRow extends StatelessWidget {
  const _SettingsSwitchRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.palette,
    required this.onChanged,
    this.live,
  });

  final String title;
  final String subtitle;
  final bool value;
  final DriveGlassPalette palette;
  final ValueChanged<bool> onChanged;
  final bool? live;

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
                style: GlassText.callout(
                  color: palette.textPrimary,
                  weight: FontWeight.w500,
                ),
              ),
              if (live != null) _ApplyBadge(live: live!, palette: palette),
              const SizedBox(height: GlassSpace.xxs),
              Text(
                subtitle,
                style: GlassText.caption(color: palette.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: GlassSpace.sm),
        GlassSwitch(semanticLabel: title, value: value, onChanged: onChanged),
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
    final palette = DriveGlassPalette.of(context);
    return GlassBadge(
      label: message,
      color: color,
      icon: icon,
      radius: GlassRadii.control,
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.smPlus,
        vertical: GlassSpace.sm,
      ),
      textStyle: GlassText.caption(color: palette.textPrimary),
      liveRegion: true,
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
      padding: const EdgeInsets.all(GlassSpace.mdPlus),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.card),
        border: Border.all(
          color: palette.hairlineBorder,
          width: GlassEnvironment.hairlineOf(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: GlassSpace.sm,
            runSpacing: GlassSpace.xs,
            children: <Widget>[
              Text(
                'Local Disk Footprint',
                style: GlassText.calloutStrong(color: palette.textPrimary),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (freeDiskBytes > 0)
                    Padding(
                      padding: const EdgeInsets.only(right: GlassSpace.smPlus),
                      child: Text(
                        '${formatBytes(freeDiskBytes)} free on Mac',
                        key: const Key('settings_free_disk_space'),
                        style: GlassText.caption(
                          color: palette.textTertiary,
                          tabular: true,
                        ),
                      ),
                    ),
                  Text(
                    formatBytes(total),
                    style: GlassText.captionStrong(
                      color: palette.textSecondary,
                      tabular: true,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: GlassSpace.smPlus),
          ClipRRect(
            borderRadius: BorderRadius.circular(GlassRadii.pill),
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
                                  math.min(width - permWidth, width * vfsRatio),
                                )
                              : 0.0;
                          return Row(
                            children: <Widget>[
                              AnimatedContainer(
                                duration: GlassEnvironment.motionOf(context)
                                    .slow,
                                curve: GlassMotion.standard,
                                width: permWidth.clamp(0.0, width),
                                color: palette.statusGreen,
                              ),
                              if (permWidth > 0 && vfsWidth > 0)
                                const SizedBox(width: GlassSpace.xxs),
                              AnimatedContainer(
                                duration: GlassEnvironment.motionOf(context)
                                    .slow,
                                curve: GlassMotion.standard,
                                width: math.max(
                                  0.0,
                                  math.min(
                                    vfsWidth,
                                    width -
                                        permWidth -
                                        (permWidth > 0 ? GlassSpace.xxs : 0),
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
          const SizedBox(height: GlassSpace.sm),
          Wrap(
            spacing: GlassSpace.mdPlus,
            runSpacing: GlassSpace.xs,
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
          width: GlassSpace.sm,
          height: GlassSpace.sm,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color),
        ),
        const SizedBox(width: GlassSpace.xsPlus),
        Text(
          '$label · ',
          style: GlassText.caption(color: palette.textSecondary),
        ),
        Text(
          value,
          style: GlassText.captionStrong(
            color: palette.textPrimary,
            tabular: true,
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
      padding: const EdgeInsets.all(GlassSpace.mdPlus),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.card),
        border: Border.all(
          color: palette.hairlineBorder,
          width: GlassEnvironment.hairlineOf(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: GlassText.bodyStrong(color: palette.textPrimary),
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: GlassSpace.smPlus),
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
    return GlassBadge(
      label: label,
      color: color,
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.sm,
        vertical: GlassSpace.xs,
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
    final textScale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(GlassType.caption) /
          GlassType.caption,
    );
    return Row(
      children: <Widget>[
        SizedBox(
          width: (96.0 * textScale).clamp(96.0, 148.0),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GlassText.caption(color: palette.textTertiary),
          ),
        ),
        const SizedBox(width: GlassSpace.xs),
        Expanded(
          child: Tooltip(
            message: value,
            waitDuration: GlassAmbientMotion.tooltipWait,
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GlassText.callout(
                color: palette.textPrimary,
                weight: FontWeight.w500,
                tabular: true,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Spinner plus label for a [GlassPill] whose action is in flight.
class _BusyLabel extends StatelessWidget {
  const _BusyLabel({required this.palette, required this.label});

  final DriveGlassPalette palette;
  final String label;

  @override
  Widget build(BuildContext context) {
    final spinnerColor =
        IconTheme.of(context).color ?? palette.onFill(palette.accentFill);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(
          width: GlassControl.iconCaption,
          height: GlassControl.iconCaption,
          child: CircularProgressIndicator(color: spinnerColor),
        ),
        const SizedBox(width: GlassSpace.xsPlus),
        Text(label),
      ],
    );
  }
}
