import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late GalleryController c;

  setUp(() async {
    lib = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    await c.initialize();
    // Let boot finish its own write: the first session is persisted once the
    // restored-or-fresh structure settles.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    lib.savedTabsSessionCalls.clear();
  });

  tearDown(() async {
    c.dispose();
    centre.dispose();
    await lib.dispose();
    await host.dispose();
  });

  Future<void> settle(Duration d) => Future<void>.delayed(d);

  test('pauses between the throws of one scroll write the session once', () async {
    final browser = c.browser;
    // Three bursts, each separated by more than the 400 ms debounce: a fling
    // with a pause between throws, twice over. Offsets only, no session change.
    for (var burst = 0; burst < 3; burst++) {
      for (var i = 1; i <= 5; i++) {
        browser.saveActiveScrollOffset((burst * 5 + i) * 40.0);
      }
      await settle(const Duration(milliseconds: 600));
      expect(
        lib.savedTabsSessionCalls,
        isEmpty,
        reason: 'a scroll pause is not a reason to write',
      );
    }
    await settle(const Duration(milliseconds: 1600));
    expect(lib.savedTabsSessionCalls, hasLength(1));
    // The write carries where the scroll really ended up.
    expect(lib.savedTabsSessionCalls.single, contains('600.0'));
  });

  test('a session change still writes within the 400 ms debounce', () async {
    c.navigateToFolder('folder_trips');
    await settle(const Duration(milliseconds: 500));
    expect(lib.savedTabsSessionCalls, hasLength(1));
  });

  test('a session already on disk is not written again', () async {
    c.browser.saveActiveScrollOffset(120);
    await settle(const Duration(milliseconds: 2200));
    expect(lib.savedTabsSessionCalls, hasLength(1));
    // Same session, same offset: nothing to say to the disk.
    c.app.persistTabsSessionAfterScroll();
    await settle(const Duration(milliseconds: 2200));
    expect(lib.savedTabsSessionCalls, hasLength(1));
  });
}
