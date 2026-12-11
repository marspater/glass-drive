import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/services/drive_library_service.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
// fake_async ships with flutter_test but is not listed in dev_dependencies.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tasks/fakes.dart';
import '../ui/fakes.dart' show FakeDriveLibraryService;
import 'transfer_runner_test.dart' show FakeRc, waitFor;

/// What the real client throws when rclone's socket is gone.
RcException refused(String method) =>
    RcException(0, '$method: SocketException: Connection refused');

/// [FakeRc] whose `job/stop` can be held, and whose calls can be refused
/// like a dead rclone.
class GatedRc extends FakeRc {
  Completer<void>? stopGate;
  var stopsStarted = 0;
  var down = false, statsDown = false, stopDown = false, stopTimesOut = false;

  /// The job takes the stop but never reports finished.
  var deaf = false;

  @override
  Future<bool> isAvailable({
    Duration within = const Duration(seconds: 1),
  }) async => !down && available;

  @override
  Future<RcJob> startJob(
    String method,
    Map<String, Object?> params, {
    required String group,
    Map<String, Object?>? config,
  }) {
    if (down) throw refused(method);
    return super.startJob(method, params, group: group, config: config);
  }

  @override
  Future<RcJobStatus?> jobStatus(int id) async {
    if (down) throw refused('job/status');
    return super.jobStatus(id);
  }

  @override
  Future<RcStats> stats(String group) async {
    if (down || statsDown) throw refused('core/stats');
    return super.stats(group);
  }

  @override
  Future<void> stopJob(int id) async {
    if (down) throw refused('job/stop');
    stopsStarted++;
    await stopGate?.future;
    if (stopDown) throw refused('job/stop');
    if (stopTimesOut) throw RcException(0, 'job/stop timed out');
    if (deaf) return calls.add(('job/stop', {'jobid': id}));
    return super.stopJob(id);
  }

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> params = const {},
    Duration? timeout,
  ]) {
    if (down) throw refused(method);
    return super.call(method, params, timeout);
  }
}

/// A runner whose cancel never returns, like a hung rc socket.
class _StuckCancelRunner extends FakeRunner {
  @override
  Future<void> cancel(TaskRecord t) {
    unawaited(super.cancel(t));
    return Completer<void>().future;
  }
}

void main() {
  late Directory dir;
  late GatedRc rc;
  final centres = <TaskCentre>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('jobstop');
    rc = GatedRc();
  });
  tearDown(() {
    for (final c in centres) {
      c.dispose();
    }
    centres.clear();
    if (rc.stopGate?.isCompleted == false) rc.stopGate!.complete();
    rc.close();
    dir.deleteSync(recursive: true);
  });

  RcloneBackendSettings settings() =>
      RcloneBackendSettings.defaults(homeDir: dir.path)
          .copyWith(downloadsDir: dir.path);

  /// The centre and its upload runner. [fastRetries] moves the centre's
  /// clock to each timer's due time and fires it at once, so retries run to
  /// their end without waiting.
  (TaskCentre, TransferRunner) centre({
    bool fastRetries = false,
    DriveLibraryService? legacy,
  }) {
    var clock = DateTime(2026);
    final up = TransferRunner(
      rc: rc,
      kind: TransferRunner.uploadKind,
      pollInterval: const Duration(milliseconds: 1),
    );
    final c = TaskCentre(
      runners: [
        TransferRunner(
          rc: rc,
          legacy: legacy,
          pollInterval: const Duration(milliseconds: 1),
        ),
        up,
      ],
      now: fastRetries ? () => clock : null,
      timer: fastRetries
          ? (d, cb) {
              clock = clock.add(d);
              return Timer(Duration.zero, cb);
            }
          : null,
    );
    centres.add(c);
    return (c, up);
  }

  TaskRecord download(TaskCentre c, String name, {String? id}) => c.enqueue(
    TransferRunner.kindName,
    key: 'download:${id ?? 'id-$name'}',
    cls: TaskClass.transfer,
    args: downloadArgs(
      DriveFile(
        id: id ?? 'id-$name',
        name: name,
        parentId: null,
        relPath: 'Videos/$name',
        inMyDrive: true,
        mimeType: 'video/mp4',
        size: 100,
        modifiedTime: '',
        durationMs: 0,
        width: 0,
        height: 0,
        thumbStatus: 'ok',
        lastOpened: 0,
      ),
      settings(),
    ),
  );

  TaskRecord moveUpload(TaskCentre c, File src) => c.enqueue(
    TransferRunner.uploadKind,
    key: 'upload:F1/src.mov',
    cls: TaskClass.transfer,
    args: uploadArgs(
      src: src.path,
      name: 'src.mov',
      isFolder: false,
      destFolderId: 'F1',
      destRelPath: 'Work',
      settings: settings(),
      size: 100,
      moveSource: true,
    ),
  );

  /// Every (state, error, attempts) [t] passes through after this call.
  List<(TaskState, String?, int)> track(TaskCentre c, TaskRecord t) {
    final seen = <(TaskState, String?, int)>[];
    c.addListener(() {
      final s = (t.state, t.error, t.attempts);
      if (seen.isEmpty || seen.last != s) seen.add(s);
    });
    return seen;
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 30));

  bool polling() => rc.calls.any((c) => c.$1 == 'core/stats');

  for (final (stop, end) in [
    ('cancel', TaskState.cancelled),
    ('pause', TaskState.paused),
  ]) {
    test('$stop: the task becomes ${end.name} and the partial file goes only '
        'once job/stop has returned', () async {
      final (c, _) = centre();
      final t = download(c, 'a.mov');
      await waitFor(polling);
      final partial = File('${dir.path}/a.mov.deadbeef.partial')
        ..writeAsStringSync('p');
      rc.stopGate = Completer<void>();
      stop == 'cancel' ? c.cancel(t.id) : c.pause(t.id);
      await waitFor(() => rc.stopsStarted > 0);
      await settle();
      expect(t.state, TaskState.running);
      expect(partial.existsSync(), isTrue);

      rc.stopGate!.complete();
      await waitFor(() => t.state == end);
      expect(partial.existsSync(), isFalse);
    });
  }

  test('a stop is followed by status checks, and a job that never '
      'finishes still lets the task settle', () async {
    final (c, _) = centre();
    final t = download(c, 'a.mov');
    await waitFor(polling);
    rc.deaf = true;
    c.cancel(t.id);
    await waitFor(() => t.state == TaskState.cancelled);
    final names = [for (final call in rc.calls) call.$1];
    expect(
      names.sublist(names.lastIndexOf('job/stop')),
      contains('job/status'),
    );
  });

  group('a stop rclone does not confirm', () {
    File partialOf(String name) =>
        File('${dir.path}/$name.deadbeef.partial')..writeAsStringSync('p');

    test('cancel keeps the partial file, and the name stays taken', () async {
      final (c, _) = centre();
      final t = download(c, 'a.mov');
      await waitFor(polling);
      final partial = partialOf('a.mov');
      rc.deaf = true;
      c.cancel(t.id);
      await waitFor(() => t.state == TaskState.cancelled);
      expect(partial.existsSync(), isTrue);

      download(c, 'a.mov', id: 'other');
      await waitFor(() => rc.copies == 2);
      expect(rc.lastCopy['dstRemote'], 'a (2).mov');
      expect(partial.existsSync(), isTrue);
    });

    test('a timed-out job/stop is not taken as rclone gone', () async {
      final (c, _) = centre();
      final t = download(c, 'a.mov');
      await waitFor(polling);
      final partial = partialOf('a.mov');
      rc.stopTimesOut = true;
      c.cancel(t.id);
      await waitFor(() => t.state == TaskState.cancelled);
      expect(partial.existsSync(), isTrue);
    });

    test('once the job lets go, the next download frees the name and '
        'removes the partial file', () async {
      final (c, _) = centre();
      final t = download(c, 'a.mov');
      await waitFor(polling);
      final partial = partialOf('a.mov');
      rc.deaf = true;
      c.cancel(t.id);
      await waitFor(() => t.state == TaskState.cancelled);
      rc.finish(1, success: false, error: 'context canceled');

      download(c, 'a.mov', id: 'other');
      await waitFor(() => rc.copies == 2);
      expect(rc.lastCopy['dstRemote'], 'a.mov');
      expect(partial.existsSync(), isFalse);
    });

    test('a resumed task still unconfirmed takes a new name; the old one '
        'is freed once its job lets go', () async {
      final (c, _) = centre();
      final t = download(c, 'a.mov');
      await waitFor(polling);
      final partial = partialOf('a.mov');
      rc.deaf = true;
      c.pause(t.id);
      await waitFor(() => t.state == TaskState.paused);
      c.resume(t.id);
      await waitFor(() => rc.copies == 2);
      expect(rc.lastCopy['dstRemote'], 'a (2).mov');
      expect(partial.existsSync(), isTrue);

      rc.deaf = false;
      download(c, 'a.mov', id: 'other');
      await waitFor(() => rc.copies == 3);
      expect(rc.lastCopy['dstRemote'], 'a.mov');
      expect(partial.existsSync(), isFalse);
    });

    test('a confirmed cancel frees the name at once', () async {
      final (c, _) = centre();
      final t = download(c, 'a.mov');
      await waitFor(polling);
      final partial = partialOf('a.mov');
      c.cancel(t.id);
      await waitFor(() => t.state == TaskState.cancelled);
      expect(partial.existsSync(), isFalse);

      download(c, 'a.mov', id: 'other');
      await waitFor(() => rc.copies == 2);
      expect(rc.lastCopy['dstRemote'], 'a.mov');
    });
  });

  test('a cancel whose runner never confirms still settles after the '
      'bound', () {
    fakeAsync((async) {
      final runner = _StuckCancelRunner();
      final c = TaskCentre(runners: [runner]);
      final t = c.enqueue(
        'fake',
        key: 'k',
        cls: TaskClass.transfer,
        persistent: false,
      );
      async.flushMicrotasks();
      var stopped = false;
      c.cancel(t.id);
      unawaited(c.whenStopped([t.id]).then((_) => stopped = true));
      async.elapse(TaskCentre.stopWait - const Duration(milliseconds: 1));
      expect((t.state, stopped), (TaskState.running, false));
      async.elapse(const Duration(milliseconds: 1));
      expect((t.state, stopped), (TaskState.cancelled, true));
      c.dispose();
    });
  });

  test('poll gives up after 6 rc failures: stops the job, stays '
      'retryable', () async {
    final (c, _) = centre();
    final t = download(c, 'a.mov');
    await waitFor(polling);
    rc.statsDown = true;
    await waitFor(() => t.state == TaskState.retrying);
    expect(rc.of('job/stop'), [
      {'jobid': 1},
    ]);
    expect(t.error, 'core/stats: SocketException: Connection refused');
  });

  test('poll give-up whose stop attempt throws is still retrying', () async {
    final (c, _) = centre();
    final t = download(c, 'a.mov');
    await waitFor(polling);
    rc
      ..statsDown = true
      ..stopDown = true;
    await waitFor(() => t.state != TaskState.running);
    expect(rc.stopsStarted, 1);
    expect(t.state, TaskState.retrying);
    expect(t.error, 'core/stats: SocketException: Connection refused');
  });

  group('rclone dies mid-transfer', () {
    test(
      'a download retries, then fails; its partial file is removed',
      () async {
        final (c, _) = centre(fastRetries: true);
        final t = download(c, 'a.mov');
        final seen = track(c, t);
        await waitFor(polling);
        final partial = File('${dir.path}/a.mov.deadbeef.partial')
          ..writeAsStringSync('p');
        rc.down = true;
        await waitFor(() => t.state == TaskState.failed);
        expect(seen.firstWhere((s) => s.$1 != TaskState.running), (
          TaskState.retrying,
          'core/stats: SocketException: Connection refused',
          1,
        ));
        expect(
          (t.error, t.attempts),
          ('rclone control channel is not available', maxTaskAttempts),
        );
        expect(partial.existsSync(), isFalse);
        expect(File('${dir.path}/a.mov').existsSync(), isFalse);
      },
    );

    test('with the legacy downloader (as the app wires it) a download '
        'retries there, and the rc job id is dropped', () async {
      final lib = FakeDriveLibraryService();
      addTearDown(lib.dispose);
      final (c, _) = centre(fastRetries: true, legacy: lib);
      final t = download(c, 'a.mov');
      final seen = track(c, t);
      await waitFor(polling);
      rc.down = true;
      await waitFor(() => lib.startedDownloadVideoIds.isNotEmpty);
      expect(seen.firstWhere((s) => s.$1 != TaskState.running), (
        TaskState.retrying,
        'core/stats: SocketException: Connection refused',
        1,
      ));
      expect((t.state, t.attempts), (TaskState.running, 2));
      expect(t.resume, {'legacy': true});
    });

    test('a moved upload retries, then fails; its source stays', () async {
      final src = File('${dir.path}/src.mov')
        ..writeAsBytesSync(List.filled(100, 1));
      final (c, runner) = centre(fastRetries: true);
      final trashed = <String>[];
      runner.trashSource = (p) async => trashed.add(p);
      final up = moveUpload(c, src);
      final seen = track(c, up);
      await waitFor(() => rc.copies == 1);
      await waitFor(polling);
      rc.down = true;
      await waitFor(() => up.state == TaskState.failed);
      expect(seen.firstWhere((s) => s.$1 != TaskState.running), (
        TaskState.retrying,
        'core/stats: SocketException: Connection refused',
        1,
      ));
      expect(
        (up.error, up.attempts),
        ('rclone control channel is not available', maxTaskAttempts),
      );
      expect(src.readAsBytesSync(), List.filled(100, 1));
      expect(trashed, isEmpty);
    });
  });

  group('rclone restarts mid-transfer', () {
    test('job gone: the download retries as a fresh copy, never stopping '
        'the new process\'s jobs', () async {
      final (c, _) = centre(fastRetries: true);
      final t = download(c, 'a.mov');
      final seen = track(c, t);
      await waitFor(polling);
      rc.restart();
      await waitFor(() => rc.copies == 2);
      expect(seen.firstWhere((s) => s.$1 != TaskState.running), (
        TaskState.retrying,
        'rclone restarted',
        1,
      ));
      rc.finish(1);
      await waitFor(() => t.state == TaskState.done);
      expect(rc.lastCopy['dstRemote'], 'a.mov');
      expect(rc.of('job/stop'), isEmpty);
    });

    test('a moved upload retries and keeps its source', () async {
      final src = File('${dir.path}/src.mov')
        ..writeAsBytesSync(List.filled(100, 1));
      final (c, runner) = centre();
      final trashed = <String>[];
      runner.trashSource = (p) async => trashed.add(p);
      final up = moveUpload(c, src);
      await waitFor(() => rc.copies == 1);
      await waitFor(polling);
      rc.restart();
      await waitFor(() => up.state == TaskState.retrying);
      expect((up.error, up.attempts), ('rclone restarted', 1));
      expect(src.readAsBytesSync(), List.filled(100, 1));
      expect(trashed, isEmpty);
    });

    test('job id reused by an unrelated job: retrying, that job is never '
        'stopped', () async {
      final (c, _) = centre();
      final t = download(c, 'a.mov');
      await waitFor(polling);
      rc
        ..restart()
        ..jobs[1] = {'executeId': rc.executeIdNow, 'finished': false};
      await waitFor(() => t.state == TaskState.retrying);
      expect((t.error, t.attempts), ('rclone restarted', 1));
      expect(rc.of('job/stop'), isEmpty);
    });
  });
}
