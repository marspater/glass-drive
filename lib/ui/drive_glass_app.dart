import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/platform/host_platform_bridge.dart';
import '../core/services/drive_library_service.dart';
import 'app_bootstrap.dart';
import 'theme/drive_glass_theme.dart';
import 'widgets/drive_glass_shell.dart';
import 'widgets/host_accessibility_scope.dart';
import 'widgets/motion_scope.dart';
import 'widgets/thumbnail_image.dart';

export 'app_bootstrap.dart' show buildDiagnosticsSource, buildFileServices;

/// Tunes Flutter's image cache for 120Hz scrolling across 3,700+ local
/// JPEG thumbnails while keeping memory strictly bounded.
void configureDriveGlassImageCache() {
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSize = 600;
  // Flutter counts 4 bytes per pixel; measured on the GPU a cached thumbnail
  // costs about 2.5x that, so a full cache is roughly 160 MB. Not a bound:
  // images still on screen stay resident outside this limit.
  cache.maximumSizeBytes = 64 << 20;
}

/// Root widget for Glass Drive.
///
/// Wraps [MaterialApp] strictly in a [ValueListenableBuilder] listening to
/// [GalleryController.accentColorNotifier] so video selection, search typing,
/// scrolling, or sync progress ticks NEVER rebuild [MaterialApp] or [ThemeData].
/// Uses [GlassDriveScrollBehavior] to disable Flutter's implicit desktop
/// scrollbars globally.
class DriveGlassApp extends StatefulWidget {
  const DriveGlassApp({
    super.key,
    this.libraryService,
    this.hostBridge,
    this.mountController,
    this.themeMode,
    this.onMaterialAppBuild,
  });

  final DriveLibraryService? libraryService;
  final HostPlatformBridge? hostBridge;
  final MountController? mountController;
  final ThemeMode? themeMode;

  /// Optional test hook invoked whenever [MaterialApp] itself rebuilds.
  final VoidCallback? onMaterialAppBuild;

  @override
  State<DriveGlassApp> createState() => _DriveGlassAppState();
}

class _DriveGlassAppState extends State<DriveGlassApp> {
  AppBootstrap? _bootstrap;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    configureDriveGlassImageCache();
    if (widget.libraryService != null) {
      _bootstrap = AppBootstrap.create(
        libraryService: widget.libraryService,
        hostBridge: widget.hostBridge,
        mountController: widget.mountController,
        initialThemeMode: widget.themeMode,
      );
    } else {
      unawaited(_initBootstrapAsync());
    }
  }

  Future<void> _initBootstrapAsync() async {
    final bootstrap = await AppBootstrap.createAsync(
      libraryService: widget.libraryService,
      hostBridge: widget.hostBridge,
      mountController: widget.mountController,
      initialThemeMode: widget.themeMode,
    );
    if (_disposed || !mounted) {
      bootstrap.dispose();
      return;
    }
    setState(() => _bootstrap = bootstrap);
  }

  @override
  void didUpdateWidget(covariant DriveGlassApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bootstrap = _bootstrap;
    if (bootstrap != null &&
        widget.themeMode != oldWidget.themeMode &&
        widget.themeMode != null) {
      bootstrap.controller.themeModeNotifier.value = widget.themeMode!;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _bootstrap?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bootstrap = _bootstrap;
    if (bootstrap == null) {
      return MaterialApp(
        title: 'Glass Drive',
        debugShowCheckedModeBanner: false,
        themeMode: widget.themeMode ?? ThemeMode.system,
        theme: ThemeData.light(),
        darkTheme: ThemeData.dark(),
        home: const SizedBox.shrink(),
      );
    }
    final controller = bootstrap.controller;
    final app = HostAccessibilityScope(
      accessibility: bootstrap.hostBridge.accessibility,
      child: ValueListenableBuilder<Color>(
        valueListenable: controller.accentColorNotifier,
        builder: (context, accent, shell) {
          return ValueListenableBuilder<ThemeMode>(
            valueListenable: controller.themeModeNotifier,
            builder: (context, themeMode, innerShell) {
              widget.onMaterialAppBuild?.call();
              return MaterialApp(
                title: 'Glass Drive',
                debugShowCheckedModeBanner: false,
                scrollBehavior: const GlassDriveScrollBehavior(),
                themeMode: themeMode,
                theme: DriveGlassTheme.build(
                  brightness: Brightness.light,
                  accentColor: accent,
                  hairline: GlassControl.hairlineForDpr(
                    MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0,
                  ),
                ),
                darkTheme: DriveGlassTheme.build(
                  brightness: Brightness.dark,
                  accentColor: accent,
                  hairline: GlassControl.hairlineForDpr(
                    MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0,
                  ),
                ),
                // Picked by MaterialApp when macOS Increase Contrast is on;
                // HostAccessibilityScope supplies the flag.
                highContrastTheme: DriveGlassTheme.build(
                  brightness: Brightness.light,
                  accentColor: accent,
                  highContrast: true,
                  hairline: GlassControl.hairlineForDpr(
                    MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0,
                  ),
                ),
                highContrastDarkTheme: DriveGlassTheme.build(
                  brightness: Brightness.dark,
                  accentColor: accent,
                  highContrast: true,
                  hairline: GlassControl.hairlineForDpr(
                    MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0,
                  ),
                ),
                builder: (context, child) => ValueListenableBuilder<bool>(
                  valueListenable: bootstrap.hostBridge.windowActive,
                  child: child,
                  builder: (context, windowActive, content) => MotionScope(
                    isWindowActive: windowActive,
                    child: content!,
                  ),
                ),
                home: innerShell,
              );
            },
            child: shell,
          );
        },
        // The shell listens to narrow notifiers itself and builds once here.
        child: DriveGlassShell(
          controller: controller,
          hostBridge: bootstrap.hostBridge,
        ),
      ),
    );
    final request = bootstrap.requestThumbnail;
    return request == null
        ? app
        : ThumbnailRequests(request: request, child: app);
  }
}
