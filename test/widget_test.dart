import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/main.dart';

import 'ui/fakes.dart';

void main() {
  testWidgets('DriveGlassApp smoke test renders shell', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final library = FakeDriveLibraryService();
    final bridge = FakeHostPlatformBridge();
    final mount = FakeMountController();

    await tester.pumpWidget(
      MyApp(
        libraryService: library,
        hostBridge: bridge,
        mountController: mount,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Drive Glass'), findsOneWidget);
    expect(find.text('My Drive'), findsWidgets);

    await tester.pumpWidget(const SizedBox.shrink());
    await library.dispose();
    await bridge.dispose();
  });
}
