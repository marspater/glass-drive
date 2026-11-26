import 'package:material_ui/material_ui.dart';

import 'ui/drive_glass_app.dart';

export 'ui/drive_glass_app.dart' show DriveGlassApp, configureDriveGlassImageCache;

/// Preserves symbol compatibility with Flutter's generated smoke test file.
typedef MyApp = DriveGlassApp;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  configureDriveGlassImageCache();
  runApp(const DriveGlassApp());
}
