import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The framework this repo pins; the accessibility fixes below need it.
const String requiredFlutterVersion = '3.50.3';

/// Fails with the reason when this run is not on a Flutter that carries the
/// framework fix for the OverlayPortal graft (flutter/flutter#193372, 3.50.3),
/// because the commits below then fail one by one for the same reason.
///
/// A stale `.dart_tool/package_config.json` is enough to run this suite against
/// the previous SDK, so the version is checked instead of assumed. An
/// unreadable version (no FLUTTER_ROOT) is not treated as a failure.
void requireFrameworkWithAccessibilityFix() {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null) return;
  final manifest = File('$root/bin/cache/flutter.version.json');
  if (!manifest.existsSync()) return;
  final Object? decoded = jsonDecode(manifest.readAsStringSync());
  if (decoded case {'frameworkVersion': final String raw}) {
    final parts = raw.split('.').map(int.tryParse).toList();
    if (parts.length < 2 || parts.any((part) => part == null)) return;
    final atLeast =
        parts[0]! > 3 ||
        (parts[0] == 3 && (parts.length > 1 ? parts[1]! > 50 : false)) ||
        (parts[0] == 3 &&
            parts.length > 1 &&
            parts[1] == 50 &&
            (parts.length > 2 ? parts[2]! >= 3 : false));
    if (!atLeast) {
      fail(
        'This suite requires Flutter $requiredFlutterVersion or newer: the pinned framework fix '
        'for the OverlayPortal semantics graft (flutter/flutter#193372) landed '
        'there. This run used $raw from $root, so every commit below would fail '
        'for that one reason. Run flutter pub get and flutter test with a '
        '3.50.3 SDK on PATH.',
      );
    }
  }
}
