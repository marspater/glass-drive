import 'package:drive_glass/ui/state/tab_state.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/tab_strip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// Every tab is a full-height slice of the bar, a small inset from its sides,
/// with a radius concentric to the bar's so its corner nests into the bar's.
void main() {
  final tabs = <BrowserTabState>[
    const BrowserTabState(id: 'a', title: 'Library'),
    const BrowserTabState(id: 'b', title: 'Downloads'),
  ];

  Future<FakeHostPlatformBridge> pumpStrip(
    WidgetTester tester, {
    double dpr = 2,
    VoidCallback? onNewTab,
  }) async {
    tester.view.physicalSize = const Size(900, 240);
    tester.view.devicePixelRatio = dpr;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 700,
              child: TabStrip(
                tabs: tabs,
                activeTabIndex: 0,
                canReopenClosedTab: false,
                hostBridge: host,
                onSelectTab: (_) {},
                onNewTab: onNewTab ?? () {},
                onCloseTab: (_) {},
                onDuplicateTab: (_) {},
                onReorderTab: (_, _) {},
                onReopenClosedTab: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return host;
  }

  testWidgets('only the empty strip answers the title bar double-click', (
    tester,
  ) async {
    var opened = 0;
    final host = await pumpStrip(tester, onNewTab: () => opened++);
    Future<void> doubleClick(Offset at) async {
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(at);
      await tester.pumpAndSettle();
    }

    final plus = tester.getRect(
      find.byKey(const Key('tab_strip_new_tab_button')),
    );
    await doubleClick(plus.center);
    expect(opened, 2);
    expect(host.windowCommands, isEmpty);

    await doubleClick(plus.centerLeft - const Offset(60, 0));
    expect(host.windowCommands, <String>['titlebarDoubleClick']);
  });

  ShapeDecoration decorationOf(WidgetTester tester, String id) => tester
      .widgetList<Container>(
        find.descendant(
          of: find.byKey(Key('tab_item_$id')),
          matching: find.byType(Container),
        ),
      )
      .map((container) => container.decoration)
      .whereType<ShapeDecoration>()
      .firstWhere(
        (decoration) => decoration.shape is RoundedSuperellipseBorder,
      );

  for (final dpr in <double>[1, 2]) {
    testWidgets('pills nest into the bar corners at DPR ${dpr.toInt()}', (
      tester,
    ) async {
      await pumpStrip(tester, dpr: dpr);
      final bar = tester.getRect(find.byKey(const Key('tab_strip_surface')));
      final first = tester.getRect(find.byKey(const Key('tab_item_a')));
      final second = tester.getRect(find.byKey(const Key('tab_item_b')));

      expect(bar.height, closeTo(TabStrip.height, 0.5));
      expect(first.left - bar.left, closeTo(GlassControl.tabInset, 0.5));
      for (final pill in <Rect>[first, second]) {
        expect(pill.top, closeTo(bar.top, 0.5));
        expect(pill.bottom, closeTo(bar.bottom, 0.5));
      }
      expect(second.left - first.right, closeTo(GlassControl.tabInset, 0.5));
      expect(first.size, second.size, reason: 'selection never resizes a pill');

      for (final id in <String>['a', 'b']) {
        final shape =
            decorationOf(tester, id).shape as RoundedSuperellipseBorder;
        expect(
          shape.borderRadius,
          BorderRadius.circular(GlassRadii.toolbar - GlassControl.tabInset),
          reason: 'concentric with the bar',
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the selected pill keeps its soft tint, never a solid accent', (
    tester,
  ) async {
    await pumpStrip(tester, dpr: 2);
    final palette = DriveGlassPalette.of(tester.element(find.byType(TabStrip)));
    final fill = decorationOf(tester, 'a').color!;
    expect(fill, palette.accentSoft);
    expect(fill.a, lessThan(1.0));
    expect(decorationOf(tester, 'b').color, Colors.transparent);
  });
}
