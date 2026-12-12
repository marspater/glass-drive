import 'dart:async';

import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

class _SlowInitLibrary extends FakeDriveLibraryService {
  _SlowInitLibrary(String session) : super(initialTabsSessionJson: session);

  final gate = Completer<void>();

  @override
  Future<void> initialize() => gate.future;
}

void main() {
  testWidgets('tab operations during startup are ignored and the saved '
      'session is restored intact', (tester) async {
    final session = TabsSessionData.encode(const <BrowserTabState>[
      BrowserTabState(id: 'tab_1', title: 'A'),
      BrowserTabState(id: 'tab_2', title: 'B'),
    ], 1);
    final library = _SlowInitLibrary(session);
    final host = FakeHostPlatformBridge();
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

    final init = c.initialize();
    await tester.pump();
    c.app.newTab();
    library.gate.complete();
    await init;
    await tester.pump();

    expect(c.app.tabs.map((t) => t.id), <String>['tab_1', 'tab_2']);
    expect(c.app.activeTabIndex, 1);
    expect(tester.takeException(), isNull);
  });
}
