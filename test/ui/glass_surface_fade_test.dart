import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:drive_glass/core/platform/glass_environment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// The lowest alpha any [Opacity] or [FadeTransition] ancestor of [element]
/// paints it at: 1.0 when nothing between it and the root fades it.
double minOpacityAbove(Element element) {
  var lowest = 1.0;
  element.visitAncestorElements((ancestor) {
    final value = switch (ancestor.widget) {
      Opacity(:final opacity) => opacity,
      FadeTransition(:final opacity) => opacity.value,
      _ => 1.0,
    };
    if (value < lowest) lowest = value;
    return true;
  });
  return lowest;
}

Widget host(Widget child) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: const Color(0xFF0A84FF),
  ),
  home: MotionScope(
    child: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  group('GlassSurfaceTransition', () {
    late AnimationController controller;

    setUp(() {
      controller = AnimationController(
        vsync: const TestVSync(),
        duration: GlassMotionData.full.surface,
      );
    });

    tearDown(() => controller.dispose());

    Future<void> pumpTransition(
      WidgetTester tester,
      GlassVariant variant, {
      double slideFromY = 0,
    }) async {
      final bridge = FakeHostPlatformBridge();
      addTearDown(bridge.dispose);
      await tester.pumpWidget(
        host(
          GlassSurfaceTransition(
            animation: controller,
            slideFrom: Offset(0, slideFromY),
            child: GlassSurface(
              hostBridge: bridge,
              variant: variant,
              child: const Text('hud content', key: Key('surface_content')),
            ),
          ),
        ),
      );
      addTearDown(controller.reset);
    }

    testWidgets('the glass is opaque from the first frame of an entry', (
      tester,
    ) async {
      await pumpTransition(tester, GlassVariant.hud, slideFromY: 0.22);
      controller.forward();
      await tester.pump();
      // Early in the entry: the content fade is done at 45% of the settle (it
      // finishes before the spring's bounce), so sample well inside it.
      await tester.pump(const Duration(milliseconds: 40));

      // The content is still arriving...
      expect(
        minOpacityAbove(
          tester.element(find.byKey(const Key('surface_content'))),
        ),
        lessThan(1.0),
      );
      // ...while the surface itself is at full opacity, so the shader never
      // falls back to its tint.
      expect(minOpacityAbove(tester.element(find.byType(GlassSurface))), 1.0);
    });

    testWidgets('at rest nothing is wrapped in an opacity layer', (
      tester,
    ) async {
      await pumpTransition(tester, GlassVariant.hud);
      controller.value = 1.0;
      await tester.pump();
      expect(minOpacityAbove(tester.element(find.byType(GlassSurface))), 1.0);
      expect(
        minOpacityAbove(
          tester.element(find.byKey(const Key('surface_content'))),
        ),
        1.0,
      );
    });

    testWidgets('a leaving surface releases its glass only at the end', (
      tester,
    ) async {
      await pumpTransition(tester, GlassVariant.inspector);
      controller.value = 1.0;
      await tester.pump();
      controller.reverse();
      await tester.pump();
      await tester.pump(GlassMotionData.full.base ~/ 3);

      expect(
        minOpacityAbove(
          tester.element(find.byKey(const Key('surface_content'))),
        ),
        lessThan(1.0),
      );
      // The glass itself is released only inside the last share of the exit:
      // GlassFadeData.resolve holds that line, asserted in the unit test.
      expect(minOpacityAbove(tester.element(find.byType(GlassSurface))), 1.0);
    });

    testWidgets('Reduce Motion settles the surface instead of animating it', (
      tester,
    ) async {
      final bridge = FakeHostPlatformBridge();
      addTearDown(bridge.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: const Color(0xFF0A84FF),
          ),
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MotionScope(
              child: Scaffold(
                body: Center(
                  child: GlassSurfaceTransition(
                    animation: controller,
                    child: GlassSurface(
                      hostBridge: bridge,
                      variant: GlassVariant.hud,
                      child: const Text(
                        'hud content',
                        key: Key('surface_content'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      controller.forward();
      await tester.pump();
      expect(
        minOpacityAbove(
          tester.element(find.byKey(const Key('surface_content'))),
        ),
        1.0,
        reason: 'Reduce Motion leaves nothing to fade',
      );
      controller.stop();
      await tester.pump();
    });
  });

  group('content-layer glass variants', () {
    late MacosHostBridge bridge;

    setUp(() {
      MacosHostBridge.debugForceNativePlatformViews = true;
      bridge = MacosHostBridge();
      addTearDown(bridge.dispose);
    });

    tearDown(() {
      MacosHostBridge.debugForceNativePlatformViews = false;
    });

    Future<void> pumpSurface(WidgetTester tester, GlassVariant variant) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox.square(
              dimension: 120,
              child: bridge.buildGlassSurface(
                variant: variant,
                borderRadius: BorderRadius.circular(12),
                brightness: Brightness.dark,
                child: const SizedBox.expand(key: Key('content')),
              ),
            ),
          ),
        ),
      );
    }

    for (final variant in <GlassVariant>[
      GlassVariant.sheet,
      GlassVariant.inspector,
    ]) {
      testWidgets('${variant.name} is frost: no Apple material behind it', (
        tester,
      ) async {
        await pumpSurface(tester, variant);
        expect(find.byType(AppKitView), findsNothing);
        expect(find.byType(BackdropFilter), findsOneWidget);
      });
    }

    testWidgets('a real popover keeps its material', (tester) async {
      await pumpSurface(tester, GlassVariant.popover);
      expect(find.byType(AppKitView), findsOneWidget);
    });

    test('the frost carries dense text: the tint is opaque enough', () {
      for (final brightness in Brightness.values) {
        for (final variant in <GlassVariant>[
          GlassVariant.sheet,
          GlassVariant.inspector,
        ]) {
          final spec = GlassMaterialSpec.resolve(
            variant: variant,
            brightness: brightness,
          );
          expect(spec.shaderEligible, isFalse);
          expect(spec.bevel, 0.0);
          expect(
            spec.tintOpacity,
            greaterThanOrEqualTo(brightness == Brightness.dark ? 0.82 : 0.88),
          );
        }
      }
    });

    test('control-layer glass still refracts', () {
      for (final variant in <GlassVariant>[
        GlassVariant.sidebar,
        GlassVariant.toolbar,
        GlassVariant.hud,
        GlassVariant.popover,
      ]) {
        final spec = GlassMaterialSpec.resolve(
          variant: variant,
          brightness: Brightness.dark,
        );
        expect(spec.shaderEligible, isTrue, reason: variant.name);
      }
    });
  });
}
