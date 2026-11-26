import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';

/// Liquid Glass Settings sheet/popover (`GlassVariant.popover`).
///
/// Surfaces live RcloneDrive mount diagnostics, one-click Start/Restart/Remount
/// with completion checkmark feedback, a sleek segmented storage comparison bar
/// contrasting the Permanent Thumbnail Store vs Temporary VFS Streaming Cache
/// (24h sliding policy + confirmation-gated clear), and a `MOUNT_HOST` editor.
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
  late final TextEditingController _hostController;
  String? _hostValidationError;
  bool _confirmingClearCache = false;
  bool _hostDirty = false;

  bool _remountCompleted = false;
  bool _clearCacheCompleted = false;
  bool _saveHostCompleted = false;

  Timer? _remountFeedbackTimer;
  Timer? _clearFeedbackTimer;
  Timer? _saveHostFeedbackTimer;

  @override
  void initState() {
    super.initState();
    _hostController = TextEditingController(
      text: widget.controller.mountStatus?.mountHost ?? '',
    );
    widget.controller.addListener(_syncHostFieldFromStatus);
  }

  @override
  void didUpdateWidget(covariant SettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncHostFieldFromStatus);
      widget.controller.addListener(_syncHostFieldFromStatus);
      _syncHostFieldFromStatus();
    }
  }

  void _syncHostFieldFromStatus() {
    if (_hostDirty) return;
    final latest = widget.controller.mountStatus?.mountHost;
    if (latest != null && latest != _hostController.text) {
      _hostController.text = latest;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncHostFieldFromStatus);
    _remountFeedbackTimer?.cancel();
    _clearFeedbackTimer?.cancel();
    _saveHostFeedbackTimer?.cancel();
    _hostController.dispose();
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

  Future<void> _saveMountHost() async {
    final trimmed = _hostController.text.trim();
    if (!RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(trimmed)) {
      setState(() {
        _hostValidationError =
            'Use a valid hostname (letters, digits, dots, and hyphens only).';
      });
      return;
    }
    setState(() => _hostValidationError = null);
    final ok = await widget.controller.updateMountHost(trimmed);
    if (ok && mounted) {
      _saveHostFeedbackTimer?.cancel();
      setState(() {
        _hostDirty = false;
        _saveHostCompleted = true;
      });
      _saveHostFeedbackTimer = Timer(const Duration(milliseconds: 1800), () {
        if (mounted) setState(() => _saveHostCompleted = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final controller = widget.controller;
    final mount = controller.mountStatus;
    final stats = controller.stats;
    final borderRadius = BorderRadius.circular(GlassRadii.popover);
    final isMounted = mount?.mounted ?? false;
    final thumbBytes = stats?.thumbDiskBytes ?? 0;
    final vfsBytes = mount?.vfsCacheBytes ?? 0;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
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
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 16, 12),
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
                            'Drive Glass Settings',
                            style: TextStyle(
                              fontFamily: DriveGlassTheme.displayFont,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.3,
                              color: palette.textPrimary,
                            ),
                          ),
                          Text(
                            'Mount diagnostics, permanent library, and VFS cache',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: palette.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Tooltip(
                      message: 'Refresh status',
                      child: IconButton(
                        onPressed: () {
                          controller.refreshMountStatus();
                          controller.refreshStats();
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
              Divider(
                height: 1,
                thickness: 0.75,
                color: palette.hairlineBorder,
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      // 1. Live Mount Status Card
                      _SettingsSectionCard(
                        title: 'RcloneDrive Mount',
                        palette: palette,
                        trailing: _StatusBadge(
                          label: isMounted ? 'Mounted' : 'Offline',
                          color: isMounted
                              ? palette.statusGreen
                              : palette.statusAmber,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _KeyValueRow(
                              label: 'Mount Point',
                              value: mount?.mountDir ??
                                  controller.libraryService.mountDirPath,
                              palette: palette,
                            ),
                            const SizedBox(height: 6),
                            _KeyValueRow(
                              label: 'Active Host',
                              value: mount?.mountHost ?? '—',
                              palette: palette,
                            ),
                            const SizedBox(height: 6),
                            _KeyValueRow(
                              label: 'LaunchAgent',
                              value: (mount?.launchAgentLoaded ?? false)
                                  ? 'Loaded (com.marspater.rclone-gdrive)'
                                  : 'Not Loaded',
                              palette: palette,
                            ),
                            if (mount?.error != null &&
                                mount!.error!.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: palette.statusRed
                                      .withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: palette.statusRed
                                        .withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Text(
                                  mount.error!,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: palette.statusRed,
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            Row(
                              children: <Widget>[
                                FilledButton.icon(
                                  key: const Key('settings_remount_button'),
                                  onPressed: controller.isMountBusy
                                      ? null
                                      : _handleRemount,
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
                                  icon: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 160),
                                    child: controller.isMountBusy
                                        ? const SizedBox(
                                            key: ValueKey<String>('loading'),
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
                                            key: ValueKey<String>(
                                              _remountCompleted
                                                  ? 'done'
                                                  : 'idle',
                                            ),
                                            size: 16,
                                          ),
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
                      const SizedBox(height: 14),
                      // 2. Segmented Storage Comparison Bar
                      _SegmentedStorageBar(
                        key: const Key('settings_storage_comparison_bar'),
                        permanentThumbBytes: thumbBytes,
                        vfsStreamingBytes: vfsBytes,
                        palette: palette,
                      ),
                      const SizedBox(height: 12),
                      // 3. Permanent Thumbnail Store vs Temporary VFS Streaming Cache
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
                                    style: DriveGlassTheme.tabularStyle
                                        .copyWith(
                                      fontFamily: DriveGlassTheme.displayFont,
                                      fontSize: 22,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.5,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${formatIntWithCommas(stats?.thumbsOk ?? 0)} / ${formatIntWithCommas(stats?.totalVideos ?? 0)} videos cached permanently',
                                    style: DriveGlassTheme.tabularStyle
                                        .copyWith(
                                      fontSize: 11.5,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Last sync: ${formatIsoDateTime(stats?.lastSync)}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: palette.textTertiary,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Saved in DriveGallery/thumbs. Never touched by cache clearing.',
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
                                label: mount?.vfsCachePolicy ?? '24h sliding',
                                color: palette.accent,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    formatBytes(vfsBytes),
                                    key: const Key('settings_vfs_cache_size'),
                                    style: DriveGlassTheme.tabularStyle
                                        .copyWith(
                                      fontFamily: DriveGlassTheme.displayFont,
                                      fontSize: 22,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: -0.5,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Temporary rclone streaming chunks',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Policy: ${mount?.vfsCachePolicy ?? '24h sliding'}',
                                    key: const Key('settings_vfs_policy_label'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: palette.textTertiary,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  if (!_confirmingClearCache)
                                    OutlinedButton.icon(
                                      key: const Key(
                                        'settings_clear_vfs_button',
                                      ),
                                      onPressed: controller.isClearingCache
                                          ? null
                                          : () => setState(
                                                () => _confirmingClearCache =
                                                    true,
                                              ),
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
                                          borderRadius:
                                              BorderRadius.circular(9),
                                        ),
                                      ),
                                      icon: AnimatedSwitcher(
                                        duration:
                                            const Duration(milliseconds: 160),
                                        child: controller.isClearingCache
                                            ? SizedBox(
                                                key: const ValueKey<String>(
                                                  'clearing',
                                                ),
                                                width: 13,
                                                height: 13,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 1.8,
                                                  color: palette.statusRed,
                                                ),
                                              )
                                            : Icon(
                                                _clearCacheCompleted
                                                    ? Icons.check_rounded
                                                    : Icons
                                                        .delete_outline_rounded,
                                                key: ValueKey<bool>(
                                                  _clearCacheCompleted,
                                                ),
                                                size: 15,
                                              ),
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
                                        color: palette.statusRed
                                            .withValues(alpha: 0.10),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: palette.statusRed
                                              .withValues(alpha: 0.35),
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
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
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: <Widget>[
                                              FilledButton(
                                                key: const Key(
                                                  'settings_confirm_clear_vfs_button',
                                                ),
                                                onPressed:
                                                    controller.isClearingCache
                                                        ? null
                                                        : _handleConfirmClearCache,
                                                style: FilledButton.styleFrom(
                                                  backgroundColor:
                                                      palette.statusRed,
                                                  foregroundColor: Colors.white,
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 10,
                                                    vertical: 6,
                                                  ),
                                                  minimumSize: Size.zero,
                                                  tapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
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
                                                  () => _confirmingClearCache =
                                                      false,
                                                ),
                                                style: TextButton.styleFrom(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 8,
                                                    vertical: 6,
                                                  ),
                                                  minimumSize: Size.zero,
                                                  tapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                ),
                                                child: Text(
                                                  'Cancel',
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    color:
                                                        palette.textSecondary,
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
                      const SizedBox(height: 14),
                      // 4. MOUNT_HOST Editor
                      _SettingsSectionCard(
                        title: 'MOUNT_HOST Configuration',
                        palette: palette,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Text(
                              'NFS/WebDAV mount host written to ~/.local/bin/rclone-gdrive-mount.sh',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: palette.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: TextField(
                                    key: const Key('settings_mount_host_field'),
                                    controller: _hostController,
                                    onChanged: (_) {
                                      setState(() {
                                        _hostDirty = true;
                                        _hostValidationError = null;
                                        _saveHostCompleted = false;
                                      });
                                    },
                                    onSubmitted: (_) => _saveMountHost(),
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: palette.textPrimary,
                                    ),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      hintText: 'e.g. drive.localhost',
                                      hintStyle: TextStyle(
                                        color: palette.textTertiary,
                                      ),
                                      filled: true,
                                      fillColor: palette.controlSurface,
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 10,
                                      ),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(9),
                                        borderSide: BorderSide(
                                          color: palette.hairlineBorder,
                                        ),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(9),
                                        borderSide: BorderSide(
                                          color: palette.hairlineBorder,
                                        ),
                                      ),
                                      focusedBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(9),
                                        borderSide: BorderSide(
                                          color: palette.accentBorder,
                                          width: 1.2,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                FilledButton.icon(
                                  key: const Key('settings_save_host_button'),
                                  onPressed: controller.isUpdatingHost
                                      ? null
                                      : _saveMountHost,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: _saveHostCompleted
                                        ? palette.statusGreen
                                        : palette.accent,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 11,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(9),
                                    ),
                                  ),
                                  icon: controller.isUpdatingHost
                                      ? const SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : Icon(
                                          _saveHostCompleted
                                              ? Icons.check_rounded
                                              : Icons.save_rounded,
                                          size: 15,
                                        ),
                                  label: Text(
                                    controller.isUpdatingHost
                                        ? 'Saving…'
                                        : (_saveHostCompleted
                                            ? 'Saved'
                                            : 'Save & Remount'),
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_hostValidationError != null) ...<Widget>[
                              const SizedBox(height: 6),
                              Text(
                                _hostValidationError!,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: palette.statusRed,
                                ),
                              ),
                            ],
                          ],
                        ),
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
}

/// Visual segmented comparison bar contrasting Permanent Thumbnail Store
/// (protected, emerald green) against Temporary VFS Streaming Cache (accent).
class _SegmentedStorageBar extends StatelessWidget {
  const _SegmentedStorageBar({
    super.key,
    required this.permanentThumbBytes,
    required this.vfsStreamingBytes,
    required this.palette,
  });

  final int permanentThumbBytes;
  final int vfsStreamingBytes;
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
