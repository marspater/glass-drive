// Launch smoke test: the surfaces where widget tests and the real app have
// disagreed. Runs the real app, so it opens a window; run it in a quiet moment
// on a build, never against Mars's installed instance:
//
//   tool/launch-smoke.sh
//
// It asserts the window is at the size the frame code derives, that the shell
// has real content, and that the sidebar is either whole or absent — never a
// hollow panel with only its resize handle in it. A launch that never applied
// a frame, or that painted an empty shell, fails here.
import 'package:drive_glass/main.dart' as app_main;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  Duration timeout = const Duration(seconds: 20),
  Duration step = const Duration(milliseconds: 500),
}) async {
  final maxSteps = timeout.inMilliseconds ~/ step.inMilliseconds;
  for (var waited = 0; waited < maxSteps && !condition(); waited++) {
    await tester.pump(step);
  }
  if (!condition()) {
    fail('Timed out after $timeout waiting for: $reason');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the app launches with a window, a shell and a whole sidebar', (
    tester,
  ) async {
    // main() installs the app's logging error handler; the test binding needs
    // its own back, or a failed expectation is reported as an assert and the
    // run hangs.
    final testOnError = FlutterError.onError;
    app_main.main();
    FlutterError.onError = testOnError;
    // The live app never settles (pointer lamp, polling, the mount watcher),
    // so pumpAndSettle would hang: pump until the shell is up, then a beat
    // more for the window frame and the first layout.
    final strip = find.byKey(const Key('tab_strip_surface'));
    await pumpUntil(
      tester,
      () => strip.evaluate().isNotEmpty,
      reason: 'tab_strip_surface to mount',
    );
    await tester.pump(const Duration(seconds: 1));

    final view = tester.view;
    final size = view.physicalSize / view.devicePixelRatio;
    // The derived default is a 1400x840 floor. The nib's 843x533 is exactly
    // what a launch with no frame applied looks like, so the floor sits well
    // above it.
    expect(
      size.width,
      greaterThanOrEqualTo(1200),
      reason: 'the window received its derived frame, not the nib size',
    );
    expect(
      size.height,
      greaterThanOrEqualTo(700),
      reason: 'the window received its derived frame, not the nib size',
    );

    // Disposed at the end of the body: a tear-down runs after the binding's
    // end-of-test check for live handles.
    final semantics = tester.ensureSemantics();

    // The shell drew: the strip and the toolbar, not a bare canvas.
    expect(find.byKey(const Key('tab_strip_surface')), findsOneWidget);
    expect(find.byKey(const Key('tab_strip_drag_region')), findsOneWidget);
    expect(find.byKey(const Key('toolbar_sidebar_toggle')), findsOneWidget);

    // The strip names the tab it shows, which is the node AX reads out.
    expect(
      find.bySemanticsLabel(RegExp(r'^Tab \d+ of \d+: .+')),
      findsWidgets,
      reason: 'the strip publishes a named button per tab',
    );

    final sidebar = find.byKey(const Key('glass_sidebar_container'));
    final handle = find.byKey(const Key('sidebar_resize_handle'));
    final tree = find.byKey(const Key('sidebar_folder_tree'));
    if (sidebar.evaluate().isNotEmpty) {
      // Docked: the panel must carry its content, not just its glass.
      expect(tree, findsOneWidget, reason: 'a docked sidebar has its tree');
      expect(handle, findsOneWidget);
      expect(
        find.byKey(const Key('scope_allVideos')),
        findsOneWidget,
        reason: 'the docked sidebar shows its labelled rows',
      );
      expect(
        find.byKey(const Key('sidebar_storage_meter')),
        findsOneWidget,
        reason: 'the docked sidebar carries its footer',
      );
      final rect = tester.getRect(sidebar);
      expect(rect.width, greaterThan(0));
      expect(rect.height, greaterThan(0));
    } else {
      // Yielded: nothing of the panel survives.
      expect(handle, findsNothing, reason: 'no hollow panel');
      expect(tree, findsNothing);
    }

    // Content or an explicit empty state: a launch that paints neither is the
    // blank-shell regression.
    final cards = find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> &&
          (key.value.startsWith('video_card_') ||
              key.value.startsWith('subfolder_card_'));
    });
    final emptyState = find.byKey(const Key('empty_gallery_state'));
    // A cold index takes a few seconds to hand the grid its first rows, so
    // the grid gets time; a shell that never fills still fails.
    await pumpUntil(
      tester,
      () => cards.evaluate().isNotEmpty || emptyState.evaluate().isNotEmpty,
      timeout: const Duration(seconds: 15),
      reason: 'gallery cards or empty_gallery_state to appear',
    );
    expect(
      cards.evaluate().isNotEmpty || emptyState.evaluate().isNotEmpty,
      isTrue,
      reason: 'the grid shows its cards or says why it is empty',
    );

    expect(
      RendererBinding.instance.rootPipelineOwner.semanticsOwner,
      isNotNull,
      reason: 'the shell publishes semantics',
    );
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });
}
