import 'package:drive_glass/ui/state/tab_state.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/tab_strip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// The selected tab is part of the bar: flush top and bottom, concentric with
/// the bar's corners, at every pixel ratio and in high contrast, where the
/// bar's border is the most visible thing on screen.
void main() {
  final tabs = <BrowserTabState>[
    const BrowserTabState(id: 'a', title: 'Library'),
    const BrowserTabState(id: 'b', title: 'Downloads'),
  ];

  Future<void> pumpStrip(
    WidgetTester tester, {
    required double devicePixelRatio,
    required bool highContrast,
    required int activeIndex,
  }) async {
    tester.view.physicalSize = const Size(900, 240);
    tester.view.devicePixelRatio = devicePixelRatio;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(highContrast: highContrast),
        child: MaterialApp(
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
                  activeTabIndex: activeIndex,
                  canReopenClosedTab: false,
                  hostBridge: host,
                  onSelectTab: (_) {},
                  onNewTab: () {},
                  onCloseTab: (_) {},
                  onDuplicateTab: (_) {},
                  onReorderTab: (_, _) {},
                  onReopenClosedTab: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final dpr in <double>[1, 2]) {
    for (final highContrast in <bool>[false, true]) {
      testWidgets(
        'the selected pill is flush with the bar at DPR ${dpr.toInt()}'
        '${highContrast ? ' in high contrast' : ''}',
        (tester) async {
          await pumpStrip(
            tester,
            devicePixelRatio: dpr,
            highContrast: highContrast,
            activeIndex: 0,
          );

          final bar = tester.getRect(
            find.byKey(const Key('tab_strip_surface')),
          );
          final selected = find.byKey(const Key('tab_item_a'));
          expect(selected, findsOneWidget);
          final pill = tester.getRect(selected);

          // Flush vertically: no gap above or below the pill.
          expect(pill.top, closeTo(bar.top, 0.5));
          expect(pill.bottom, closeTo(bar.bottom, 0.5));
          expect(pill.height, closeTo(TabStrip.height, 0.5));

          final fill = tester
              .widgetList<Container>(
                find.descendant(of: selected, matching: find.byType(Container)),
              )
              .map((c) => c.decoration)
              .whereType<ShapeDecoration>()
              .firstWhere(
                (d) => d.shape is RoundedSuperellipseBorder,
                orElse: () => throw StateError('no pill decoration'),
              );
          final shape = fill.shape as RoundedSuperellipseBorder;
          expect(
            shape.borderRadius,
            BorderRadius.circular(GlassRadii.toolbar),
            reason: 'concentric with the bar at zero inset',
          );
          expect(
            fill.color!.a,
            1.0,
            reason: "the bar's border must not read through the pill",
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('an unselected pill keeps its inset', (tester) async {
    await pumpStrip(
      tester,
      devicePixelRatio: 2,
      highContrast: false,
      activeIndex: 0,
    );

    final bar = tester.getRect(find.byKey(const Key('tab_strip_surface')));
    final inactive = tester.getRect(find.byKey(const Key('tab_item_b')));
    expect(
      inactive.height,
      lessThan(TabStrip.height),
      reason: 'only the selected pill merges with the bar',
    );
    expect(inactive.top, greaterThan(bar.top + 0.5));
  });
}
