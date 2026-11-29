import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';

import 'core/logging/app_logger.dart';
import 'core/platform/liquid_glass.dart';
import 'core/perf/perf_marks.dart';
import 'ui/drive_glass_app.dart';

export 'ui/drive_glass_app.dart'
    show DriveGlassApp, configureDriveGlassImageCache;

/// Preserves symbol compatibility with Flutter's generated smoke test file.
typedef MyApp = DriveGlassApp;

void main() {
  runZonedGuarded<void>(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      AppLogger.instance.initialize();
      PerfMarks.mark('main');

      FlutterError.onError = (FlutterErrorDetails details) {
        AppLogger.instance.error(
          'FlutterError',
          details.exceptionAsString(),
          details.exception,
          details.stack,
        );
        FlutterError.presentError(details);
      };

      PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
        AppLogger.instance.error(
          'PlatformDispatcher',
          'Uncaught platform error',
          error,
          stack,
        );
        return true;
      };

      if (kReleaseMode) {
        // A widget that fails to build leaves a gap instead of a grey slab;
        // FlutterError.onError above has already logged it.
        ErrorWidget.builder = (_) => const SizedBox.shrink();
      }

      configureDriveGlassImageCache();
      unawaited(LiquidGlass.load());
      runApp(const DriveGlassApp());
    },
    (Object error, StackTrace stack) {
      AppLogger.instance.error('Zone', 'Uncaught zoned error', error, stack);
    },
  );
}
