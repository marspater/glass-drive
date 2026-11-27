import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  test('Fix thumbnails is off by default and survives a save and load', () {
    expect(const UiPreferences().fixThumbnails, isFalse);
    expect(UiPreferences.fromJson(const {}).fixThumbnails, isFalse);
    final on = const UiPreferences().copyWith(fixThumbnails: true);
    expect(UiPreferences.fromJson(on.toJson()).fixThumbnails, isTrue);
    expect(on == const UiPreferences(), isFalse);
  });

  testWidgets('the scan runs only while the setting is on', (tester) async {
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    final centre = TaskCentre(runners: const []);
    final c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    await c.initialize();
    await tester.pump();
    await c.app.refreshAllAfterSync();
    expect(lib.queuedThumbQualityScans, isEmpty, reason: 'off by default');

    c.setFixThumbnails(true);
    await tester.pump();
    expect(lib.queuedThumbQualityScans, hasLength(1));
    expect((await lib.getUiPreferences()).fixThumbnails, isTrue);

    // Each refresh (a sync ended, new thumbnails landed) queues the next batch.
    await c.app.refreshAllAfterSync();
    expect(lib.queuedThumbQualityScans, hasLength(2));

    c.setFixThumbnails(false);
    await c.app.refreshAllAfterSync();
    expect(lib.queuedThumbQualityScans, hasLength(2));
  });
}
