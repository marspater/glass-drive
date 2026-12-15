import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/core/platform/rclone_rc_client.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
// fake_async ships with flutter_test but is not listed in dev_dependencies.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../tasks/fakes.dart';
import 'support/transfer_harness.dart';
import 'transfer_runner_test.dart' show waitFor;

const _opt = 'opt';
const _folderF1 = 'F1';
const _bMov = 'b.mov';
const _okMov = 'ok.mov';
const _sub = 'Sub';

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

typedef _Held = bool Function(String method, Map<String, Object?> params);

final _bytes = List.filled(5, 1);

// Drive's MD5 checksum of [_bytes].
const _bytesMd5 = '2f4401f2ce3be3d8b3624f9c7aa806d9';

final _verifyChecks = <(String, bool, _Held)>[
  (
    'file, landing check',
    false,
    (m, q) => m == 'operations/stat' && q[_opt] == null,
  ),
  (
    'file, MD5 check',
    false,
    (m, q) => m == 'operations/stat' && q[_opt] != null,
  ),
  (
    'folder, landing check',
    true,
    (m, q) => m == 'operations/list' && (q[_opt]! as Map)['showHash'] == null,
  ),
  (
    'folder, MD5 check',
    true,
    (m, q) => m == 'operations/list' && (q[_opt]! as Map)['showHash'] == true,
  ),
];

String _makeSource({required bool folder}) {
  if (folder) {
    final d = Directory(p.join(dir.path, 'Pics'))..createSync();
    File(p.join(d.path, 'x.jpg')).writeAsBytesSync(_bytes);
    return d.path;
  }
  return (File(p.join(dir.path, aMov))..writeAsBytesSync(_bytes)).path;
}

/// Everything Drive will answer proves the copy: only the cancel may keep
/// the source from the Trash.
Map<String, Object?> _driveMatch(String src, {required bool folder}) {
  final hash = {'md5': _bytesMd5};
  if (folder) {
    return {
      'list': [
        {'Path': 'x.jpg', 'Size': 5, 'Hashes': hash},
      ],
    };
  }
  return {
    'item': {
      'Name': aMov,
      'Size': 5,
      'ModTime': File(src).lastModifiedSync().toUtc().toIso8601String(),
      'Hashes': hash,
    },
  };
}

Future<void> _cancelDuringVerification({
  required bool folder,
  required _Held isHeld,
  required bool lateError,
}) async {
  final src = _makeSource(folder: folder);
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
    () => rc.of(folder ? 'sync/copy' : 'operations/copyfile').length == 1,
  );
  final match = _driveMatch(src, folder: folder);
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
  expect(FileSystemEntity.typeSync(src), isNot(FileSystemEntityType.notFound));
}

void _cancelledMoveGroup() {
  group('a cancelled move stops during verification', () {
    for (final (label, folder, isHeld) in _verifyChecks) {
      for (final lateError in [false, true]) {
        test('$label: Cancel ends the run at once, and a late '
            '${lateError ? 'error' : 'match'} neither trashes nor keeps '
            'the source', () {
          return _cancelDuringVerification(
            folder: folder,
            isHeld: isHeld,
            lateError: lateError,
          );
        });
      }
    }
  });
}

void _keptJobSweepGroup() {
  group('the kept-job sweep observes cancellation', () {
    /// A download of [name] whose cancel rclone never confirms.
    Future<File> keep(TaskCentre c, String name) {
      final copies = rc.copies;
      return cancelKeepingPartial(
        c,
        name,
        ready: () async {
          await waitFor(() => rc.copies == copies + 1);
          await waitFor(() => rc.calls.any((x) => x.$1 == 'core/stats'));
        },
      );
    }

    test('Cancel during the sweep ends the new download at once', () async {
      final (c, _) = centre(TransferRunner.kindName);
      final partial = await keep(c, aMov);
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
      download(c, aMov, id: 'other');
      await waitFor(() => rc.copies == 2);
      expect(rc.lastCopy['dstRemote'], 'a (2).mov');
    });

    test(
      'a download cancelled before its copy starts never sends one',
      () async {
        final (c, _) = centre(TransferRunner.kindName);
        await keep(c, aMov);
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
      await keep(c, aMov);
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

    for (final (label, hangs, blamed)
        in <(String, bool Function(String), String)>[
          (
            'the mount folder',
            (String path) => path == mount(),
            'Google Drive folder is not responding',
          ),
          (
            'a source inside the mount',
            (String path) => p.isWithin(mount(), path),
            'folder holding these items is not responding',
          ),
        ]) {
      test('a hung lookup of $label refuses the whole plan', () {
        final ok = local(_okMov);
        final inside = p.join(mount(), _sub, _bMov);
        svc.resolveLinks = (path) => hangs(path)
            ? Completer<String>()
                  .future // the NFS server never answers
            : Future.value(path);
        svc.isLink = (path) async => false;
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
          expect((error! as StateError).message, contains(blamed));
        });
        expect(tasks.live, isEmpty);
      });
    }

    test('a link to a stalled share is skipped without resolving it', () async {
      final ok = local(_okMov);
      final target = p.join(dir.path, 'nas', 'movie.mov');
      File(target).createSync(recursive: true);
      final link = p.join(dir.path, 'src', 'link.mov');
      Link(link).createSync(target);
      final resolved = <String>[];
      svc.resolveLinks = (path) {
        resolved.add(path);
        return p.equals(path, target)
            ? Completer<String>()
                  .future // the share never answers
            : Future.value(path);
      };
      final out = await svc.planBatch([ok, link], _folderF1);
      expect(out.map((t) => t.args['name']), [_okMov]);
      expect(resolved, isNot(contains(target)));
    });

    test('a case probe never resolves an unselected link that shares the '
        'name', () async {
      final ok = local(_okMov);
      // An unselected OK.MOV beside it links to a share that never answers.
      final link = p.join(dir.path, 'src', _okMov.toUpperCase());
      svc.isLink = (path) async => p.equals(path, link);
      svc.resolveLinks = (path) => p.equals(path, link)
          ? Completer<String>()
                .future // the share never answers
          : Future.value(path);
      final out = await svc
          .planBatch([ok], _folderF1)
          .timeout(
            const Duration(seconds: 5),
            onTimeout: () => fail('the probe followed the link and stalled'),
          );
      expect(out.map((t) => t.args['name']), [_okMov]);
    });

    test('a numeric-only name folds case like the mount around it', () async {
      final mountDir = Directory(p.join(dir.path, 'Drive'))..createSync();
      final inside = Directory(p.join(mountDir.path, '123'))..createSync();
      // A case-insensitive volume: the other spelling resolves to the same
      // stored path, and every other path resolves to itself.
      final stored = {mountDir.path, inside.path};
      final svc = UploadService(
        db: db,
        tasks: tasks,
        settings: () => settings().copyWith(mountDir: mountDir.path),
        trashExisting: (_) async {},
        kickSync: () async => true,
        onMessage: messages.add,
      );
      addTearDown(svc.dispose);
      svc.resolveLinks = (path) async {
        for (final real in stored) {
          if (real.toLowerCase() == path.toLowerCase()) return real;
        }
        return path;
      };
      final out = await svc.planBatch([inside.path], _folderF1);
      expect(out, isEmpty);
      expect(messages.single, contains('inside it'));
    });

    test(
      'a numeric mount name never lets the parent volume decide for it',
      () async {
        // /Volumes/123 on a case-sensitive volume under a case-insensitive one:
        // the mount's own name has no case, so its probe can only reach the
        // parent, whose answer says nothing about the mounted volume.
        final parent = Directory(p.join(dir.path, 'Volumes'))..createSync();
        final mountDir = Directory(p.join(parent.path, '123'))..createSync();
        final source = p.join(mountDir.path, 'Film.mov');
        File(source).writeAsStringSync('x');
        final svc = UploadService(
          db: db,
          tasks: tasks,
          settings: () => settings().copyWith(mountDir: mountDir.path),
          trashExisting: (_) async {},
          kickSync: () async => true,
          onMessage: messages.add,
        );
        addTearDown(svc.dispose);
        svc.resolveLinks = (path) async =>
            path.toLowerCase() == parent.path.toLowerCase()
            ? parent.path
            : path;
        final out = await svc.planBatch([source], _folderF1);
        expect(out, isEmpty);
        expect(messages.single, contains('inside it'));
      },
    );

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
  useTransferHarness('round3');
  _cancelledMoveGroup();
  _keptJobSweepGroup();
  _uploadPlannerGroup();
}
