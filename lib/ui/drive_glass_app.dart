import 'package:material_ui/material_ui.dart';

import '../core/platform/host_platform_bridge.dart';
import '../core/services/drive_library_service.dart';
import '../data/app_bootstrap.dart';
import 'theme/drive_glass_theme.dart';
import 'widgets/drive_glass_shell.dart';
import 'widgets/motion_scope.dart';
import 'widgets/thumbnail_image.dart';

export '../data/app_bootstrap.dart'
    show buildDiagnosticsSource, buildFileServices;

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
  late final AppBootstrap _bootstrap;

  @override
  void initState() {
    super.initState();
    configureDriveGlassImageCache();
    _bootstrap = AppBootstrap.create(
      libraryService: widget.libraryService,
      hostBridge: widget.hostBridge,
      mountController: widget.mountController,
      initialThemeMode: widget.themeMode,
    );
  }

  @override
  void didUpdateWidget(covariant DriveGlassApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.themeMode != oldWidget.themeMode && widget.themeMode != null) {
      _bootstrap.controller.themeModeNotifier.value = widget.themeMode!;
    }
  }

  @override
  void dispose() {
    _bootstrap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _bootstrap.controller;
    final app = ValueListenableBuilder<Color>(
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
              ),
              darkTheme: DriveGlassTheme.build(
                brightness: Brightness.dark,
                accentColor: accent,
              ),
              // Picked by MaterialApp when macOS Increase Contrast is on.
              highContrastTheme: DriveGlassTheme.build(
                brightness: Brightness.light,
                accentColor: accent,
                highContrast: true,
              ),
              highContrastDarkTheme: DriveGlassTheme.build(
                brightness: Brightness.dark,
                accentColor: accent,
                highContrast: true,
              ),
              builder: (context, child) => MotionScope(child: child!),
              home: innerShell,
            );
          },
          child: shell,
        );
      },
      // The shell listens to narrow notifiers itself and builds once here.
      child: DriveGlassShell(
        controller: controller,
        hostBridge: _bootstrap.hostBridge,
      ),
    );
    final request = _bootstrap.requestThumbnail;
    return request == null
        ? app
        : ThumbnailRequests(request: request, child: app);
  }
}
