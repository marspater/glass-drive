// Probe: does the details panel still fill its column once it sits inside
// the AnimatedSwitcher the shell now wraps it in? Mirrors the Positioned
// (top/right/bottom) slot from drive_glass_shell.dart.
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/file_details_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/ui/fakes.dart';

void main() {
  Future<double> panelHeight(WidgetTester tester, {required bool switcher, int fix = 0}) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final Widget panel = FileDetailsPanel(
      hostBridge: FakeHostPlatformBridge(),
      preview: const SizedBox(),
      count: 0, // empty state: the shortest content
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: Stack(
            children: <Widget>[
              Positioned(
                top: 100,
                right: 16,
                bottom: 20,
                child: switcher
                    ? AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        layoutBuilder: fix == 2
                            ? (current, previous) => Stack(
                                fit: StackFit.expand,
                                children: <Widget>[...previous, ?current],
                              )
                            : AnimatedSwitcher.defaultLayoutBuilder,
                        child: fix == 1
                            ? SizedBox(height: double.infinity, child: panel)
                            : fix == 3
                            ? SizedBox.expand(child: panel)
                            : panel,
                      )
                    : panel,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final box = tester.getRect(find.byKey(const Key('file_details_panel')));
    // ignore: avoid_print
    print('switcher=$switcher fix=$fix panel rect=$box');
    return box.height;
  }

  testWidgets('old slot: panel fills the column', (tester) async {
    expect(await panelHeight(tester, switcher: false), 780);
  });

  testWidgets('new slot: panel fills the column', (tester) async {
    expect(await panelHeight(tester, switcher: true), 780);
  });

  for (final fix in <int>[1, 2, 3]) {
    testWidgets('candidate fix $fix', (tester) async {
      await panelHeight(tester, switcher: true, fix: fix);
    });
  }
}
