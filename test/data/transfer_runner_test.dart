import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/task_store.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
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
  Map<String, Map<String, Object?>>? statReplies;
  Map<String, dynamic> listReply = {'list': <Object?>[]};
  Object? startError;
  void Function(String method, Map<String, Object?> params)? onCall;
  // When set, operations/stat waits on it: a Drive lookup that stalls.
  Completer<Map<String, dynamic>>? statGate;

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
    onCall?.call(method, params);
    final gate = statGate;
    if (method == 'operations/stat' && gate != null) return gate.future;
    return switch (method) {
      'operations/stat' => statReplies?[params['remote']] ?? statReply,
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

const folderKey = 'download:FOLD';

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

  TaskCentre centre({
    FakeDriveLibraryService? legacy,
    Future<DownloadSource?> Function(String)? placeOf,
  }) {
    final c = TaskCentre(
      runners: [
        TransferRunner(
          rc: rc,
          legacy: legacy,
          pollInterval: const Duration(milliseconds: 1),
        )..placeOf = placeOf,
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

  for (final trashed in [false, true]) {
    test('a ${trashed ? 'trashed ' : ''}file is fetched from its folder by '
        'id, not by a path that may be stale', () async {
      final c = centre();
      c.enqueue(
        TransferRunner.kindName,
        key: 'download:id-t.mov',
        cls: TaskClass.transfer,
        args: {
          ...downloadArgs(file('t.mov'), settings()),
          'relPath': 'Old/t.mov',
          'folderId': 'F1',
          'trashed': trashed,
        },
      );
      await waitFor(() => rc.copies == 1);
      expect(
        (rc.lastCopy['srcFs'], rc.lastCopy['srcRemote']),
        (
          'gdrive${trashed ? ',trashed_only=true' : ''},root_folder_id=F1:',
          't.mov',
        ),
      );
    });
  }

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
    // cancel() and the poll loop may both stop it.
    expect(rc.of('job/stop'), allOf(isNotEmpty, everyElement({'jobid': 1})));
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

  (TaskCentre, TransferRunner) uploadCentre() {
    final r = TransferRunner(
      rc: rc,
      kind: TransferRunner.uploadKind,
      pollInterval: const Duration(milliseconds: 1),
    );
    final c = TaskCentre(runners: [r], store: TaskStore(db));
    centres.add(c);
    return (c, r);
  }

  TaskRecord moveUpload(
    TaskCentre c,
    String src,
    String name, {
    bool? folder,
  }) => c.enqueue(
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
      moveSource: true,
    ),
  );

  test('materializeLocalSource reads every file under a source', () {
    final f = File('${dir.path}/one.mov')..writeAsBytesSync([1, 2]);
    final d = Directory('${dir.path}/Pics/sub')..createSync(recursive: true);
    File('${dir.path}/Pics/a.jpg').writeAsBytesSync([1]);
    File('${d.path}/b.jpg').writeAsBytesSync(const []);
    expect(materializeLocalSource(f.path), 1);
    expect(materializeLocalSource('${dir.path}/Pics'), 2);
  });

  test(
    'an upload downloads cloud placeholders before rclone reads them',
    () async {
      final src = File('${dir.path}/a.mov')
        ..writeAsBytesSync(List.filled(100, 1));
      final (c, r) = uploadCentre();
      r.materialize = (path) async =>
          rc.calls.add(('materialize', {'p': path}));
      upload(c, src.path, 'a.mov');
      await waitFor(() => rc.copies == 1);
      final names = rc.calls.map((e) => e.$1).toList();
      expect(rc.of('materialize').single, {'p': src.path});
      expect(
        names.indexOf('materialize'),
        lessThan(names.indexOf('operations/copyfile')),
      );
    },
  );

  test(
    'a source that cannot be read fails with the reason, nothing copied',
    () async {
      final src = File('${dir.path}/a.mov')..writeAsBytesSync([1]);
      final (c, r) = uploadCentre();
      r.materialize = (path) async => throw const FileSystemException(
        'read',
        '',
        OSError('Resource deadlock avoided', 11),
      );
      final t = upload(c, src.path, 'a.mov');
      await waitFor(() => t.error != null);
      expect(
        t.error,
        'Could not read "a.mov" on this Mac: '
        'Resource deadlock avoided',
      );
      expect(rc.copies, 0);
    },
  );

  test('a missing source fails at once without retrying', () async {
    final (c, _) = uploadCentre();
    final t = upload(c, '${dir.path}/gone.mov', 'gone.mov');
    await waitFor(() => t.state == TaskState.failed);
    expect(t.error, contains('no longer exists'));
    expect(t.canRetry, isFalse);
    expect(t.attempts, 1);
  });

  test('a missing source renamed as duplicate does not auto-resolve from size only', () async {
    final (c, _) = uploadCentre();
    rc.statReplies = {
      'clip (2).mp4': {'item': null},
      'clip.mp4': {
        'item': {'Name': 'clip.mp4', 'Size': 4096},
      },
    };
    final t = c.enqueue(
      TransferRunner.uploadKind,
      key: 'upload:F1/clip (2).mp4',
      cls: TaskClass.transfer,
      args: uploadArgs(
        src: '${dir.path}/clip.mp4',
        name: 'clip (2).mp4',
        isFolder: false,
        destFolderId: 'F1',
        destRelPath: 'Work',
        settings: settings(),
        size: 4096,
        moveSource: true,
      ),
    );
    await waitFor(() => t.state == TaskState.failed);
    expect(t.error, contains('no longer exists on this Mac'));
    expect(t.canRetry, isFalse);
    expect(rc.copies, 0);
  });

  test('already-exists upload conflict is marked non-retryable', () async {
    final src = File('${dir.path}/dup.mp4')..writeAsBytesSync([1, 2, 3]);
    rc.statReply = {
      'item': {'Name': 'dup.mp4', 'Size': 99},
    };
    final (c, _) = uploadCentre();
    final t = upload(c, src.path, 'dup.mp4');
    await waitFor(() => t.state == TaskState.failed);
    expect(t.error, contains('already exists'));
    expect(t.canRetry, isFalse);
  });

  String md5Hex(List<int> bytes) => md5.convert(bytes).toString();

  Map<String, dynamic> statOf(File f, {String? hash}) => {
    'item': {
      'Name': p.basename(f.path),
      'Size': f.lengthSync(),
      'ModTime': f.statSync().modified.toUtc().toIso8601String(),
      'Hashes': {'md5': ?hash},
    },
  };

  test(
    'a moved file goes to the Trash only once Drive has the same bytes',
    () async {
      final bytes = List.filled(100, 1);
      final src = File('${dir.path}/a.mov')..writeAsBytesSync(bytes);
      final (c, r) = uploadCentre();
      final trashed = <String>[];
      r.trashSource = (path) async => trashed.add(path);
      final t = moveUpload(c, src.path, 'a.mov');
      await waitFor(() => rc.copies == 1);
      expect(trashed, isEmpty);
      // The name check lists the Drive folder: 2,243 files took 5.6 s.
      expect(rc.timeouts['operations/stat'], const Duration(minutes: 2));
      rc.timeouts.clear();
      rc.statReply = statOf(src, hash: md5Hex(bytes).toUpperCase());
      rc.finish(1);
      await waitFor(() => t.state == TaskState.done);
      expect(rc.timeouts['operations/stat'], const Duration(minutes: 2));
      expect(trashed, [src.path]);
      expect(rc.of('operations/stat').last['opt'], {
        'showHash': true,
        'hashTypes': ['md5'],
      });
      expect(t.resume['verified'], isTrue);
    },
  );

  test('a moved file stays when Drive has other bytes or no MD5', () async {
    final src = File('${dir.path}/a.mov')
      ..writeAsBytesSync(List.filled(100, 1));
    final (c, r) = uploadCentre();
    final trashed = <String>[];
    r.trashSource = (path) async => trashed.add(path);
    final kept = <String>[];
    r.sourceKept = kept.add;
    // Same size and time, other content (edited while rclone read it, or
    // a file IgnoreExisting kept): still an upload, never a move.
    final a = moveUpload(c, src.path, 'a.mov');
    await waitFor(() => rc.copies == 1);
    rc.statReply = statOf(src, hash: md5Hex(List.filled(100, 2)));
    rc.finish(1);
    await waitFor(() => a.state == TaskState.done);
    rc.statReply = {'item': null};
    final b = moveUpload(c, src.path, 'b.mov');
    await waitFor(() => rc.copies == 2);
    rc.statReply = statOf(src);
    rc.finish(2);
    await waitFor(() => b.state == TaskState.done);
    expect(trashed, isEmpty);
    expect(kept, [src.path, src.path]); // both moves said so
    expect(src.existsSync(), isTrue);
  });

  test(
    'a moved file that rclone skipped over another file stays put',
    () async {
      final src = File('${dir.path}/a.mov')
        ..writeAsBytesSync(List.filled(100, 1));
      final (c, r) = uploadCentre();
      final trashed = <String>[];
      r.trashSource = (path) async => trashed.add(path);
      final t = moveUpload(c, src.path, 'a.mov');
      await waitFor(() => rc.copies == 1);
      rc.statReply = {
        'item': {
          'Name': 'a.mov',
          'Size': 42,
          'ModTime': '2020-01-01T00:00:00Z',
        },
      };
      rc.finish(1);
      await waitFor(() => t.state == TaskState.failed);
      expect(t.error, contains('already exists'));
      expect(trashed, isEmpty);
    },
  );

  test('a moved folder is trashed only when every file matches by MD5 and '
      'it has no links Drive never got', () async {
    Directory folder(String name) {
      final d = Directory('${dir.path}/$name')..createSync();
      File('${d.path}/x.jpg').writeAsBytesSync(List.filled(5, 1));
      return d;
    }

    final plain = folder('Plain');
    final linked = folder('Linked');
    final other = folder('Other');
    Link('${linked.path}/l').createSync('${linked.path}/x.jpg');
    final (c, r) = uploadCentre();
    final trashed = <String>[];
    r.trashSource = (path) async => trashed.add(path);
    Future<void> run(Directory d, int job, String hash) async {
      rc.listReply = {
        'list': [
          {
            'Path': 'x.jpg',
            'Size': 5,
            'Hashes': {'md5': hash},
          },
        ],
      };
      final t = moveUpload(c, d.path, p.basename(d.path), folder: true);
      await waitFor(() => rc.of('sync/copy').length == job);
      rc.finish(job);
      await waitFor(() => t.state == TaskState.done);
    }

    final good = md5Hex(List.filled(5, 1));
    await run(plain, 1, good);
    await run(linked, 2, good);
    await run(other, 3, md5Hex(List.filled(5, 9))); // same size, other bytes
    expect(trashed, [plain.path]);
  });

  test('a move the app quit after trashing finishes on relaunch', () async {
    rc.jobs[1] = {'executeId': 'exec-1', 'finished': true, 'success': true};
    rc.statReply = {
      'item': {'Name': 'a.mov', 'Size': 100, 'ModTime': '2020-01-01T00:00:00Z'},
    };
    final o = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/a.mov',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
      state: TaskState.running,
      attempts: 1,
      resume: {
        'jobId': 1,
        'executeId': 'exec-1',
        'group': 'task/9',
        'verified': true,
      },
      args: uploadArgs(
        src: '${dir.path}/gone.mov', // already in the Trash
        name: 'a.mov',
        isFolder: false,
        destFolderId: 'F1',
        destRelPath: 'Work',
        settings: settings(),
        size: 100,
        moveSource: true,
      ),
    );
    o.id = TaskStore(db).insert(o);
    final (c, r) = uploadCentre();
    r.trashSource = (_) async => fail('trashed twice');
    await c.restore();
    expect(live(c, o.id), isNull); // done leaves live at once
    expect(
      TaskStore(db).history().singleWhere((t) => t.id == o.id).state,
      TaskState.done,
    );
  });

  test('a verified move whose rclone job is gone after a restart is done, '
      'not "no longer exists"', () async {
    final o = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/a.mov',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
      state: TaskState.running,
      attempts: 1,
      resume: {
        'jobId': 1,
        'executeId': 'old-rclone',
        'group': 'task/9',
        'verified': true,
      },
      args: uploadArgs(
        src: '${dir.path}/gone.mov',
        name: 'a.mov',
        isFolder: false,
        destFolderId: 'F1',
        destRelPath: 'Work',
        settings: settings(),
        size: 100,
        moveSource: true,
      ),
    );
    o.id = TaskStore(db).insert(o);
    final (c, r) = uploadCentre();
    r.trashSource = (_) async => fail('trashed twice');
    await c.restore();
    expect(live(c, o.id)!.state, TaskState.paused);
    c.resume(o.id);
    await waitFor(() => live(c, o.id) == null);
    expect(rc.copies, 0);
    expect(
      TaskStore(db).history().singleWhere((t) => t.id == o.id).state,
      TaskState.done,
    );
  });

  test('a move whose job finished while the app was away saves the '
      'verified checkpoint before trashing', () async {
    final bytes = List.filled(100, 1);
    final src = File('${dir.path}/a.mov')..writeAsBytesSync(bytes);
    rc.jobs[1] = {'executeId': 'exec-1', 'finished': true, 'success': true};
    rc.statReply = statOf(src, hash: md5Hex(bytes));
    final o = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/a.mov',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
      state: TaskState.running,
      attempts: 1,
      resume: {'jobId': 1, 'executeId': 'exec-1', 'group': 'task/9'},
      args: uploadArgs(
        src: src.path,
        name: 'a.mov',
        isFolder: false,
        destFolderId: 'F1',
        destRelPath: 'Work',
        settings: settings(),
        size: 100,
        moveSource: true,
      ),
    );
    o.id = TaskStore(db).insert(o);
    final (c, r) = uploadCentre();
    final persistedAtTrash = <Object?>[];
    // A quit right after this call must still find the checkpoint on disk.
    r.trashSource = (path) async => persistedAtTrash.add(
      TaskStore(db)
          .loadLive()
          .singleWhere((t) => t.id == o.id)
          .resume['verified'],
    );
    await c.restore();
    await waitFor(() => live(c, o.id) == null);
    expect(persistedAtTrash, [true]);
    expect(rc.copies, 0);
    expect(
      TaskStore(db).history().singleWhere((t) => t.id == o.id).state,
      TaskState.done,
    );
  });

  test('Cancel during the move check keeps the source', () async {
    final bytes = List.filled(100, 1);
    final src = File('${dir.path}/a.mov')..writeAsBytesSync(bytes);
    final (c, r) = uploadCentre();
    final trashed = <String>[];
    r.trashSource = (path) async => trashed.add(path);
    final t = moveUpload(c, src.path, 'a.mov');
    await waitFor(() => rc.copies == 1);
    rc.statReply = statOf(src, hash: md5Hex(bytes));
    rc.onCall = (method, params) {
      if (method == 'operations/stat' && params['opt'] != null) c.cancel(t.id);
    };
    rc.finish(1);
    await waitFor(() => t.state.isTerminal);
    expect(t.state, TaskState.cancelled);
    expect(trashed, isEmpty);
    expect(src.existsSync(), isTrue);
  });

  test('a source swapped after hashing, mtime restored, stays put', () async {
    final bytes = List.filled(100, 1);
    final src = File('${dir.path}/a.mov')..writeAsBytesSync(bytes);
    final (c, r) = uploadCentre();
    final trashed = <String>[];
    r.trashSource = (path) async => trashed.add(path);
    final kept = <String>[];
    r.sourceKept = kept.add;
    final t = moveUpload(c, src.path, 'a.mov');
    await waitFor(() => rc.copies == 1);
    // Drive holds the original bytes; while their MD5 is fetched, another
    // app swaps in same-size content and sets the old mtime back.
    rc.statReply = statOf(src, hash: md5Hex(bytes));
    final mtime = src.lastModifiedSync();
    rc.onCall = (method, params) {
      if (method != 'operations/stat' || params['opt'] == null) return;
      final tmp = File('${dir.path}/swap')
        ..writeAsBytesSync(List.filled(100, 2))
        ..setLastModifiedSync(mtime);
      tmp.renameSync(src.path);
    };
    rc.finish(1);
    await waitFor(() => t.state == TaskState.done);
    expect(trashed, isEmpty);
    expect(kept, [src.path]);
    expect(src.readAsBytesSync(), List.filled(100, 2));
  });

  test('Cancel while a cloud placeholder downloads stops at once', () async {
    final src = File('${dir.path}/a.mov')..writeAsBytesSync([1]);
    final (c, r) = uploadCentre();
    var reading = false;
    r.materialize = (_) {
      reading = true;
      return Completer<void>().future; // File Provider never answers
    };
    final t = upload(c, src.path, 'a.mov');
    await waitFor(() => reading);
    c.cancel(t.id);
    await waitFor(() => t.state.isTerminal);
    expect(t.state, TaskState.cancelled);
    expect(rc.copies, 0);
  });

  test('Cancel during a slow destination name check stops at once', () async {
    final src = File('${dir.path}/a.mov')..writeAsBytesSync([1]);
    final (c, r) = uploadCentre();
    var reading = false;
    r.materialize = (_) async => reading = true;
    rc.statGate = Completer(); // Drive never answers the lookup
    final t = upload(c, src.path, 'a.mov');
    await waitFor(() => rc.of('operations/stat').isNotEmpty);
    c.cancel(t.id);
    await waitFor(() => t.state.isTerminal);
    expect(t.state, TaskState.cancelled);
    expect(reading, isFalse);
    expect(rc.copies, 0);
  });

  test('a named pipe in a dropped folder is skipped, never opened', () {
    final d = Directory('${dir.path}/Dev')..createSync();
    File('${d.path}/a').writeAsBytesSync([1]);
    final r = Process.runSync('/usr/bin/mkfifo', ['${d.path}/pipe']);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    // Opening the pipe would block this isolate forever: a regression
    // hangs the run here.
    expect(materializeLocalSource(d.path), 1);
    expect(localDigests(d.path)!.keys, ['a']);
  }, timeout: const Timeout(Duration(seconds: 10)));

  test('localDigests refuses links and hashes every file', () {
    final d = Directory('${dir.path}/D')..createSync();
    File('${d.path}/a').writeAsBytesSync([1, 2, 3]);
    final got = localDigests(d.path)!;
    expect(got.keys, ['a']);
    expect(got['a']!.md5, md5Hex([1, 2, 3]));
    expect(got['a']!.size, 3);
    Link('${d.path}/l').createSync('${d.path}/a');
    expect(localDigests(d.path), isNull);
    expect(localDigests('${dir.path}/missing'), isNull);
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
    await waitFor(() => live(c, o.id)?.state == TaskState.failed);
    expect(live(c, o.id)!.error, contains('no longer exists'));
    expect(rc.copies, 0); // fails before rclone is asked to read it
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

  test('a reattached upload that fails for good offers no Retry', () async {
    rc.jobs[1] = {'executeId': 'exec-1', 'finished': true, 'success': true};
    rc.statReply = {
      'item': {'Name': 'gone.mov', 'Size': 1},
    };
    final o = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/gone.mov',
      cls: TaskClass.transfer,
      createdAt: DateTime(2026),
      state: TaskState.running,
      attempts: 1,
      resume: {'jobId': 1, 'executeId': 'exec-1', 'group': 'task/9'},
      args: uploadArgs(
        src: '${dir.path}/gone.mov',
        name: 'gone.mov',
        isFolder: false,
        destFolderId: 'F1',
        destRelPath: 'Work',
        settings: settings(),
      ),
    );
    o.id = TaskStore(db).insert(o);
    final c = centre();
    await c.restore();
    final t = live(c, o.id)!;
    expect(t.state, TaskState.failed);
    expect(t.error, contains('no longer exists'));
    expect(t.canRetry, isFalse);
  });

  test(
    'downloadFolder: sync/copy from the folder id into a free local name',
    () async {
      Directory('${dir.path}/Pics').createSync();
      final c = centre();
      final t = c.enqueue(
        TransferRunner.kindName,
        key: folderKey,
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
        // A retry skips a file edited in the reused folder.
        '_config': {'MultiThreadStreams': 8, 'UpdateOlder': true},
      });
      expect(t.resume['dst'], 'Pics (2)');
      expect(t.args['fileId'], 'FOLD'); // task views key downloads by it
      rc.finish(1);
      await waitFor(() => t.state == TaskState.done);
    },
  );

  test('downloadFolder: a trashed folder is listed from the Trash', () async {
    final c = centre(
      placeOf: (id) async => (
        name: 'Pics',
        relPath: 'Pics',
        trashed: true,
        folderId: 'root',
        shared: false,
      ),
    );
    c.enqueue(
      TransferRunner.kindName,
      key: folderKey,
      cls: TaskClass.transfer,
      args: downloadFolderArgs(
        const SubfolderCard(
          id: 'FOLD',
          name: 'Pics',
          relPath: 'Pics',
          videoCount: 0,
        ),
        settings(),
      ),
    );
    await waitFor(() => rc.of('sync/copy').isNotEmpty);
    expect(
      rc.of('sync/copy').single['srcFs'],
      'gdrive,trashed_only=true,root_folder_id=FOLD:',
    );
  });

  test('new ops have no legacy fallback without rc', () async {
    rc.available = false;
    final lib = FakeDriveLibraryService();
    addTearDown(lib.dispose);
    final c = centre(legacy: lib);
    final t = c.enqueue(
      TransferRunner.kindName,
      key: folderKey,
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
