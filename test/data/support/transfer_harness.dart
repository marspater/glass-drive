import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:flutter_test/flutter_test.dart';

import '../transfer_runner_test.dart' show FakeRc, waitFor;

const jobStop = 'job/stop';
const aMov = 'a.mov';

/// What the real client throws when rclone's socket is gone.
RcException refused(String method) =>
    RcException(0, '$method: SocketException: Connection refused');

/// [FakeRc] whose `job/stop` can be held, whose calls can be refused like a
/// dead rclone, and whose calls matching [hold] never answer until the test
/// completes them from [held].
class GatedRc extends FakeRc {
  Completer<void>? stopGate;
  var stopsStarted = 0;
  var down = false, statsDown = false, stopDown = false, stopTimesOut = false;

  /// The job takes the stop but never reports finished.
  var deaf = false;
  bool Function(String method, Map<String, Object?> params)? hold;
  final held = <Completer<Map<String, dynamic>>>[];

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
    if (down) throw refused(jobStop);
    stopsStarted++;
    await stopGate?.future;
    if (stopDown) throw refused(jobStop);
    if (stopTimesOut) throw RcException(0, 'job/stop timed out');
    if (deaf) return calls.add((jobStop, {'jobid': id}));
    return super.stopJob(id);
  }

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> params = const {},
    Duration? timeout,
  ]) {
    if (down) throw refused(method);
    if (hold?.call(method, params) ?? false) {
      calls.add((method, params));
      final c = Completer<Map<String, dynamic>>();
      held.add(c);
      return c.future;
    }
    return super.call(method, params, timeout);
  }
}

late Directory dir;
late GatedRc rc;
final centres = <TaskCentre>[];

RcloneBackendSettings settings() =>
    RcloneBackendSettings.defaults(homeDir: dir.path)
        .copyWith(downloadsDir: dir.path);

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

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 30));

/// Cancels [name]'s download once [ready] holds, with rclone deaf to the stop,
/// and returns the partial file that must then stay on disk.
Future<File> cancelKeepingPartial(
  TaskCentre c,
  String name, {
  required Future<void> Function() ready,
  String? id,
  String body = 'p',
}) async {
  final t = download(c, name, id: id);
  await ready();
  final partial = File('${dir.path}/$name.deadbeef.partial')
    ..writeAsStringSync(body);
  rc.deaf = true;
  c.cancel(t.id);
  await waitFor(() => t.state == TaskState.cancelled);
  return partial;
}

/// Registers the per-test temp folder and [GatedRc], and their clean-up.
void useTransferHarness(String tempPrefix) {
  setUp(() {
    dir = Directory.systemTemp.createTempSync(tempPrefix);
    rc = GatedRc();
  });
  tearDown(() {
    for (final c in centres) {
      c.dispose();
    }
    centres.clear();
    for (final h in rc.held) {
      if (!h.isCompleted) h.complete({});
    }
    if (rc.stopGate?.isCompleted == false) rc.stopGate!.complete();
    rc.close();
    dir.deleteSync(recursive: true);
  });
}
