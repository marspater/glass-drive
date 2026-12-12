import 'package:drive_glass/core/platform/glass_environment.dart';
import 'package:drive_glass/core/platform/glass_tokens.dart';
import 'package:drive_glass/core/platform/host_accessibility.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/host_accessibility_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('GlassColorLabels.glyphFor', () {
    test('gives every colour label a distinct silhouette', () {
      final glyphs = <IconData?>[
        for (final label in GlassColorLabels.names) ...<IconData?>[
          GlassColorLabels.glyphFor(label),
        ],
      ];
      expect(glyphs, everyElement(isNotNull));
      expect(glyphs.toSet(), hasLength(GlassColorLabels.names.length));
      expect(
        GlassColorLabels.glyphFor('grey'),
        GlassColorLabels.glyphFor('gray'),
      );
      expect(GlassColorLabels.glyphFor(null), isNull);
      expect(GlassColorLabels.glyphFor('chartreuse'), isNull);
    });
  });

  group('GlassColorLabelCue', () {
    Widget host({
      required bool differentiateWithoutColor,
      String? label = 'green',
    }) {
      return MaterialApp(
        home: GlassEnvironment(
          differentiateWithoutColor: differentiateWithoutColor,
          child: Center(
            child: GlassColorLabelCue(
              key: const Key('cue'),
              label: label,
              swatch: GlassColorLabels.swatchFor(label, fallback: Colors.grey),
            ),
          ),
        ),
      );
    }

    testWidgets('draws the hue as a swatch by default', (tester) async {
      await tester.pumpWidget(host(differentiateWithoutColor: false));

      expect(find.byIcon(Icons.circle_rounded), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('cue')),
          matching: find.byType(Container),
        ),
        findsOneWidget,
      );
    });

    testWidgets('swaps the hue for its silhouette when colour is not enough', (
      tester,
    ) async {
      await tester.pumpWidget(host(differentiateWithoutColor: true));

      expect(find.byIcon(Icons.circle_rounded), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('cue')),
          matching: find.byType(Container),
        ),
        findsNothing,
      );
    });

    testWidgets('keeps the swatch for a label it has no silhouette for', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(differentiateWithoutColor: true, label: 'chartreuse'),
      );

      expect(find.byType(Icon), findsNothing);
    });
  });

  group('HostAccessibilityScope', () {
    testWidgets('carries Differentiate Without Colour into the environment', (
      tester,
    ) async {
      final host = ValueNotifier<HostAccessibility>(
        const HostAccessibility(differentiateWithoutColor: true),
      );
      addTearDown(host.dispose);

      await tester.pumpWidget(
        HostAccessibilityScope(
          accessibility: host,
          child: MaterialApp(
            home: Builder(
              builder: (context) => GlassColorLabelCue(
                key: const Key('cue'),
                label: 'red',
                swatch: GlassColorLabels.red,
              ),
            ),
          ),
        ),
      );

      expect(
        GlassEnvironment.differentiateWithoutColorOf(
          tester.element(find.byKey(const Key('cue'))),
        ),
        isTrue,
      );
      expect(find.byIcon(Icons.square_rounded), findsOneWidget);
    });
  });
}
