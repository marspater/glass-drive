import 'package:drive_glass/ui/state/tab_state.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/tab_strip.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// The strip is a row of equals inside the bar: every tab takes the strip's
/// height, the selected one is the bar lifted by one step rather than a
/// coloured control, and the close affordance never moves a tab.
void main() {
  final tabs = <BrowserTabState>[
    const BrowserTabState(id: 'a', title: 'Library'),
    const BrowserTabState(id: 'b', title: 'Downloads'),
    const BrowserTabState(id: 'c', title: 'Shared'),
  ];

  Future<FakeHostPlatformBridge> pumpStrip(
    WidgetTester tester, {
    required double devicePixelRatio,
    required bool highContrast,
    required int activeIndex,
    List<BrowserTabState>? tabList,
    double width = 700,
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
                width: width,
                child: TabStrip(
                  tabs: tabList ?? tabs,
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
    return host;
  }

  ShapeDecoration pillDecoration(WidgetTester tester, String id) {
    final pill = find.byKey(Key('tab_item_$id'));
    return tester
        .widgetList<Container>(
          find.descendant(of: pill, matching: find.byType(Container)),
        )
        .map((container) => container.decoration)
        .whereType<ShapeDecoration>()
        .firstWhere(
          (decoration) => decoration.shape is RoundedSuperellipseBorder,
          orElse: () => throw StateError('no pill decoration on tab $id'),
        );
  }

  for (final dpr in <double>[1, 2]) {
    for (final highContrast in <bool>[false, true]) {
      testWidgets('every tab takes the strip height at DPR ${dpr.toInt()}'
          '${highContrast ? ' in high contrast' : ''}', (tester) async {
        await pumpStrip(
          tester,
          devicePixelRatio: dpr,
          highContrast: highContrast,
          activeIndex: 0,
        );

        final bar = tester.getRect(find.byKey(const Key('tab_strip_surface')));
        for (final tab in tabs) {
          final rect = tester.getRect(find.byKey(Key('tab_item_${tab.id}')));
          expect(rect.height, closeTo(TabStrip.height, 0.5));
          expect(rect.top, closeTo(bar.top, 0.5));
          expect(rect.bottom, closeTo(bar.bottom, 0.5));
          expect(
            rect.width,
            closeTo(
              tester.getSize(find.byKey(const Key('tab_item_a'))).width,
              0.5,
            ),
            reason: 'one width for every tab',
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('the selected tab is the bar lifted, not an accent control', (
    tester,
  ) async {
    await pumpStrip(
      tester,
      devicePixelRatio: 2,
      highContrast: false,
      activeIndex: 0,
    );

    final palette = DriveGlassPalette.of(tester.element(find.byType(TabStrip)));
    final selected = pillDecoration(tester, 'a');
    expect(
      selected.color!.a,
      1.0,
      reason: 'opaque, so no rim or thumbnail reads through the tab',
    );
    expect(selected.color, palette.tabSelectedFill);
    expect(selected.color, isNot(palette.accent));
    expect(selected.color, isNot(palette.accentSoft));

    final shape = selected.shape as RoundedSuperellipseBorder;
    expect(
      shape.borderRadius,
      const BorderRadius.vertical(top: Radius.circular(GlassRadii.toolbar)),
      reason: 'the bar\'s own top corners, open into it below',
    );

    expect(
      pillDecoration(tester, 'b').color,
      Colors.transparent,
      reason: 'an unselected tab has no fill of its own',
    );
  });

  testWidgets('separators only stand between unselected neighbours', (
    tester,
  ) async {
    await pumpStrip(
      tester,
      devicePixelRatio: 2,
      highContrast: false,
      activeIndex: 1,
    );

    final palette = DriveGlassPalette.of(tester.element(find.byType(TabStrip)));
    final dividers = tester
        .widgetList<ColoredBox>(
          find.descendant(
            of: find.byType(TabStrip),
            matching: find.byType(ColoredBox),
          ),
        )
        .toList();
    expect(
      dividers.where((box) => box.color == palette.hairlineBorder),
      isEmpty,
      reason: 'the tab on each side of the selection opens into it',
    );
  });

  testWidgets('the close affordance never resizes a tab', (tester) async {
    await pumpStrip(
      tester,
      devicePixelRatio: 2,
      highContrast: false,
      activeIndex: 0,
    );

    final before = tester.getSize(find.byKey(const Key('tab_item_b'))).width;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(const Key('tab_item_b'))));
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byKey(const Key('tab_item_b'))).width,
      closeTo(before, 0.5),
    );
    expect(find.byKey(const Key('tab_close_b')), findsOneWidget);
  });

  testWidgets('a new tab button carries no frame until it is hovered', (
    tester,
  ) async {
    await pumpStrip(
      tester,
      devicePixelRatio: 2,
      highContrast: false,
      activeIndex: 0,
    );

    final palette = DriveGlassPalette.of(tester.element(find.byType(TabStrip)));
    final button = find.byKey(const Key('tab_strip_new_tab_button'));
    final box = tester.widget<AnimatedContainer>(
      find.descendant(of: button, matching: find.byType(AnimatedContainer)),
    );
    expect(
      (box.decoration! as BoxDecoration).color,
      isNot(palette.controlSurface),
      reason: 'the + sits in the bar instead of hanging as its own control',
    );
    expect(
      (box.decoration! as BoxDecoration).border,
      isNull,
      reason: 'no frame of its own',
    );
  });

  testWidgets('the strip keeps one named button per tab and a close', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpStrip(
      tester,
      devicePixelRatio: 2,
      highContrast: false,
      activeIndex: 0,
    );

    expect(find.bySemanticsLabel('Tab 1 of 3: Library'), findsOneWidget);
    expect(find.bySemanticsLabel('Tab 2 of 3: Downloads'), findsOneWidget);
    expect(find.bySemanticsLabel('Close tab Library'), findsOneWidget);
    handle.dispose();
  });
}
