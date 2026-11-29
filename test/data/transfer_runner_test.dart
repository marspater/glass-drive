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
  final timeouts = <String, Duration?>{};
  int bytes = 0;
  Map<String, dynamic> statReply = {'item': null};
  Map<String, dynamic> listReply = {'list': <Object?>[]};
  Object? startError;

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
  List<Map<String, Object?>> of(String method) => [
    for (final c in calls)
      if (c.$1 == method) c.$2,
  ];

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
    if (startError != null) throw startError!;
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
    // The real allowlist: a method missing from it throws before any request.
    if (!RcloneRcClient.allowed.contains(method)) {
      throw ArgumentError.value(method, 'method', 'rc method not allowed');
    }
    calls.add((method, params));
    timeouts[method] = timeout;
    return switch (method) {
      'operations/stat' => statReply,
      'operations/list' => listReply,
      _ => {},
    };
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
        TransferRunner(
          rc: rc,
          kind: TransferRunner.uploadKind,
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

  RcloneBackendSettings settings() =>
      RcloneBackendSettings.defaults(homeDir: dir.path)
          .copyWith(downloadsDir: dir.path);

  TaskRecord upload(TaskCentre c, String src, String name, {bool? folder}) =>
      c.enqueue(
        TransferRunner.uploadKind,
        key: 'upload:F1/$name',
        cls: TaskClass.transfer,
        args: uploadArgs(
          src: src,
          name: name,
          isFolder: folder ?? false,
          destFolderId: 'F1',
          destRelPath: 'Work',
          settings: settings(),
          size: 100,
        ),
      );

  TaskRecord? live(TaskCentre c, int id) =>
      c.live.where((t) => t.id == id).firstOrNull;

  test('a trashed file downloads from the trash view of the remote', () async {
    final c = centre();
    c.enqueue(
      TransferRunner.kindName,
      key: 'download:id-t.mov',
      cls: TaskClass.transfer,
      args: {...downloadArgs(file('t.mov'), settings()), 'trashed': true},
    );
    await waitFor(() => rc.copies == 1);
    expect(rc.lastCopy['srcFs'], 'gdrive,trashed_only=true:');
    expect(
      downloadArgs(
        file('t.mov').copyWith(trashed: true),
        settings(),
      )['trashed'],
      isTrue,
    );
  });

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

  test('a job error "dial tcp ... i/o timeout" is a network error', () async {
    final c = centre();
    var reported = 0;
    c.onNetworkError = () => reported++;
    final t = enqueue(c, file('a.mov'));
    await waitFor(() => rc.copies == 1);
    rc.finish(
      1,
      success: false,
      error: 'dial tcp 142.250.0.1:443: i/o timeout',
    );
    await waitFor(() => t.state == TaskState.retrying);
    // Charged until the network monitor's probe confirms offline.
    expect(
      (t.error, t.attempts, reported),
      ('dial tcp 142.250.0.1:443: i/o timeout', 1, 1),
    );
  });

  test(
    'a dead rc socket ("connection refused") is not a network error',
    () async {
      final c = centre();
      var reported = 0;
      c.onNetworkError = () => reported++;
      rc.startError = RcException(
        0,
        'operations/copyfile: SocketException: Connection refused',
      );
      final t = enqueue(c, file('a.mov'));
      await waitFor(() => t.state == TaskState.retrying);
      expect((t.attempts, reported), (1, 0));
    },
  );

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

  test(
    'a Drive name with path parts stays inside the downloads folder',
    () async {
      final c = centre();
      enqueue(c, file('../../Library/LaunchAgents/x.plist'));
      await waitFor(() => rc.copies == 1);
      final dst = rc.lastCopy['dstRemote']! as String;
      expect(dst, isNot(contains('/')));
      enqueue(c, file('..'));
      await waitFor(() => rc.copies == 2);
      expect(rc.lastCopy['dstRemote'], '_');
    },
  );

  test('names that differ only by case never share a destination', () async {
    final c = centre();
    enqueue(c, file('Clip.mov'));
    enqueue(c, file('clip.mov').copyWithForTest(id: 'other-clip'));
    await waitFor(() => rc.copies == 2);
    final names = rc.calls
        .where((c) => c.$1 == 'operations/copyfile')
        .map((c) => (c.$2['dstRemote']! as String).toLowerCase())
        .toSet();
    expect(names, hasLength(2));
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

  test('uploadFile: stat first, then copyfile by folder id with '
      'IgnoreExisting', () async {
    final src = File('${dir.path}/a.mov')
      ..writeAsBytesSync(List.filled(100, 1));
    final c = centre();
    final t = upload(c, src.path, 'a (2).mov');
    await waitFor(() => rc.copies == 1);
    expect(rc.of('operations/stat').single, {
      'fs': 'gdrive,root_folder_id=F1:',
      'remote': 'a (2).mov',
    });
    expect(rc.lastCopy, {
      'srcFs': dir.path,
      'srcRemote': 'a.mov',
      'dstFs': 'gdrive,root_folder_id=F1:',
      'dstRemote': 'a (2).mov',
      '_group': 'task/${t.id}',
      '_config': {'IgnoreExisting': true},
    });
    expect(t.resume.containsKey('dst'), isFalse);
    rc.finish(1);
    await waitFor(() => t.state == TaskState.done);
  });

  test(
    'uploadFolder: sync/copy into <folder id>:<name>, empty dirs too',
    () async {
      final src = Directory('${dir.path}/Pics')..createSync();
      final c = centre();
      final t = upload(c, src.path, 'Pics', folder: true);
      await waitFor(() => rc.of('sync/copy').isNotEmpty);
      expect(rc.of('sync/copy').single, {
        'srcFs': src.path,
        'dstFs': 'gdrive,root_folder_id=F1:Pics',
        'createEmptySrcDirs': true,
        '_group': 'task/${t.id}',
        '_config': {'IgnoreExisting': true},
      });
      rc.finish(1);
      await waitFor(() => t.state == TaskState.done);
    },
  );

  test('an upload whose name is taken fails at once, nothing copied', () async {
    rc.statReply = {
      'item': {'Name': 'a.mov', 'IsDir': false},
    };
    final c = centre();
    final t = upload(c, '${dir.path}/a.mov', 'a.mov');
    await waitFor(() => t.state == TaskState.failed);
    expect(t.error, contains('already exists'));
    expect(t.attempts, 1); // not retried
    expect(rc.copies, 0);
  });

  test('an interrupted upload pauses (never "done" from the local source) '
      'and its Resume skips the stat check', () async {
    File('${dir.path}/a.mov').writeAsBytesSync(List.filled(100, 1));
    rc.statReply = {
      'item': {'Name': 'a.mov'}, // its own first attempt landed
    };
    final o = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/a.mov',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
      state: TaskState.running,
      attempts: 1,
      resume: {'jobId': 3, 'executeId': 'old', 'group': 'task/9'},
      args: uploadArgs(
        src: '${dir.path}/a.mov',
        name: 'a.mov',
        isFolder: false,
        destFolderId: 'F1',
        destRelPath: 'Work',
        settings: settings(),
        size: 100,
      ),
    );
    o.id = TaskStore(db).insert(o);
    final c = centre();
    await c.restore();
    expect(live(c, o.id)!.state, TaskState.paused);
    c.resume(o.id);
    await waitFor(() => rc.copies == 1);
    expect(rc.of('operations/stat'), isEmpty);
    expect(rc.lastCopy['_config'], {'IgnoreExisting': true});
  });

  test('a retried upload that rclone skipped over someone else\'s file is '
      'a name collision, not done; its own file counts as done', () async {
    final src = File('${dir.path}/a.mov')
      ..writeAsBytesSync(List.filled(100, 1));
    final mod = src.statSync().modified.toUtc().toIso8601String();
    TaskRecord retried(String key) {
      final o = TaskRecord(
        kind: TransferRunner.uploadKind,
        key: key,
        cls: TaskClass.transfer,
        createdAt: DateTime(2026),
        state: TaskState.paused,
        attempts: 1,
        resume: {'jobId': 3, 'executeId': 'old', 'group': 'task/9'},
        args: uploadArgs(
          src: src.path,
          name: 'a.mov',
          isFolder: false,
          destFolderId: 'F1',
          destRelPath: 'Work',
          settings: settings(),
          size: 100,
        ),
      );
      o.id = TaskStore(db).insert(o);
      return o;
    }

    final other = retried('upload:F1/a.mov');
    final c = centre();
    await c.restore();
    rc.statReply = {
      'item': {'Name': 'a.mov', 'Size': 42, 'ModTime': mod},
    };
    c.resume(other.id);
    await waitFor(() => rc.copies == 1);
    rc.finish(1);
    await waitFor(() => live(c, other.id)?.state == TaskState.failed);
    expect(live(c, other.id)!.error, contains('already exists'));

    final own = retried('upload:F1/b.mov');
    await c.restore();
    rc.statReply = {
      'item': {'Name': 'a.mov', 'Size': 100, 'ModTime': mod},
    };
    c.resume(own.id);
    await waitFor(() => rc.copies == 2);
    rc.finish(2);
    await waitFor(() => live(c, own.id) == null);
  });

  test('a retried upload whose local source is gone says so', () async {
    final src = File('${dir.path}/a.mov')
      ..writeAsBytesSync(List.filled(100, 1));
    final o = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/a.mov',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
      state: TaskState.paused,
      attempts: 1,
      resume: {'jobId': 3, 'executeId': 'old', 'group': 'task/9'},
      args: uploadArgs(
        src: src.path,
        name: 'a.mov',
        isFolder: false,
        destFolderId: 'F1',
        destRelPath: 'Work',
        settings: settings(),
        size: 100,
      ),
    );
    o.id = TaskStore(db).insert(o);
    final c = centre();
    await c.restore();
    rc.statReply = {
      'item': {'Name': 'a.mov', 'Size': 42, 'ModTime': '2020-01-01T00:00:00Z'},
    };
    src.deleteSync();
    c.resume(o.id);
    await waitFor(() => rc.copies == 1);
    rc.finish(1);
    await waitFor(() => live(c, o.id)?.state == TaskState.failed);
    expect(live(c, o.id)!.error, contains('no longer exists'));
  });

  test('an upload job that finished while the app was away is checked the '
      'same way', () async {
    final src = File('${dir.path}/a.mov')
      ..writeAsBytesSync(List.filled(100, 1));
    rc.jobs[1] = {'executeId': 'exec-1', 'finished': true, 'success': true};
    rc.statReply = {
      'item': {'Name': 'a.mov', 'Size': 42, 'ModTime': '2020-01-01T00:00:00Z'},
    };
    final o = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/a.mov',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
      state: TaskState.running,
      attempts: 2,
      resume: {'jobId': 1, 'executeId': 'exec-1', 'group': 'task/9'},
      args: uploadArgs(
        src: src.path,
        name: 'a.mov',
        isFolder: false,
        destFolderId: 'F1',
        destRelPath: 'Work',
        settings: settings(),
        size: 100,
      ),
    );
    o.id = TaskStore(db).insert(o);
    final c = centre();
    await c.restore();
    expect(live(c, o.id)!.state, TaskState.failed);
    expect(live(c, o.id)!.error, contains('already exists'));
  });

  test('a retried folder upload fails when skipped files differ, never '
      'overwriting; all present counts as done', () async {
    final src = Directory('${dir.path}/Pics')..createSync();
    File('${src.path}/a.txt').writeAsStringSync('abc');
    File('${src.path}/sub/b.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('hello');
    TaskRecord retried(String key) {
      final o = TaskRecord(
        kind: TransferRunner.uploadKind,
        key: key,
        cls: TaskClass.transfer,
        createdAt: DateTime(2026),
        state: TaskState.paused,
        attempts: 1,
        resume: {'jobId': 3, 'executeId': 'old', 'group': 'task/9'},
        args: uploadArgs(
          src: src.path,
          name: 'Pics',
          isFolder: true,
          destFolderId: 'F1',
          destRelPath: 'Work',
          settings: settings(),
        ),
      );
      o.id = TaskStore(db).insert(o);
      return o;
    }

    final bad = retried('upload:F1/Pics');
    final c = centre();
    await c.restore();
    rc.listReply = {
      'list': [
        {'Path': 'a.txt', 'Size': 3},
        {'Path': 'sub/b.txt', 'Size': 99}, // someone else's file was kept
      ],
    };
    c.resume(bad.id);
    await waitFor(() => rc.of('sync/copy').length == 1);
    rc.finish(1);
    await waitFor(() => live(c, bad.id)?.state == TaskState.failed);
    expect(live(c, bad.id)!.error, contains('1 of 2 files'));
    expect(rc.of('operations/list').single, {
      'fs': 'gdrive,root_folder_id=F1:Pics',
      'remote': '',
      'opt': {'recurse': true, 'filesOnly': true},
    });
    expect(rc.of('sync/copy').single['_config'], {'IgnoreExisting': true});
    // A recursive Drive listing can outlast the 5 s default.
    expect(rc.timeouts['operations/list'], const Duration(minutes: 5));

    final good = retried('upload:F1/Pics2');
    await c.restore();
    rc.listReply = {
      'list': [
        {'Path': 'a.txt', 'Size': 3},
        {'Path': 'sub/b.txt', 'Size': 5},
      ],
    };
    c.resume(good.id);
    await waitFor(() => rc.of('sync/copy').length == 2);
    rc.finish(2);
    await waitFor(() => live(c, good.id) == null);
  });

  test(
    'a finished folder upload whose source is gone reattaches as done',
    () async {
      rc.jobs[1] = {'executeId': 'exec-1', 'finished': true, 'success': true};
      final o = TaskRecord(
        kind: TransferRunner.uploadKind,
        key: 'upload:F1/Gone',
        cls: TaskClass.transfer,
        createdAt: DateTime(2026),
        state: TaskState.running,
        attempts: 1,
        resume: {'jobId': 1, 'executeId': 'exec-1', 'group': 'task/9'},
        args: uploadArgs(
          src: '${dir.path}/Gone',
          name: 'Gone',
          isFolder: true,
          destFolderId: 'F1',
          destRelPath: 'Work',
          settings: settings(),
        ),
      );
      o.id = TaskStore(db).insert(o);
      final c = centre();
      await c.restore();
      expect(live(c, o.id), isNull); // done, not paused as interrupted
      expect(
        TaskStore(db).history().singleWhere((t) => t.id == o.id).state,
        TaskState.done,
      );
      expect(rc.of('operations/list'), isEmpty);
    },
  );

  test(
    'downloadFolder: sync/copy from the folder id into a free local name',
    () async {
      Directory('${dir.path}/Pics').createSync();
      final c = centre();
      final t = c.enqueue(
        TransferRunner.kindName,
        key: 'download:FOLD',
        cls: TaskClass.transfer,
        args: downloadFolderArgs(
          const SubfolderCard(
            id: 'FOLD',
            name: 'Pics',
            relPath: 'Work/Pics',
            videoCount: 0,
          ),
          settings(),
        ),
      );
      await waitFor(() => rc.of('sync/copy').isNotEmpty);
      expect(rc.of('sync/copy').single, {
        'srcFs': 'gdrive,root_folder_id=FOLD:',
        'dstFs': '${dir.path}/Pics (2)',
        'createEmptySrcDirs': true,
        '_group': 'task/${t.id}',
        '_config': {'MultiThreadStreams': 8},
      });
      expect(t.resume['dst'], 'Pics (2)');
      expect(t.args['fileId'], 'FOLD'); // task views key downloads by it
      rc.finish(1);
      await waitFor(() => t.state == TaskState.done);
    },
  );

  test('new ops have no legacy fallback without rc', () async {
    rc.available = false;
    final lib = FakeDriveLibraryService();
    addTearDown(lib.dispose);
    final c = centre(legacy: lib);
    final t = c.enqueue(
      TransferRunner.kindName,
      key: 'download:FOLD',
      cls: TaskClass.transfer,
      args: downloadFolderArgs(
        const SubfolderCard(id: 'FOLD', name: 'P', relPath: 'P', videoCount: 0),
        settings(),
      ),
    );
    // Retryable: a later attempt may find rc up, so it is not failed outright.
    await waitFor(() => t.state == TaskState.retrying);
    expect(lib.startedDownloadVideoIds, isEmpty);
  });

  test('driveFolderFs refuses ids and remotes that would change options', () {
    expect(driveFolderFs('gdrive', 'a-B_9'), 'gdrive,root_folder_id=a-B_9:');
    for (final bad in ['a,b', 'a:b', 'a/b', '', 'x y']) {
      expect(() => driveFolderFs('gdrive', bad), throwsArgumentError);
    }
    expect(() => driveFolderFs('g,x=1', 'id'), throwsArgumentError);
    expect(() => driveFolderFs('g:', 'id'), throwsArgumentError);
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
