@Tags(<String>['golden'])
library;

import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Pixel goldens for the unified component set and the chrome corner.
///
/// They pin the rendered weight of `GlassIconTile`, `GlassBadge`,
/// `GlassDivider` and the `GlassSurface` chrome silhouette at device pixel
/// ratios 1 and 2, so the superellipse corner (P2-10) can never silently
/// revert to a circular one. The ratio is injected through `MediaQuery`, which
/// is where the controls read it, so the two scenes differ exactly as they do
/// on a 1x and a 2x display.
///
/// Run them with `flutter test --run-skipped test/ui/golden`, and regenerate on
/// intent with `flutter test --run-skipped --update-goldens test/ui/golden`.
/// `dart_test.yaml` skips the tag by default so the Linux CI runner, which
/// renders glyphs and gradients differently, never compares them.
const Color _accent = Color(0xFF0A84FF);
const Size _frame = Size(220, 220);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required double dpr,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: DriveGlassTheme.build(
        brightness: Brightness.dark,
        accentColor: _accent,
      ),
      builder: (context, appChild) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(devicePixelRatio: dpr, disableAnimations: true),
        child: appChild!,
      ),
      home: Scaffold(
        backgroundColor: const Color(0xFF0B0D11),
        body: Center(
          child: RepaintBoundary(
            key: const Key('golden_frame'),
            child: SizedBox(
              width: _frame.width,
              height: _frame.height,
              child: Center(child: child),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _expectGolden(
  WidgetTester tester,
  String name,
  Widget child, {
  required double dpr,
}) async {
  await _pump(tester, child, dpr: dpr);
  await expectLater(
    find.byKey(const Key('golden_frame')),
    matchesGoldenFile('goldens/${name}_dpr${dpr.toInt()}.png'),
  );
}

void main() {
  group('GlassIconTile', () {
    const Widget tile = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        GlassIconTile(icon: Icons.delete_outline_rounded, tint: _accent),
        SizedBox(height: GlassSpace.md),
        GlassIconTile(
          icon: Icons.copy_all_rounded,
          size: GlassIconTileSize.medium,
          fill: Color(0x380A84FF),
          glyphColor: _accent,
        ),
        SizedBox(height: GlassSpace.md),
        GlassIconTile(
          icon: Icons.movie_creation_outlined,
          size: GlassIconTileSize.large,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[Color(0x2E0A84FF), Color(0xFF1A1D24)],
          ),
          glyphColor: Color(0xFFB9C0CC),
          borderColor: Color(0xFF2A3038),
        ),
      ],
    );

    for (final dpr in <double>[1, 2]) {
      testWidgets('tile at DPR $dpr', (tester) async {
        await _expectGolden(tester, 'icon_tile', tile, dpr: dpr);
      });
    }
  });

  group('GlassBadge', () {
    const Widget badge = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        GlassBadge(label: 'Recommended Keeper', color: _accent),
        SizedBox(height: GlassSpace.sm),
        GlassBadge(
          label: 'Rename failed',
          color: Color(0xFFFF453A),
          icon: Icons.error_outline_rounded,
          radius: GlassRadii.control,
          padding: EdgeInsets.symmetric(
            horizontal: GlassSpace.md,
            vertical: GlassSpace.sm,
          ),
          textStyle: TextStyle(fontSize: 12, color: Color(0xFFFF453A)),
        ),
        SizedBox(height: GlassSpace.sm),
        GlassBadge(
          label: 'A',
          color: Color(0xFF30D158),
          padding: EdgeInsets.symmetric(
            horizontal: GlassSpace.xsPlus,
            vertical: GlassSpace.xxs,
          ),
          textStyle: TextStyle(fontSize: 10, color: Color(0xFF30D158)),
        ),
      ],
    );

    for (final dpr in <double>[1, 2]) {
      testWidgets('badge at DPR $dpr', (tester) async {
        await _expectGolden(tester, 'badge', badge, dpr: dpr);
      });
    }
  });

  group('GlassDivider', () {
    const Widget rule = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(width: 200, child: GlassDivider()),
        SizedBox(height: GlassSpace.md),
        SizedBox(width: 200, child: GlassDivider(spacing: 24)),
        SizedBox(height: GlassSpace.md),
        SizedBox(width: 200, child: GlassDivider(indent: 16)),
      ],
    );

    for (final dpr in <double>[1, 2]) {
      testWidgets('divider at DPR $dpr', (tester) async {
        await _expectGolden(tester, 'divider', rule, dpr: dpr);
      });
    }
  });

  group('GlassSurface chrome', () {
    for (final dpr in <double>[1, 2]) {
      testWidgets('toolbar chrome corner at DPR $dpr', (tester) async {
        final bridge = MacosHostBridge();
        addTearDown(bridge.dispose);
        await _expectGolden(
          tester,
          'chrome_toolbar',
          SizedBox(
            width: 160,
            height: 64,
            child: GlassSurface(
              hostBridge: bridge,
              variant: GlassVariant.toolbar,
              child: const Center(
                child: Text('Chrome', style: TextStyle(fontSize: 13)),
              ),
            ),
          ),
          dpr: dpr,
        );
      });
    }
  });
}
