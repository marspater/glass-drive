import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  testWidgets('a tab that left the trashed folder mid-operation is not '
      'sent to My Drive', (tester) async {
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    final centre = TaskCentre(runners: const []);
    final ops = FakeFileOps();
    final c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () =>
          (ops: ops, uploads: FakeUploads(), drive: FakeShareDrive()),
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    await c.initialize();
    await tester.pump();
    c.navigateToFolder('folder_kyoto');
    await tester.pump();

    ops.onCall = () async => c.navigateToFolder('folder_studio');
    await c.app.trashItems(<String>['folder_trips']);
    await tester.pump();

    expect(c.app.browser.query.folderId, 'folder_studio');
  });
}
