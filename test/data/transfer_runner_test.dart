import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/task_store.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import '../ui/fakes.dart';

/// In-memory rclone rc: jobs keyed by id, ids restart at 1 on [restart].
class FakeRc extends RcloneRcClient {
  FakeRc() : super('/nonexistent/rc.sock');

  bool available = true;
  String executeIdNow = 'exec-1';
  var _nextId = 1;
  final jobs = <int, Map<String, Object?>>{};
  final calls = <(String, Map<String, Object?>)>[];
  int bytes = 0;

  void restart() {
    executeIdNow = 'exec-${executeIdNow.hashCode}';
    jobs.clear();
    _nextId = 1;
  }

  void finish(int id, {bool success = true, String error = ''}) => jobs[id]!
    ..['finished'] = true
    ..['success'] = success
    ..['error'] = error;

  int get copies => calls.where((c) => c.$1 == 'operations/copyfile').length;
  Map<String, Object?> get lastCopy =>
      calls.lastWhere((c) => c.$1 == 'operations/copyfile').$2;

  @override
  Future<bool> isAvailable({
    Duration within = const Duration(seconds: 1),
  }) async => available;

  @override
  Future<RcJob> startJob(
    String method,
    Map<String, Object?> params, {
    required String group,
    Map<String, Object?>? config,
  }) async {
    calls.add((method, {...params, '_group': group, '_config': config}));
    final id = _nextId++;
    jobs[id] = {'executeId': executeIdNow, 'group': group, 'finished': false};
    return (id: id, executeId: executeIdNow);
  }

  @override
  Future<RcJobStatus?> jobStatus(int id) async {
    calls.add(('job/status', {'jobid': id}));
    final j = jobs[id];
    return j == null ? null : RcJobStatus.fromJson({'id': id, ...j});
  }

  @override
  Future<RcStats> stats(String group) async {
    calls.add(('core/stats', {'group': group}));
    return RcStats.fromJson({'bytes': bytes, 'totalBytes': 100});
  }

  @override
  Future<void> stopJob(int id) async {
    calls.add(('job/stop', {'jobid': id}));
    finish(id, success: false, error: 'context canceled');
  }

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> params = const {},
    Duration? timeout,
  ]) async {
    calls.add((method, params));
    return {};
  }
}

Future<void> waitFor(bool Function() cond) async {
  for (var i = 0; i < 2000 && !cond(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(cond(), isTrue, reason: 'condition not reached');
}

void main() {
  late Directory dir;
  late FakeRc rc;
  late Database db;
  final centres = <TaskCentre>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('dl');
    rc = FakeRc();
    db = sqlite3.openInMemory();
    runLibraryMigrations(db);
  });
  tearDown(() {
    for (final c in centres) {
      c.dispose();
    }
    centres.clear();
    rc.close();
    db.close();
    dir.deleteSync(recursive: true);
  });

  TaskCentre centre({FakeDriveLibraryService? legacy}) {
    final c = TaskCentre(
      runners: [
        TransferRunner(
          rc: rc,
          legacy: legacy,
          pollInterval: const Duration(milliseconds: 1),
        ),
      ],
      store: TaskStore(db),
    );
    centres.add(c);
    return c;
  }

  DriveFile file(String name, {int size = 100}) => FakeDriveLibraryService
      .sampleVideos
      .first
      .copyWithForTest(id: 'id-$name', name: name, size: size);

  TaskRecord enqueue(TaskCentre c, DriveFile f) => c.enqueue(
    TransferRunner.kindName,
    key: 'download:${f.id}',
    cls: TaskClass.transfer,
    args: downloadArgs(
      f,
      RcloneBackendSettings.defaults(homeDir: dir.path)
          .copyWith(downloadsDir: dir.path),
    ),
  );

  /// A row left `running` by a previous app run.
  TaskRecord orphan(String name, Map<String, Object?> resume) {
    final t = TaskRecord(
      kind: TransferRunner.kindName,
      key: 'download:id-$name',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
      state: TaskState.running,
      attempts: 1,
      resume: resume,
      args: downloadArgs(
        file(name),
        RcloneBackendSettings.defaults(homeDir: dir.path)
            .copyWith(downloadsDir: dir.path),
      ),
    );
    t.id = TaskStore(db).insert(t);
    return t;
  }

  TaskRecord? live(TaskCentre c, int id) =>
      c.live.where((t) => t.id == id).firstOrNull;

  test('copyfile on the rc channel, progress from core/stats, done', () async {
    final c = centre();
    final t = enqueue(c, file('a.mov'));
    await waitFor(() => rc.copies == 1);
    expect(rc.lastCopy, {
      'srcFs': 'gdrive:',
      'srcRemote': FakeDriveLibraryService.sampleVideos.first.relPath,
      'dstFs': dir.path,
      'dstRemote': 'a.mov',
      '_group': 'task/${t.id}',
      '_config': {'MultiThreadStreams': 8},
    });
    expect(t.resume, {
      'jobId': 1,
      'executeId': 'exec-1',
      'group': 'task/${t.id}',
      'dst': 'a.mov',
    });
    rc.bytes = 40;
    await waitFor(() => t.progress == 0.4);
    rc.finish(1);
    await waitFor(() => t.state == TaskState.done);
    expect(rc.calls.any((c) => c.$1 == 'job/list'), isFalse);
  });

  test('a taken name becomes "name (2).ext", also between two runs', () async {
    File('${dir.path}/a.mov').writeAsStringSync('mine');
    final c = centre();
    enqueue(c, file('a.mov'));
    await waitFor(() => rc.copies == 1);
    expect(rc.lastCopy['dstRemote'], 'a (2).mov');
    final f2 = file('b.mov').copyWithForTest(id: 'other-b');
    enqueue(c, file('b.mov'));
    enqueue(c, f2);
    await waitFor(() => rc.copies == 2);
    // The second transfer slot is taken by a.mov; finish it to start f2.
    rc.finish(1);
    await waitFor(() => rc.copies == 3);
    final names = rc.calls
        .where((c) => c.$1 == 'operations/copyfile')
        .map((c) => c.$2['dstRemote'])
        .toList();
    expect(names, ['a (2).mov', 'b.mov', 'b (2).mov']);
    expect(File('${dir.path}/a.mov').readAsStringSync(), 'mine');
  });

  test('cancel stops our job with job/stop and ends cancelled', () async {
    final c = centre();
    final t = enqueue(c, file('a.mov'));
    await waitFor(() => rc.calls.any((c) => c.$1 == 'core/stats'));
    final partial = File('${dir.path}/a.mov.deadbeef.partial')
      ..writeAsStringSync('p');
    c.cancel(t.id);
    await waitFor(() => t.state == TaskState.cancelled);
    expect(rc.calls.where((c) => c.$1 == 'job/stop').single.$2, {'jobid': 1});
    expect(partial.existsSync(), isFalse);
  });

  test('reattach with the same executeId keeps running and polls on', () async {
    rc.jobs[1] = {'executeId': 'exec-1', 'finished': false};
    final o = orphan('a.mov', {
      'jobId': 1,
      'executeId': 'exec-1',
      'group': 'task/9',
      'dst': 'a.mov',
    });
    final c = centre();
    await c.restore();
    expect(live(c, o.id)!.state, TaskState.running);
    rc.bytes = 70;
    await waitFor(() => live(c, o.id)?.progress == 0.7);
    rc.finish(1);
    await waitFor(() => live(c, o.id) == null);
    expect(rc.copies, 0); // polled the existing job, never re-issued
    expect(rc.calls.any((c) => c.$1 == 'job/list'), isFalse);
  });

  test('a different executeId (rclone restarted, id reused) pauses; '
      'Resume restarts the file and clears the leftover', () async {
    rc.restart();
    rc.jobs[1] = {'executeId': rc.executeIdNow, 'finished': false}; // unrelated
    File('${dir.path}/a.mov.1a2b3c4d.partial').writeAsStringSync('p');
    File('${dir.path}/a.mov.keep').writeAsStringSync('k');
    File('${dir.path}/b.mov.1a2b3c4d.partial').writeAsStringSync('other');
    final o = orphan('a.mov', {
      'jobId': 1,
      'executeId': 'exec-1',
      'group': 'task/9',
      'dst': 'a.mov',
    });
    final c = centre();
    await c.restore();
    final t = live(c, o.id)!;
    expect(t.state, TaskState.paused);
    expect(t.error, interruptedMessage);
    expect(File('${dir.path}/a.mov.1a2b3c4d.partial').existsSync(), isFalse);
    expect(File('${dir.path}/a.mov.keep').existsSync(), isTrue);
    expect(File('${dir.path}/b.mov.1a2b3c4d.partial').existsSync(), isTrue);
    expect(rc.calls.any((c) => c.$1 == 'job/stop'), isFalse);

    c.resume(t.id);
    await waitFor(() => rc.copies == 1);
    expect(rc.lastCopy['dstRemote'], 'a.mov');
  });

  test(
    'a job that finished while the app was away is done or failed',
    () async {
      rc.jobs[1] = {'executeId': 'exec-1', 'finished': true, 'success': true};
      rc.jobs[2] = {
        'executeId': 'exec-1',
        'finished': true,
        'success': false,
        'error': 'quota',
      };
      final ok = orphan('a.mov', {
        'jobId': 1,
        'executeId': 'exec-1',
        'group': 'g',
        'dst': 'a.mov',
      });
      final bad = orphan('b.mov', {
        'jobId': 2,
        'executeId': 'exec-1',
        'group': 'g',
        'dst': 'b.mov',
      });
      final c = centre();
      await c.restore();
      expect(live(c, ok.id), isNull);
      expect(live(c, bad.id)!.state, TaskState.failed);
      expect(live(c, bad.id)!.error, 'quota');
      final hist = await c.history();
      expect(hist.firstWhere((t) => t.id == ok.id).state, TaskState.done);
    },
  );

  test('an unknown job with a complete file at dst counts as done', () async {
    File('${dir.path}/a.mov').writeAsBytesSync(List.filled(100, 0));
    final o = orphan('a.mov', {
      'jobId': 5,
      'executeId': 'gone',
      'group': 'g',
      'dst': 'a.mov',
    });
    final c = centre();
    await c.restore();
    expect(live(c, o.id), isNull);
    expect(File('${dir.path}/a.mov').lengthSync(), 100);
  });

  test('without rc it falls back to the legacy downloader', () async {
    rc.available = false;
    final lib = FakeDriveLibraryService();
    addTearDown(lib.dispose);
    final c = centre(legacy: lib);
    final f = FakeDriveLibraryService.sampleVideos.first;
    final t = enqueue(c, f);
    await waitFor(() => lib.startedDownloadVideoIds.length == 1);
    await waitFor(() => (t.progress ?? 0) > 0);
    expect(t.resume, {'legacy': true});
    lib.emitDownloads([
      DownloadJob(
        id: f.id,
        name: f.name,
        relPath: f.relPath,
        destPath: '',
        state: DownloadState.done,
        startedAt: DateTime(2026),
      ),
    ]);
    await waitFor(() => t.state == TaskState.done);
    expect(rc.copies, 0);

    // A legacy row left running reattaches as paused.
    final o = orphan('x.mov', {'legacy': true});
    final c2 = centre(legacy: lib);
    await c2.restore();
    expect(live(c2, o.id)!.state, TaskState.paused);
  });
}

extension on DriveFile {
  DriveFile copyWithForTest({String? id, String? name, int? size}) => DriveFile(
    id: id ?? this.id,
    name: name ?? this.name,
    parentId: parentId,
    relPath: relPath,
    inMyDrive: true,
    mimeType: mimeType,
    size: size ?? this.size,
    modifiedTime: modifiedTime,
    durationMs: durationMs,
    width: width,
    height: height,
    thumbStatus: thumbStatus,
    lastOpened: lastOpened,
  );
}
