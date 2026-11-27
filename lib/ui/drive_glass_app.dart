import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../core/logging/app_logger.dart';
import '../core/models/drive_models.dart';
import '../core/platform/host_platform_bridge.dart';
import '../core/platform/macos_mount_controller.dart';
import '../core/platform/network_path.dart';
import '../core/platform/platform_factory.dart';
import '../core/platform/power_source.dart';
import '../core/services/drive_library_service.dart';
import '../data/drive_api_client.dart';
import '../data/drive_library_service_impl.dart';
import '../data/drive_rate_gate.dart';
import '../data/file_operations_service.dart';
import '../data/library_database.dart';
import '../data/network_watch.dart';
import '../data/operation_journal.dart';
import '../data/rclone_config.dart';
import '../data/rclone_rc_client.dart';
import '../data/task_centre.dart';
import '../core/tasks/task_models.dart';
import '../data/task_store.dart';
import '../data/thumbnail_fetcher.dart';
import '../data/transfer_runner.dart';
import '../data/upload_service.dart';
import 'state/gallery_controller.dart';
import 'theme/drive_glass_theme.dart';
import 'widgets/drive_glass_shell.dart';
import 'widgets/motion_scope.dart';
import 'widgets/thumbnail_image.dart';

/// Tunes Flutter's image cache for 120Hz scrolling across 3,700+ local
/// JPEG thumbnails while keeping memory strictly bounded.
void configureDriveGlassImageCache() {
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSize = 600;
  cache.maximumSizeBytes = 180 << 20;
}

/// The file-operation stack on the library [db], wired to [controller]
/// (index refresh, conflict prompt, toasts). Call after migrations.
FileServices buildFileServices({
  required Database db,
  required DriveApiClient drive,
  required TaskCentre tasks,
  required FileOpRunner runner,
  required GalleryController controller,
  required Future<bool> Function() kickSync,
  RcloneRcClient? rc,
}) {
  final c = controller;
  final ops = FileOperationsService(
    db: db,
    journal: OperationJournal(db),
    drive: drive,
    tasks: tasks,
    runner: runner,
    rc: rc,
    onIndexChanged: () => unawaited(c.refreshAllAfterSync()),
    kickSync: kickSync,
    resolver: c.resolveConflict,
    onMessage: (m) => c.showToast(m, isError: true),
  );
  final uploads = UploadService(
    db: db,
    tasks: tasks,
    settings: () => c.backendSettings,
    // Replace uploads only once Drive has the old item in the Trash.
    trashExisting: (id) async {
      if (!await (await ops.trash([id])).settled) {
        throw StateError('Could not move the existing item to Trash');
      }
    },
    restoreExisting: (ids) async {
      if (!await (await ops.restore(ids)).settled) {
        throw StateError('Could not restore replaced items from Trash');
      }
    },
    onMessage: (m) => c.showToast(m, isError: true),
    kickSync: kickSync,
    rc: rc,
  );
  return (ops: ops, uploads: uploads, drive: drive);
}

/// What Settings > Diagnostics reads in the real app. [tokens] is read when
/// the test runs: the token manager exists only once file services are built.
DiagnosticsSource buildDiagnosticsSource({
  RcloneRcClient? rc,
  NetworkWatch? watch,
  required GoogleTokenManager? Function() tokens,
}) => DiagnosticsSource(
  rc: rc,
  watch: watch,
  refreshToken: () async {
    final t = tokens();
    if (t == null) throw StateError('Drive token manager not loaded yet');
    await t.getToken(forceRefresh: true);
  },
);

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
  late final DriveLibraryService _libraryService;
  late final HostPlatformBridge _hostBridge;
  late final MountController _mountController;
  late final bool _ownsLibraryService;
  late final GalleryController _controller;
  late final TaskCentre _taskCentre;
  Database? _taskDb;
  RcloneRcClient? _rc;
  PowerSource? _power;
  NetworkPathSource? _netPath;
  NetworkWatch? _netWatch;
  GoogleTokenManager? _tokens;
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
    Object? dbError;
    if (_ownsLibraryService) {
      if (mount is MacosMountController) {
        _rc = RcloneRcClient(mount.rcSocketPath);
      }
      // A locked or corrupt DB falls back to the in-memory task centre.
      try {
        _taskDb = openLibraryDatabase(
          p.join(
            requireHomeDir(),
            'Library',
            'Application Support',
            'DriveGallery',
            'library.db',
          ),
        );
      } catch (e) {
        dbError = e;
        AppLogger.instance.error(
          'DriveGlassApp',
          'Library database open failed',
          e,
        );
      }
    }
    final transfers = TransferRunner(rc: _rc, legacy: _libraryService);
    // One gate for every Drive call: thumbnails, the task centre, file ops.
    final gate = DriveRateGate();
    final lib = _libraryService;
    void Function(String id)? onThumbUpdated;
    ThumbnailRunner? thumbs;
    var phase7Runners = const <TaskRunner>[];
    if (lib is DriveLibraryServiceImpl) {
      onThumbUpdated = (id) => ThumbnailImage.thumbnailLanded(
        thumbsDirPath: lib.thumbsDirPath,
        videoId: id,
      );
      lib.hostBridge = _hostBridge;
      lib.onThumbnailUpdated = onThumbUpdated;
      thumbs = lib.createThumbnailRunner(gate)..onLanded = onThumbUpdated;
      phase7Runners = lib.createPhase7Runners(
        bridge: _hostBridge,
        onUpdated: onThumbUpdated,
      );
    }
    final db = _taskDb;
    // File ops and uploads exist only for the real library; tests with an
    // injected service never reach the user's data or Drive.
    final real = db != null && lib is DriveLibraryServiceImpl;
    final opRunner = real ? FileOpRunner() : null;
    final uploadRunner = real
        ? TransferRunner(rc: _rc, kind: TransferRunner.uploadKind)
        : null;
    _taskCentre = TaskCentre(
      runners: [transfers, ?uploadRunner, ?opRunner, ?thumbs, ...phase7Runners],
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
      uploadTransfers: uploadRunner,
      rcRemountCheck: rc != null && mount is MacosMountController
          ? () => _rcNeedsRemount(rc, mount.mountScriptPath)
          : null,
      remountCheck: _ownsLibraryService && mount is MacosMountController
          ? mount.needsRemount
          : null,
      createFileServices:
          db != null && opRunner != null && lib is DriveLibraryServiceImpl
          ? () => _fileServices(db, gate, opRunner, lib)
          : null,
      initialThemeMode: widget.themeMode,
    );
    if (dbError != null) {
      _controller.app.initError =
          'Could not open the library database: $dbError';
    }
    if (_ownsLibraryService && rc != null) {
      final source = _netPath = NetworkPathSource();
      _netWatch = NetworkWatch(
        paths: source.paths,
        probe: () => _probeRemote(rc),
        tasks: _taskCentre,
        progressOf: (id) =>
            transfers.progressOf(id) ?? uploadRunner?.progressOf(id),
        refreshToken: () async => _tokens?.getToken(),
        pollPath: source.pollNow,
        onOnline: () => unawaited(_controller.app.retryPendingUploadRestorations()),
      );
      source.start();
    }
    if (_ownsLibraryService) {
      _controller.diagnostics = buildDiagnosticsSource(
        rc: rc,
        watch: _netWatch,
        tokens: () => _tokens,
      );
    }
    unawaited(_controller.initialize());
  }

  /// One read-only Drive call through rclone's own network path and auth.
  Future<void> _probeRemote(RcloneRcClient rc) async {
    // A dead socket says nothing about the network; leave the queue alone.
    if (!await rc.isAvailable()) throw const ProbeSkipped();
    final name = _controller.backendSettings.remoteName.trim();
    await rc.call('operations/about', {
      'fs': '${name.isEmpty ? 'gdrive' : name}:',
    }, NetworkWatch.probeTimeout);
  }

  /// Runs after migrations (the journal reads `operations` at once) and after
  /// the settings load (the token manager takes their conf path and remote).
  FileServices _fileServices(
    Database db,
    DriveRateGate gate,
    FileOpRunner runner,
    DriveLibraryServiceImpl lib,
  ) {
    final s = _controller.backendSettings;
    // shortcut: a remote or rclone.conf change in Settings reaches the token
    // manager only after a relaunch; rebuild the client on change if needed.
    final drive = DriveApiClient(
      tokens: _tokens = GoogleTokenManager(
        rcloneConfPath: s.rcloneConfigPath,
        remoteName: s.remoteName.trim().isEmpty
            ? 'gdrive'
            : s.remoteName.trim(),
      ),
      gate: gate,
    );
    lib.driveApiClient = drive;
    return buildFileServices(
      db: db,
      drive: drive,
      tasks: _taskCentre,
      runner: runner,
      controller: _controller,
      kickSync: () => lib.startSync(quiet: true),
      rc: _rc,
    );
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
  void didUpdateWidget(covariant DriveGlassApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.themeMode != oldWidget.themeMode && widget.themeMode != null) {
      _controller.themeModeNotifier.value = widget.themeMode!;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _power?.dispose();
    _netWatch?.dispose();
    _netPath?.dispose();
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
        return ValueListenableBuilder<ThemeMode>(
          valueListenable: _controller.themeModeNotifier,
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
              builder: (context, child) => MotionScope(child: child!),
              home: innerShell,
            );
          },
          child: shell,
        );
      },
      // The shell listens to narrow notifiers itself and builds once here.
      child: DriveGlassShell(controller: _controller, hostBridge: _hostBridge),
    );
    final request = _requestThumbnail;
    return request == null
        ? app
        : ThumbnailRequests(request: request, child: app);
  }
}
