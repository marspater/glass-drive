import 'package:flutter/widgets.dart';

import '../models/drive_models.dart';

export '../models/drive_models.dart' show NativeMenuEntry, OpenWithApp;

enum GlassVariant { sidebar, toolbar, hud, popover }

abstract class HostPlatformBridge {
  Future<int> getAccentColorArgb();
  Stream<int> get accentColorChanges;
  Future<P3ColorData> getAccentColorP3();
  Stream<P3ColorData> get accentColorP3Changes;
  Future<bool> supportsLiquidGlass();
  Future<void> showQuickLook(String filePath);
  Future<void> showQuickLookFiles(
    List<String> filePaths, {
    int initialIndex = 0,
  });
  Future<bool> openInIina(String filePath);
  Future<bool> openInPlayer(
    String filePath, {
    String? playerAppPath,
    bool alreadyVerified = false,
  });
  Future<List<OpenWithApp>> getOpenWithApps(String filePath);
  Future<List<OpenWithApp>> getOpenWithAppsForExtension(String extension);
  Future<bool> openWithApp(
    String filePath,
    String appPath, {
    bool alreadyVerified = false,
  });
  Future<String?> showNativeContextMenu({
    required Offset position,
    required List<NativeMenuEntry> items,
    List<OpenWithApp> openWithApps = const <OpenWithApp>[],
  });
  Future<bool> startFileDrag(List<String> filePaths);
  Stream<List<String>> get droppedFilesStream;
  Future<bool> copyFilesToPasteboard(List<String> filePaths);
  Future<List<String>> readFilesFromPasteboard();
  Future<List<String>> pickFilesForUpload({
    bool allowDirectories = false,
    bool allowMultiple = true,
  });
  Future<String?> pickDownloadDirectory();
  Future<void> sendTaskNotification({
    required String title,
    required String body,
    String? identifier,
  });
  Future<bool> revealInFinder(String filePath);

  /// Moves a local file or folder to the Trash; false when it could not.
  Future<bool> moveToTrash(String path);
  Future<bool> openUrl(String url);
  Future<bool> openTerminalWithCommand(String command);
  Future<void> copyToClipboard(String text);
  Future<void> setWindowTitle(String title);
  Future<void> performWindowDrag();

  Future<ThumbnailScoreResult?> scoreThumbnail(String path);

  Future<VideoFrameSampleResult> sampleVideoFrames({
    required String videoPath,
    required String destPath,
    bool mountBacked = false,
    List<double> positions = const <double>[0.1, 0.25, 0.5, 0.75, 0.9],
  });

  Future<bool> extractFrameAt({
    required String videoPath,
    required int timestampMs,
    required String destPath,
    bool mountBacked = false,
  });

  Widget buildGlassSurface({
    required GlassVariant variant,
    required BorderRadius borderRadius,
    Brightness? brightness,
    bool elevated = false,
    Widget? child,
  });
}

abstract class MountController {
  Future<MountStatus> getStatus();
  Future<bool> ensureMounted({bool forceCheck = false});
  Future<MountStatus> startOrRestartMount();
  Future<void> warmVfsDirectory(String relPath);

  /// Stops the backend and unmounts, and stays unmounted: [ensureMounted]
  /// reports false until [startOrRestartMount] is called.
  Future<MountStatus> unmount();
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
