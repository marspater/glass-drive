import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';

void main() {
  tearDown(() => GlassMotion.reduced = false);

  testWidgets('disableAnimations zeroes GlassMotion and ambient motion', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await tester.pumpWidget(
      const MaterialApp(home: MotionScope(child: SizedBox())),
    );

    expect(GlassMotion.reduced, isTrue);
    expect(GlassMotion.fast, Duration.zero);
    expect(GlassMotion.base, Duration.zero);
    expect(GlassMotion.slow, Duration.zero);
    expect(GlassMotion.surface, Duration.zero);
    expect(isAmbientMotionEnabled, isFalse);
    await tester.pumpAndSettle();
  });

  testWidgets('default keeps the interaction durations', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: MotionScope(child: SizedBox())),
    );

    expect(GlassMotion.reduced, isFalse);
    expect(GlassMotion.base, const Duration(milliseconds: 220));
  });

  testWidgets('MotionScope pauses ambient motion and tickers when inactive', (
    tester,
  ) async {
    bool? ambient;
    bool? tickerEnabled;

    Widget buildProbe(bool active) => MaterialApp(
      home: MotionScope(
        allowAmbientInTests: true,
        isWindowActive: active,
        child: Builder(
          builder: (context) {
            ambient = MotionScope.isAmbientEnabled(context);
            tickerEnabled = TickerMode.valuesOf(context).enabled;
            return const SizedBox();
          },
        ),
      ),
    );

    await tester.pumpWidget(buildProbe(true));
    expect(ambient, isTrue);
    expect(tickerEnabled, isTrue);

    await tester.pumpWidget(buildProbe(false));
    expect(ambient, isFalse);
    expect(tickerEnabled, isFalse);
  });
}
