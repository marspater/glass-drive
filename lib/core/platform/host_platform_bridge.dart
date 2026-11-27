import 'package:flutter/widgets.dart';

import '../models/drive_models.dart';

enum GlassVariant { sidebar, toolbar, hud, popover }

abstract class HostPlatformBridge {
  Future<int> getAccentColorArgb();
  Stream<int> get accentColorChanges;
  Future<P3ColorData> getAccentColorP3();
  Stream<P3ColorData> get accentColorP3Changes;
  Future<bool> supportsLiquidGlass();
  Future<void> showQuickLook(String filePath);
  Future<bool> openInIina(String filePath);
  Future<bool> openInPlayer(String filePath, {String? playerAppPath});
  Future<bool> revealInFinder(String filePath);
  Future<bool> openUrl(String url);
  Future<bool> openTerminalWithCommand(String command);
  Future<void> copyToClipboard(String text);
  Future<void> setWindowTitle(String title);
  Future<void> performWindowDrag();

  Future<ThumbnailScoreResult?> scoreThumbnail(String path);

  Future<VideoFrameSampleResult> sampleVideoFrames({
    required String videoPath,
    required String destPath,
    List<double> positions = const <double>[0.1, 0.25, 0.5, 0.75, 0.9],
    int maxBytes = 20 * 1024 * 1024,
  });

  Future<bool> extractFrameAt({
    required String videoPath,
    required int timestampMs,
    required String destPath,
  });

  Widget buildGlassSurface({
    required GlassVariant variant,
    required BorderRadius borderRadius,
    Widget? child,
  });
}

abstract class MountController {
  Future<MountStatus> getStatus();
  Future<bool> ensureMounted();
  Future<MountStatus> startOrRestartMount();
  Future<int> clearVfsStreamingCache();
  Future<bool> updateMountHost(String newHost);
  Future<RcloneBackendSettings> loadSettings();

  /// [beforeRemount] runs right before the mount restarts, and only then.
  Future<MountApplyResult> applySettingsAndRemount(
    RcloneBackendSettings settings, {
    void Function()? beforeRemount,
  });
  Future<RcloneBackendSettings> resetSettingsToDefaults();
  Future<List<String>> listRemotes({
    String? rcloneBinaryPath,
    String? rcloneConfigPath,
  });
  Future<String> readRecentMountLogs({int maxLines = 40});
}
