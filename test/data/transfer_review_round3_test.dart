import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
// fake_async ships with flutter_test but is not listed in dev_dependencies.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../tasks/fakes.dart';
import 'job_stop_guarantee_test.dart' show GatedRc;
import 'transfer_runner_test.dart' show waitFor;

/// [GatedRc] whose rc calls matching [hold] never answer until the test
/// completes them from [held].
class HoldRc extends GatedRc {
  bool Function(String method, Map<String, Object?> params)? hold;
  final held = <Completer<Map<String, dynamic>>>[];

  @override
  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> params = const {},
    Duration? timeout,
  ]) {
    if (hold?.call(method, params) ?? false) {
      calls.add((method, params));
      final c = Completer<Map<String, dynamic>>();
      held.add(c);
      return c.future;
    }
    return super.call(method, params, timeout);
  }
}

const _opt = 'opt';
const _aMov = 'a.mov';
const _folderF1 = 'F1';
const _bMov = 'b.mov';
const _okMov = 'ok.mov';
const _sub = 'Sub';

late Directory dir;
late HoldRc rc;
final centres = <TaskCentre>[];

RcloneBackendSettings settings() =>
    RcloneBackendSettings.defaults(homeDir: dir.path)
        .copyWith(downloadsDir: dir.path);

(TaskCentre, TransferRunner) centre(String kind) {
  final r = TransferRunner(
    rc: rc,
    kind: kind,
    pollInterval: const Duration(milliseconds: 1),
  );
  final c = TaskCentre(runners: [r]);
  centres.add(c);
  return (c, r);
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 30));

void _cancelledMoveGroup() {
  group('a cancelled move stops during verification', () {
    String md5Hex(List<int> bytes) => md5.convert(bytes).toString();
    final bytes = List.filled(5, 1);

    for (final (label, folder, isHeld) in [
      (
        'file, landing check',
        false,
        (String m, Map<String, Object?> q) =>
            m == 'operations/stat' && q[_opt] == null,
      ),
      (
        'file, MD5 check',
        false,
        (String m, Map<String, Object?> q) =>
            m == 'operations/stat' && q[_opt] != null,
      ),
      (
        'folder, landing check',
        true,
        (String m, Map<String, Object?> q) =>
            m == 'operations/list' && (q[_opt]! as Map)['showHash'] == null,
      ),
      (
        'folder, MD5 check',
        true,
        (String m, Map<String, Object?> q) =>
            m == 'operations/list' && (q[_opt]! as Map)['showHash'] == true,
      ),
    ]) {
      for (final lateError in [false, true]) {
        test('$label: Cancel ends the run at once, and a late '
            '${lateError ? 'error' : 'match'} neither trashes nor keeps '
            'the source', () async {
          final String src;
          if (folder) {
            final d = Directory(p.join(dir.path, 'Pics'))..createSync();
            File(p.join(d.path, 'x.jpg')).writeAsBytesSync(bytes);
            src = d.path;
          } else {
            src = (File(p.join(dir.path, _aMov))..writeAsBytesSync(bytes)).path;
          }
          final (c, r) = centre(TransferRunner.uploadKind);
          final trashed = <String>[], kept = <String>[];
          r.trashSource = (path) async => trashed.add(path);
          r.sourceKept = kept.add;
          final t = c.enqueue(
            TransferRunner.uploadKind,
            key: 'upload:F1/${p.basename(src)}',
            cls: TaskClass.transfer,
            args: uploadArgs(
              src: src,
              name: p.basename(src),
              isFolder: folder,
              destFolderId: _folderF1,
              destRelPath: 'Work',
              settings: settings(),
              size: 5,
              moveSource: true,
            ),
          );
          await waitFor(
            () =>
                rc.of(folder ? 'sync/copy' : 'operations/copyfile').length == 1,
          );
          // Everything Drive will answer proves the copy: only the cancel
          // may keep the source from the Trash.
          final hash = {'md5': md5Hex(bytes)};
          final match = folder
              ? {
                  'list': [
                    {'Path': 'x.jpg', 'Size': 5, 'Hashes': hash},
                  ],
                }
              : {
                  'item': {
                    'Name': _aMov,
                    'Size': 5,
                    'ModTime': File(src)
                        .lastModifiedSync()
                        .toUtc()
                        .toIso8601String(),
                    'Hashes': hash,
                  },
                };
          rc
            ..statReply = match
            ..listReply = match
            ..hold = isHeld;
          rc.finish(1);
          await waitFor(() => rc.held.isNotEmpty);
          c.cancel(t.id);
          await waitFor(() => t.state.isTerminal);
          expect(t.state, TaskState.cancelled);

          final late = rc.held.single;
          lateError
              ? late.completeError(RcException(0, 'timed out'))
              : late.complete(match);
          await settle();
          expect(trashed, isEmpty);
          expect(kept, isEmpty);
          expect(t.resume['verified'], isNot(true));
          expect(
            FileSystemEntity.typeSync(src),
            isNot(FileSystemEntityType.notFound),
          );
        });
      }
    }
  });
}

void _keptJobSweepGroup() {
  group('the kept-job sweep observes cancellation', () {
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

    /// A download of [name] whose cancel rclone never confirms.
    Future<File> keep(TaskCentre c, String name) async {
      final copies = rc.copies;
      final t = download(c, name);
      await waitFor(() => rc.copies == copies + 1);
      await waitFor(() => rc.calls.any((x) => x.$1 == 'core/stats'));
      rc.deaf = true;
      c.cancel(t.id);
      await waitFor(() => t.state == TaskState.cancelled);
      return File(p.join(dir.path, '$name.deadbeef.partial'))
        ..writeAsStringSync('p');
    }

    test('Cancel during the sweep ends the new download at once', () async {
      final (c, _) = centre(TransferRunner.kindName);
      final partial = await keep(c, _aMov);
      rc.stopGate = Completer<void>();
      final stops = rc.stopsStarted;
      final b = download(c, _bMov);
      await waitFor(() => rc.stopsStarted > stops);
      c.cancel(b.id);
      await waitFor(() => b.state.isTerminal);
      expect(b.state, TaskState.cancelled);

      rc.stopGate!.complete();
      await settle();
      expect(rc.copies, 1);
      // The old job never let go: its name and partial file stay kept.
      expect(partial.existsSync(), isTrue);
      download(c, _aMov, id: 'other');
      await waitFor(() => rc.copies == 2);
      expect(rc.lastCopy['dstRemote'], 'a (2).mov');
    });

    test(
      'a download cancelled before its copy starts never sends one',
      () async {
        final (c, _) = centre(TransferRunner.kindName);
        await keep(c, _aMov);
        rc.stopGate = Completer<void>();
        final stops = rc.stopsStarted;
        final b = download(c, _bMov);
        await waitFor(() => rc.stopsStarted > stops);
        c.cancel(b.id);
        rc.stopGate!.complete();
        await waitFor(() => b.state.isTerminal);
        await settle();
        expect(b.state, TaskState.cancelled);
        expect(rc.copies, 1);
      },
    );

    test('kept jobs are stopped together, not one after another', () async {
      final (c, _) = centre(TransferRunner.kindName);
      await keep(c, _aMov);
      await keep(c, _bMov);
      rc.stopGate = Completer<void>();
      final stops = rc.stopsStarted;
      download(c, 'c.mov');
      await waitFor(() => rc.stopsStarted == stops + 2);
    });
  });
}

void _uploadPlannerGroup() {
  group('the upload planner never blocks on the mount', () {
    late Database db;
    late TaskCentre tasks;
    late UploadService svc;
    late List<String> messages;

    setUp(() {
      db = sqlite3.openInMemory();
      runLibraryMigrations(db);
      db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'ROOT')");
      db.execute('''
        INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed)
        VALUES ('F1', 'Work', 'ROOT', 'Work', 1, 0)
      ''');
      tasks = TaskCentre(runners: [FakeRunner(TransferRunner.uploadKind)]);
      messages = [];
      svc = UploadService(
        db: db,
        tasks: tasks,
        settings: settings,
        trashExisting: (_) async {},
        kickSync: () async => true,
        onMessage: messages.add,
      );
    });
    tearDown(() {
      svc.dispose();
      tasks.dispose();
      db.close();
    });

    String local(String name) =>
        (File(p.join(dir.path, 'src', name))
              ..createSync(recursive: true)
              ..writeAsBytesSync([1]))
            .path;

    String mount() => p.join(dir.path, 'RcloneDrive');

    for (final (label, hangs) in [
      ('the mount folder', (String path) => path == mount()),
      ('a source inside the mount', (String path) => p.isWithin(mount(), path)),
    ]) {
      test('a hung lookup of $label refuses the whole plan', () {
        final ok = local(_okMov);
        final inside = p.join(mount(), _sub, _bMov);
        svc.resolveLinks = (path) => hangs(path)
            ? Completer<String>()
                  .future // the NFS server never answers
            : Future.value(path);
        fakeAsync((async) {
          Object? error;
          var done = false;
          unawaited(
            svc
                .planBatch([ok, inside], _folderF1)
                .then<void>(
                  (_) => done = true,
                  onError: (Object e) => error = e,
                ),
          );
          async.elapse(const Duration(minutes: 1));
          expect(done, isFalse);
          expect(error, isA<StateError>());
          expect(
            (error! as StateError).message,
            contains('Google Drive folder is not responding'),
          );
        });
        expect(tasks.live, isEmpty);
      });
    }

    test('a healthy mount still skips sources inside it', () async {
      Directory(p.join(mount(), _sub)).createSync(recursive: true);
      final out = await svc.planBatch([
        p.join(mount(), _sub),
        local(_okMov),
      ], _folderF1);
      expect(out.map((t) => t.args['name']), [_okMov]);
      expect(messages.single, contains('Google Drive folder'));
    });
  });
}

void main() {
  setUp(() {
    dir = Directory.systemTemp.createTempSync('round3');
    rc = HoldRc();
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
  _cancelledMoveGroup();
  _keptJobSweepGroup();
  _uploadPlannerGroup();
}
