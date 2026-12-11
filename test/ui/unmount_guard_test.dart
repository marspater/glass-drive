import 'dart:async';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tasks/fakes.dart' show FakeRunner;
import 'fakes.dart';

const _aMp4 = 'a.mp4';
const _notSettled = 'the run has not settled';

/// Takes [stopGate] to let go of a job, as rclone's `job/stop` can.
class _SlowStopRunner extends FakeRunner {
  _SlowStopRunner() : super(TransferRunner.uploadKind);

  final stopGate = Completer<void>();

  @override
  Future<void> cancel(TaskRecord t) async {
    await stopGate.future;
    await super.cancel(t);
  }
}

void main() {
  late FakeMountController mount;
  late TaskCentre centre;
  late GalleryController c;

  Future<void> start(WidgetTester tester, FakeRunner runner) async {
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    mount = FakeMountController();
    centre = TaskCentre(runners: <TaskRunner>[runner]);
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: mount,
      taskCentre: centre,
      createFileServices: () =>
          (ops: FakeFileOps(), uploads: FakeUploads(), drive: FakeShareDrive()),
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    await c.initialize();
    await tester.pump();
  }

  TaskRecord upload(String name) => centre.enqueue(
    TransferRunner.uploadKind,
    key: 'upload:$name',
    cls: TaskClass.transfer,
    args: <String, Object?>{'name': name},
    persistent: false,
  );

  Iterable<GalleryToast> toasts() => c.app.toasts.value;

  testWidgets('eject with a running transfer is refused and touches nothing', (
    tester,
  ) async {
    await start(tester, FakeRunner(TransferRunner.uploadKind));
    final t = upload(_aMp4);
    await tester.pump();
    expect(t.state, TaskState.running);

    await c.app.ejectMount();
    await tester.pump();

    expect(mount.unmountCalls, 0);
    expect(t.state, TaskState.running);
    final toast = toasts().single;
    expect(toast.isError, isTrue);
    expect(
      toast.message,
      '1 transfer is still running. Pause it or wait, then eject.',
    );
    expect(c.app.isMountBusy, isFalse);
  });

  testWidgets('the refusal counts running transfers only', (tester) async {
    await start(tester, FakeRunner(TransferRunner.uploadKind));
    final tasks = <TaskRecord>[for (var i = 0; i < 3; i++) upload('f$i.mp4')];
    await tester.pump();
    expect(tasks.where((t) => t.state == TaskState.running), hasLength(2));

    await c.app.ejectMount();

    expect(mount.unmountCalls, 0);
    expect(
      toasts().single.message,
      '2 transfers are still running. Pause them or wait, then eject.',
    );
  });

  testWidgets('eject still pauses waiting transfers and the next mount '
      'resumes them', (tester) async {
    await start(tester, FakeRunner(TransferRunner.uploadKind));
    centre.pauseQueue(); // nothing runs, so nothing blocks the eject
    final waiting = <TaskRecord>[upload(_aMp4), upload('b.mp4')];
    final mine = upload('mine.mp4');
    centre.pause(mine.id);
    await tester.pump();

    await c.app.ejectMount();
    await tester.pump();
    expect(mount.unmountCalls, 1);
    expect(waiting.map((t) => t.state), everyElement(TaskState.paused));

    await c.app.startOrRestartMount();
    await tester.pump();
    expect(waiting.map((t) => t.state), everyElement(TaskState.queued));
    expect(mine.state, TaskState.paused);
  });

  testWidgets('restart waits for a slow stop before rclone is killed', (
    tester,
  ) async {
    final runner = _SlowStopRunner();
    await start(tester, runner);
    final t = upload(_aMp4);
    await tester.pump();
    expect(t.state, TaskState.running);

    final restart = c.app.startOrRestartMount();
    await tester.pump();
    await tester.pump();
    expect(mount.startOrRestartCalls, 0, reason: _notSettled);

    runner.stopGate.complete();
    await restart;
    await tester.pump();
    expect(mount.startOrRestartCalls, 1);
    expect(t.state, isNot(TaskState.paused), reason: 'resumed afterwards');
    expect(c.app.isMountBusy, isFalse);
  });

  testWidgets('apply and host change wait for a slow stop before remounting', (
    tester,
  ) async {
    final runner = _SlowStopRunner();
    await start(tester, runner);
    final t = upload(_aMp4);
    await tester.pump();

    final apply = c.applyBackendSettingsAndRemount(
      c.backendSettings.copyWith(bwLimit: '50M'),
    );
    await tester.pump();
    await tester.pump();
    expect(mount.appliedSettings, hasLength(1));
    expect(mount.remountsProceeded, 0, reason: _notSettled);

    runner.stopGate.complete();
    await apply;
    await tester.pump();
    expect(mount.remountsProceeded, 1);
    expect(t.state, isNot(TaskState.paused));

    final host = c.app.updateMountHost('nas.local');
    await host;
    expect(mount.remountsProceeded, 2);
  });

  bool started(FakeRunner runner, TaskRecord t) =>
      runner.started.contains(t.id);

  testWidgets('a transfer enqueued during a restart starts only after it', (
    tester,
  ) async {
    final runner = FakeRunner(TransferRunner.uploadKind);
    await start(tester, runner);
    mount.restartGate = Completer<void>();

    final restart = c.app.startOrRestartMount();
    await tester.pump();
    final held = upload('late.mp4');
    await tester.pump();
    expect(started(runner, held), isFalse, reason: 'rclone is going down');

    mount.restartGate!.complete();
    await restart;
    await tester.pump();
    expect(started(runner, held), isTrue);
  });

  testWidgets('a transfer enqueued after an eject waits for the next mount', (
    tester,
  ) async {
    final runner = FakeRunner(TransferRunner.uploadKind);
    await start(tester, runner);
    await c.app.ejectMount();
    expect(mount.unmountCalls, 1);

    final t = upload('after.mp4');
    await tester.pump();
    expect(started(runner, t), isFalse);

    await c.app.startOrRestartMount();
    await tester.pump();
    expect(started(runner, t), isTrue);
  });

  testWidgets('a mount seen by a status refresh lifts the eject hold', (
    tester,
  ) async {
    final runner = FakeRunner(TransferRunner.uploadKind);
    await start(tester, runner);
    final mounted = mount.status;
    await c.app.ejectMount();
    final t = upload('after.mp4');
    await tester.pump();
    expect(started(runner, t), isFalse);

    mount.status = mounted; // mounted again outside the app
    await c.app.refreshMountStatus();
    await tester.pump();
    expect(started(runner, t), isTrue);
  });

  testWidgets('a transfer the user paused stays paused after a restart', (
    tester,
  ) async {
    final runner = _SlowStopRunner();
    await start(tester, runner);
    final t = upload(_aMp4);
    await tester.pump();
    centre.pause(t.id); // still settling: its job has not stopped yet

    // Eject refuses while the stop settles.
    await c.app.ejectMount();
    expect(mount.unmountCalls, 0);

    final restart = c.app.startOrRestartMount();
    await tester.pump();
    await tester.pump();
    expect(mount.startOrRestartCalls, 0, reason: _notSettled);

    runner.stopGate.complete();
    await restart;
    await tester.pump();
    expect(mount.startOrRestartCalls, 1);
    expect(t.state, TaskState.paused);
  });

  testWidgets('a resume while the stop settles does not start it into the '
      'restart', (tester) async {
    final runner = _SlowStopRunner();
    await start(tester, runner);
    final t = upload(_aMp4);
    await tester.pump();
    mount.restartGate = Completer<void>();

    final restart = c.app.startOrRestartMount();
    await tester.pump();
    centre.resume(t.id); // the user clicks Resume meanwhile
    runner.stopGate.complete();
    await tester.pump();
    await tester.pump();
    expect(mount.startOrRestartCalls, 1);
    expect(runner.started.where((id) => id == t.id), hasLength(1));

    mount.restartGate!.complete();
    await restart;
    await tester.pump();
    expect(runner.started.where((id) => id == t.id), hasLength(2));
  });

  testWidgets('no mount operation leaves new transfers held', (tester) async {
    final runner = FakeRunner(TransferRunner.uploadKind);
    await start(tester, runner);
    Future<void> startsNow(String name) async {
      final t = upload(name);
      await tester.pump();
      expect(started(runner, t), isTrue, reason: name);
      runner.complete(t.id);
      await tester.pump();
    }

    mount.restartConnects = false;
    await c.app.startOrRestartMount();
    await startsNow('after-failed-restart');

    mount.restartConnects = true;
    final running = upload('running.mp4');
    await tester.pump();
    await c.app.ejectMount(); // refused: a transfer is running
    expect(mount.unmountCalls, 0);
    runner.complete(running.id);
    await startsNow('after-refused-eject');

    mount.unmountError = 'Uploads pending';
    await c.app.ejectMount();
    expect(mount.unmountCalls, 1);
    await startsNow('after-eject-error');

    mount.simulateRollbackOnApply = true;
    await c.applyBackendSettingsAndRemount(
      c.backendSettings.copyWith(bwLimit: '50M'),
    );
    await startsNow('after-rollback');

    mount.restartError = StateError('launchctl failed');
    await c.app.startOrRestartMount();
    await startsNow('after-thrown-error');
  });
}
