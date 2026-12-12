import 'dart:math' as math;

import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const Color _accent = Color(0xFF0A84FF);

Widget _host(Widget child, {bool highContrast = false}) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: _accent,
  ),
  builder: (context, appChild) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(highContrast: highContrast, disableAnimations: true),
    child: appChild!,
  ),
  home: Scaffold(
    backgroundColor: const Color(0xFF101216),
    body: Center(child: child),
  ),
);

BoxDecoration _plateOf(WidgetTester tester) {
  final container = tester.widget<Container>(
    find
        .descendant(
          of: find.byType(GlassIconTile),
          matching: find.byType(Container),
        )
        .first,
  );
  return container.decoration! as BoxDecoration;
}

/// Signed distance to a rounded rectangle of [radius], zero on its boundary
/// and negative inside. Mirrors the optical shader's `sdRoundRect`.
double _roundedRectDistance(Offset point, Rect rect, double radius) {
  final p = point - rect.center;
  final q = Offset(
    p.dx.abs() - rect.width / 2 + radius,
    p.dy.abs() - rect.height / 2 + radius,
  );
  final outside = Offset(math.max(q.dx, 0), math.max(q.dy, 0)).distance;
  return math.min(math.max(q.dx, q.dy), 0.0) + outside - radius;
}

void main() {
  group('GlassIconTile', () {
    testWidgets('small is a 36pt plate with an 18pt row glyph', (tester) async {
      await tester.pumpWidget(
        _host(const GlassIconTile(icon: Icons.folder_rounded, tint: _accent)),
      );
      expect(tester.getSize(find.byType(GlassIconTile)), const Size(36, 36));
      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.size, GlassControl.iconRow);
      final decoration = _plateOf(tester);
      expect(decoration.color!.a, closeTo(GlassAlpha.tileFill, 1e-6));
      expect(
        decoration.borderRadius,
        BorderRadius.circular(GlassRadii.control),
      );
    });

    testWidgets('medium and large follow the shared size ladder', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              GlassIconTile(
                icon: Icons.copy_all_rounded,
                size: GlassIconTileSize.medium,
                tint: _accent,
              ),
              GlassIconTile(
                icon: Icons.movie_creation_outlined,
                size: GlassIconTileSize.large,
                gradient: LinearGradient(
                  colors: <Color>[Colors.black, Colors.white],
                ),
              ),
            ],
          ),
        ),
      );
      final tiles = tester.widgetList<GlassIconTile>(
        find.byType(GlassIconTile),
      );
      expect(tiles.map((t) => t.size.dimension), <double>[40, 64]);
      final glyphs = tester.widgetList<Icon>(find.byType(Icon)).toList();
      expect(glyphs.map((i) => i.size), <double>[
        20,
        GlassControl.iconPlaceholder,
      ]);
      final large = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(GlassIconTile).last,
              matching: find.byType(Container),
            )
            .first,
      );
      final decoration = large.decoration! as BoxDecoration;
      expect(decoration.gradient, isNotNull);
      expect(decoration.color, isNull);
      expect(decoration.borderRadius, BorderRadius.circular(GlassRadii.panel));
    });

    testWidgets('the plate washes harder under Increase Contrast', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const GlassIconTile(icon: Icons.folder_rounded, tint: _accent),
          highContrast: true,
        ),
      );
      expect(
        _plateOf(tester).color!.a,
        closeTo(GlassAlpha.badgeFillHighContrast, 1e-6),
      );
    });
  });

  group('GlassBadge', () {
    testWidgets('reads the badge fill and rim pair', (tester) async {
      await tester.pumpWidget(
        _host(const GlassBadge(label: 'Kept', color: _accent)),
      );
      final decoration =
          tester
                  .widget<Container>(
                    find
                        .descendant(
                          of: find.byType(GlassBadge),
                          matching: find.byType(Container),
                        )
                        .first,
                  )
                  .decoration!
              as BoxDecoration;
      expect(decoration.color!.a, closeTo(GlassAlpha.badgeFill, 1e-6));
      final border = decoration.border! as Border;
      expect(border.top.color.a, closeTo(GlassAlpha.badgeRim, 1e-6));
      expect(find.text('Kept'), findsOneWidget);
    });

    testWidgets('switches to the High Contrast pair', (tester) async {
      await tester.pumpWidget(
        _host(
          const GlassBadge(label: 'Kept', color: _accent),
          highContrast: true,
        ),
      );
      final decoration =
          tester
                  .widget<Container>(
                    find
                        .descendant(
                          of: find.byType(GlassBadge),
                          matching: find.byType(Container),
                        )
                        .first,
                  )
                  .decoration!
              as BoxDecoration;
      expect(
        decoration.color!.a,
        closeTo(GlassAlpha.badgeFillHighContrast, 1e-6),
      );
      final border = decoration.border! as Border;
      expect(
        border.top.color.a,
        closeTo(GlassAlpha.badgeRimHighContrast, 1e-6),
      );
    });

    testWidgets('carries an optional leading glyph', (tester) async {
      await tester.pumpWidget(
        _host(
          const GlassBadge(
            label: 'Rename failed',
            color: _accent,
            icon: Icons.error_outline_rounded,
          ),
        ),
      );
      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.size, GlassControl.iconBody);
      expect(find.text('Rename failed'), findsOneWidget);
    });
  });

  group('GlassMeterBar', () {
    testWidgets('fills to value and clamps above one', (tester) async {
      await tester.pumpWidget(
        _host(
          const SizedBox(
            width: 200,
            child: GlassMeterBar(
              value: 0.4,
              color: _accent,
              trackColor: Color(0xFF20242C),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
            .widthFactor,
        closeTo(0.4, 1e-6),
      );
      expect(
        tester.getSize(find.byType(GlassMeterBar)).height,
        GlassControl.progressBarHeight,
      );

      await tester.pumpWidget(
        _host(
          const SizedBox(
            width: 200,
            child: GlassMeterBar(
              value: 1.5,
              color: _accent,
              trackColor: Color(0xFF20242C),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
            .widthFactor,
        1.0,
      );
    });
  });

  group('GlassMetaRow', () {
    testWidgets('renders a selectable value in the shared label column', (
      tester,
    ) async {
      final palette = DriveGlassPalette.dark(_accent);
      await tester.pumpWidget(
        _host(
          SizedBox(
            width: 320,
            child: GlassMetaRow(
              label: 'Path',
              value: '/Videos/Clip.mkv',
              palette: palette,
              valueKey: const Key('meta_path_value'),
            ),
          ),
        ),
      );
      final value = tester.widget<SelectableText>(
        find.byKey(const Key('meta_path_value')),
      );
      expect(value.data, '/Videos/Clip.mkv');
      expect(
        tester.getSize(find.text('Path')).width,
        GlassControl.previewLabelColumn,
      );
    });
  });

  group('chrome corner geometry', () {
    // The optical shader's SDF is a rounded rectangle, while the silhouette is
    // the superellipse. The two only agree visually if the circular boundary
    // encloses every point of the superellipse: otherwise the shader paints a
    // flat face in the sliver past its own edge. This pins that relationship
    // for every radius and aspect the chrome uses.
    test('the circular SDF at radius r encloses the superellipse of r', () {
      for (final radius in <double>[6, 10, 12, 14, 16, 18, 20, 24]) {
        for (final size in <Size>[
          const Size(64, 64),
          const Size(160, 64),
          const Size(320, 48),
          const Size(80, 200),
        ]) {
          final rect = Offset.zero & size;
          final path = RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(radius),
          ).getOuterPath(rect);
          final metrics = path.computeMetrics().first;
          final steps = (metrics.length / 0.5).ceil();
          for (var i = 0; i <= steps; i++) {
            final point = metrics.getTangentForOffset(i * 0.5)!.position;
            final d = _roundedRectDistance(point, rect, radius);
            expect(
              d,
              lessThanOrEqualTo(0.01),
              reason:
                  'superellipse point $point escapes the circular SDF '
                  '(radius $radius, size $size, d=$d)',
            );
          }
        }
      }
    });
  });

  group('GlassDivider', () {
    testWidgets('is one physical pixel in the palette hairline colour', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(const SizedBox(width: 200, child: GlassDivider(spacing: 12))),
      );
      final divider = tester.widget<Divider>(find.byType(Divider));
      expect(divider.thickness, 0.5);
      expect(divider.height, 12);
      expect(divider.color, DriveGlassPalette.dark(_accent).hairlineBorder);
    });

    testWidgets('spacing zero keeps the rule exactly as thick as its stroke', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(const SizedBox(width: 200, child: GlassDivider())),
      );
      final divider = tester.widget<Divider>(find.byType(Divider));
      expect(divider.thickness, 1.0);
      expect(divider.height, 1.0);
    });
  });
}
