import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/task_store.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../tasks/fakes.dart';
import 'transfer_runner_test.dart' show FakeRc, waitFor;

const _sub = 'Sub';
const _folderF1 = 'F1';
const _trash = 'Trash';
const _pics = 'pics';
const _trashE2 = 'trash E2';
const _restoreE2 = 'restore E2';
const _operationsList = 'operations/list';
const _newFolderId = 'NEW1';
const _listKey = 'list';
const _restore = 'restore';

void main() {
  late Directory dir;
  late Database db;
  late FakeRunner runner;
  late TaskCentre tasks;
  late FakeRc rc;
  late UploadService svc;
  late RcloneBackendSettings settings;
  late List<String> events;
  late List<String> messages;
  late Future<void> Function(String id) trash;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('upfix');
    db = sqlite3.openInMemory();
    runLibraryMigrations(db);
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'ROOT')");
    db.execute('''
      INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
        ('F1', 'Work', 'ROOT', 'Work', 1, 0),
        ('TR', 'Old', 'ROOT', 'Old', 1, 1),
        ('IN', 'Inner', 'TR', 'Old/Inner', 1, 0),
        ('DEEP', 'Deep', 'IN', 'Old/Inner/Deep', 1, 0),
        ('CA', 'A', 'CB', 'A', 1, 0),
        ('CB', 'B', 'CA', 'B', 1, 0),
        ('E2', 'Pics', 'F1', 'Work/Pics', 1, 0)
    ''');
    db.execute('''
      INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, trashed) VALUES
        ('E1', 'A.mov', 'F1', 'Work/A.mov', 1, 0)
    ''');
    runner = FakeRunner(TransferRunner.uploadKind);
    tasks = TaskCentre(runners: [runner, FakeRunner(TransferRunner.kindName)]);
    rc = FakeRc();
    settings = RcloneBackendSettings.defaults(homeDir: dir.path)
        .copyWith(downloadsDir: dir.path);
    events = [];
    messages = [];
    trash = (id) async => events.add('trash $id');
    svc = UploadService(
      db: db,
      tasks: tasks,
      settings: () => settings,
      trashExisting: (id) => trash(id),
      restoreExisting: (ids) async => events.add('restore ${ids.join(',')}'),
      kickSync: () async => true,
      onMessage: messages.add,
      rc: rc,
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
    final path = p.join(dir.path, 'src', name);
    if (folder) {
      Directory(path).createSync(recursive: true);
    } else {
      File(path)
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(7, 0));
    }
    return path;
  }

  group('U1 mount folder as an upload source', () {
    test('skips the mount, anything in it and anything holding it', () async {
      final mount = p.join(dir.path, 'RcloneDrive');
      Directory(p.join(mount, _sub)).createSync(recursive: true);
      final out = await svc.planBatch([
        mount,
        p.join(mount, _sub),
        // The Mac volume is case-insensitive.
        p.join(dir.path, 'rclonedrive', _sub),
        dir.path,
        local('ok.mov'),
      ], _folderF1);
      expect(out.map((t) => t.args['name']), ['ok.mov']);
      expect(messages, hasLength(4));
      expect(messages.first, contains('RcloneDrive'));
    });
  });

  group('U5 refusal walks the parent chain', () {
    test('refuses a folder under a trashed folder', () {
      expect(svc.refusal('IN'), contains(_trash));
      expect(svc.refusal('DEEP'), contains(_trash));
      expect(svc.refusal(_folderF1), isNull);
    });

    test('a parent cycle in the index terminates', () {
      expect(svc.refusal('CA'), isNull);
    });
  });

  group('U4 failed folder Replace', () {
    Future<TaskRecord> failFolderReplace({bool started = true}) async {
      final t = (await svc.plan(
        [local(_pics, folder: true)],
        _folderF1,
        (c) async => const UploadConflictResolution(
          action: UploadConflictAction.replace,
        ),
      )).single;
      expect(t.args['op'], 'uploadFolder');
      await waitFor(() => runner.started.contains(t.id));
      if (started) t.resume = {'jobId': 1, 'executeId': 'x', 'group': 'g'};
      runner.fail(t.id, const TaskError('disk gone'));
      return t;
    }

    Map<String, Object?> dirItem(String name, String id) => {
      'Path': name,
      'Name': name,
      'IsDir': true,
      'ID': id,
    };

    void expectRolledBackWithMessage() {
      // Only the replaced original was trashed, never a folder of that name.
      expect(events, [_trashE2, _restoreE2]);
      expect(messages.single, allOf(contains('Work/pics'), contains(_trash)));
      expect(rc.of(_operationsList), isEmpty);
      expect(svc.pendingRestorationIds, isEmpty);
    }

    // Whatever the Drive folder holds, ownership of a same-named folder is
    // unproven: restore the original and leave the cleanup to the user.
    final listings = {
      'one candidate': [dirItem(_pics, _newFolderId)],
      'two candidates': [dirItem(_pics, _newFolderId), dirItem(_pics, 'NEW2')],
      'a candidate without an id': [
        {'Name': _pics, 'IsDir': true},
      ],
    };
    for (final MapEntry(:key, :value) in listings.entries) {
      test('$key: trashes nothing, restores and names the folder', () async {
        rc.listReply = {_listKey: value};
        await failFolderReplace();
        await waitFor(() => events.any((e) => e.startsWith(_restore)));
        expectRolledBackWithMessage();
      });
    }

    test('a job that never started restores silently', () async {
      rc.listReply = {
        _listKey: [dirItem(_pics, _newFolderId)],
      };
      await failFolderReplace(started: false);
      await waitFor(() => events.any((e) => e.startsWith(_restore)));
      expect(events, [_trashE2, _restoreE2]);
      expect(messages, isEmpty);
      expect(rc.of(_operationsList), isEmpty);
    });

    test(
      'a folder Replace that failed while closed restores and says so',
      () async {
        svc.dispose();
        tasks.dispose();
        final store = TaskStore(db);
        tasks = TaskCentre(runners: [runner], store: store);
        UploadService open() => UploadService(
          db: db,
          tasks: tasks,
          settings: () => settings,
          trashExisting: (id) => trash(id),
          restoreExisting: (ids) async =>
              events.add('restore ${ids.join(',')}'),
          kickSync: () async => true,
          onMessage: messages.add,
          rc: rc,
        );
        svc = open();
        final t = (await svc.plan(
          [local(_pics, folder: true)],
          _folderF1,
          (c) async => const UploadConflictResolution(
            action: UploadConflictAction.replace,
          ),
        )).single;
        await waitFor(() => runner.started.contains(t.id));
        store.update(t..resume = {'jobId': 1, 'executeId': 'x', 'group': 'g'});
        svc.dispose();
        tasks.dispose();

        final resumed = FakeRunner(TransferRunner.uploadKind)
          ..reattachResults[t.id] = TaskState.failed;
        tasks = TaskCentre(runners: [resumed], store: store);
        svc = open();
        rc.listReply = {
          _listKey: [dirItem(_pics, _newFolderId)],
        };
        await tasks.restore();
        await svc.reconcilePendingReplacements();
        expect(messages.where((m) => m.contains('interrupted')), hasLength(1));
        expect(messages.where((m) => m.contains('incomplete')), hasLength(1));
        expect(events, [_trashE2, _restoreE2]);
        expect(rc.of(_operationsList), isEmpty);
      },
    );

    test('a failed restore is retried without repeating the message', () async {
      var fail = true;
      svc.dispose();
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings,
        trashExisting: (id) => trash(id),
        restoreExisting: (ids) async {
          if (fail) throw StateError('offline');
          events.add('restore ${ids.join(',')}');
        },
        kickSync: () async => true,
        onMessage: messages.add,
        rc: rc,
      );
      await failFolderReplace();
      await waitFor(() => svc.pendingRestorationIds.isNotEmpty);
      await svc.retryPendingRestorations();
      fail = false;
      await svc.retryPendingRestorations();
      expect(events, [_trashE2, _restoreE2]);
      expect(messages.where((m) => m.contains('incomplete')), hasLength(1));
    });

    test(
      'a Retry running into the partial does not hold the rollback',
      () async {
        final t = await failFolderReplace();
        await waitFor(() => events.any((e) => e.startsWith(_restore)));
        tasks.retry(t.id);
        await waitFor(
          () => runner.started.where((id) => id == t.id).length == 2,
        );
        await svc.retryPendingRestorations();
        expectRolledBackWithMessage();
      },
    );
  });
}
