import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';

import 'core/logging/app_logger.dart';
import 'core/platform/glass_tokens.dart';
import 'core/platform/liquid_glass.dart';
import 'core/perf/perf_marks.dart';
import 'ui/drive_glass_app.dart';
import 'ui/pan_smoother.dart';

export 'ui/drive_glass_app.dart'
    show DriveGlassApp, configureDriveGlassImageCache;

/// Preserves symbol compatibility with Flutter's generated smoke test file.
typedef MyApp = DriveGlassApp;

/// Restrained visible fallback widget used in release builds when a subtree
/// fails to build.
Widget buildReleaseErrorWidget(FlutterErrorDetails details) =>
    const _ReleaseErrorFallback();

class _ReleaseErrorFallback extends StatelessWidget {
  const _ReleaseErrorFallback();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0x14FF3B30),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0x38FF3B30)),
      ),
      child: const Padding(
        padding: EdgeInsets.all(6),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Icon(
            Icons.warning_amber_rounded,
            size: GlassControl.iconLarge,
            color: Color(0xCCFF3B30),
            textDirection: TextDirection.ltr,
          ),
        ),
      ),
    );
  }
}

void main() {
  runZonedGuarded<void>(
    () {
      SmoothPanBinding.ensureInitialized();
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
        // A widget that fails to build renders a restrained fallback instead
        // of collapsing silently; FlutterError.onError above has already
        // logged it.
        ErrorWidget.builder = buildReleaseErrorWidget;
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
