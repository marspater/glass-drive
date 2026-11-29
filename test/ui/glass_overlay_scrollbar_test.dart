import 'dart:ui' show PointerDeviceKind;

import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_overlay_scrollbar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _scrollbar = find.byType(GlassOverlayScrollbar);
final _thumb = find.descendant(
  of: _scrollbar,
  matching: find.byType(AnimatedContainer),
);
final _opacity = find.descendant(
  of: _scrollbar,
  matching: find.byType(AnimatedOpacity),
);

Future<void> _pumpScrollbar(
  WidgetTester tester,
  ScrollController controller, {
  double height = 300,
  double contentHeight = 600,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Center(
        child: SizedBox(
          width: 200,
          height: height,
          child: GlassOverlayScrollbar(
            controller: controller,
            padding: EdgeInsets.zero,
            child: SingleChildScrollView(
              controller: controller,
              child: SizedBox(height: contentHeight, width: 200),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('viewport resize updates the thumb without revealing it', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await _pumpScrollbar(tester, controller);
    expect(tester.getSize(_thumb).height, 150);
    expect(tester.widget<AnimatedOpacity>(_opacity).opacity, 0);

    await _pumpScrollbar(tester, controller, height: 180);
    expect(controller.offset, 0);
    expect(tester.getSize(_thumb).height, 54);
    expect(tester.widget<AnimatedOpacity>(_opacity).opacity, 0);
  });

  testWidgets('hover survives a resize and clears when the track disappears', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await _pumpScrollbar(tester, controller);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(_thumb));
    await tester.pumpAndSettle();
    expect(tester.getSize(_thumb).width, 8);

    await _pumpScrollbar(tester, controller, height: 260);
    expect(tester.getSize(_thumb).width, 8);

    await _pumpScrollbar(tester, controller, height: 260, contentHeight: 200);
    expect(_thumb, findsNothing);
    await mouse.moveTo(const Offset(30, 30));
    await _pumpScrollbar(tester, controller, height: 260);
    expect(tester.getSize(_thumb).width, 5.5);
    expect(tester.widget<AnimatedOpacity>(_opacity).opacity, 0);

    controller.jumpTo(12);
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(_opacity).opacity, 1);
    await tester.pump(GlassAmbientMotion.scrollbarFade);
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(_opacity).opacity, 0);
    await mouse.removePointer();
  });
}
