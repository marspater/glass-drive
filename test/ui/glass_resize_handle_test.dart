import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _handleKey = Key('handle');

/// The handle on a panel of [width] pixels, adding each change to it.
Widget _handle({
  required double width,
  required ValueChanged<double> onDelta,
  bool fromTrailingEdge = false,
  VoidCallback? onReset,
}) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: const Color(0xFF007AFF),
  ),
  home: Scaffold(
    body: Center(
      child: Builder(
        builder: (context) => SizedBox(
          width: 24,
          height: 400,
          child: GlassResizeHandle(
            handleKey: _handleKey,
            palette: DriveGlassPalette.of(context),
            currentWidth: width,
            label: 'Resize panel width',
            minWidth: 200,
            maxWidth: 400,
            fromTrailingEdge: fromTrailingEdge,
            onResizeDelta: onDelta,
            onResetWidth: onReset ?? () {},
          ),
        ),
      ),
    ),
  ),
);

/// A panel that really resizes: the handle's changes land in [width].
class _Panel extends StatelessWidget {
  const _Panel({required this.width});

  final ValueNotifier<double> width;

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: DriveGlassTheme.build(
      brightness: Brightness.dark,
      accentColor: const Color(0xFF007AFF),
    ),
    home: Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => ValueListenableBuilder<double>(
            valueListenable: width,
            builder: (context, w, _) => SizedBox(
              width: 24,
              height: 400,
              child: GlassResizeHandle(
                handleKey: _handleKey,
                palette: DriveGlassPalette.of(context),
                currentWidth: w,
                label: 'Resize panel width',
                minWidth: 200,
                maxWidth: 1000,
                onResizeDelta: (delta) => width.value += delta,
                onResetWidth: () {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Drags the handle by [offset]: a lead-in takes the pan, then the distance
/// counts, so the sum of the reported changes is exactly [offset].
Future<void> _dragBy(WidgetTester tester, Offset offset) async {
  final gesture = await tester.startGesture(
    tester.getCenter(find.byKey(_handleKey)),
  );
  await gesture.moveBy(const Offset(20, 0)); // the slop that takes the pan
  await gesture.moveBy(offset);
  await gesture.up();
  await tester.pump();
}

void main() {
  testWidgets('a leading-edge drag adds to the width and stops at the bound', (
    tester,
  ) async {
    var width = 300.0;
    final changes = <double>[];
    await tester.pumpWidget(_handle(width: width, onDelta: changes.add));

    await _dragBy(tester, const Offset(60, 0));
    width += changes.fold<double>(0, (s, d) => s + d);
    expect(width, 360);
    await tester.pumpAndSettle();

    // The owner rebuilds with the new width, as a real panel does.
    changes.clear();
    await tester.pumpWidget(_handle(width: width, onDelta: changes.add));
    await _dragBy(tester, const Offset(400, 0));
    width += changes.fold<double>(0, (s, d) => s + d);
    expect(width, 400);
    await tester.pumpAndSettle();
  });

  testWidgets('a trailing-edge drag comes back in the drag direction', (
    tester,
  ) async {
    var width = 300.0;
    final changes = <double>[];
    await tester.pumpWidget(
      _handle(width: width, onDelta: changes.add, fromTrailingEdge: true),
    );

    // Dragging left widens the panel; the parent subtracts the change.
    await _dragBy(tester, const Offset(-60, 0));
    final total = changes.fold<double>(0, (s, d) => s + d);
    expect(total, lessThan(0));
    width -= total;
    expect(width, 360);
    await tester.pumpAndSettle();
  });

  testWidgets('a keyboard step is kept when the pointer drag resumes', (
    tester,
  ) async {
    final width = ValueNotifier<double>(300);
    addTearDown(width.dispose);
    await tester.pumpWidget(_Panel(width: width));

    final drag = await tester.startGesture(
      tester.getCenter(find.byKey(_handleKey)),
    );
    await drag.moveBy(const Offset(20, 0)); // the slop that takes the pan
    await drag.moveBy(const Offset(10, 0));
    await tester.pump();
    expect(width.value, 310);

    // The arrow key steps the panel while the pointer is still down.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(width.value, 322);

    // The next point of the drag counts from the stepped width, not the one
    // the pointer left behind.
    await drag.moveBy(const Offset(-1, 0));
    await tester.pump();
    expect(width.value, 321);
    await drag.up();
    // Lets the double-tap recognizer's countdown expire.
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a pointer update that lands before the step rebuilds keeps '
      'the step', (tester) async {
    final width = ValueNotifier<double>(300);
    addTearDown(width.dispose);
    await tester.pumpWidget(_Panel(width: width));

    final drag = await tester.startGesture(
      tester.getCenter(find.byKey(_handleKey)),
    );
    await drag.moveBy(const Offset(20, 0)); // the slop that takes the pan
    await drag.moveBy(const Offset(10, 0));
    await tester.pump();
    expect(width.value, 310);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    // The step lands in the owner; its rebuild is still a frame away.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(width.value, 322);
    await drag.moveBy(const Offset(-1, 0));
    await tester.pump();
    expect(width.value, 321);
    await drag.up();
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('the handle is a slider that VoiceOver can step and reset', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final changes = <double>[];
    var resets = 0;
    await tester.pumpWidget(
      _handle(width: 300, onDelta: changes.add, onReset: () => resets++),
    );

    final node = tester.getSemantics(find.byKey(_handleKey));
    expect(node.label, 'Resize panel width');
    expect(node.value, '300 pixels');
    expect(node.increasedValue, '316 pixels');
    expect(node.decreasedValue, '284 pixels');

    // Tab reaches the handle, then the arrows step it.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(changes, [GlassControl.resizeKeyStep]);
    changes.clear();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(changes, [-GlassControl.resizeKeyStep]);

    await tester.tap(find.byKey(_handleKey));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(_handleKey));
    await tester.pumpAndSettle();
    expect(resets, 1);
    handle.dispose();
  });
}
