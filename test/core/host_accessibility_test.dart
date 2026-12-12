import 'package:drive_glass/core/platform/host_accessibility.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HostAccessibility.tryParse', () {
    test('reads every flag from the host payload', () {
      expect(
        HostAccessibility.tryParse(<Object?, Object?>{
          'increaseContrast': true,
          'reduceMotion': false,
          'reduceTransparency': true,
          'differentiateWithoutColor': true,
        }),
        const HostAccessibility(
          increaseContrast: true,
          reduceTransparency: true,
          differentiateWithoutColor: true,
        ),
      );
    });

    test('ignores keys it does not know', () {
      expect(
        HostAccessibility.tryParse(<Object?, Object?>{
          'increaseContrast': false,
          'reduceMotion': true,
          'reduceTransparency': false,
          'differentiateWithoutColor': false,
          'invertColors': true,
        }),
        const HostAccessibility(reduceMotion: true),
      );
    });

    test('rejects payloads of the wrong shape', () {
      expect(HostAccessibility.tryParse(null), isNull);
      expect(HostAccessibility.tryParse(true), isNull);
      expect(
        HostAccessibility.tryParse(<Object?, Object?>{
          'increaseContrast': true,
          'reduceMotion': true,
        }),
        isNull,
      );
      expect(
        HostAccessibility.tryParse(<Object?, Object?>{
          'increaseContrast': 1,
          'reduceMotion': true,
          'reduceTransparency': true,
          'differentiateWithoutColor': true,
        }),
        isNull,
      );
    });
  });

  group('HostAccessibility.applyTo', () {
    test('sets the matching MediaQuery flags', () {
      final data = const HostAccessibility(
        increaseContrast: true,
        reduceMotion: true,
      ).applyTo(const MediaQueryData());
      expect(data.highContrast, isTrue);
      expect(data.disableAnimations, isTrue);
      expect(data.reduceMotion, isTrue);
    });

    test('keeps flags the platform already set', () {
      final data = HostAccessibility.none.applyTo(
        const MediaQueryData(highContrast: true, disableAnimations: true),
      );
      expect(data.highContrast, isTrue);
      expect(data.disableAnimations, isTrue);
      expect(data.reduceMotion, isFalse);
    });
  });
}
