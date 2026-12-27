import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/task_store.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import '../tasks/fakes.dart';
import 'transfer_runner_test.dart' show FakeRc, waitFor;

void main() {
  late Directory dir;
  late Database db;
  late FakeRunner runner;
  late TaskCentre tasks;
  late FakeRc rc;
  late UploadService svc;
  late RcloneBackendSettings settings;
  late List<String> trashed;
  late List<String> restored;
  late int kicks;
  var now = DateTime(2026);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('up');
    db = sqlite3.openInMemory();
    runLibraryMigrations(db);
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'ROOT')");
    db.execute('''
      INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
        ('F1', 'Work', 'ROOT', 'Work', 1, 0),
        ('SH', 'Shared', NULL, '', 0, 0),
        ('TR', 'Old', 'ROOT', 'Old', 1, 1),
        ('E2', 'Pics', 'F1', 'Work/Pics', 1, 0)
    ''');
    db.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
        ('E1', 'A.mov', 'F1', 'Work/A.mov', 1, 0),
        ('GONE', 'b.mov', 'F1', 'Work/b.mov', 1, 1)
    ''');
    runner = FakeRunner(TransferRunner.uploadKind);
    tasks = TaskCentre(runners: [runner, FakeRunner(TransferRunner.kindName)]);
    rc = FakeRc();
    settings = RcloneBackendSettings.defaults(homeDir: dir.path)
        .copyWith(downloadsDir: dir.path);
    trashed = [];
    restored = [];
    kicks = 0;
    now = DateTime(2026);
    svc = UploadService(
      db: db,
      tasks: tasks,
      settings: () => settings,
      trashExisting: (id) async => trashed.add(id),
      restoreExisting: (ids) async => restored.addAll(ids),
      kickSync: () async {
        kicks++;
        return true;
      },
      rc: rc,
      now: () => now,
    );
  });
  tearDown(() {
    svc.dispose();
    tasks.dispose();
    rc.close();
    db.close();
    dir.deleteSync(recursive: true);
  });

  String local(String name, {bool folder = false}) {
    final path = '${dir.path}/src/$name';
    if (folder) {
      Directory(path).createSync(recursive: true);
    } else {
      File(path)
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(7, 0));
    }
    return path;
  }

  Future<UploadConflictResolution?> never(UploadConflict c) =>
      fail('unexpected conflict ${c.name}');

  test(
    'refuses read-only mounts, shared, trashed and unknown folders',
    () async {
      expect(svc.refusal('F1'), isNull);
      expect(svc.refusal('ROOT'), isNull); // root is never a folders row
      expect(svc.refusal('SH'), contains('My Drive'));
      expect(svc.refusal('TR'), contains('Trash'));
      expect(svc.refusal('nope'), isNotNull);
      settings = settings.copyWith(readOnly: true);
      expect(svc.refusal('F1'), contains('read-only'));
      await expectLater(
        svc.plan([local('x.mov')], 'F1', never),
        throwsStateError,
      );
      expect(tasks.live, isEmpty);
    },
  );

  test(
    'no conflict: one upload task per item with file size and folder op',
    () async {
      final out = await svc.plan(
        [local('x.mov'), local('Album', folder: true), local('b.mov')],
        'F1',
        never, // b.mov is only in the Trash
      );
      expect(out.map((t) => t.kind).toSet(), {TransferRunner.uploadKind});
      expect(out.map((t) => t.args['name']), ['x.mov', 'Album', 'b.mov']);
      expect(out[0].args['op'], 'uploadFile');
      expect(out[0].args['size'], 7);
      expect(out[1].args['op'], 'uploadFolder');
      expect(out[0].args['destRelPath'], 'Work');
      expect(out[0].key, 'upload:F1/x.mov');
      expect(
        out.every((t) => t.persistent && t.cls == TaskClass.transfer),
        isTrue,
      );
    },
  );

  test('keep both renames case-insensitively; skip drops; apply-to-all '
      'answers files and folders separately', () async {
    final asked = <String>[];
    final out = await svc.plan(
      [local('a.mov'), local('pics', folder: true), local('extra.txt')],
      'F1',
      (c) async {
        asked.add(c.name);
        return const UploadConflictResolution(
          action: UploadConflictAction.keepBoth,
          applyToAll: true,
        );
      },
    );
    expect(asked, ['a.mov', 'pics']);
    expect(out.map((t) => t.args['name']), [
      'a (2).mov',
      'pics (2)',
      'extra.txt',
    ]);

    final skipped = await svc.plan(
      [local('a.mov')],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.skip),
    );
    expect(skipped, isEmpty);
  });

  test(
    'replace trashes the existing item first, then uploads the name',
    () async {
      final out = await svc.plan(
        [local('a.mov')],
        'F1',
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      );
      expect(trashed, ['E1']);
      expect(out.single.args['name'], 'a.mov');
    },
  );

  test(
    'failed replace while closed restores originals and reports recovery',
    () async {
      svc.dispose();
      tasks.dispose();
      final store = TaskStore(db);
      tasks = TaskCentre(runners: [runner], store: store);
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (id) async {
          db.execute('UPDATE files SET trashed = 1 WHERE id = ?', [id]);
        },
        restoreExisting: (ids) async => restored.addAll(ids),
        kickSync: () async => true,
      );
      final task = (await svc.plan(
        [local('a.mov')],
        'F1',
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      )).single;
      await waitFor(() => runner.started.contains(task.id));
      expect(
        db.select(
          "SELECT value FROM meta WHERE key = 'upload_replace_pending'",
        ),
        isNotEmpty,
      );
      svc.dispose();
      tasks.dispose();

      // rclone finished with an error while the UI was closed. Reattachment
      // settles the persisted running task before UploadService observes it.
      final resumed = FakeRunner(TransferRunner.uploadKind)
        ..reattachResults[task.id] = TaskState.failed;
      tasks = TaskCentre(runners: [resumed], store: store);
      final messages = <String>[];
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (id) async {},
        restoreExisting: (ids) async => restored.addAll(ids),
        kickSync: () async => true,
        onMessage: messages.add,
      );
      await tasks.restore();
      await svc.reconcilePendingReplacements();
      expect(restored, ['E1']);
      expect(messages.single, contains('did not complete'));
      expect(svc.pendingRestorationIds, isEmpty);
      await svc.reconcilePendingReplacements();
      expect(restored, ['E1']);
    },
  );

  test('legacy replacement args survive failed startup reattachment', () async {
    svc.dispose();
    tasks.dispose();
    final store = TaskStore(db);
    final old = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/a.mov',
      cls: TaskClass.transfer,
      createdAt: DateTime.now(),
      state: TaskState.running,
      args: {
        'name': 'a.mov',
        'destFolderId': 'F1',
        'destRelPath': 'Work',
        'replaced': ['E1'],
      },
    );
    old.id = store.insert(old);
    final resumed = FakeRunner(TransferRunner.uploadKind)
      ..reattachResults[old.id] = TaskState.failed;
    tasks = TaskCentre(runners: [resumed], store: store);
    final messages = <String>[];
    svc = UploadService(
      db: db,
      tasks: tasks,
      settings: () => settings,
      trashExisting: (id) async {},
      restoreExisting: (ids) async => restored.addAll(ids),
      kickSync: () async => true,
      onMessage: messages.add,
    );
    await tasks.restore();
    await svc.reconcilePendingReplacements();
    expect(restored, ['E1']);
    expect(messages.single, contains('did not complete'));
    await svc.reconcilePendingReplacements();
    expect(restored, ['E1']);
  });

  test(
    'a restored original is not restored again with the failed one',
    () async {
      db.execute('INSERT INTO meta(key, value) VALUES(?, ?)', [
        'upload_replace_pending',
        '[{"txId":"t","phase":"restore_needed","ids":["E1","E2"]}]',
      ]);
      final calls = <String>[];
      final other = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (_) async {},
        restoreExisting: (ids) async {
          calls.addAll(ids);
          if (ids.contains('E1')) throw StateError('down');
        },
        kickSync: () async => true,
      );
      addTearDown(other.dispose);

      await other.retryPendingRestorations();
      await other.retryPendingRestorations();

      expect(calls, ['E1', 'E2', 'E1']);
    },
  );

  test(
    'sync reconciliation during Replace leaves active originals trashed',
    () async {
      svc.dispose();
      final trashStarted = Completer<void>();
      final finishTrash = Completer<void>();
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (id) async {
          db.execute('UPDATE files SET trashed = 1 WHERE id = ?', [id]);
          trashStarted.complete();
          await finishTrash.future;
        },
        restoreExisting: (ids) async => restored.addAll(ids),
        kickSync: () async => true,
      );
      final planning = svc.plan(
        [local('a.mov')],
        'F1',
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      );
      await trashStarted.future;
      await svc.reconcilePendingReplacements();
      expect(restored, isEmpty);
      final entries = jsonDecode(
        db
                .select(
                  "SELECT value FROM meta WHERE key = 'upload_replace_pending'",
                )
                .single['value']
            as String,
      ) as List;
      expect((entries.single as Map)['phase'], 'trashing');
      finishTrash.complete();
      final task = (await planning).single;
      await waitFor(() => runner.started.contains(task.id));
      await svc.reconcilePendingReplacements();
      expect(restored, isEmpty);
      runner.complete(task.id);
      await waitFor(() => task.state == TaskState.done);
      expect(
        db.select(
          "SELECT value FROM meta WHERE key = 'upload_replace_pending'",
        ),
        isEmpty,
      );
    },
  );

  test('replace restores the trashed item when the upload fails', () async {
    final t = (await svc.plan(
      [local('a.mov')],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.replace),
    )).single;
    expect(trashed, ['E1']);
    await waitFor(() => runner.started.contains(t.id));
    runner.fail(t.id, const TaskError('disk gone'));
    await waitFor(() => restored.isNotEmpty);
    expect(restored, ['E1']);
  });

  test('replace keeps the item trashed when the upload succeeds', () async {
    final t = (await svc.plan(
      [local('a.mov')],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.replace),
    )).single;
    await waitFor(() => runner.started.contains(t.id));
    runner.complete(t.id);
    await waitFor(() => kicks == 1);
    expect(restored, isEmpty);
  });

  test('replace trashes every existing item of that name', () async {
    db.execute(
      "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed) "
      "VALUES ('E9', 'a.MOV', 'F1', 'Work/a.MOV', 1, 0)",
    );
    await svc.plan(
      [local('a.mov')],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.replace),
    );
    expect(trashed.toSet(), {'E1', 'E9'});
  });

  test('a cancelled resolver queues nothing and trashes nothing', () async {
    final out = await svc.plan(
      [local('x.mov'), local('a.mov')],
      'F1',
      (c) async => null,
    );
    expect(out, isEmpty);
    expect(trashed, isEmpty);
    expect(tasks.live, isEmpty);
  });

  test('replace on every file conflict never trashes a folder', () async {
    final out = await svc.plan(
      [local('a.mov'), local('pics', folder: true)],
      'F1',
      (c) async => c.isDirectory
          ? const UploadConflictResolution(action: UploadConflictAction.skip)
          : const UploadConflictResolution(
              action: UploadConflictAction.replace,
              applyToAll: true,
            ),
    );
    expect(trashed, ['E1']);
    expect(out.map((t) => t.args['name']), ['a.mov']);
  });

  test('two sources replacing one name both upload', () async {
    final other = File('${dir.path}/other/a.mov')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[1]);
    final out = await svc.plan(
      [local('a.mov'), other.path],
      'F1',
      (c) async => const UploadConflictResolution(
        action: UploadConflictAction.replace,
        applyToAll: true,
      ),
    );
    expect(trashed, ['E1']);
    expect(out.map((t) => t.args['name']), ['a.mov', 'a (2).mov']);
    expect(out.map((t) => t.id).toSet(), hasLength(2));
  });

  test('replace is refused while that name is still uploading', () async {
    final src = local('a.mov');
    tasks
            .enqueue(
              TransferRunner.uploadKind,
              key: 'upload:F1/a.mov',
              cls: TaskClass.transfer,
              args: {'destFolderId': 'F1', 'src': src, 'name': 'a.mov'},
            )
            .state =
        TaskState.paused;
    await expectLater(
      svc.plan(
        [src],
        'F1',
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      ),
      throwsStateError,
    );
    expect(trashed, isEmpty);
    expect(tasks.live, hasLength(1));
  });

  test('rename uploads under the typed name and refuses a path', () async {
    Future<List<TaskRecord>> rename(String name) => svc.plan(
      [local('a.mov')],
      'F1',
      (c) async => UploadConflictResolution(
        action: UploadConflictAction.rename,
        customName: name,
      ),
    );
    await expectLater(rename('../b.mov'), throwsStateError);
    expect((await rename('b2.mov')).single.args['name'], 'b2.mov');
    expect(trashed, isEmpty);
  });

  test('two items of one name, or one in flight, get free names', () async {
    final first = await svc.plan([local('x.mov')], 'F1', never);
    final other = File('${dir.path}/other/x.mov')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[1]);
    final out = await svc.plan([local('x.mov'), other.path], 'F1', never);
    expect(first.single.args['name'], 'x.mov');
    expect(out.map((t) => t.args['name']), ['x (2).mov', 'x (3).mov']);
  });

  test('placeholders follow the live task until the synced row lands; '
      'the end refreshes the destination and kicks a sync', () async {
    final t = (await svc.plan([local('new.mov')], 'F1', never)).single;
    await waitFor(() => runner.started.contains(t.id));
    expect(svc.placeholders('F1').single.name, 'new.mov');
    expect(svc.placeholders('ROOT'), isEmpty);

    runner.complete(t.id);
    await waitFor(() => kicks == 1);
    expect(rc.of('vfs/refresh').single, {'dir': 'Work', 'recursive': 'false'});
    expect(svc.placeholders('F1').single.state, TaskState.done);

    db.execute(
      "INSERT INTO files(id, name, parent_id, in_my_drive) VALUES('N', 'new.mov', 'F1', 1)",
    );
    expect(svc.placeholders('F1'), isEmpty);
  });

  test('a failed upload into the root refreshes the root; a done one that '
      'never syncs drops after 5 minutes', () async {
    final a = (await svc.plan([local('a.mov')], 'ROOT', never)).single;
    final b = (await svc.plan([local('b.mov')], 'ROOT', never)).single;
    await waitFor(() => runner.started.length == 2);
    runner.fail(a.id, const TaskError('boom'));
    await waitFor(() => kicks == 1);
    expect(rc.of('vfs/refresh').single, {'recursive': 'false'});
    expect(svc.placeholders('ROOT').map((u) => u.name), ['b.mov']);
    runner.complete(b.id);
    await waitFor(() => kicks == 2);
    expect(svc.placeholders('ROOT'), hasLength(1));
    now = now.add(const Duration(minutes: 6));
    expect(svc.placeholders('ROOT'), isEmpty);
  });

  test('downloadFolder queues a download task keyed by the folder id', () {
    final t = svc.downloadFolder(
      const SubfolderCard(
        id: 'E2',
        name: 'Pics',
        relPath: 'Work/Pics',
        videoCount: 3,
      ),
    );
    expect(t.kind, TransferRunner.kindName);
    expect(t.key, 'download:E2');
    expect(t.args['op'], 'downloadFolder');
    expect(t.args['fileId'], 'E2');
    expect(t.args['dir'], dir.path);
  });

  test('upload replace persists transaction before trashing and reconciles on crash', () async {
    svc.dispose();
    var pendingDuringTrash = false;
    final crashSvc = UploadService(
      db: db,
      tasks: tasks,
      settings: () => settings,
      trashExisting: (id) async {
        // Verify the transaction is already persisted in meta before trashing.
        final row = db.select(
          "SELECT value FROM meta WHERE key = 'upload_replace_pending'",
        );
        pendingDuringTrash =
            row.isNotEmpty && (row.first['value'] as String).contains(id);
        trashed.add(id);
        db.execute('UPDATE files SET trashed = 1 WHERE id = ?', [id]);
        throw StateError('simulated crash');
      },
      restoreExisting: (ids) async => restored.addAll(ids),
      kickSync: () async => true,
      rc: rc,
      now: () => now,
    );
    addTearDown(crashSvc.dispose);

    await crashSvc.plan(
      [local('A.mov')],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.replace),
    );
    expect(pendingDuringTrash, isTrue);

    // Simulate a hard crash between _trashExisting and _tasks.enqueue:
    // fresh TaskCentre on restart has no enqueued upload task, while meta holds
    // the persisted 'trashing' transaction.
    crashSvc.dispose();
    restored.clear();
    db.execute(
      "INSERT OR REPLACE INTO meta(key, value) VALUES('upload_replace_pending', ?)",
      [
        '[{"txId":"tx_crash","destFolderId":"F1","name":"a.mov",'
            '"taskKey":"upload:F1/a.mov","ids":["E1"],"phase":"trashing"}]',
      ],
    );

    final freshTasks = TaskCentre(
      runners: [FakeRunner(TransferRunner.uploadKind)],
    );
    addTearDown(freshTasks.dispose);
    final recoveredSvc = UploadService(
      db: db,
      tasks: freshTasks,
      settings: () => settings,
      trashExisting: (id) async => trashed.add(id),
      restoreExisting: (ids) async => restored.addAll(ids),
      kickSync: () async => true,
      rc: rc,
      now: () => now,
    );
    addTearDown(recoveredSvc.dispose);

    await recoveredSvc.reconcilePendingReplacements();
    expect(restored, ['E1']);
    expect(recoveredSvc.pendingRestorationIds, isEmpty);
  });

  test(
    'recovery does not mistake an untouched duplicate for the upload',
    () async {
      db.execute(
        "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES ('E3', 'A.mov', 'F1', 'Work/A.mov', 1, 0)",
      );
      svc.dispose();
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (id) async {
          if (id == 'E3') throw const ReplaceTrashNotStarted('not started');
          db.execute('UPDATE files SET trashed = 1 WHERE id = ?', [id]);
        },
        restoreExisting: (ids) async => restored.addAll(ids),
        kickSync: () async => true,
      );
      await svc.plan(
        [local('A.mov')],
        'F1',
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      );
      final entries = jsonDecode(
        db
                .select(
                  "SELECT value FROM meta WHERE key = 'upload_replace_pending'",
                )
                .single['value']
            as String,
      ) as List;
      final entry = entries.single as Map<String, dynamic>;
      expect(entry['ids'], ['E1']);
      expect(entry['originalIds'], containsAll(['E1', 'E3']));
      // Simulate the crash after narrowing restoration IDs but before enqueue.
      entry['phase'] = 'trashing';
      entry.remove('taskId');
      db.execute(
        "UPDATE meta SET value = ? WHERE key = 'upload_replace_pending'",
        [jsonEncode(entries)],
      );
      svc.dispose();
      final freshTasks = TaskCentre(
        runners: [FakeRunner(TransferRunner.uploadKind)],
      );
      addTearDown(freshTasks.dispose);
      final recovered = UploadService(
        db: db,
        tasks: freshTasks,
        settings: () => settings,
        trashExisting: (id) async {},
        restoreExisting: (ids) async => restored.addAll(ids),
        kickSync: () async => true,
      );
      addTearDown(recovered.dispose);
      await recovered.reconcilePendingReplacements();
      expect(restored, ['E1']);
    },
  );

  test('legacy narrowed journal restores even with a same-name item', () async {
    db.execute("UPDATE files SET trashed = 1 WHERE id = 'E1'");
    db.execute(
      "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES ('E3', 'A.mov', 'F1', 'Work/A.mov', 1, 0)",
    );
    db.execute(
      "INSERT OR REPLACE INTO meta(key, value) VALUES('upload_replace_pending', ?)",
      [
        jsonEncode([
          {
            'txId': 'old',
            'destFolderId': 'F1',
            'name': 'A.mov',
            'ids': ['E1'],
            'phase': 'trashing',
          },
        ]),
      ],
    );
    await svc.reconcilePendingReplacements();
    expect(restored, ['E1']);
  });

  test('failed upload restoration notifies user, retains ids, and succeeds on retry', () async {
    svc.dispose();
    var shouldFailRestore = true;
    final messages = <String>[];
    final localSvc = UploadService(
      db: db,
      tasks: tasks,
      settings: () => settings,
      trashExisting: (id) async {
        trashed.add(id);
        db.execute('UPDATE files SET trashed = 1 WHERE id = ?', [id]);
      },
      restoreExisting: (ids) async {
        if (shouldFailRestore) {
          throw StateError('network down');
        }
        restored.addAll(ids);
      },
      onMessage: messages.add,
      kickSync: () async => true,
      rc: rc,
      now: () => now,
    );
    addTearDown(localSvc.dispose);

    final out = await localSvc.plan(
      [local('A.mov')],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.replace),
    );
    expect(trashed, ['E1']);
    await waitFor(() => runner.started.contains(out.single.id));
    runner.fail(out.single.id, const TaskError('upload failed'));

    await waitFor(() => messages.isNotEmpty);
    expect(messages.single, contains('Trash'));
    expect(localSvc.pendingRestorationIds, ['E1']);
    expect(restored, isEmpty);

    // Once Drive is reachable again, retrying restores E1 and clears pending state.
    shouldFailRestore = false;
    await localSvc.retryPendingRestorations();
    expect(restored, ['E1']);
    expect(localSvc.pendingRestorationIds, isEmpty);
  });

  test(
    'failed upload restoration schedules automatic backoff retry timer',
    () async {
      svc.dispose();
      var shouldFailRestore = true;
      final scheduled = <({Duration delay, void Function() fire})>[];
      final localSvc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (id) async {
          trashed.add(id);
          db.execute('UPDATE files SET trashed = 1 WHERE id = ?', [id]);
        },
        restoreExisting: (ids) async {
          if (shouldFailRestore) throw StateError('offline');
          restored.addAll(ids);
        },
        kickSync: () async => true,
        rc: rc,
        now: () => now,
        timer: (delay, cb) {
          scheduled.add((delay: delay, fire: cb));
          return Timer(const Duration(days: 1), () {})..cancel();
        },
      );
      addTearDown(localSvc.dispose);

      final out = await localSvc.plan(
        [local('A.mov')],
        'F1',
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      );
      await waitFor(() => runner.started.contains(out.single.id));
      runner.fail(out.single.id, const TaskError('upload failed'));
      await waitFor(() => scheduled.isNotEmpty);

      expect(scheduled.single.delay, const Duration(seconds: 30));
      expect(localSvc.pendingRestorationIds, ['E1']);

      shouldFailRestore = false;
      scheduled.single.fire();
      await waitFor(() => restored.isNotEmpty);
      expect(restored, ['E1']);
      expect(localSvc.pendingRestorationIds, isEmpty);
    },
  );

  test('new failed upload arriving while timer restoration is in flight is also restored', () async {
    svc.dispose();
    db.execute(
      "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed) "
      "VALUES('E3', 'C.mov', 'F1', 'Work/C.mov', 1, 0)",
    );
    var failFirstA = true;
    final gateA = Completer<void>();
    var awaitingA = false;
    final scheduled = <({Duration delay, void Function() fire})>[];
    final localSvc = UploadService(
      db: db,
      tasks: tasks,
      settings: () => settings,
      trashExisting: (id) async {
        trashed.add(id);
        db.execute('UPDATE files SET trashed = 1 WHERE id = ?', [id]);
      },
      restoreExisting: (ids) async {
        if (ids.contains('E1')) {
          if (failFirstA) {
            failFirstA = false;
            throw StateError('offline');
          }
          awaitingA = true;
          await gateA.future;
        }
        restored.addAll(ids);
      },
      kickSync: () async => true,
      rc: rc,
      now: () => now,
      timer: (delay, cb) {
        scheduled.add((delay: delay, fire: cb));
        return Timer(const Duration(days: 1), () {})..cancel();
      },
    );
    addTearDown(localSvc.dispose);

    // 1. Upload A fails and its initial restore fails -> retry timer scheduled.
    final taskA = (await localSvc.plan(
      [local('A.mov')],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.replace),
    )).single;
    await waitFor(() => runner.started.contains(taskA.id));
    runner.fail(taskA.id, const TaskError('boom A'));
    await waitFor(() => scheduled.isNotEmpty);

    // 2. Plan upload B while A's retry timer is about to run.
    final taskB = (await localSvc.plan(
      [local('C.mov')],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.replace),
    )).single;
    await waitFor(() => runner.started.contains(taskB.id));

    // 3. Fire A's retry timer; while restore(E1) is awaiting gateA, fail upload B.
    scheduled.single.fire();
    await waitFor(() => awaitingA);
    runner.fail(taskB.id, const TaskError('boom B'));
    await waitFor(() => localSvc.pendingRestorationIds.contains('E3'));

    // 4. Complete restore(E1); E3 must also be picked up and restored in the same pass.
    gateA.complete();
    await waitFor(() => restored.contains('E3'));
    expect(restored, containsAll(['E1', 'E3']));
    expect(localSvc.pendingRestorationIds, isEmpty);
  });

  test('a moved folder merge trashes nothing behind a link', () async {
    db.execute(
      'INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) '
      "VALUES ('EXT', 'ext', 'E2', 'Work/Pics/ext', 1, 0)",
    );
    final pics = local('Pics', folder: true);
    final kept = File('$pics/b.jpg')..writeAsBytesSync([4, 5, 6]);
    final outside = Directory('${dir.path}/outside')..createSync();
    final secret = File('${outside.path}/secret.txt')..writeAsBytesSync([1]);
    // Drive has Pics/ext, so a followed link would be merged file by file.
    final link = Link('$pics/ext')..createSync(outside.path);

    final runner = TransferRunner(
      rc: rc,
      kind: TransferRunner.uploadKind,
      pollInterval: const Duration(milliseconds: 1),
    );
    final moved = <String>[];
    runner.trashSource = (path) async {
      moved.add(path);
      File(path).deleteSync();
    };
    final centre = TaskCentre(runners: [runner]);
    final mover = UploadService(
      db: db,
      tasks: centre,
      settings: () => settings,
      trashExisting: (id) async => fail('nothing on Drive may be trashed'),
      kickSync: () async => true,
      rc: rc,
    );
    addTearDown(() {
      mover.dispose();
      centre.dispose();
    });
    // Drive holds a file, with the same bytes, once its copy has started.
    rc.onCall = (method, params) {
      if (method != 'operations/stat') return;
      final name = params['remote']! as String;
      final copy = rc
          .of('operations/copyfile')
          .where((c) => c['dstRemote'] == name)
          .firstOrNull;
      if (copy == null) {
        rc.statReply = {'item': null};
        return;
      }
      final src = File('${copy['srcFs']}/${copy['srcRemote']}');
      if (!src.existsSync()) return;
      rc.statReply = {
        'item': {
          'Name': name,
          'Size': src.lengthSync(),
          'ModTime': src.statSync().modified.toUtc().toIso8601String(),
          'Hashes': {'md5': localDigests(src.path)!['']!.md5},
        },
      };
    };

    final out = await mover.plan(
      [pics],
      'F1',
      (c) async =>
          const UploadConflictResolution(action: UploadConflictAction.merge),
      moveSources: true,
    );
    await waitFor(() {
      for (final id in rc.jobs.keys) {
        rc.finish(id);
      }
      return out.every((t) => t.state == TaskState.done);
    });

    expect(moved, [kept.path]);
    expect(secret.existsSync(), isTrue);
    expect(link.existsSync(), isTrue);
  });

  test(
    'failed replace strips replacement args so retry never re-restores',
    () async {
      svc.dispose();
      tasks.dispose();
      final store = TaskStore(db);
      tasks = TaskCentre(runners: [runner], store: store);
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (id) async => trashed.add(id),
        restoreExisting: (ids) async => restored.addAll(ids),
        kickSync: () async => true,
        rc: rc,
        now: () => now,
      );

      final t = (await svc.plan(
        [local('A.mov')],
        'F1',
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      )).single;
      await waitFor(() => runner.started.contains(t.id));
      expect(t.args['replaced'], ['E1']);
      expect(t.args['replacementTxId'], isNotNull);

      runner.fail(t.id, const TaskError('upload failed'));
      await waitFor(() => restored.length == 1);
      expect(t.args.containsKey('replaced'), isFalse);
      expect(t.args.containsKey('replacementTxId'), isFalse);
      final persisted = store.history().singleWhere((r) => r.id == t.id);
      expect(persisted.args.containsKey('replaced'), isFalse);
      expect(persisted.args.containsKey('replacementTxId'), isFalse);

      restored.clear();
      tasks.retry(t.id);
      await waitFor(() => runner.started.where((id) => id == t.id).length == 2);
      runner.fail(t.id, const TaskError('second failure'));
      await waitFor(() => t.state == TaskState.failed);
      await pumpEventQueue();
      expect(restored, isEmpty);
    },
  );

  test(
    'duplicate move-upload of the same source in flight is skipped',
    () async {
      final src = local('move_me.mp4');
      final first = await svc.plan([src], 'F1', never, moveSources: true);
      final second = await svc.plan([src], 'F1', never, moveSources: true);
      expect(first.map((t) => t.args['name']), ['move_me.mp4']);
      expect(second, isEmpty);
      expect(tasks.live.where((t) => !t.state.isTerminal), hasLength(1));
    },
  );

  test('reconcileFailedUploads resolves verified missing-source moves, '
      'does not trust size-only matches, requeues reappeared sources, and marks '
      'unresolved ones non-retryable', () async {
    db.execute(
      'INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, '
      'mime_type, size, modified_time, trashed) '
      'VALUES (?, ?, ?, ?, 1, ?, ?, ?, 0)',
      [
        'D_DONE',
        'Stockholm.mp4',
        'F1',
        'Stockholm.mp4',
        'video/mp4',
        1234,
        '2026-12-20T12:00:00Z',
      ],
    );
    final reappeared = local('back.mp4');
    TaskRecord addFailed(
      String key,
      String src,
      String name,
      int size, {
      Map<String, Object?> resume = const {},
    }) {
      final t = tasks.enqueue(
        TransferRunner.uploadKind,
        key: key,
        cls: TaskClass.transfer,
        args: {
          'op': 'uploadFile',
          'src': src,
          'name': name,
          'destFolderId': 'F1',
          'size': size,
          'moveSource': true,
        },
      );
      if (resume.isNotEmpty) t.resume = resume;
      return t;
    }

    final verified = addFailed(
      'upload:F1/verified.mp4',
      '${dir.path}/verified.mp4',
      'verified.mp4',
      1234,
      resume: const {'verified': true},
    );
    final sizeOnly = addFailed(
      'upload:F1/stockholm (2).mp4',
      '${dir.path}/Stockholm.mp4',
      'Stockholm (2).mp4',
      1234,
    );
    final back = addFailed('upload:F1/back.mp4', reappeared, 'back.mp4', 1);
    final gone = addFailed(
      'upload:F1/gone (2).mp4',
      '${dir.path}/gone.mp4',
      'gone (2).mp4',
      50,
    );
    await waitFor(
      () =>
          runner.started.contains(verified.id) &&
          runner.started.contains(sizeOnly.id),
    );
    runner.fail(
      verified.id,
      const TaskError('"verified.mp4" no longer exists on this Mac'),
    );
    runner.fail(
      sizeOnly.id,
      const TaskError('"Stockholm (2).mp4" no longer exists on this Mac'),
    );
    await waitFor(
      () =>
          runner.started.contains(back.id) && runner.started.contains(gone.id),
    );
    runner.fail(
      back.id,
      const TaskError('"back.mp4" no longer exists on this Mac'),
    );
    runner.fail(
      gone.id,
      const TaskError('"gone (2).mp4" no longer exists on this Mac'),
    );
    await waitFor(
      () =>
          verified.state == TaskState.failed &&
          sizeOnly.state == TaskState.failed &&
          back.state == TaskState.failed &&
          gone.state == TaskState.failed,
    );

    final result = await svc.reconcileFailedUploads();
    expect(result.resolved, 1);
    expect(result.requeued, 1);
    expect(result.markedNonRetryable, 2);
    expect(verified.state, TaskState.done);
    expect(sizeOnly.state, TaskState.failed);
    expect(sizeOnly.canRetry, isFalse);
    expect(back.state, anyOf(TaskState.queued, TaskState.running));
    expect(gone.state, TaskState.failed);
    expect(gone.canRetry, isFalse);
    expect(gone.error, '"gone.mp4" no longer exists on this Mac');
  });

  test('TaskStore.updateSettledSnapshot refuses to overwrite newer or active rows', () {
    final store = TaskStore(db);
    final t = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/snap.mp4',
      cls: TaskClass.transfer,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(2000),
      state: TaskState.failed,
      args: {
        'name': 'snap.mp4',
        'replaced': ['OLD_ID'],
      },
    );
    t.id = store.insert(t);

    // Simulate retry: row moves to active 'queued' state with newer timestamp.
    t
      ..state = TaskState.queued
      ..updatedAt = DateTime.fromMillisecondsSinceEpoch(3000);
    t.args['keep'] = true;
    store.update(t);

    // Stale failed snapshot from earlier must NOT overwrite queued row.
    final stale = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/snap.mp4',
      cls: TaskClass.transfer,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(2000),
      state: TaskState.failed,
      args: {'name': 'snap.mp4'},
    )..id = t.id;
    expect(store.updateIfSettledNotNewer(stale), isFalse);
    final afterActive = store.loadLive().single;
    expect(afterActive.state, TaskState.queued);
    expect(afterActive.args['keep'], isTrue);

    // Row finishes as 'done' at t=4000.
    t
      ..state = TaskState.done
      ..updatedAt = DateTime.fromMillisecondsSinceEpoch(4000);
    t.args
      ..remove('keep')
      ..['replaced'] = ['OLD_ID'];
    store.update(t);

    // Older timestamp or mismatched terminal state or null timestamp rejected.
    final olderDone = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/snap.mp4',
      cls: TaskClass.transfer,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(3500),
      state: TaskState.done,
      args: {'name': 'snap.mp4'},
    )..id = t.id;
    final sameMsFailed = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/snap.mp4',
      cls: TaskClass.transfer,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(4000),
      state: TaskState.failed,
      args: {'name': 'snap.mp4'},
    )..id = t.id;
    final nullTsDone = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/snap.mp4',
      cls: TaskClass.transfer,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      state: TaskState.done,
      args: {'name': 'snap.mp4'},
    )..id = t.id;
    expect(store.updateIfSettledNotNewer(olderDone), isFalse);
    expect(store.updateIfSettledNotNewer(sameMsFailed), isFalse);
    expect(store.updateIfSettledNotNewer(nullTsDone), isFalse);
    expect(store.history().single.args['replaced'], ['OLD_ID']);

    // Matching terminal state and timestamp succeeds and clears args.
    final matchingDone = TaskRecord(
      kind: TransferRunner.uploadKind,
      key: 'upload:F1/snap.mp4',
      cls: TaskClass.transfer,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(4000),
      state: TaskState.done,
      args: {'name': 'snap.mp4'},
    )..id = t.id;
    expect(store.updateIfSettledNotNewer(matchingDone), isTrue);
    expect(store.history().single.args.containsKey('replaced'), isFalse);
  });

  test(
    'reconcileFailedUploads does not double-count a task retried during probe',
    () async {
      final reappeared = local('race.mp4');
      final t = tasks.enqueue(
        TransferRunner.uploadKind,
        key: 'upload:F1/race.mp4',
        cls: TaskClass.transfer,
        args: {
          'op': 'uploadFile',
          'src': reappeared,
          'name': 'race.mp4',
          'destFolderId': 'F1',
          'size': 7,
        },
      );
      await waitFor(() => runner.started.contains(t.id));
      runner.fail(
        t.id,
        const TaskError('"race.mp4" no longer exists on this Mac'),
      );
      await waitFor(() => t.state == TaskState.failed);

      final fut = svc.reconcileFailedUploads();
      // Retry synchronously while the off-UI probe isolate is in flight.
      tasks.retry(t.id);
      final result = await fut;
      expect(result.requeued, 0);
      expect(result.resolved, 0);
      expect(result.markedNonRetryable, 0);
    },
  );

  test(
    'reconcileFailedUploads adopts persisted failed uploads after restore',
    () async {
      final store = TaskStore(db);
      final reappeared = local('persisted_back.mp4');
      final persisted = TaskRecord(
        kind: TransferRunner.uploadKind,
        key: 'upload:F1/persisted_back.mp4',
        cls: TaskClass.transfer,
        createdAt: now,
        updatedAt: now,
        state: TaskState.failed,
        error: '"persisted_back.mp4" no longer exists on this Mac',
        args: {
          'op': 'uploadFile',
          'src': reappeared,
          'name': 'persisted_back.mp4',
          'destFolderId': 'F1',
          'size': 7,
        },
      )..canRetry = true;
      final savedId = store.insert(persisted);

      final secondRunner = FakeRunner(TransferRunner.uploadKind);
      final secondTasks = TaskCentre(
        runners: [secondRunner],
        store: store,
        now: () => now,
      );
      addTearDown(secondTasks.dispose);
      await secondTasks.restore();
      expect(
        secondTasks.live.singleWhere((t) => t.id == savedId).state,
        TaskState.failed,
      );

      final secondSvc = UploadService(
        db: db,
        tasks: secondTasks,
        settings: () => settings,
        trashExisting: (id) async {},
        kickSync: () async => true,
        rc: rc,
        now: () => now,
      );
      addTearDown(secondSvc.dispose);

      final result = await secondSvc.reconcileFailedUploads();
      expect(result.requeued, 1);
      expect(
        secondTasks.live.singleWhere((t) => t.id == savedId).state,
        anyOf(TaskState.queued, TaskState.running),
      );
    },
  );

  test(
    'reconcileFailedUploads looks up persisted failures once per service',
    () async {
      final store = TaskStore(db);
      final centre = TaskCentre(
        runners: [FakeRunner(TransferRunner.uploadKind)],
        store: store,
        now: () => now,
      );
      addTearDown(centre.dispose);
      await centre.restore();
      final service = UploadService(
        db: db,
        tasks: centre,
        settings: () => settings,
        trashExisting: (id) async {},
        kickSync: () async => true,
        rc: rc,
        now: () => now,
      );
      addTearDown(service.dispose);

      // Written after restore(), so only the persisted lookup can find it.
      int insertFailed(String name) => store.insert(
        TaskRecord(
          kind: TransferRunner.uploadKind,
          key: 'upload:F1/$name',
          cls: TaskClass.transfer,
          createdAt: now,
          updatedAt: now,
          state: TaskState.failed,
          error: '"$name" no longer exists on this Mac',
          args: {
            'op': 'uploadFile',
            'src': local(name),
            'name': name,
            'destFolderId': 'F1',
            'size': 7,
          },
        )..canRetry = true,
      );

      final first = insertFailed('late_one.mp4');
      expect((await service.reconcileFailedUploads()).requeued, 1);
      expect(centre.live.any((t) => t.id == first), isTrue);

      final second = insertFailed('late_two.mp4');
      expect((await service.reconcileFailedUploads()).requeued, 0);
      expect(centre.live.any((t) => t.id == second), isFalse);
    },
  );

  test('dropping a paused move again resumes it instead of skipping', () async {
    final src = local('paused_move.mp4');
    final first = await svc.plan([src], 'F1', never, moveSources: true);
    expect(tasks.pause(first.single.id), isTrue);
    await pumpEventQueue();
    expect(first.single.state, TaskState.paused);

    final second = await svc.plan([src], 'F1', never, moveSources: true);
    expect(second.map((t) => t.id), [first.single.id]);
    expect(first.single.state, isNot(TaskState.paused));
    expect(tasks.live.where((t) => !t.state.isTerminal), hasLength(1));
  });

  test('a non-retryable missing-source failure is requeued once its source '
      'is back', () async {
    final store = TaskStore(db);
    final src = '${dir.path}/came_back.mp4';
    final saved = store.insert(
      TaskRecord(
        kind: TransferRunner.uploadKind,
        key: 'upload:F1/came_back.mp4',
        cls: TaskClass.transfer,
        createdAt: now,
        updatedAt: now,
        state: TaskState.failed,
        error: '"came_back.mp4" no longer exists on this Mac',
        args: {
          'op': 'uploadFile',
          'src': src,
          'name': 'came_back.mp4',
          'destFolderId': 'F1',
          'size': 7,
        },
      )..canRetry = false,
    );
    final centre = TaskCentre(
      runners: [FakeRunner(TransferRunner.uploadKind)],
      store: store,
      now: () => now,
    );
    addTearDown(centre.dispose);
    await centre.restore();
    final service = UploadService(
      db: db,
      tasks: centre,
      settings: () => settings,
      trashExisting: (id) async {},
      kickSync: () async => true,
      rc: rc,
      now: () => now,
    );
    addTearDown(service.dispose);

    // Still missing: stays out of the task panel.
    expect((await service.reconcileFailedUploads()).requeued, 0);
    expect(centre.live.any((t) => t.id == saved), isFalse);

    File(src).writeAsStringSync('content');
    expect((await service.reconcileFailedUploads()).requeued, 1);
    expect(
      centre.live.singleWhere((t) => t.id == saved).state,
      anyOf(TaskState.queued, TaskState.running),
    );
  });

  test('in-flight copy does not suppress a move of the same source', () async {
    final src = local('dup_move.mp4');
    final copyTasks = await svc.plan([src], 'F1', never);
    expect(copyTasks, hasLength(1));
    expect(copyTasks.single.args['moveSource'], isNot(true));

    final moveTasks = await svc.plan([src], 'F1', never, moveSources: true);
    expect(moveTasks, hasLength(1));
    expect(moveTasks.single.args['moveSource'], isTrue);
  });

  group('a rolled-back Replace is not uploaded again', () {
    late TaskCentre centre;
    late UploadService service;
    late Completer<void> restoring;
    late List<String> folder;

    UploadService newService() => UploadService(
      db: db,
      tasks: centre,
      settings: () => settings,
      trashExisting: (id) async => folder.remove(id),
      restoreExisting: (ids) async {
        await restoring.future;
        folder.addAll(ids);
      },
      kickSync: () async => true,
      rc: rc,
      now: () => now,
    );

    setUp(() {
      svc.dispose();
      centre = TaskCentre(
        runners: [
          TransferRunner(
            rc: rc,
            kind: TransferRunner.uploadKind,
            pollInterval: const Duration(milliseconds: 1),
          ),
        ],
      );
      restoring = Completer<void>();
      folder = ['E1'];
      service = newService();
    });
    tearDown(() {
      service.dispose();
      centre.dispose();
    });

    Future<TaskRecord> failOnNetwork({bool quitFirst = false}) async {
      final t = (await service.plan(
        [local('a.mov')],
        'F1',
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      )).single;
      await waitFor(() => t.resume['jobId'] != null);
      if (quitFirst) service.dispose();
      t.attempts = maxTaskAttempts;
      rc.finish(
        t.resume['jobId']! as int,
        success: false,
        error: 'dial tcp: lookup www.googleapis.com: no such host',
      );
      await waitFor(() => t.state == TaskState.failed);
      if (!quitFirst) expect(service.pendingRestorationIds, ['E1']);
      return t;
    }

    Future<void> expectOnlyTheOriginal(TaskRecord t) async {
      await waitFor(() => t.state == TaskState.failed || rc.copies > 1);
      expect(rc.copies, 1);
      expect(t.error, contains('choose Replace'));
      expect(t.canRetry, isFalse);
      expect(service.pendingRestorationIds, ['E1']);
      restoring.complete();
      await waitFor(() => service.pendingRestorationIds.isEmpty);
      expect(folder, ['E1']);
    }

    test('by the network coming back', () async {
      final t = await failOnNetwork();
      centre.setOffline(true);
      centre.setOffline(false);
      expect(t.state, isNot(TaskState.failed)); // it was auto-retried
      await expectOnlyTheOriginal(t);
    });

    test('after a restart found the failure', () async {
      // The app quit before it saw the upload fail.
      final t = await failOnNetwork(quitFirst: true);
      service = newService();
      unawaited(service.reconcilePendingReplacements());
      await waitFor(() => service.pendingRestorationIds.isNotEmpty);
      expect(centre.retry(t.id), isTrue);
      await expectOnlyTheOriginal(t);
    });

    test('by a manual Retry', () async {
      final t = await failOnNetwork();
      expect(centre.retry(t.id), isTrue);
      await expectOnlyTheOriginal(t);
    });
  });
}
