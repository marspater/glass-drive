import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/core/tasks/task_models.dart';
import 'package:drive_glass/data/migrations.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/data/transfer_runner.dart';
import 'package:drive_glass/data/upload_service.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../data/transfer_runner_test.dart' show FakeRc, waitFor;
import 'fakes.dart';

typedef _DropHarness = ({
  Database db,
  FakeRc rc,
  TransferRunner runner,
  TaskCentre centre,
  UploadService uploads,
  MacosHostBridge bridge,
  List<Object?> trashed,
});

class _SlowInitLibrary extends FakeDriveLibraryService {
  _SlowInitLibrary(this.gate);

  final Completer<void> gate;

  @override
  Future<void> initialize() async {
    await gate.future;
    await super.initialize();
  }
}

/// A drop, from the native channel message to rclone and the Trash: the real
/// bridge, app state, upload planner and transfer runner. Which operation a
/// drag's modifier keys give is native (RunnerTests).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('drive_glass/host_bridge');
  const a11yChannel = EventChannel('drive_glass/accessibility');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// The in-memory index, fake rclone, transfer runner, task centre, upload
  /// service and host bridge one drop needs, plus the paths the app trashes.
  /// A test wires nothing itself: it only gives the bridge a drop.
  _DropHarness dropHarness(Directory dir) {
    final db = sqlite3.openInMemory();
    runLibraryMigrations(db);
    db.execute("INSERT INTO meta(key, value) VALUES('root_id', 'root')");
    final rc = FakeRc();
    final runner = TransferRunner(
      rc: rc,
      kind: TransferRunner.uploadKind,
      pollInterval: const Duration(milliseconds: 1),
    );
    final centre = TaskCentre(runners: [runner]);
    final settings = RcloneBackendSettings.defaults(homeDir: dir.path);
    final uploads = UploadService(
      db: db,
      tasks: centre,
      settings: () => settings,
      trashExisting: (_) async => fail('nothing on Drive may be trashed'),
      kickSync: () async => true,
      rc: rc,
    );

    final trashed = <Object?>[];
    MacosHostBridge.debugForceNativePlatformViews = true;
    messenger.setMockStreamHandler(
      a11yChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'moveToTrash') return null;
      final args = call.arguments;
      if (args is! Map<Object?, Object?>) return null;
      if (args['path'] case final String path) {
        trashed.add(path);
        return true;
      }
      return null;
    });
    return (
      db: db,
      rc: rc,
      runner: runner,
      centre: centre,
      uploads: uploads,
      bridge: MacosHostBridge(),
      trashed: trashed,
    );
  }

  for (final (drag, arguments, moves)
      in <(String, Object Function(String), bool)>[
        (
          'an ordinary drag',
          (path) => {
            'filePaths': [path],
            'operation': 'copy',
          },
          false,
        ),
        (
          'an Option-drag',
          (path) => {
            'filePaths': [path],
            'operation': 'copy',
          },
          false,
        ),
        ('a drop without an operation', (path) => [path], false),
        (
          'a Command-drag',
          (path) => {
            'filePaths': [path],
            'operation': 'move',
          },
          true,
        ),
      ]) {
    test(
      '$drag ${moves ? 'moves' : 'copies and keeps'} the original',
      () async {
        final dir = Directory.systemTemp.createTempSync('drop_op_');
        final src = File('${dir.path}/a.mov')..writeAsBytesSync([1, 2, 3]);
        final (:db, :rc, :runner, :centre, :uploads, :bridge, :trashed) =
            dropHarness(dir);
        final lib = FakeDriveLibraryService();
        final c = GalleryController(
          libraryService: lib,
          hostBridge: bridge,
          mountController: FakeMountController(),
          taskCentre: centre,
          uploadTransfers: runner,
          createFileServices: () =>
              (ops: FakeFileOps(), uploads: uploads, drive: null),
        );
        addTearDown(() async {
          c.dispose();
          uploads.dispose();
          centre.dispose();
          rc.close();
          db.close();
          await lib.dispose();
          await bridge.dispose();
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockStreamHandler(a11yChannel, null);
          MacosHostBridge.debugForceNativePlatformViews = false;
          dir.deleteSync(recursive: true);
        });
        await c.initialize();

        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(
            MethodCall('onFilesDropped', arguments(src.path)),
          ),
          (_) {},
        );
        await waitFor(() => rc.copies == 1);
        expect(rc.lastCopy['srcFs'], dir.path);
        expect(rc.lastCopy['srcRemote'], 'a.mov');
        final task = centre.live.single;
        expect(task.args['moveSource'], moves ? isTrue : isNull);
        // Drive holds the same bytes: nothing stands in the way of a move.
        rc.statReply = {
          'item': {
            'Name': 'a.mov',
            'Size': 3,
            'ModTime': src.statSync().modified.toUtc().toIso8601String(),
            'Hashes': {'md5': localDigests(src.path)!['']!.md5},
          },
        };
        rc.finish(1);
        await waitFor(() => task.state == TaskState.done);
        await pumpEventQueue();

        expect(trashed, moves ? [src.path] : isEmpty);
      },
    );
  }

  test('a Command-drag dropped during startup still moves the original', () async {
    final dir = Directory.systemTemp.createTempSync('drop_startup_');
    final src = File(p.join(dir.path, 'early.mov'))
      ..writeAsBytesSync([1, 2, 3]);
    final (:db, :rc, :runner, :centre, :uploads, :bridge, :trashed) =
        dropHarness(dir);
    final initGate = Completer<void>();
    final lib = _SlowInitLibrary(initGate);
    final c = GalleryController(
      libraryService: lib,
      hostBridge: bridge,
      mountController: FakeMountController(),
      taskCentre: centre,
      uploadTransfers: runner,
      createFileServices: () =>
          (ops: FakeFileOps(), uploads: uploads, drive: null),
    );
    addTearDown(() async {
      if (!initGate.isCompleted) initGate.complete();
      c.dispose();
      uploads.dispose();
      centre.dispose();
      rc.close();
      db.close();
      await lib.dispose();
      await bridge.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockStreamHandler(a11yChannel, null);
      MacosHostBridge.debugForceNativePlatformViews = false;
      dir.deleteSync(recursive: true);
    });

    final init = c.initialize();
    await pumpEventQueue();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('onFilesDropped', {
          'filePaths': [src.path],
          'operation': 'move',
        }),
      ),
      (_) {},
    );
    await pumpEventQueue();
    // Drop waits for file services instead of falling back to copy-only upload.
    expect(lib.uploadedFileBatches, isEmpty);

    initGate.complete();
    await init;
    await waitFor(() => rc.copies == 1);
    final task = centre.live.single;
    expect(task.args['moveSource'], isTrue);
    rc.statReply = {
      'item': {
        'Name': 'early.mov',
        'Size': 3,
        'ModTime': src.statSync().modified.toUtc().toIso8601String(),
        'Hashes': {'md5': localDigests(src.path)!['']!.md5},
      },
    };
    rc.finish(1);
    await waitFor(() => task.state == TaskState.done);
    await pumpEventQueue();
    expect(trashed, [src.path]);
  });
}
