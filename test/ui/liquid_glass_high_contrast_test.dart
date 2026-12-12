import 'package:drive_glass/core/platform/glass_tokens.dart';
import 'package:drive_glass/core/platform/liquid_glass.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('shader glass keeps the spec border in high contrast only', (
    tester,
  ) async {
    final bridge = await _shaderGlassBridge(tester);

    for (final highContrast in <bool>[true, false]) {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(highContrast: highContrast),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                key: ValueKey<bool>(highContrast),
                width: 240,
                height: 80,
                child: bridge.buildGlassSurface(
                  variant: GlassVariant.toolbar,
                  borderRadius: BorderRadius.circular(18),
                  brightness: Brightness.dark,
                  // Painted edge to edge, like a focused full-height tab.
                  child: const ColoredBox(color: Color(0xFF00FF00)),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final spec = GlassMaterialSpec.resolve(
        variant: GlassVariant.toolbar,
        brightness: Brightness.dark,
        highContrast: highContrast,
      );
      final bordered = find.byWidgetPredicate((w) {
        if (w is! DecoratedBox) return false;
        // Over the content: a full-height focused tab must not hide the rim.
        if (w.position != DecorationPosition.foreground) return false;
        final d = w.decoration;
        return d is ShapeDecoration &&
            d.shape is RoundedSuperellipseBorder &&
            (d.shape as RoundedSuperellipseBorder).side.color ==
                spec.borderColor &&
            (d.shape as RoundedSuperellipseBorder).side.width ==
                spec.borderWidth &&
            spec.borderWidth > 0;
      });
      expect(bordered, highContrast ? findsOneWidget : findsNothing);
      if (highContrast) {
        expect(
          spec.borderWidth,
          2 *
              GlassMaterialSpec.resolve(
                variant: GlassVariant.toolbar,
                brightness: Brightness.dark,
              ).borderWidth,
        );
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a contrast change keeps the content mounted', (tester) async {
    final bridge = await _shaderGlassBridge(tester);

    Future<State> pumpWith(bool highContrast) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(highContrast: highContrast),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 240,
                height: 80,
                child: bridge.buildGlassSurface(
                  variant: GlassVariant.toolbar,
                  borderRadius: BorderRadius.circular(18),
                  brightness: Brightness.dark,
                  child: const _Probe(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.state(find.byType(_Probe));
    }

    final before = await pumpWith(false);
    expect(await pumpWith(true), same(before));
    expect(await pumpWith(false), same(before));
    expect(tester.takeException(), isNull);
  });
}

/// A host bridge whose glass is the loaded shader, torn down with the test.
Future<MacosHostBridge> _shaderGlassBridge(WidgetTester tester) async {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        SystemChannels.platform_views,
        (call) async => null,
      );
  MacosHostBridge.debugForceNativePlatformViews = true;
  addTearDown(() {
    MacosHostBridge.debugForceNativePlatformViews = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, null);
    LiquidGlass.ready.value = false;
  });
  final loading = LiquidGlass.debugUse(LiquidGlass.shadedAsset);
  await tester.pump();
  await tester.runAsync(() => loading);
  final bridge = MacosHostBridge();
  addTearDown(bridge.dispose);
  return bridge;
}

class _Probe extends StatefulWidget {
  const _Probe();

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
