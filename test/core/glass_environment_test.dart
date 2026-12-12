import 'package:drive_glass/core/platform/glass_environment.dart';
import 'package:drive_glass/core/platform/glass_tokens.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GlassMotionData', () {
    test('full motion keeps the token durations', () {
      expect(GlassMotionData.full.reduced, isFalse);
      expect(GlassMotionData.full.fast, GlassMotion.fastDuration);
      expect(GlassMotionData.full.base, GlassMotion.baseDuration);
      expect(GlassMotionData.full.slow, GlassMotion.slowDuration);
      expect(GlassMotionData.full.surface, GlassMotion.surfaceDuration);
    });

    test('Reduce Motion collapses every duration', () {
      final data = GlassMotionData.from(reduced: true);
      expect(data.reduced, isTrue);
      expect(data.fast, Duration.zero);
      expect(data.base, Duration.zero);
      expect(data.slow, Duration.zero);
      expect(data.surface, Duration.zero);
    });

    test('compares by value', () {
      expect(GlassMotionData.from(reduced: false), GlassMotionData.full);
      expect(GlassMotionData.from(reduced: true), isNot(GlassMotionData.full));
    });
  });

  group('GlassBadgeAlphas', () {
    test('acks the contrast setting', () {
      expect(
        GlassBadgeAlphas.of(highContrast: false),
        isNot(GlassBadgeAlphas.highContrast),
      );
      expect(
        GlassBadgeAlphas.of(highContrast: true).fill,
        GlassAlpha.badgeFillHighContrast,
      );
      expect(
        GlassBadgeAlphas.of(highContrast: true).rim,
        GlassAlpha.badgeRimHighContrast,
      );
    });
  });

  group('GlassEnvironment lookups', () {
    late BuildContext probe;
    Future<void> pump(WidgetTester tester, GlassEnvironment environment) async {
      await tester.pumpWidget(environment);
      probe = tester.element(find.byKey(const Key('probe')));
    }

    testWidgets('resolve from the nearest environment', (tester) async {
      final badge = GlassBadgeAlphas.of(highContrast: true);
      await pump(
        tester,
        GlassEnvironment(
          hairline: 0.5,
          motion: GlassMotionData.from(reduced: true),
          reduceTransparency: true,
          increaseContrast: true,
          badge: badge,
          child: const SizedBox(key: Key('probe')),
        ),
      );
      expect(GlassEnvironment.hairlineOf(probe), 0.5);
      expect(GlassEnvironment.motionOf(probe).base, Duration.zero);
      expect(GlassEnvironment.reduceTransparencyOf(probe), isTrue);
      expect(GlassEnvironment.increaseContrastOf(probe), isTrue);
      expect(GlassEnvironment.badgeOf(probe), badge);
    });

    testWidgets('fall back to the device ratio and MediaQuery', (tester) async {
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(
            devicePixelRatio: 2,
            highContrast: true,
            disableAnimations: true,
          ),
          child: SizedBox(key: Key('probe')),
        ),
      );
      probe = tester.element(find.byKey(const Key('probe')));
      expect(GlassEnvironment.maybeOf(probe), isNull);
      expect(GlassEnvironment.hairlineOf(probe), 0.5);
      expect(GlassEnvironment.motionOf(probe).reduced, isTrue);
      expect(GlassEnvironment.motionOf(probe).fast, Duration.zero);
      expect(GlassEnvironment.increaseContrastOf(probe), isTrue);
      expect(GlassEnvironment.badgeOf(probe), GlassBadgeAlphas.highContrast);
      expect(GlassEnvironment.reduceTransparencyOf(probe), isFalse);
    });
  });

  group('token families', () {
    test('sheets keep their shipped geometry', () {
      expect(GlassSheet.prompt, const Size(420, 520));
      expect(GlassSheet.sharing, const Size(460, 600));
      expect(GlassSheet.duplicates, const Size(480, 500));
      expect(GlassSheet.tasks, const Size(520, 560));
      expect(GlassSheet.thumbnail, const Size(580, 580));
      expect(GlassSheet.smartFolder, const Size(680, 640));
      expect(GlassSheet.conflictReview, const Size(720, 680));
      expect(GlassSheet.settings, const Size(740, 740));
      expect(GlassSheet.bulkRename, const Size(780, 680));
      expect(GlassSheet.listMaxHeight, lessThan(GlassSheet.prompt.height));
    });

    test('motion tokens stay ordered', () {
      expect(GlassMotion.fastDuration, lessThan(GlassMotion.baseDuration));
      expect(GlassMotion.baseDuration, lessThan(GlassMotion.slowDuration));
      expect(GlassMotion.slowDuration, lessThan(GlassMotion.surfaceDuration));
      expect(
        GlassAmbientMotion.toastDwell,
        lessThan(GlassAmbientMotion.toastDwellWithAction),
      );
      expect(
        GlassAmbientMotion.tabsSessionDebounce.inMilliseconds,
        greaterThan(0),
      );
    });

    test('press and line height tokens are sane', () {
      expect(GlassMotion.pressScaleLabel, 1.0);
      expect(GlassMotion.pressScaleIcon, lessThan(1.0));
      expect(GlassMotion.pressScaleIcon, greaterThan(0.8));
      expect(GlassType.lineTight, lessThan(GlassType.lineBody));
      expect(GlassType.lineBody, lessThan(GlassType.lineAiry));
    });

    test('scrollbar and palette metrics', () {
      expect(
        GlassScrollbar.thumbWidth,
        lessThan(GlassScrollbar.thumbWidthExpanded),
      );
      expect(
        GlassScrollbar.thumbWidthExpanded,
        lessThanOrEqualTo(GlassScrollbar.hitStrip),
      );
      expect(
        GlassScrollbar.thumbAlpha,
        lessThan(GlassScrollbar.thumbAlphaHover),
      );
      expect(
        GlassScrollbar.thumbAlphaHover,
        lessThan(GlassScrollbar.thumbAlphaDrag),
      );
      expect(GlassPalette.itemExtent, greaterThan(0));
    });

    test('the hairline is one physical pixel at both ratios', () {
      expect(GlassControl.hairlineForDpr(1), 1.0);
      expect(GlassControl.hairlineForDpr(2), 0.5);
      expect(GlassControl.hairlineForDpr(3), closeTo(1 / 3, 1e-9));
      expect(GlassControl.hairlineForDpr(0), 1.0);
      expect(GlassControl.hairlineForDpr(double.nan), 1.0);
    });

    test('folder art marks flip with the theme', () {
      expect(
        GlassFolderArtPalette.docMark(Brightness.dark),
        GlassFolderArtPalette.docPaper,
      );
      expect(
        GlassFolderArtPalette.docMark(Brightness.light),
        GlassFolderArtPalette.docInk,
      );
      expect(
        GlassFolderArtPalette.docMarkFor(true),
        GlassFolderArtPalette.docPaper,
      );
    });
  });
}
