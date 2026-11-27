import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/models/drive_models.dart';
import '../core/platform/host_platform_bridge.dart';
import '../core/platform/macos_mount_controller.dart';
import '../core/platform/platform_factory.dart';
import '../core/platform/power_source.dart';
import '../core/services/drive_library_service.dart';
import '../data/drive_library_service_impl.dart';
import '../data/drive_rate_gate.dart';
import '../data/library_database.dart';
import '../data/rclone_rc_client.dart';
import '../data/task_centre.dart';
import '../core/tasks/task_models.dart';
import '../data/task_store.dart';
import '../data/thumbnail_fetcher.dart';
import '../data/transfer_runner.dart';
import 'state/gallery_controller.dart';
import 'theme/drive_glass_theme.dart';
import 'widgets/drive_glass_shell.dart';
import 'widgets/thumbnail_image.dart';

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
  late final TaskCentre _taskCentre;
  Database? _taskDb;
  RcloneRcClient? _rc;
  PowerSource? _power;
  void Function(String fileId)? _requestThumbnail;

  @override
  void initState() {
    super.initState();
    configureDriveGlassImageCache();
    _ownsLibraryService = widget.libraryService == null;
    _libraryService = widget.libraryService ?? createDriveLibraryService();
    _hostBridge = widget.hostBridge ?? createHostPlatformBridge();
    _mountController = widget.mountController ?? createMountController();
    final mount = _mountController;
    // Real DB, rc socket and pmset only for the real app; injected services
    // (tests) get an in-memory centre on the legacy downloader path.
    if (_ownsLibraryService) {
      if (mount is MacosMountController) {
        _rc = RcloneRcClient(mount.rcSocketPath);
      }
      _taskDb = openLibraryDatabase(
        p.join(
          requireHomeDir(),
          'Library',
          'Application Support',
          'DriveGallery',
          'library.db',
        ),
      );
    }
    final transfers = TransferRunner(rc: _rc, legacy: _libraryService);
    final gate = DriveRateGate();
    final lib = _libraryService;
    final thumbs = lib is DriveLibraryServiceImpl
        ? (lib.createThumbnailRunner(gate)
            ..onLanded = (id) => ThumbnailImage.thumbnailLanded(
              thumbsDirPath: lib.thumbsDirPath,
              videoId: id,
            ))
        : null;
    final db = _taskDb;
    _taskCentre = TaskCentre(
      runners: [transfers, ?thumbs],
      store: db == null ? null : TaskStore(db),
      rateGate: gate,
    );
    if (lib is DriveLibraryServiceImpl) {
      lib.taskCentre = _taskCentre;
      _requestThumbnail = (id) =>
          enqueueThumbnail(_taskCentre, id, TaskClass.interactive);
    }
    if (_ownsLibraryService) {
      _power = PowerSource()..start(_taskCentre.setOnBattery);
    }
    final rc = _rc;
    _controller = GalleryController(
      libraryService: _libraryService,
      hostBridge: _hostBridge,
      mountController: _mountController,
      taskCentre: _taskCentre,
      transfers: transfers,
      rcRemountCheck: rc != null && mount is MacosMountController
          ? () => _rcNeedsRemount(rc, mount.mountScriptPath)
          : null,
    );
    unawaited(_controller.initialize());
  }

  static Future<bool> _rcNeedsRemount(
    RcloneRcClient rc,
    String scriptPath,
  ) async {
    if (await rc.isAvailable()) return false;
    try {
      final script = await File(scriptPath).readAsString();
      return !RegExp(
        r'(?:^|\s)--rc(?:\s|\\|$)',
        multiLine: true,
      ).hasMatch(script);
    } on FileSystemException {
      return false; // no script yet: the first Apply writes one with rc
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _power?.dispose();
    final lib = _libraryService;
    if (lib is DriveLibraryServiceImpl && lib.taskCentre == _taskCentre) {
      lib.taskCentre = null;
    }
    _taskCentre.dispose();
    _rc?.close();
    _taskDb?.close();
    if (_ownsLibraryService) {
      unawaited(_libraryService.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = ValueListenableBuilder<Color>(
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
    final request = _requestThumbnail;
    return request == null
        ? app
        : ThumbnailRequests(request: request, child: app);
  }
}
