import 'dart:async';

import 'package:drive_glass/core/platform/liquid_glass.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';

/// Enables Flutter leak tracking across all tests in `test/`.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // Eagerly initialize process-lifetime static ValueNotifiers before any test
  // phase starts so leak_tracker does not attribute them to the first test
  // that happens to touch LiquidGlass.
  LiquidGlass.ready;
  LiquidGlass.playButtonReady;

  LeakTesting.enable();
  LeakTesting.settings = LeakTesting.settings.withIgnored(
    notDisposed: <String, int?>{
      // Flutter's global PaintingBinding.instance.imageCache retains handles
      // and live image entries across widget tests.
      'ImageStreamCompleterHandle': null,
      '_LiveImage': null,
      '_CachedImage': null,
    },
  );
  await testMain();
}
