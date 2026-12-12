import 'dart:io';

import 'package:drive_glass/core/platform/glass_environment.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The accent every baseline is rendered with; the palette reads it, so it
/// must not drift per surface.
const Color goldenAccent = Color(0xFF007AFF);

/// One combination of rendering settings a surface is pinned in.
@immutable
class GoldenLeg {
  const GoldenLeg({
    required this.devicePixelRatio,
    required this.brightness,
    required this.highContrast,
    required this.reduceTransparency,
  });

  final double devicePixelRatio;
  final Brightness brightness;
  final bool highContrast;
  final bool reduceTransparency;

  /// Baseline file name and failure label: `dpr2-dark-highContrast-reduced`.
  String get id {
    final b = StringBuffer('dpr${devicePixelRatio.toStringAsFixed(0)}');
    b.write(brightness == Brightness.dark ? '-dark' : '-light');
    if (highContrast) b.write('-highContrast');
    if (reduceTransparency) b.write('-reducedTransparency');
    return b.toString();
  }

  String get label =>
      'DPR ${devicePixelRatio.toStringAsFixed(0)}, '
      '${brightness.name}, '
      '${highContrast ? 'high contrast' : 'standard contrast'}, '
      '${reduceTransparency ? 'reduce transparency' : 'full glass'}';

  @override
  String toString() => '$id ($label)';
}

/// Whether this machine can hold the baselines.
///
/// They are macOS renders of a macOS app: the Linux runner composites and
/// antialiases differently, so a baseline made there is a second truth rather
/// than a check. Tests pass `skip: !goldenBaselinesSupported` and
/// `tool/goldens/goldens.sh` refuses the same way.
bool get goldenBaselinesSupported => Platform.isMacOS;

/// Every leg a surface is pinned in: DPR 1 and 2, light and dark, standard and
/// high contrast, full and reduced transparency.
List<GoldenLeg> goldenMatrix() => <GoldenLeg>[
  for (final double dpr in <double>[1, 2])
    for (final Brightness brightness in Brightness.values)
      for (final bool highContrast in <bool>[false, true])
        for (final bool reduceTransparency in <bool>[false, true])
          GoldenLeg(
            devicePixelRatio: dpr,
            brightness: brightness,
            highContrast: highContrast,
            reduceTransparency: reduceTransparency,
          ),
];

/// Pins [build] in every leg of [goldenMatrix].
///
/// Baselines live beside this harness as `<surface>/<leg>.png`. A mismatch
/// names the surface and the exact leg, because the matrix is 16 renders and
/// "a pixel moved" is useless without knowing which one.
///
/// Goldens run on macOS only: they are renders of a macOS-targeted app, and a
/// Linux runner composites them differently, so a Linux baseline would either
/// be a second truth or a permanently red check. `tool/goldens/goldens.sh`
/// refuses to run elsewhere for the same reason.
Future<void> expectGoldenMatrix(
  WidgetTester tester, {
  required String surface,
  required Widget Function(BuildContext context) build,
  Size size = const Size(200, 64),
  EdgeInsets padding = const EdgeInsets.all(GlassSpace.md),
}) async {
  final bool previousShadows = debugDisableShadows;
  debugDisableShadows = true;
  try {
    for (final GoldenLeg leg in goldenMatrix()) {
      tester.view.devicePixelRatio = leg.devicePixelRatio;
      tester.view.physicalSize = size * leg.devicePixelRatio;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: DriveGlassTheme.build(
            brightness: leg.brightness,
            accentColor: goldenAccent,
            highContrast: leg.highContrast,
          ),
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              highContrast: leg.highContrast,
              textScaler: TextScaler.noScaling,
            ),
            child: child!,
          ),
          home: GlassEnvironment(
            reduceTransparency: leg.reduceTransparency,
            // The app renders surfaces inside a Material; ink and ripples
            // assert without one.
            child: Material(
              type: MaterialType.transparency,
              child: ColoredBox(
                color: const Color(0xFF808080),
                child: Center(
                  child: Padding(
                    padding: padding,
                    child: Builder(
                      builder: (BuildContext context) => SizedBox(
                        key: const ValueKey<String>('golden_surface'),
                        width: size.width - padding.horizontal,
                        child: build(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await expectLater(
        find.byKey(const ValueKey<String>('golden_surface')),
        matchesGoldenFile('$surface/${leg.id}.png'),
        reason: 'surface "$surface", ${leg.label}',
      );
    }
  } finally {
    debugDisableShadows = previousShadows;
  }
}
