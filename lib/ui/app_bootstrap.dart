import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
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
import '../core/tasks/task_models.dart';
import 'state/gallery_controller.dart';
import 'widgets/thumbnail_image.dart';
import '../data/drive_api_client.dart';
import '../data/drive_library_service_impl.dart';
import '../data/drive_rate_gate.dart';
import '../data/file_operations_service.dart';
import '../data/library_database.dart';
import '../data/network_watch.dart';
import '../data/operation_journal.dart';
import '../data/rclone_config.dart';
import '../core/platform/rclone_rc_client.dart';
import '../data/task_centre.dart';
import '../data/task_store.dart';
import '../data/thumbnail_fetcher.dart';
import '../data/transfer_runner.dart';
import '../data/upload_service.dart';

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
  String? dbPath,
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
    dbPath: dbPath,
    tasks: tasks,
    settings: () => c.backendSettings,
    // Replace uploads only once Drive has the old item in the Trash.
    trashExisting: (id) async {
      final OpResult op;
      try {
        op = await ops.trash([id], undoable: false);
      } on FileOpException catch (e) {
        // Refused before anything was journaled or sent to Drive.
        throw ReplaceTrashNotStarted(e);
      }
      if (!await op.settled) {
        throw StateError('Could not move the existing item to Trash');
      }
    },
    restoreExisting: (ids) => restoreReplaced(ops, drive, ids),
    onMessage: (m) => c.showToast(m, isError: true),
    kickSync: kickSync,
    rc: rc,
  );
  return (ops: ops, uploads: uploads, drive: drive);
}

/// Puts the originals of a failed upload Replace back from the Trash, each on
/// its own. One Drive no longer has is finished; any other failure throws once
/// the rest were tried, so the caller retries.
Future<void> restoreReplaced(
  FileOperationsService ops,
  DriveApiClient drive,
  List<String> ids,
) async {
  var failed = false;
  for (final id in ids) {
    try {
      // evenIfLive: the index may show the item live while Drive has it in
      // the Trash (the trash landed, its settle did not).
      final op = await ops.restore([id], undoable: false, evenIfLive: true);
      if (await op.settled) continue;
    } on FileOpException catch (e) {
      AppLogger.instance.warn('AppBootstrap', 'Could not restore $id', e);
    }
    try {
      if (await drive.get(id) == null) continue;
    } on DriveWriteError catch (e) {
      AppLogger.instance.warn('AppBootstrap', 'Could not ask about $id', e);
    }
    failed = true;
  }
  if (failed) throw StateError('Could not restore replaced items from Trash');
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

/// Assembles and owns the data-layer services, database, task centre, and
/// [GalleryController] outside of widget [State].
class AppBootstrap {
  AppBootstrap._({
    required this.libraryService,
    required this.hostBridge,
    required this.mountController,
    required this.controller,
    required this._taskCentre,
    required this._ownsLibraryService,
    required this._requestThumbnail,
    this._taskDb,
    this._rc,
    this._power,
    this._netPath,
    this._netWatch,
  }) {
    _unwireGate = wirePollGate(
      windowActive: hostBridge.windowActive,
      tasks: _taskCentre,
      power: _power,
      netPath: _netPath,
      setBackgroundWorkActive: (active) =>
          unawaited(hostBridge.setBackgroundWorkActive(active)),
    );
  }

  factory AppBootstrap.create({
    DriveLibraryService? libraryService,
    HostPlatformBridge? hostBridge,
    MountController? mountController,
    ThemeMode? initialThemeMode,
  }) => _createSync(
    libraryService: libraryService,
    hostBridge: hostBridge,
    mountController: mountController,
    initialThemeMode: initialThemeMode,
  );

  /// Asynchronous counterpart to [AppBootstrap.create] for cold launch:
  /// prepares the SQLite database directory, WAL mode, and schema off the UI
  /// isolate via [Isolate.run] before opening the live connection, so the
  /// first frame never blocks on filesystem or SQLite work.
  static Future<AppBootstrap> createAsync({
    DriveLibraryService? libraryService,
    HostPlatformBridge? hostBridge,
    MountController? mountController,
    ThemeMode? initialThemeMode,
  }) async {
    Object? preflightError;
    if (libraryService == null) {
      final dbPath = _defaultLibraryDbPath();
      try {
        await Isolate.run(() {
          final db = openLibraryDatabase(dbPath);
          try {
            ensureLibrarySchema(db);
          } finally {
            db.close();
          }
        });
      } on Object catch (e) {
        preflightError = e;
        AppLogger.instance.error(
          'DriveGlassApp',
          'Library database preflight failed',
          e,
        );
      }
    }
    return _createSync(
      libraryService: libraryService,
      hostBridge: hostBridge,
      mountController: mountController,
      initialThemeMode: initialThemeMode,
      preflightError: preflightError,
    );
  }

  static String _defaultLibraryDbPath() => p.join(
    requireHomeDir(),
    'Library',
    'Application Support',
    'DriveGallery',
    'library.db',
  );

  static AppBootstrap _createSync({
    DriveLibraryService? libraryService,
    HostPlatformBridge? hostBridge,
    MountController? mountController,
    ThemeMode? initialThemeMode,
    Object? preflightError,
  }) {
    final ownsLibraryService = libraryService == null;
    final lib = libraryService ?? createDriveLibraryService();
    final bridge = hostBridge ?? createHostPlatformBridge();
    final mount = mountController ?? createMountController();

    // Real DB, rc socket and pmset only for the real app; injected services
    // (tests) get an in-memory centre on the legacy downloader path.
    Object? dbError = preflightError;
    Database? taskDb;
    RcloneRcClient? rc;
    if (ownsLibraryService) {
      if (mount is MacosMountController) {
        rc = RcloneRcClient(mount.rcSocketPath);
      }
      // A locked or corrupt DB falls back to the in-memory task centre.
      if (dbError == null) {
        try {
          taskDb = openLibraryDatabase(_defaultLibraryDbPath());
        } catch (e) {
          dbError = e;
          AppLogger.instance.error(
            'DriveGlassApp',
            'Library database open failed',
            e,
          );
        }
      }
    }

    final transfers = TransferRunner(rc: rc, legacy: lib);
    // One gate for every Drive call: thumbnails, the task centre, file ops.
    final gate = DriveRateGate();
    void Function(String id)? onThumbUpdated;
    ThumbnailRunner? thumbs;
    var phase7Runners = const <TaskRunner>[];
    if (lib is DriveLibraryServiceImpl) {
      onThumbUpdated = (id) => ThumbnailImage.thumbnailLanded(
        thumbsDirPath: lib.thumbsDirPath,
        videoId: id,
      );
      lib.rateGate = gate;
      lib.hostBridge = bridge;
      lib.onThumbnailUpdated = onThumbUpdated;
      thumbs = lib.createThumbnailRunner(gate)..onLanded = onThumbUpdated;
      phase7Runners = lib.createPhase7Runners(
        bridge: bridge,
        onUpdated: onThumbUpdated,
      );
    }

    final real = taskDb != null && lib is DriveLibraryServiceImpl;
    final opRunner = real ? FileOpRunner() : null;
    final uploadRunner = real
        ? TransferRunner(rc: rc, kind: TransferRunner.uploadKind)
        : null;
    final taskCentre = TaskCentre(
      runners: [transfers, ?uploadRunner, ?opRunner, ?thumbs, ...phase7Runners],
      store: taskDb == null ? null : TaskStore(taskDb),
      rateGate: gate,
    );

    void Function(String fileId)? requestThumbnail;
    if (lib is DriveLibraryServiceImpl) {
      lib.taskCentre = taskCentre;
      requestThumbnail = (id) =>
          enqueueThumbnail(taskCentre, id, TaskClass.interactive);
    }

    PowerSource? power;
    if (ownsLibraryService) {
      power = PowerSource()..start(taskCentre.setOnBattery);
    }

    GoogleTokenManager? tokens;
    late final GalleryController controller;

    controller = GalleryController(
      libraryService: lib,
      hostBridge: bridge,
      mountController: mount,
      taskCentre: taskCentre,
      transfers: transfers,
      uploadTransfers: uploadRunner,
      rcRemountCheck: rc != null && mount is MacosMountController
          ? () => _rcNeedsRemount(rc!, mount.mountScriptPath)
          : null,
      remountCheck: ownsLibraryService && mount is MacosMountController
          ? mount.needsRemount
          : null,
      createFileServices:
          taskDb != null && opRunner != null && lib is DriveLibraryServiceImpl
          ? () {
              final s = controller.backendSettings;
              // Built once: AppState refuses a remote or rclone.conf change
              // while these services are live, so the identity stays fixed.
              final drive = DriveApiClient(
                tokens: tokens = GoogleTokenManager(
                  rcloneConfPath: s.rcloneConfigPath,
                  remoteName: s.remoteName.trim().isEmpty
                      ? 'gdrive'
                      : s.remoteName.trim(),
                ),
                gate: gate,
              );
              lib.driveApiClient = drive;
              return buildFileServices(
                db: taskDb!,
                dbPath: _defaultLibraryDbPath(),
                drive: drive,
                tasks: taskCentre,
                runner: opRunner,
                controller: controller,
                kickSync: () => lib.startSync(quiet: true),
                rc: rc,
              );
            }
          : null,
      initialThemeMode: initialThemeMode,
    );

    if (dbError != null) {
      controller.app.initError =
          'Could not open the library database: $dbError';
    }

    NetworkPathSource? netPath;
    NetworkWatch? netWatch;
    if (ownsLibraryService && rc != null) {
      final rcClient = rc;
      final source = netPath = NetworkPathSource();
      netWatch = NetworkWatch(
        paths: source.paths,
        probe: () => _probeRemote(rcClient, controller),
        tasks: taskCentre,
        progressOf: (id) =>
            transfers.progressOf(id) ?? uploadRunner?.progressOf(id),
        refreshToken: () async => tokens?.getToken(),
        pollPath: source.pollNow,
        onOnline: () =>
            unawaited(controller.app.retryPendingUploadRestorations()),
      );
      source.start();
    }

    if (ownsLibraryService) {
      controller.diagnostics = buildDiagnosticsSource(
        rc: rc,
        watch: netWatch,
        tokens: () => tokens,
      );
    }

    unawaited(controller.initialize());

    return AppBootstrap._(
      libraryService: lib,
      hostBridge: bridge,
      mountController: mount,
      controller: controller,
      taskCentre: taskCentre,
      ownsLibraryService: ownsLibraryService,
      requestThumbnail: requestThumbnail,
      taskDb: taskDb,
      rc: rc,
      power: power,
      netPath: netPath,
      netWatch: netWatch,
    );
  }

  final DriveLibraryService libraryService;
  final HostPlatformBridge hostBridge;
  final MountController mountController;
  final GalleryController controller;
  final TaskCentre _taskCentre;
  final bool _ownsLibraryService;
  final void Function(String fileId)? _requestThumbnail;
  final Database? _taskDb;
  final RcloneRcClient? _rc;
  final PowerSource? _power;
  final NetworkPathSource? _netPath;
  final NetworkWatch? _netWatch;

  void Function(String fileId)? get requestThumbnail => _requestThumbnail;

  late final VoidCallback _unwireGate;

  /// Gates background polling and macOS App Nap assertions on host activity.
  ///
  /// Keeps [PowerSource] and [NetworkPathSource] aligned with [windowActive]
  /// (keeping network polling on while a transfer is live), and notifies
  /// [setBackgroundWorkActive] while unpaused non-terminal tasks exist.
  /// Returns the unwire callback.
  @visibleForTesting
  static VoidCallback wirePollGate({
    required ValueListenable<bool> windowActive,
    required TaskCentre tasks,
    PowerSource? power,
    NetworkPathSource? netPath,
    void Function(bool active)? setBackgroundWorkActive,
  }) {
    bool? lastActiveWork;
    void update() {
      final active = windowActive.value;
      power?.setWindowActive(active);
      netPath?.setWindowActive(
        active ||
            tasks.live.any(
              (t) => GalleryController.isTransferTask(t) && !t.state.isTerminal,
            ),
      );
      final hasActiveWork = tasks.live.any((t) {
        if (t.state.isTerminal || t.state == TaskState.paused) return false;
        if (t.state == TaskState.running) return true;
        return t.cls == TaskClass.interactive ||
            (!tasks.queuePaused && !tasks.offline);
      });
      if (hasActiveWork != lastActiveWork) {
        lastActiveWork = hasActiveWork;
        setBackgroundWorkActive?.call(hasActiveWork);
      }
    }

    windowActive.addListener(update);
    tasks.addListener(update);
    update();
    return () {
      windowActive.removeListener(update);
      tasks.removeListener(update);
      if (lastActiveWork != false) {
        lastActiveWork = false;
        setBackgroundWorkActive?.call(false);
      }
    };
  }

  /// One read-only Drive call through rclone's own network path and auth.
  static Future<void> _probeRemote(
    RcloneRcClient rc,
    GalleryController controller,
  ) async {
    // A dead socket says nothing about the network; leave the queue alone.
    if (!await rc.isAvailable()) throw const ProbeSkipped();
    final name = controller.backendSettings.remoteName.trim();
    await rc.call('operations/about', {
      'fs': '${name.isEmpty ? 'gdrive' : name}:',
    }, NetworkWatch.probeTimeout);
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

  void dispose() {
    _unwireGate();
    controller.dispose();
    _power?.dispose();
    _netWatch?.dispose();
    _netPath?.dispose();
    final lib = libraryService;
    if (lib is DriveLibraryServiceImpl && lib.taskCentre == _taskCentre) {
      lib.taskCentre = null;
    }
    _taskCentre.dispose();
    _rc?.close();
    _taskDb?.close();
    if (_ownsLibraryService) {
      unawaited(libraryService.dispose());
    }
  }
}
