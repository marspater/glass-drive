import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/glass_tokens.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';

import 'dart:ui' show ColorSpace;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tasks/fakes.dart' show FakeRunner;
import 'fakes.dart';

const _busyId = 'busy';
const _studioId = 'folder_studio';
const _busyName = 'Now Busy';

/// Drive answers per folder; unlisted folders are empty.
class _CheckingDrive extends FakeShareDrive {
  final Set<String> notEmpty = <String>{};

  @override
  Future<bool> isFolderEmpty(String folderId) async =>
      !notEmpty.contains(folderId);
}

CleanupReport _report(List<DriveFolder> emptyFolders) => CleanupReport(
  suggestions: const <CleanupSuggestion>[],
  duplicates: const DuplicateScanResult(
    groups: <DuplicateGroup>[],
    totalReclaimableBytes: 0,
    scannedFiles: 0,
    elapsedMs: 0,
  ),
  emptyFolders: emptyFolders,
  driveTrashBytes: 0,
  driveTrashCount: 0,
  vfsCacheBytes: 0,
  thumbnailCacheBytes: 0,
  thumbnailCacheFiles: 0,
  orphanedThumbnailBytes: 0,
  orphanedThumbnailFiles: 0,
  largestFiles: const <DriveFile>[],
  oldestFiles: const <DriveFile>[],
  totalReclaimableBytes: 0,
);

DriveFolder _folder(String id, String name) => DriveFolder(
  id: id,
  name: name,
  parentId: 'root',
  relPath: name,
  directCount: 0,
  totalCount: 0,
);

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late FakeFileOps ops;
  late FakeUploads uploads;
  late _CheckingDrive drive;
  late FakeMountController mount;
  late GalleryController c;

  GalleryController build({
    FakeDriveLibraryService? library,
    List<TaskRunner> runners = const <TaskRunner>[],
  }) {
    lib = library ?? FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    mount = FakeMountController();
    centre = TaskCentre(runners: runners);
    ops = FakeFileOps();
    uploads = FakeUploads();
    drive = _CheckingDrive();
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: mount,
      taskCentre: centre,
      createFileServices: () => (ops: ops, uploads: uploads, drive: drive),
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    return c;
  }

  Future<void> start(
    WidgetTester tester, {
    List<TaskRunner> runners = const <TaskRunner>[],
  }) async {
    build(runners: runners);
    await c.initialize();
    await tester.pump();
  }

  Iterable<String> toasts() => c.app.toasts.value.map((t) => t.message);

  testWidgets('A1: the mount folder or a folder holding it is never uploaded', (
    tester,
  ) async {
    await start(tester);
    final mountDir = lib.mountDirPath;
    await c.app.handleDroppedFiles(<String>[mountDir, p.dirname(mountDir)]);
    await tester.pump();
    expect(uploads.plans, isEmpty);
    expect(toasts().where((m) => m.contains('RcloneDrive')), hasLength(1));
  });

  testWidgets('A13: pasting a copied Drive file copies it on Drive', (
    tester,
  ) async {
    await start(tester);
    c.navigateToFolder(_studioId);
    await tester.pump();
    final mountDir = lib.mountDirPath;
    host.pasteboardFiles = <String>[
      p.join(mountDir, 'Trips/Shinkansen Arrival.mp4'),
      p.join(mountDir, 'not indexed.mp4'),
      '/tmp/outside.mov',
    ];
    expect(await c.app.pasteFilesFromPasteboard(), isTrue);
    await tester.pump();
    expect(ops.calls, contains('copy vid_trips_main folder_studio'));
    expect(
      lib.relinkedLocalPaths,
      contains(p.join(mountDir, 'not indexed.mp4')),
    );
    expect(uploads.plans.single.$1, <String>['/tmp/outside.mov']);
  });

  testWidgets('A5: a tab inside a trashed folder leaves it, and New Folder '
      'refuses a folder that is gone', (tester) async {
    await start(tester);
    c.navigateToFolder('folder_kyoto');
    await tester.pump();
    await c.app.trashItems(<String>['folder_trips']);
    await tester.pump();
    expect(c.app.browser.query.folderId, isEmpty);

    // A folder the index knows is in the Trash, or under a trashed one.
    uploads.trashedFolders.add('gone_folder');
    c.navigateToFolder('gone_folder');
    await tester.pump();
    expect(c.app.newFolderRefusal, isNotNull);
    c.navigateToFolder(_studioId);
    await tester.pump();
    expect(c.app.newFolderRefusal, isNull);
  });

  testWidgets('A7: an eject pauses waiting transfers too and resumes only '
      'what it paused', (tester) async {
    final runner = FakeRunner(TransferRunner.uploadKind);
    await start(tester, runners: <TaskRunner>[runner]);
    TaskRecord add(String name) => centre.enqueue(
      TransferRunner.uploadKind,
      key: 'upload:$name',
      cls: TaskClass.transfer,
      args: <String, Object?>{'name': name},
      persistent: false,
    );
    centre.pauseQueue(); // a running transfer would refuse the eject
    final tasks = <TaskRecord>[for (var i = 0; i < 3; i++) add('f$i.mp4')];
    final mine = add('mine.mp4'); // the user's own pause
    centre.pause(mine.id);
    await tester.pump();
    expect(tasks.where((t) => t.state == TaskState.queued), hasLength(3));

    await c.app.ejectMount();
    await tester.pump();
    expect(runner.started, isEmpty, reason: 'nothing new started');
    expect(tasks.map((t) => t.state), everyElement(TaskState.paused));

    await c.app.startOrRestartMount();
    await tester.pump();
    expect(
      tasks.map((t) => t.state),
      everyElement(anyOf(TaskState.running, TaskState.queued)),
    );
    expect(mine.state, TaskState.paused);
  });

  testWidgets('A12: cleanup trashes the folders still empty and names the '
      'rest', (tester) async {
    await start(tester);
    c.app.selectWorkspaceSection(WorkspaceSection.cleanup);
    lib.cleanupOverride = _report(<DriveFolder>[
      _folder('e1', 'Empty One'),
      _folder(_busyId, _busyName),
    ]);
    await c.app.loadCleanupAssistant();
    drive.notEmpty.add(_busyId);
    final after = lib.cleanupOverride = _report(<DriveFolder>[
      _folder(_busyId, _busyName),
    ]);

    await c.app.trashEmptyFolders(<String>['e1', _busyId]);
    await tester.pump();
    expect(ops.calls, contains('trash e1'));
    expect(toasts().any((m) => m.contains(_busyName)), isTrue);
    expect(c.app.cleanupReport, same(after));
  });

  testWidgets('A22: the sRGB accent stream is read as sRGB', (tester) async {
    await start(tester);
    host.emitAccentColor(0xFF336699);
    await tester.pump();
    expect(c.app.accentColor.colorSpace, ColorSpace.sRGB);
    expect(c.app.accentColor.toARGB32(), 0xFF336699);
  });

  testWidgets('A30: a tab opened during startup does not overwrite the saved '
      'session', (tester) async {
    final seeded = TabsSessionData.encode(<BrowserTabState>[
      const BrowserTabState(
        id: 'tab_7',
        title: 'Studio',
        query: FileQuery(folderId: _studioId),
      ),
    ], 0);
    build(library: FakeDriveLibraryService(initialTabsSessionJson: seeded));
    final init = c.initialize();
    c.app.newTab();
    c.app.setSidebarCollapsed(true);
    await init;
    await tester.pump();
    expect(c.app.tabs.map((t) => t.id), contains('tab_7'));
    expect(lib.savedUiPreferencesCalls, isEmpty);
  });

  testWidgets('retryDownload strips stale replaced and replacementTxId args', (
    tester,
  ) async {
    final runner = FakeRunner(TransferRunner.uploadKind);
    await start(tester, runners: <TaskRunner>[runner]);
    final failed = centre.enqueue(
      TransferRunner.uploadKind,
      key: 'upload:root/replace_live.mov',
      cls: TaskClass.transfer,
      args: <String, Object?>{
        'op': 'uploadFile',
        'src': '/tmp/replace_live.mov',
        'name': 'replace_live.mov',
        'destFolderId': 'root',
        'destRelPath': '',
        'remote': 'gdrive',
        'replaced': <String>['old_1'],
        'replacementTxId': 'tx_1',
      },
      persistent: false,
    );
    await tester.pump();
    runner.fail(failed.id, const TaskError('boom'));
    await tester.pump();

    await c.app.retryDownload(
      DownloadJob(
        id: 'upload_${failed.id}',
        name: 'replace_live.mov',
        relPath: 'replace_live.mov',
        destPath: '',
        state: DownloadState.error,
        startedAt: DateTime(2026),
        totalBytes: 1,
      ),
    );
    await tester.pump();
    expect(failed.args.containsKey('replaced'), isFalse);
    expect(failed.args.containsKey('replacementTxId'), isFalse);

    final cancelled = centre.enqueue(
      TransferRunner.uploadKind,
      key: 'upload:root/replace_dead.mov',
      cls: TaskClass.transfer,
      args: <String, Object?>{
        'op': 'uploadFile',
        'src': '/tmp/replace_dead.mov',
        'name': 'replace_dead.mov',
        'destFolderId': 'root',
        'destRelPath': '',
        'remote': 'gdrive',
        'replaced': <String>['old_2'],
        'replacementTxId': 'tx_2',
      },
      persistent: false,
    );
    await tester.pump();
    centre.cancel(cancelled.id);
    await tester.pump();

    await c.app.retryDownload(
      DownloadJob(
        id: 'upload_${cancelled.id}',
        name: 'replace_dead.mov',
        relPath: 'replace_dead.mov',
        destPath: '',
        state: DownloadState.cancelled,
        startedAt: DateTime(2026),
        totalBytes: 1,
      ),
    );
    await tester.pump();
    final reEnqueued = centre.live.singleWhere(
      (t) => t.key == 'upload:root/replace_dead.mov',
    );
    expect(reEnqueued.args.containsKey('replaced'), isFalse);
    expect(reEnqueued.args.containsKey('replacementTxId'), isFalse);
  });

  testWidgets('fallback move drop informs the user that originals stay', (
    tester,
  ) async {
    final fallbackLib = FakeDriveLibraryService();
    final fallbackHost = FakeHostPlatformBridge();
    final fallbackMount = FakeMountController();
    final fallbackCentre = TaskCentre(runners: const <TaskRunner>[]);
    final fallbackController = GalleryController(
      libraryService: fallbackLib,
      hostBridge: fallbackHost,
      mountController: fallbackMount,
      taskCentre: fallbackCentre,
    );
    addTearDown(() async {
      fallbackController.dispose();
      fallbackCentre.dispose();
      await fallbackLib.dispose();
      await fallbackHost.dispose();
    });
    await fallbackController.initialize();
    await tester.pump();

    await fallbackController.app.handleDroppedFiles(<String>[
      '/tmp/fallback_move.mov',
    ], move: true);
    await tester.pump();
    expect(fallbackLib.uploadedFileBatches.single.localPaths, <String>[
      '/tmp/fallback_move.mov',
    ]);
    expect(
      fallbackController.app.toasts.value.map((t) => t.message),
      contains(
        contains('originals kept: move to Trash requires the upload service'),
      ),
    );
  });

  testWidgets('error toast stays visible at 5s and auto-dismisses at 9s', (
    tester,
  ) async {
    await start(tester);

    c.app.showToast('Write failed', isError: true);
    expect(toasts(), contains('Write failed'));

    await tester.pump(const Duration(seconds: 5));
    expect(toasts(), contains('Write failed'));

    await tester.pump(
      GlassAmbientMotion.toastDwellError - const Duration(seconds: 5),
    );
    expect(toasts(), isNot(contains('Write failed')));
  });

  testWidgets('error toast burst caps simultaneous errors at 4', (
    tester,
  ) async {
    await start(tester);

    for (var i = 1; i <= 6; i++) {
      c.app.showToast('Error $i', isError: true);
    }
    final active = c.app.toasts.value.where((t) => t.isError).toList();
    expect(active, hasLength(4));
    expect(active.map((t) => t.message), <String>[
      'Error 3',
      'Error 4',
      'Error 5',
      'Error 6',
    ]);

    await tester.pump(GlassAmbientMotion.toastDwellError);
    expect(c.app.toasts.value.where((t) => t.isError), isEmpty);
  });
}
