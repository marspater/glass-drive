import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

class _FailingClipboardHost extends FakeHostPlatformBridge {
  @override
  Future<void> copyToClipboard(String text) async =>
      throw StateError('pasteboard unavailable');
}

void main() {
  Future<GalleryController> controller(
    WidgetTester tester,
    FakeDriveLibraryService library,
    FakeHostPlatformBridge host,
  ) async {
    final centre = TaskCentre(runners: const []);
    final c = GalleryController(
      libraryService: library,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await library.dispose();
      await host.dispose();
    });
    await c.initialize();
    await tester.pump();
    return c;
  }

  final video = FakeDriveLibraryService.sampleVideos.first;

  testWidgets('an unresolved file copies the mount path, one slash', (
    tester,
  ) async {
    final host = FakeHostPlatformBridge();
    final c = await controller(
      tester,
      FakeDriveLibraryService(mountDirPath: '/m/', resolvePaths: false),
      host,
    );
    await c.app.copyVideoPath(video);
    expect(host.copiedTexts.last, '/m/${video.relPath}');
  });

  testWidgets('a clipboard failure shows an error toast', (tester) async {
    final c = await controller(
      tester,
      FakeDriveLibraryService(),
      _FailingClipboardHost(),
    );
    await c.app.copyVideoPath(video);
    expect(
      c.app.toasts.value.map((t) => t.message),
      contains('Could not copy path.'),
    );
  });
}
