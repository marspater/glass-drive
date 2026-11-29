import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget host(Widget child) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: const Color(0xFF007AFF),
  ),
  home: Scaffold(body: Center(child: child)),
);

double opacityOf(WidgetTester tester, Key key) {
  final dimmed = find.descendant(
    of: find.byKey(key),
    matching: find.byType(Opacity),
  );
  return dimmed.evaluate().isEmpty
      ? 1.0
      : tester.widget<Opacity>(dimmed.first).opacity;
}

void main() {
  testWidgets('only real actions dim when they have no onTap', (tester) async {
    await tester.pumpWidget(
      host(
        const Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            GlassPill(key: Key('label'), label: 'Static', staticLabel: true),
            GlassPill(key: Key('action'), label: 'Action', action: true),
            GlassPill(key: Key('default'), label: 'Default'),
            GlassPill(key: Key('prominent'), label: 'Go', prominent: true),
          ],
        ),
      ),
    );
    expect(opacityOf(tester, const Key('label')), 1.0);
    expect(opacityOf(tester, const Key('action')), 0.45);
    expect(
      opacityOf(tester, const Key('default')),
      0.45,
      reason: 'pills are actions unless they opt out with staticLabel',
    );
    expect(opacityOf(tester, const Key('prominent')), 0.45);
  });

  testWidgets('a disabled action is still announced as a disabled button', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(const GlassPill(key: Key('a'), label: 'Action', action: true)),
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('a')),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.button == true &&
              w.properties.enabled == false,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('buttons keep the arrow cursor', (tester) async {
    await tester.pumpWidget(
      host(GlassPill(key: const Key('p'), label: 'Go', onTap: () {})),
    );
    final regions = tester
        .widgetList<MouseRegion>(
          find.descendant(
            of: find.byKey(const Key('p')),
            matching: find.byType(MouseRegion),
          ),
        )
        .map((r) => r.cursor);
    expect(regions, contains(SystemMouseCursors.basic));
    expect(regions, isNot(contains(SystemMouseCursors.click)));
  });

  testWidgets('a static label is not announced as a button', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      host(const GlassPill(label: 'Static', staticLabel: true)),
    );
    final node = tester.getSemantics(find.text('Static'));
    expect(node, isSemantics(isButton: false));
    handle.dispose();
  });

  testWidgets('an explicit inactive pill reads as not selected', (
    tester,
  ) async {
    Widget pillWith(bool? active) =>
        GlassPill(key: const Key('p'), label: 'Tab', active: active, onTap: () {});
    Semantics semanticsOf() => tester.widget<Semantics>(
      find
          .descendant(
            of: find.byKey(const Key('p')),
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.button == true,
            ),
          )
          .first,
    );
    await tester.pumpWidget(host(pillWith(false)));
    expect(semanticsOf().properties.selected, isFalse);
    await tester.pumpWidget(host(pillWith(true)));
    expect(semanticsOf().properties.selected, isTrue);
    await tester.pumpWidget(host(pillWith(null)));
    expect(semanticsOf().properties.selected, isNull, reason: 'plain button');
  });

  testWidgets('segmented arrows select and move focus with the selection', (
    tester,
  ) async {
    var selected = 0;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) => SizedBox(
            width: 300,
            child: GlassSegmentedControl<int>(
              options: const <GlassSegmentOption<int>>[
                GlassSegmentOption(value: 0, label: 'A', key: Key('s0')),
                GlassSegmentOption(value: 1, label: 'B', key: Key('s1')),
                GlassSegmentOption(value: 2, label: 'C', key: Key('s2')),
              ],
              selected: selected,
              onChanged: (v) => setState(() => selected = v),
            ),
          ),
        ),
      ),
    );
    bool focused(String key) => find
        .descendant(
          of: find.byKey(Key(key)),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Focus &&
                w.focusNode != null &&
                w.focusNode == FocusManager.instance.primaryFocus,
          ),
        )
        .evaluate()
        .isNotEmpty;

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(focused('s0'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(selected, 1);
    expect(focused('s1'), isTrue, reason: 'focus follows the selection');
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(selected, 2);
    expect(focused('s2'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(selected, 0, reason: 'wraps around');
    expect(focused('s0'), isTrue);
  });

  testWidgets('a compact segmented control slides one equal-width highlight', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        GlassSegmentedControl<int>(
          expand: false,
          options: const <GlassSegmentOption<int>>[
            GlassSegmentOption(value: 0, label: 'Short', key: Key('a')),
            GlassSegmentOption(value: 1, label: 'Much longer', key: Key('b')),
          ],
          selected: 1,
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.byType(AnimatedAlign), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('a'))).width,
      tester.getSize(find.byKey(const Key('b'))).width,
    );
  });

  testWidgets('a closing modal plays the exit scale', (tester) async {
    Widget at(Widget? modal) => host(
      SizedBox.expand(child: GlassModalHost(modal: modal)),
    );
    const modal = SizedBox(key: Key('m'), width: 100, height: 100);
    await tester.pumpWidget(at(modal));
    await tester.pumpAndSettle();
    await tester.pumpWidget(at(null));
    await tester.pump(GlassMotion.base ~/ 2);
    final scale = tester
        .widget<Transform>(
          find.ancestor(of: find.byKey(const Key('m')), matching: find.byType(Transform)).first,
        )
        .transform
        .entry(0, 0); // x scale; getMaxScaleOnAxis would see z = 1
    expect(scale, inExclusiveRange(GlassMotion.exitScale, 1.0));
    expect(
      scale,
      greaterThan(GlassMotion.enterScale + 0.04),
      reason: 'exits toward exitScale, not back along the enter spring',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('m')), findsNothing);
  });

  testWidgets('switch, slider and dropdown are labelled controls', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    var on = false;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) => SizedBox(
            width: 240,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                GlassSwitch(
                  key: const Key('sw'),
                  value: on,
                  semanticLabel: 'Wi-Fi only',
                  onChanged: (v) => setState(() => on = v),
                ),
                GlassSlider(
                  value: 0.5,
                  semanticLabel: 'Cache size',
                  onChanged: (_) {},
                ),
                GlassDropdown<int>(
                  value: 1,
                  semanticLabel: 'Quality',
                  items: const <DropdownMenuItem<int>>[
                    DropdownMenuItem(value: 1, child: Text('High')),
                    DropdownMenuItem(value: 2, child: Text('Low')),
                  ],
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.bySemanticsLabel('Wi-Fi only'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Cache size')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Quality')), findsOneWidget);
    final sw = tester.getSemantics(find.bySemanticsLabel('Wi-Fi only'));
    expect(sw, isSemantics(hasToggledState: true, isToggled: false));

    // Keyboard: Tab focuses the switch, Space flips it.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(on, isTrue);
    handle.dispose();
  });

  test('High Contrast strengthens focus and hover tints', () {
    const accent = Color(0xFF007AFF);
    for (final b in Brightness.values) {
      final normal = DriveGlassTheme.build(brightness: b, accentColor: accent);
      final hc = DriveGlassTheme.build(
        brightness: b,
        accentColor: accent,
        highContrast: true,
      );
      expect(hc.focusColor.a, greaterThan(normal.focusColor.a));
      expect(hc.hoverColor, isNot(normal.hoverColor));
      final p = hc.extension<DriveGlassPalette>()!;
      expect(p.focusHalo(highContrast: true).a, 1.0);
    }
  });

  test('onFill picks near-black on light fills and white on dark ones', () {
    final p = DriveGlassPalette.dark(const Color(0xFF007AFF));
    expect(p.onFill(p.statusAmber), isNot(p.onAccent));
    expect(p.onFill(const Color(0xFF0A3D91)), p.onAccent);
  });
}
