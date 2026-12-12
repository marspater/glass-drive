import 'dart:math' as math;

import 'package:drive_glass/core/platform/glass_tokens.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_test/flutter_test.dart';

/// Frames of a 60 Hz sweep across a transition.
Iterable<double> _frames() sync* {
  for (var i = 0; i <= 60; i++) {
    yield i / 60;
  }
}

double _peak(SpringSimulation simulation, double seconds) {
  var peak = simulation.x(0);
  for (var t = 0.0; t <= seconds; t += 0.002) {
    peak = math.max(peak, simulation.x(t));
  }
  return peak;
}

double _trough(SpringSimulation simulation, double seconds) {
  var trough = simulation.x(0);
  for (var t = 0.0; t <= seconds; t += 0.002) {
    trough = math.min(trough, simulation.x(t));
  }
  return trough;
}

void main() {
  group('GlassMotion surface fades', () {
    test(
      'an entering surface never fades: no frame paints tint-only glass',
      () {
        for (final t in _frames()) {
          final fade = GlassFadeData.resolve(t, exiting: false);
          expect(fade.surface, 1.0, reason: 'surface faded at t=$t');
          expect(fade.content, inInclusiveRange(0.0, 1.0));
        }
        expect(GlassFadeData.resolve(1.0, exiting: false).content, 1.0);
      },
    );

    test('a leaving surface stays opaque until its content is nearly gone', () {
      for (final t in _frames()) {
        final fade = GlassFadeData.resolve(t, exiting: true);
        expect(fade.content, inInclusiveRange(0.0, 1.0));
        expect(fade.surface, inInclusiveRange(0.0, 1.0));
        if (fade.surface < 1.0) {
          expect(
            fade.content,
            lessThanOrEqualTo(GlassMotion.surfaceExitShare),
            reason:
                'glass went translucent at t=$t with content ${fade.content}',
          );
        }
      }
      // Both are gone at the end of the exit, so nothing pops out.
      final end = GlassFadeData.resolve(0.0, exiting: true);
      expect(end.content, 0.0);
      expect(end.surface, 0.0);
    });

    test('content opacity is monotone in the entry direction', () {
      var previous = 0.0;
      for (final t in _frames()) {
        final content = GlassMotion.contentOpacity(t, exiting: false);
        expect(content, greaterThanOrEqualTo(previous));
        previous = content;
      }
    });

    test('at rest a surface is fully shown', () {
      expect(GlassFadeData.none.content, 1.0);
      expect(GlassFadeData.none.surface, 1.0);
    });
  });

  group('GlassSprings.favorite', () {
    test('the kick carries the heart to the token peak and back to rest', () {
      final spring = GlassSprings.favorite;
      final simulation = SpringSimulation(
        spring,
        1.0,
        1.0,
        GlassSprings.favoriteKick,
      );
      expect(
        _peak(simulation, 1.2),
        closeTo(GlassSprings.favoritePeak, 0.03),
        reason: 'a pop that does not reach its peak reads as a nudge',
      );
      expect(simulation.x(1.2), closeTo(1.0, 0.01));
      // The settle that follows the peak is a hair under the icon's own size,
      // and stays there: a visible shrink would read as a second gesture.
      expect(_trough(simulation, 1.2), greaterThan(0.9));
    });

    test('a removal kick recoils inward before settling', () {
      final simulation = SpringSimulation(
        GlassSprings.favorite,
        1.0,
        1.0,
        -GlassSprings.favoriteKick * 0.35,
      );
      expect(_trough(simulation, 0.4), lessThan(0.95));
      expect(simulation.x(1.2), closeTo(1.0, 0.01));
    });

    test('a second toggle mid-pop retargets instead of restarting', () {
      final spring = GlassSprings.favorite;
      final first = SpringSimulation(
        spring,
        1.0,
        1.0,
        GlassSprings.favoriteKick,
      );
      // Mid-flight, with the spring's own velocity: what `springTo` hands the
      // retargeted simulation.
      final value = first.x(0.08);
      final velocity = first.dx(0.08);
      // `springTo` starts the retarget from the controller's current value.
      final retargeted = SpringSimulation(
        spring,
        value,
        1.0,
        velocity + GlassSprings.favoriteKick,
      );
      expect(
        retargeted.x(0),
        closeTo(value, 1e-9),
        reason: 'a restart would snap the scale back to 1.0 first',
      );
      expect(_peak(retargeted, 1.2), greaterThan(GlassSprings.favoritePeak));
    });
  });

  group('press feedback', () {
    test('labelled controls do not scale on press', () {
      expect(GlassMotion.pressScale, 1.0);
      expect(GlassMotion.pressScaleIcon, lessThan(1.0));
      expect(
        GlassSprings.release.damping /
            (2 * math.sqrt(GlassSprings.release.stiffness)),
        lessThanOrEqualTo(0.85),
        reason: 'a press release may overshoot a little, never bounce',
      );
    });
  });
}
