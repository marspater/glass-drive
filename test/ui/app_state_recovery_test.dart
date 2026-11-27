import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../tasks/fakes.dart' show FakeRunner;
import 'fakes.dart';

class _ExternalEditLibrary extends FakeDriveLibraryService {
  late int localSize = sample.size + 100;
  String localModifiedTime = '2026-11-27T10:00:00Z';
  String localMd5 = 'first-edit';
  final checked = <DriveFile>[];
  Future<void>? checkGate;

  DriveFile get sample => FakeDriveLibraryService.sampleVideos.first;

  @override
  Future<ExternalEditStatus?> checkExternalEdit(DriveFile file) async {
    checked.add(file);
    await checkGate;
    return ExternalEditStatus(
      fileId: file.id,
      localPath: '$mountDirPath/${file.relPath}',
      modifiedExternally:
          file.size != localSize ||
          file.modifiedTime != localModifiedTime ||
          file.md5 != localMd5,
      localSize: localSize,
      localModifiedTime: localModifiedTime,
      localMd5: localMd5,
    );
  }
}

void main() {
  Future<GalleryController> start(
    WidgetTester tester,
    FakeDriveLibraryService library,
    FakeHostPlatformBridge host,
    TaskCentre centre,
  ) async {
    final c = GalleryController(
      libraryService: library,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await library.dispose();
      await host.dispose();
    });
    await c.initialize();
    await tester.pump();
    return c;
  }

  testWidgets('quiet sync recovery refreshes after repeated errors', (
    tester,
  ) async {
    final library = FakeDriveLibraryService();
    final c = await start(
      tester,
      library,
      FakeHostPlatformBridge(),
      TaskCentre(runners: []),
    );
    const running = SyncStatus(
      running: true,
      phase: SyncPhase.listing,
      quiet: true,
    );
    const failed = SyncStatus(
      phase: SyncPhase.error,
      quiet: true,
      errorKind: SyncErrorKind.networkOffline,
      error: 'offline',
    );
    for (var i = 0; i < 2; i++) {
      library.emitSyncStatus(running);
      library.emitSyncStatus(failed);
      await tester.pump();
    }
    final before = library.recordedQueries.length;
    library.emitSyncStatus(running);
    await tester.pump();
    expect(c.syncStatus.phase, SyncPhase.error);
    library.emitSyncStatus(
      const SyncStatus(phase: SyncPhase.done, quiet: true, rowsWritten: 1),
    );
    await tester.pump();
    await tester.pump();
    expect(library.recordedQueries.length, greaterThan(before));
    expect(c.syncStatus.phase, SyncPhase.done);
  });

  testWidgets(
    'a retained failure notifies once and a failed retry notifies again',
    (tester) async {
      final runner = FakeRunner(TransferRunner.uploadKind, (t, ctx) async {
        throw const TaskError('rejected');
      });
      final centre = TaskCentre(runners: [runner]);
      final host = FakeHostPlatformBridge();
      final c = await start(tester, FakeDriveLibraryService(), host, centre);
      c.didChangeAppLifecycleState(AppLifecycleState.hidden);
      final task = centre.enqueue(
        TransferRunner.uploadKind,
        key: 'upload:clip',
        cls: TaskClass.transfer,
        args: {'name': 'clip'},
        persistent: false,
      );
      await tester.pump();
      expect(task.state, TaskState.failed);
      expect(host.sentNotifications, hasLength(1));
      centre.pauseQueue();
      centre.resumeQueue();
      await tester.pump();
      expect(host.sentNotifications, hasLength(1));
      centre.retry(task.id);
      await tester.pump();
      expect(task.state, TaskState.failed);
      expect(host.sentNotifications, hasLength(2));
    },
  );

  testWidgets('external edit baseline advances and tracks later edits', (
    tester,
  ) async {
    final library = _ExternalEditLibrary();
    final c = await start(
      tester,
      library,
      FakeHostPlatformBridge(),
      TaskCentre(runners: []),
    );
    await c.openWithApp(library.sample, '/Applications/IINA.app');
    final before = library.recordedQueries.length;
    await c.app.checkPendingExternalEdits();
    expect(library.recordedQueries.length, greaterThan(before));
    final afterFirst = library.recordedQueries.length;
    await c.app.checkPendingExternalEdits();
    expect(library.recordedQueries.length, afterFirst);
    expect(library.checked.last.size, library.localSize);
    expect(library.checked.last.modifiedTime, library.localModifiedTime);
    expect(library.checked.last.md5, library.localMd5);
    library.localSize++;
    library.localModifiedTime = '2026-11-27T11:00:00Z';
    library.localMd5 = 'second-edit';
    await c.app.checkPendingExternalEdits();
    expect(library.recordedQueries.length, greaterThan(afterFirst));
    final afterSecond = library.recordedQueries.length;
    await c.app.checkPendingExternalEdits();
    expect(library.recordedQueries.length, afterSecond);
  });
  testWidgets('overlapping foreground checks share one edit notification', (
    tester,
  ) async {
    final library = _ExternalEditLibrary();
    final c = await start(
      tester,
      library,
      FakeHostPlatformBridge(),
      TaskCentre(runners: []),
    );
    await c.openWithApp(library.sample, '/Applications/IINA.app');
    final gate = Completer<void>();
    library.checkGate = gate.future;
    final before = library.recordedQueries.length;
    final first = c.app.checkPendingExternalEdits();
    final second = c.app.checkPendingExternalEdits();
    expect(library.checked, hasLength(1));
    gate.complete();
    await Future.wait([first, second]);
    expect(library.recordedQueries.length, before + 1);
    expect(
      c.app.toasts.value.where(
        (t) => t.message.contains('after external edit'),
      ),
      hasLength(1),
    );
  });
}
