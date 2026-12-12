import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double _scaleOf(WidgetTester tester, Finder within) => tester
    .widget<ScaleTransition>(
      find.descendant(of: within, matching: find.byType(ScaleTransition)).first,
    )
    .scale
    .value;

void main() {
  test('SpringCurve overshoots, settles on 1 and stays ordered by bounce', () {
    const bouncy = SpringCurve(bounce: 0.42);
    const calm = SpringCurve(bounce: 0);
    expect(bouncy.transform(0), 0);
    expect(bouncy.transform(1), 1);
    var peak = 0.0, calmPeak = 0.0;
    for (var i = 1; i < 200; i++) {
      final t = i / 200;
      if (bouncy.transform(t) > peak) peak = bouncy.transform(t);
      if (calm.transform(t) > calmPeak) calmPeak = calm.transform(t);
    }
    expect(peak, inInclusiveRange(1.05, 1.2), reason: 'visible overshoot');
    expect(calmPeak, lessThanOrEqualTo(1.0), reason: 'no bounce asked for');
    expect(bouncy.transform(0.99), closeTo(1, 0.005), reason: 'settled');
  });

  testWidgets('SpringScale retargets mid-flight without a jump', (
    tester,
  ) async {
    Widget at(double s) => MaterialApp(
      home: Center(
        child: SpringScale(
          scale: s,
          child: const SizedBox.square(dimension: 40),
        ),
      ),
    );
    await tester.pumpWidget(at(1));
    await tester.pumpWidget(at(1.5));
    await tester.pump(const Duration(milliseconds: 60));
    final mid = _scaleOf(tester, find.byType(SpringScale));
    expect(mid, inExclusiveRange(1.0, 1.5));
    await tester.pumpWidget(at(1)); // turn around before arriving
    expect(
      _scaleOf(tester, find.byType(SpringScale)),
      closeTo(mid, 0.001),
      reason: 'continues from where it was',
    );
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.byType(SpringScale)), closeTo(1, 0.002));
  });

  testWidgets('spring pop only has a scale transition while animating', (
    tester,
  ) async {
    Widget at(bool starred) => MaterialApp(
      home: SpringScale.pop(
        trigger: starred,
        active: starred,
        child: const Icon(Icons.favorite_rounded),
      ),
    );

    await tester.pumpWidget(at(false));
    expect(find.byType(ScaleTransition), findsNothing);
    await tester.pumpWidget(at(true));
    expect(find.byType(ScaleTransition), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(ScaleTransition), findsNothing);

    await tester.pumpWidget(at(false));
    await tester.pumpWidget(at(true));
    expect(find.byType(ScaleTransition), findsOneWidget);
    await tester.pumpWidget(at(false));
    expect(find.byType(ScaleTransition), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('an icon-only control dips and bounces back', (tester) async {
    var taps = 0;
    // Icon-only: labelled controls do not scale at all (macOS darkens them).
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: GlassPressable(
            pressScale: GlassMotion.pressScaleIcon,
            onTap: () => taps++,
            builder: (_, _, _) => const SizedBox.square(dimension: 40),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(GlassPressable)); // down and up, no dwell
    expect(taps, 1);
    var low = 1.0, high = 1.0;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final s = _scaleOf(tester, find.byType(GlassPressable));
      if (s < low) low = s;
      if (s > high) high = s;
    }
    expect(low, lessThan(0.985), reason: 'squeeze is visible');
    expect(
      high,
      greaterThan(1.0),
      reason: 'settles from above, never from below',
    );
    expect(high, lessThan(1.01), reason: 'AppKit-tight: no visible bounce');
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.byType(GlassPressable)), closeTo(1, 0.002));
  });

  testWidgets('a labelled control holds its size while pressed', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: GlassPressable(
            onTap: () {},
            builder: (_, _, _) => const Text('Rename'),
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlassPressable)),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        _scaleOf(tester, find.byType(GlassPressable)),
        closeTo(1.0, 1e-9),
        reason: 'a scaled label blurs for the whole spring settle',
      );
    }
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('disabling a pressed control lets it back up', (tester) async {
    Widget at(VoidCallback? onTap) => MaterialApp(
      home: Center(
        child: GlassPressable(
          pressScale: GlassMotion.pressScaleIcon,
          onTap: onTap,
          builder: (_, _, _) => const SizedBox.square(dimension: 40),
        ),
      ),
    );
    await tester.pumpWidget(at(() {}));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlassPressable)),
    );
    await tester.pump(const Duration(milliseconds: 150)); // press recognised
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_scaleOf(tester, find.byType(GlassPressable)), lessThan(0.97));
    await tester.pumpWidget(at(null));
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.byType(GlassPressable)), closeTo(1, 0.002));
    await gesture.up();
  });

  testWidgets('enabling reduced motion settles an active spring', (
    tester,
  ) async {
    Widget at(double scale, bool reduced) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: MotionScope(
          child: SpringScale(scale: scale, child: const SizedBox()),
        ),
      ),
    );
    await tester.pumpWidget(at(1, false));
    await tester.pumpWidget(at(1.5, false));
    await tester.pump(const Duration(milliseconds: 60));
    expect(_scaleOf(tester, find.byType(SpringScale)), isNot(1.5));
    await tester.pumpWidget(at(1.5, true));
    expect(_scaleOf(tester, find.byType(SpringScale)), 1.5);
    expect(tester.hasRunningAnimations, isFalse, reason: 'spring stopped');
  });

  testWidgets('enabling reduced motion settles a pressed control', (
    tester,
  ) async {
    Widget at(bool reduced) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: MotionScope(
          child: Center(
            child: GlassPressable(
              pressScale: GlassMotion.pressScaleIcon,
              onTap: () {},
              builder: (_, _, _) => const SizedBox.square(dimension: 40),
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(at(false));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GlassPressable)),
    );
    await tester.pump(const Duration(milliseconds: 150)); // press recognised
    await tester.pump(const Duration(milliseconds: 40)); // mid-squeeze
    expect(_scaleOf(tester, find.byType(GlassPressable)), lessThan(1.0));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(at(true));
    expect(_scaleOf(tester, find.byType(GlassPressable)), 1.0);
    expect(tester.hasRunningAnimations, isFalse, reason: 'spring stopped');
    await gesture.up();
  });

  testWidgets('reduced motion jumps instead of springing', (tester) async {
    Widget at(double s) => MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: SpringScale(scale: s, child: const SizedBox()),
      ),
    );
    await tester.pumpWidget(at(1));
    await tester.pumpWidget(at(1.4));
    expect(_scaleOf(tester, find.byType(SpringScale)), 1.4);
  });
}
