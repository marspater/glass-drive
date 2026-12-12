import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/core/platform/glass_environment.dart';
import 'package:drive_glass/core/platform/glass_tokens.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';

void main() {
  testWidgets('disableAnimations zeroes GlassMotion and ambient motion', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await tester.pumpWidget(
      const MaterialApp(home: MotionScope(child: SizedBox())),
    );

    expect(
      GlassEnvironment.motionOf(tester.element(find.byType(MotionScope))).base,
      Duration.zero,
    );
    expect(
      MotionScope.isReduced(tester.element(find.byType(SizedBox))),
      isTrue,
    );
    expect(
      MotionScope.isAmbientEnabled(tester.element(find.byType(SizedBox))),
      isFalse,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('default keeps the interaction durations', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: MotionScope(child: SizedBox())),
    );

    expect(
      MotionScope.isReduced(tester.element(find.byType(SizedBox))),
      isFalse,
    );
    expect(
      GlassEnvironment.motionOf(tester.element(find.byType(SizedBox))).base,
      GlassMotion.baseDuration,
    );
  });

  testWidgets('MotionScope pauses only ambient motion when inactive', (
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
    expect(tickerEnabled, isTrue);
  });
}
