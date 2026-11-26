// Synthetic scroll/navigation benchmark. Run in profile mode via
// tool/perf/run_benchmark.sh (flutter drive --profile -d macos ...).
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/ui/fakes.dart';
import 'support/benchmark_script.dart';
import 'support/synthetic_library.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('synthetic gallery benchmark', (tester) async {
    final lib = buildSyntheticLibrary();
    final thumbs = await tester.runAsync(
      () => ensureSyntheticThumbs(lib.videos),
    );
    final library = FakeDriveLibraryService(
      videos: lib.videos,
      folders: lib.folders,
      thumbsDirPath: thumbs!,
    );
    final mount = FakeMountController();
    addTearDown(library.dispose);

    binding.reportData = await runGalleryBenchmark(
      tester,
      binding,
      name: 'synthetic',
      // Real host bridge: under a test binding it renders the BackdropFilter
      // fallback glass (closer to the app than the fakes' flat DecoratedBox).
      app: DriveGlassApp(
        libraryService: library,
        hostBridge: MacosHostBridge(),
        mountController: mount,
        themeMode: ThemeMode.dark,
      ),
      searchTerm: 'sunset',
      openFolderId: (_) => kLargeFolderId,
    );
  });
}
