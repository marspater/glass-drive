import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../models/drive_models.dart';
import 'host_accessibility.dart';
import 'window_arrangement.dart';

export '../models/drive_models.dart' show NativeMenuEntry, OpenWithApp;
export 'host_accessibility.dart' show HostAccessibility;
export 'window_arrangement.dart';

/// Which layer of macOS chrome a glass surface belongs to.
///
/// Tahoe reserves Liquid Glass, with its refraction, for the navigation and
/// control layer ([sidebar], [toolbar], [hud], [popover]). Dense content that
/// carries long text columns — forms, dialogs, lists, inspectors — is the
/// content layer and takes the frost ([sheet], [inspector]): the same tint and
/// blur, no refraction under the text and no adaptive shadow.
enum GlassVariant { sidebar, toolbar, hud, popover, sheet, inspector }

enum DropOperation { copy, move }

/// What [HostPlatformBridge.recoverableReplace] did.
enum ReplaceOutcome {
  /// The destination does not hold the new content. What it held is still
  /// there, or in the Trash if the final rename failed.
  failed,

  /// The destination holds the new content.
  replaced,

  /// The destination holds the new content, but the source of a move could
  /// not be removed. The replacement is good and must not be rolled back.
  replacedSourceKept,
}

@immutable
class DroppedFilesEvent {
  const DroppedFilesEvent({required this.filePaths, required this.operation});

  final List<String> filePaths;
  final DropOperation operation;

  bool get isMove => operation == DropOperation.move;

  @override
  bool operator ==(Object other) =>
      other is DroppedFilesEvent &&
      other.operation == operation &&
      listEquals(other.filePaths, filePaths);

  @override
  int get hashCode => Object.hash(operation, Object.hashAll(filePaths));
}

@immutable
class DestinationCapabilities {
  const DestinationCapabilities({
    required this.exists,
    required this.isWritable,
    required this.isCaseSensitiveVolume,
    required this.hasCaseOnlyCollision,
    this.collidingName,
    this.availableBytes,
  });

  final bool exists;
  final bool isWritable;
  final bool isCaseSensitiveVolume;
  final bool hasCaseOnlyCollision;
  final String? collidingName;
  final int? availableBytes;

  @override
  bool operator ==(Object other) =>
      other is DestinationCapabilities &&
      other.exists == exists &&
      other.isWritable == isWritable &&
      other.isCaseSensitiveVolume == isCaseSensitiveVolume &&
      other.hasCaseOnlyCollision == hasCaseOnlyCollision &&
      other.collidingName == collidingName &&
      other.availableBytes == availableBytes;

  @override
  int get hashCode => Object.hash(
    exists,
    isWritable,
    isCaseSensitiveVolume,
    hasCaseOnlyCollision,
    collidingName,
    availableBytes,
  );
}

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
  Stream<DroppedFilesEvent> get droppedFilesEvents;

  /// Files being dragged over the window, or 0.
  ValueListenable<int> get hoveringFileCount;
  ValueListenable<bool> get windowActive;
  Stream<bool> get windowActiveChanges;

  /// The system display accessibility preferences, kept current.
  ValueListenable<HostAccessibility> get accessibility;
  Future<void> closeWindow();
  Future<bool> copyFilesToPasteboard(List<String> filePaths);
  Future<List<String>> readFilesFromPasteboard();
  Future<String?> pickDownloadDirectory();
  Future<void> sendTaskNotification({
    required String title,
    required String body,
    String? identifier,
  });
  Future<bool> revealInFinder(String filePath);

  /// Moves a local file or folder to the Trash; false when it could not.
  Future<bool> moveToTrash(String path);

  /// Atomically writes [bytes] to [destinationPath] via temp file + fsync + rename.
  Future<bool> atomicWriteBytes({
    required String destinationPath,
    required Uint8List bytes,
    bool trashExisting = false,
  });

  /// Replaces [destinationPath] with [sourcePath] recoverably (moving existing item to Trash first)
  /// using an atomic temp + fsync + rename write.
  Future<ReplaceOutcome> recoverableReplace({
    required String sourcePath,
    required String destinationPath,
    bool moveSource = false,
  });

  /// Inspects [destinationPath] for existence, write permissions, APFS case-only collisions,
  /// and available volume space.
  Future<DestinationCapabilities> inspectPathCapabilities(
    String destinationPath,
  );
  Future<bool> openUrl(String url);
  Future<bool> openTerminalWithCommand(String command);
  Future<void> copyToClipboard(String text);
  Future<void> setWindowTitle(String title);
  Future<void> performWindowDrag();

  /// Whether a press in the title bar drags the window.
  Future<void> setWindowMovable(bool movable);

  /// Updates whether macOS should keep timers active for queued background work.
  ///
  /// When [active] is `true`, the host holds a process activity assertion so
  /// App Nap does not throttle transfers or thumbnails while unfocused.
  Future<void> setBackgroundWorkActive(bool active);

  /// Fills the screen or takes half of it. The arrangement is [WindowArrangement]
  /// values the window's own minimum allows; a frame below it is not applied.
  Future<void> arrangeWindow(WindowArrangement arrangement);

  /// Expands the window to the visible frame, or back to the size it had.
  Future<void> zoomWindow();

  /// Back to the size the window had before it was filled, tiled or in full
  /// screen, which it leaves.
  Future<void> restoreWindowSize();

  /// The bordered full screen macOS offers, not a borderless takeover.
  Future<void> toggleWindowFullScreen();

  /// What a double-click on the title bar does, per `AppleActionOnDoubleClick`.
  /// The Flutter drag regions cover the title bar band, so AppKit never sees it.
  Future<void> performTitlebarDoubleClick();

  /// The window's current arrangement, for the Window menu's titles.
  ValueListenable<WindowChromeState> get windowChrome;

  /// Set [waitForTextModel] for background scans only: the first use after an
  /// install or OS update can take minutes. Without it, the studio-intro check
  /// is skipped until the model is ready.
  Future<ThumbnailScoreResult?> scoreThumbnail(
    String path, {
    bool waitForTextModel = false,
  });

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

  /// [beforeRemount] runs, and is awaited, right before the mount restarts,
  /// and only then.
  Future<MountApplyResult> applySettingsAndRemount(
    RcloneBackendSettings settings, {
    Future<void> Function()? beforeRemount,
  });
  Future<RcloneBackendSettings> resetSettingsToDefaults();
  Future<List<String>> listRemotes({
    String? rcloneBinaryPath,
    String? rcloneConfigPath,
  });
  Future<String> readRecentMountLogs({int maxLines = 40});
}
