import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/platform/liquid_glass.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'shader and glass surfaces handle Size.zero and degenerate sizes cleanly',
    (tester) async {
      await LiquidGlass.load();
      final bridge = MacosHostBridge();
      addTearDown(bridge.dispose);

      for (final size in <Size>[
        Size.zero,
        const Size(0, 80),
        const Size(80, 0),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.dark,
              accentColor: const Color(0xFF0A84FF),
            ),
            home: MotionScope(
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox.fromSize(
                  size: size,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const LiquidGlassShadow(
                        radius: GlassRadii.toolbar,
                        dark: true,
                        adaptive: true,
                        child: SizedBox.expand(),
                      ),
                      if (LiquidGlass.ready.value)
                        const LiquidGlassBackdrop(
                          radius: GlassRadii.toolbar,
                          dark: true,
                          reduced: false,
                          style: LiquidGlassStyle(tint: 0.25),
                          child: SizedBox.expand(),
                        ),
                      if (LiquidGlass.playButtonReady.value)
                        const LiquidGlassPlayButtonBackdrop(
                          child: SizedBox.expand(),
                        ),
                      GlassSurface(
                        hostBridge: bridge,
                        variant: GlassVariant.toolbar,
                        child: const SizedBox.expand(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
    },
  );
}
