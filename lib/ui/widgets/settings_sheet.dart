import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';

/// Liquid Glass Settings sheet/popover (`GlassVariant.popover`).
///
/// Surfaces live RcloneDrive mount diagnostics, one-click Start/Restart/Remount,
/// clear separation of the Permanent Thumbnail Store vs Temporary rclone VFS
/// Streaming Cache (with 24h sliding cache policy and safe cache clear), and a
/// `MOUNT_HOST` viewer/editor.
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
    _hostController.dispose();
    super.dispose();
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
      setState(() => _hostDirty = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final controller = widget.controller;
    final mount = controller.mountStatus;
    final stats = controller.stats;
    final borderRadius = BorderRadius.circular(GlassRadii.popover);
    final mounted = mount?.mounted ?? false;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
      child: widget.hostBridge.buildGlassSurface(
        variant: GlassVariant.popover,
        borderRadius: borderRadius,
        child: DecoratedBox(
          key: const Key('settings_sheet_surface'),
          decoration: glassChromeDecoration(
            palette: palette,
            borderRadius: borderRadius,
            elevated: true,
          ),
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
                          label: mounted ? 'Mounted' : 'Offline',
                          color: mounted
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
                                      : controller.startOrRestartMount,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: palette.accent,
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
                                          mounted
                                              ? Icons.refresh_rounded
                                              : Icons.play_arrow_rounded,
                                          size: 16,
                                        ),
                                  label: Text(
                                    controller.isMountBusy
                                        ? 'Working…'
                                        : (mounted
                                            ? 'Restart / Remount'
                                            : 'Start Mount'),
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
                      // 2. Permanent Thumbnail Store vs Temporary VFS Streaming Cache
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
                                    formatBytes(stats?.thumbDiskBytes ?? 0),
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
                                    formatBytes(mount?.vfsCacheBytes ?? 0),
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
                                        foregroundColor: palette.statusRed,
                                        side: BorderSide(
                                          color: palette.statusRed
                                              .withValues(alpha: 0.45),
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
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 15,
                                      ),
                                      label: const Text(
                                        'Clear Streaming Cache',
                                        style: TextStyle(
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
                                                        : () async {
                                                            setState(
                                                              () =>
                                                                  _confirmingClearCache =
                                                                      false,
                                                            );
                                                            await controller
                                                                .clearVfsStreamingCache();
                                                          },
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
                      // 3. MOUNT_HOST Editor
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
                                FilledButton(
                                  key: const Key('settings_save_host_button'),
                                  onPressed: controller.isUpdatingHost
                                      ? null
                                      : _saveMountHost,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: palette.accent,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 11,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(9),
                                    ),
                                  ),
                                  child: Text(
                                    controller.isUpdatingHost
                                        ? 'Saving…'
                                        : 'Save & Remount',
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
