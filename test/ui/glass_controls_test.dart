import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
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
            GlassPill(key: Key('label'), label: 'Static'),
            GlassPill(key: Key('action'), label: 'Action', action: true),
            GlassPill(key: Key('prominent'), label: 'Go', prominent: true),
          ],
        ),
      ),
    );
    expect(opacityOf(tester, const Key('label')), 1.0);
    expect(opacityOf(tester, const Key('action')), 0.45);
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

  test('onFill picks near-black on light fills and white on dark ones', () {
    final p = DriveGlassPalette.dark(const Color(0xFF007AFF));
    expect(p.onFill(p.statusAmber), isNot(p.onAccent));
    expect(p.onFill(const Color(0xFF0A3D91)), p.onAccent);
  });
}
