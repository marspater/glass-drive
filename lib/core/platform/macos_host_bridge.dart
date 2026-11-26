import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'host_platform_bridge.dart';

class MacosHostBridge implements HostPlatformBridge {
  final StreamController<int> _accentController =
      StreamController<int>.broadcast();

  @override
  Future<int> getAccentColorArgb() async => 0xFF007AFF;

  @override
  Stream<int> get accentColorChanges => _accentController.stream;

  @override
  Future<bool> supportsLiquidGlass() async => false;

  @override
  Future<void> showQuickLook(String filePath) async {}

  @override
  Future<bool> openInIina(String filePath) async => false;

  @override
  Future<bool> revealInFinder(String filePath) async => false;

  @override
  Future<bool> openUrl(String url) async => false;

  @override
  Future<void> copyToClipboard(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  @override
  Future<void> setWindowTitle(String title) async {}

  @override
  Widget buildGlassSurface({
    required GlassVariant variant,
    required BorderRadius borderRadius,
    Widget? child,
  }) {
    final isDark = PlatformDispatcher.instance.platformBrightness == Brightness.dark;
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: (isDark ? const Color(0xFF1C1C1E) : const Color(0xFFF5F5F7))
                .withValues(alpha: 0.72),
            borderRadius: borderRadius,
          ),
          child: child,
        ),
      ),
    );
  }
}
