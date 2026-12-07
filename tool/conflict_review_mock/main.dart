import 'package:drive_glass/core/platform/platform_factory.dart';
import 'package:drive_glass/ui/pan_smoother.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';

/// `flutter run --profile -d macos -t tool/conflict_review_mock/main.dart`
/// Quit the installed app first: only one build may own the backend.
void main() {
  SmoothPanBinding.ensureInitialized();
  runApp(
    ConflictReviewMockApp(router: createMockRouter(createHostPlatformBridge())),
  );
}
