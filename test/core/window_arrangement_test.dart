import 'package:drive_glass/core/platform/window_arrangement.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WindowArrangement', () {
    test('round-trips its bridge names', () {
      for (final arrangement in WindowArrangement.values) {
        expect(
          WindowArrangement.fromBridgeName(arrangement.bridgeName),
          arrangement,
        );
      }
    });

    test('ignores names the host never sends', () {
      expect(WindowArrangement.fromBridgeName('tileTop'), isNull);
      expect(WindowArrangement.fromBridgeName(null), isNull);
      expect(WindowArrangement.fromBridgeName(3), isNull);
    });
  });

  group('WindowChromeState', () {
    test('reads what the host bridge reports', () {
      final state = WindowChromeState.fromMap(<String, Object?>{
        'arrangement': 'tileLeft',
        'isZoomed': false,
        'isFullScreen': false,
      });

      expect(state.arrangement, WindowArrangement.tileLeft);
      expect(state.isZoomed, isFalse);
      expect(state.isFullScreen, isFalse);
      expect(state.isFilled, isFalse);
    });

    test('treats a fill or a zoom as covering the screen', () {
      expect(
        const WindowChromeState(arrangement: WindowArrangement.fill).isFilled,
        isTrue,
      );
      expect(const WindowChromeState(isZoomed: true).isFilled, isTrue);
    });

    test('falls back to the unknown state for a map it cannot read', () {
      for (final payload in <Object?>[null, <String, Object?>{}, 'fill', 42]) {
        expect(WindowChromeState.fromMap(payload), WindowChromeState.unknown);
      }
    });

    test('an empty arrangement means the window is untied', () {
      final state = WindowChromeState.fromMap(<String, Object?>{
        'arrangement': '',
        'isZoomed': true,
        'isFullScreen': true,
      });

      expect(state.arrangement, isNull);
      expect(state.isZoomed, isTrue);
      expect(state.isFullScreen, isTrue);
    });

    test('compares by value, so the shell only rebuilds on a change', () {
      expect(
        WindowChromeState.fromMap(<String, Object?>{'arrangement': 'fill'}),
        const WindowChromeState(arrangement: WindowArrangement.fill),
      );
      expect(
        const WindowChromeState(arrangement: WindowArrangement.fill),
        isNot(
          const WindowChromeState(arrangement: WindowArrangement.tileRight),
        ),
      );
      expect(
        const WindowChromeState().hashCode,
        WindowChromeState.unknown.hashCode,
      );
    });
  });
}
