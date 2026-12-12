import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'fakes.dart';

/// Holds each relink until [gate] completes.
class _SlowRelinkLibrary extends FakeDriveLibraryService {
  final gate = Completer<void>();

  @override
  Future<DriveFile?> relinkLocalFile(String localPath) async {
    await gate.future;
    return super.relinkLocalFile(localPath);
  }
}

void main() {
  testWidgets('a paste lands in the folder it started in, even if the user '
      'moves on meanwhile', (tester) async {
    final lib = _SlowRelinkLibrary();
    final host = FakeHostPlatformBridge();
    final centre = TaskCentre(runners: const []);
    final ops = FakeFileOps();
    final uploads = FakeUploads();
    final c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () =>
          (ops: ops, uploads: uploads, drive: FakeShareDrive()),
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    await c.initialize();
    await tester.pump();

    c.navigateToFolder('folder_studio');
    await tester.pump();
    host.pasteboardFiles = <String>[
      p.join(lib.mountDirPath, 'Trips/Shinkansen Arrival.mp4'),
      '/tmp/outside.mov',
    ];
    final paste = c.app.pasteFilesFromPasteboard();
    await tester.pump();
    c.navigateToFolder('folder_kyoto');
    await tester.pump();

    lib.gate.complete();
    expect(await paste, isTrue);
    await tester.pump();
    expect(ops.calls, contains('copy vid_trips_main folder_studio'));
    expect(uploads.plans.single.$2, 'folder_studio');
  });
}
