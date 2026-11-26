import 'package:flutter/widgets.dart';

import '../models/drive_models.dart';

enum GlassVariant {
  sidebar,
  toolbar,
  hud,
  popover,
}

abstract class HostPlatformBridge {
  Future<int> getAccentColorArgb();
  Stream<int> get accentColorChanges;
  Future<bool> supportsLiquidGlass();
  Future<void> showQuickLook(String filePath);
  Future<bool> openInIina(String filePath);
  Future<bool> revealInFinder(String filePath);
  Future<bool> openUrl(String url);
  Future<void> copyToClipboard(String text);
  Future<void> setWindowTitle(String title);
  Future<void> performWindowDrag() async {}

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
}
