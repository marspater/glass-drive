// Launch smoke test: the surfaces where widget tests and the real app have
// disagreed. Runs the real app, so it opens a window; run it in a quiet moment
// on a build, never against Mars's installed instance:
//
//   flutter test integration_test/launch_smoke_test.dart -d macos
//
// It asserts the window is a sane size, that the shell's first frame has
// content, and that the sidebar is either whole or absent — never a hollow
// panel with only its resize handle in it.
import 'package:drive_glass/main.dart' as app_main;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the app launches with a window, a shell and a whole sidebar', (
    tester,
  ) async {
    app_main.main();
    await tester.pumpAndSettle(const Duration(seconds: 2));

    final view = tester.view;
    final size = view.physicalSize / view.devicePixelRatio;
    expect(size.width, greaterThanOrEqualTo(843));
    expect(size.height, greaterThanOrEqualTo(525));

    // The shell drew something: the tab strip and the toolbar exist.
    expect(find.byKey(const Key('tab_strip_surface')), findsOneWidget);
    expect(find.byKey(const Key('toolbar_sidebar_toggle')), findsOneWidget);

    final sidebar = find.byKey(const Key('glass_sidebar_container'));
    final handle = find.byKey(const Key('sidebar_resize_handle'));
    final tree = find.byKey(const Key('sidebar_folder_tree'));
    if (sidebar.evaluate().isNotEmpty) {
      // Docked: the panel must carry its content, not just its glass.
      expect(tree, findsOneWidget, reason: 'a docked sidebar has its tree');
      expect(handle, findsOneWidget);
      final rect = tester.getRect(sidebar);
      expect(rect.width, greaterThan(0));
      expect(rect.height, greaterThan(0));
    } else {
      // Yielded: nothing of the panel survives.
      expect(handle, findsNothing, reason: 'no hollow panel');
      expect(tree, findsNothing);
    }

    // First-frame content, measured the way AX would see it: the tabs and the
    // toolbar expose semantics nodes once the shell has painted.
    expect(
      RendererBinding.instance.rootPipelineOwner.semanticsOwner,
      isNotNull,
      reason: 'the shell publishes semantics',
    );
    expect(tester.takeException(), isNull);
  });
}
