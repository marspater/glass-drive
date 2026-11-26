import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/platform/host_platform_bridge.dart';
import '../core/platform/platform_factory.dart';
import '../core/services/drive_library_service.dart';
import '../data/drive_library_service_impl.dart';
import 'state/gallery_controller.dart';
import 'theme/drive_glass_theme.dart';
import 'widgets/drive_glass_shell.dart';

/// Tunes Flutter's image cache for 120Hz scrolling across 3,700+ local
/// JPEG thumbnails while keeping memory strictly bounded.
void configureDriveGlassImageCache() {
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSize = 600;
  cache.maximumSizeBytes = 180 << 20;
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
    this.themeMode = ThemeMode.system,
    this.onMaterialAppBuild,
  });

  final DriveLibraryService? libraryService;
  final HostPlatformBridge? hostBridge;
  final MountController? mountController;
  final ThemeMode themeMode;

  /// Optional test hook invoked whenever [MaterialApp] itself rebuilds.
  final VoidCallback? onMaterialAppBuild;

  @override
  State<DriveGlassApp> createState() => _DriveGlassAppState();
}

class _DriveGlassAppState extends State<DriveGlassApp> {
  late final DriveLibraryService _libraryService;
  late final HostPlatformBridge _hostBridge;
  late final MountController _mountController;
  late final bool _ownsLibraryService;
  late final GalleryController _controller;

  @override
  void initState() {
    super.initState();
    configureDriveGlassImageCache();
    _ownsLibraryService = widget.libraryService == null;
    _libraryService = widget.libraryService ?? createDriveLibraryService();
    _hostBridge = widget.hostBridge ?? createHostPlatformBridge();
    _mountController = widget.mountController ?? createMountController();
    _controller = GalleryController(
      libraryService: _libraryService,
      hostBridge: _hostBridge,
      mountController: _mountController,
    );
    unawaited(_controller.initialize());
  }

  @override
  void dispose() {
    _controller.dispose();
    if (_ownsLibraryService) {
      unawaited(_libraryService.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Color>(
      valueListenable: _controller.accentColorNotifier,
      builder: (context, accent, shell) {
        widget.onMaterialAppBuild?.call();
        return MaterialApp(
          title: 'Glass Drive',
          debugShowCheckedModeBanner: false,
          scrollBehavior: const GlassDriveScrollBehavior(),
          themeMode: widget.themeMode,
          theme: DriveGlassTheme.build(
            brightness: Brightness.light,
            accentColor: accent,
          ),
          darkTheme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: accent,
          ),
          home: shell,
        );
      },
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          return DriveGlassShell(
            controller: _controller,
            hostBridge: _hostBridge,
          );
        },
      ),
    );
  }
}
