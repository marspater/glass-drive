import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/preview_panel.dart';
import 'package:drive_glass/ui/widgets/tab_strip.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// An Open With lookup that never answers, like a stalled mount.
class _HangingOpenWithBridge extends FakeHostPlatformBridge {
  int openWithLookups = 0;

  @override
  Future<List<OpenWithApp>> getOpenWithApps(String filePath) {
    openWithLookups++;
    return Completer<List<OpenWithApp>>().future;
  }
}

/// A pill's fill from its [ShapeDecoration]: the flat colour, or for a lit
/// [GlassPill] the middle, unlit stop of its gradient.
Color pillFill(Decoration decoration) {
  final shape = decoration as ShapeDecoration;
  return shape.color ?? (shape.gradient! as LinearGradient).colors[1];
}

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late GalleryController c;

  Future<void> pumpShell(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
    FakeHostPlatformBridge? bridge,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    lib = FakeDriveLibraryService();
    host = bridge ?? FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () =>
          (ops: FakeFileOps(), uploads: FakeUploads(), drive: FakeShareDrive()),
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    unawaited(c.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        // Bare, as DriveGlassApp mounts it: an outer rebuild on every
        // controller change would hide parts that fail to listen.
        home: DriveGlassShell(controller: c, hostBridge: host),
      ),
    );
    await tester.pumpAndSettle();
  }

  final card = find.byKey(const Key('video_card_vid_root_4k'));
  final grid = find.byKey(const Key('gallery_scroll_view'));
  final panel = find.byKey(const Key('file_details_panel'));
  final empty = find.byKey(const Key('file_details_empty'));
  double gridWidth(WidgetTester tester) => tester.getSize(grid).width;

  group('details panel never reflows the grid on selection', () {
    testWidgets(
      'details panel stays closed on startup and new tabs until invoked',
      (tester) async {
        await pumpShell(tester);
        expect(panel, findsNothing);
        expect(empty, findsNothing);

        c.newTab();
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        expect(empty, findsNothing);

        c.showDetails();
        await tester.pumpAndSettle();
        expect(empty, findsOneWidget);
      },
    );

    testWidgets('wide window docks the panel, empty with no selection', (
      tester,
    ) async {
      await pumpShell(tester);
      c.showDetails();
      await tester.pumpAndSettle();
      expect(empty, findsOneWidget);
      final before = gridWidth(tester);
      final cardWidth = tester.getSize(card).width;

      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(c.selectedIds, contains('vid_root_4k'));
      expect(panel, findsOneWidget);
      expect(empty, findsNothing);
      expect(gridWidth(tester), before);
      expect(tester.getSize(card).width, cardWidth);

      c.clearSelection();
      await tester.pumpAndSettle();
      expect(empty, findsOneWidget);
      expect(gridWidth(tester), before);
      expect(tester.getSize(card).width, cardWidth);
    });

    testWidgets('narrow window floats the panel only for a selection', (
      tester,
    ) async {
      await pumpShell(tester, size: const Size(1100, 800));
      c.showDetails();
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      final before = gridWidth(tester);

      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(empty, findsNothing);
      expect(gridWidth(tester), before);

      c.clearSelection();
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(gridWidth(tester), before);
    });

    testWidgets('toggling the preview panel re-lays out the grid', (
      tester,
    ) async {
      await pumpShell(tester);
      c.showDetails();
      await tester.pumpAndSettle();
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      final docked = gridWidth(tester);

      c.togglePreviewPanel();
      await tester.pumpAndSettle();
      expect(c.previewPanelOpen, isTrue);
      expect(panel, findsNothing);
      // No stale details gutter is left between the grid and the preview.
      expect(
        tester.getTopRight(grid).dx,
        closeTo(tester.getTopLeft(find.byType(PreviewPanel)).dx, 1),
      );

      c.togglePreviewPanel();
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(gridWidth(tester), docked);
    });
  });

  testWidgets('a context menu does not wait for the Open With lookup', (
    tester,
  ) async {
    final bridge = _HangingOpenWithBridge();
    await pumpShell(tester, bridge: bridge);

    await tester.tap(card, buttons: kSecondaryMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(bridge.contextMenuCalls, hasLength(1));
    expect(bridge.contextMenuCalls.single.openWithApps, isEmpty);
    expect(bridge.openWithLookups, 1);
  });

  group('tab strip', () {
    Future<void> pumpTwoTabs(WidgetTester tester) async {
      await pumpShell(tester);
      c.newTab();
      await tester.pumpAndSettle();
      c.selectTab(0);
      await tester.pumpAndSettle();
      expect(c.tabs, hasLength(2));
      expect(c.activeTabIndex, 0);
    }

    Finder pill(int i) => find.byKey(Key('tab_item_${c.tabs[i].id}'));
    Finder pillBody(int i) => find
        .descendant(
          of: pill(i),
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.decoration is ShapeDecoration,
          ),
        )
        .first;

    testWidgets('a press activates an inactive tab even if the mouse moves', (
      tester,
    ) async {
      await pumpTwoTabs(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(pill(1)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(c.activeTabIndex, 1);
      await gesture.moveBy(const Offset(8, 2));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(c.activeTabIndex, 1);
    });

    testWidgets('a press on an inactive tab close button does not switch', (
      tester,
    ) async {
      await pumpTwoTabs(tester);
      final secondId = c.tabs[1].id;
      final firstId = c.tabs[0].id;
      // The close button of an inactive tab shows on hover.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(pill(1)));
      addTearDown(mouse.removePointer);
      await tester.pumpAndSettle();
      final close = find.byKey(Key('tab_close_$secondId'));
      expect(close, findsOneWidget);

      await mouse.moveTo(tester.getCenter(close));
      await tester.pump();
      await mouse.down(tester.getCenter(close));
      await tester.pump();
      expect(c.activeTabIndex, 0);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(c.tabs.map((t) => t.id), <String>[firstId]);
      expect(c.activeTab.id, firstId);
    });

    testWidgets('an inactive pill is fainter than the control surface', (
      tester,
    ) async {
      await pumpTwoTabs(tester);
      final palette = DriveGlassPalette.of(tester.element(pill(1)));
      final color = pillFill(tester.widget<Container>(pillBody(1)).decoration!);
      expect(color.a, lessThan(palette.controlSurface.a));
    });

    testWidgets('every tab has one width; hover and close never resize it', (
      tester,
    ) async {
      await pumpTwoTabs(tester);
      final width = tester.getSize(pillBody(0)).width;
      expect(width, tester.getSize(pillBody(1)).width);
      expect(width, greaterThanOrEqualTo(GlassControl.tabMinWidth));
      expect(width, lessThanOrEqualTo(GlassControl.tabMaxWidth));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: tester.getCenter(pillBody(1)));
      await tester.pump(); // no animation to settle: the size is final at once
      expect(find.byKey(Key('tab_close_${c.tabs[1].id}')), findsOneWidget);
      expect(tester.getSize(pillBody(1)).width, width);
    });
  });

  testWidgets('disabled Back/Forward stay fainter than the control surface', (
    tester,
  ) async {
    await pumpShell(tester);
    expect(c.canGoBack, isFalse);
    expect(c.canGoForward, isFalse);
    for (final key in const <Key>[
      Key('toolbar_back_button'),
      Key('toolbar_forward_button'),
    ]) {
      final button = find.byKey(key);
      final palette = DriveGlassPalette.of(tester.element(button));
      final boxFinder = find
          .descendant(of: button, matching: find.byType(AnimatedContainer))
          .first;
      final box = tester.widget<AnimatedContainer>(boxFinder);
      // The pill's fill as composited: its own alpha times any dimming
      // between the button and the body.
      final dims = find.descendant(
        of: button,
        matching: find.ancestor(of: boxFinder, matching: find.byType(Opacity)),
      );
      final opacity = dims
          .evaluate()
          .map((e) => (e.widget as Opacity).opacity)
          .fold(1.0, (a, b) => a * b);
      final color = pillFill(box.decoration!);
      expect(
        color.a * opacity,
        lessThan(palette.controlSurface.a),
        reason: '$key',
      );
    }
  });

  testWidgets(
    'selecting a visible tab in an overflowing strip keeps scroll stationary',
    (tester) async {
      await pumpShell(tester);
      for (var i = 0; i < 13; i++) {
        c.newTab();
      }
      await tester.pumpAndSettle();

      final scrollableFinder = find.descendant(
        of: find.byType(TabStrip),
        matching: find.byType(Scrollable),
      );
      final scrollable = tester.state<ScrollableState>(scrollableFinder);
      final initialOffset = scrollable.position.pixels;
      expect(initialOffset, greaterThan(0));

      // Select a tab that is already fully visible near the right edge.
      final visibleIndex = c.tabs.length - 2;
      c.selectTab(visibleIndex);
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, equals(initialOffset));
    },
  );

  testWidgets(
    'narrow window with sidebar and preview panel open does not overflow',
    (tester) async {
      tester.view.physicalSize = const Size(640, 480);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await pumpShell(tester);
      c.togglePreviewPanel();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'generic folder artwork toggle renders on-theme folder art live',
    (tester) async {
      await pumpShell(tester);
      final folders = c.subfolders;
      expect(folders, isNotEmpty);
      final firstId = folders.first.id;
      expect(find.byKey(Key('folder_generic_art_$firstId')), findsNothing);

      c.setUseGenericFolderArt(true);
      await tester.pumpAndSettle();
      expect(find.byKey(Key('folder_generic_art_$firstId')), findsOneWidget);

      c.setUseGenericFolderArt(false);
      await tester.pumpAndSettle();
      expect(find.byKey(Key('folder_generic_art_$firstId')), findsNothing);
    },
  );

  testWidgets('FileListView adapts columns on narrow widths without overflow', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(520, 600));
    c.toggleViewMode();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('SearchPopover appears directly underneath the search bar', (
    tester,
  ) async {
    await pumpShell(tester);
    final searchField = find.byKey(const Key('toolbar_search_field'));
    await tester.tap(searchField);
    await tester.pumpAndSettle();

    final popover = find.byKey(const Key('search_popover_surface'));
    expect(popover, findsOneWidget);

    final searchRect = tester.getRect(searchField);
    final popoverRect = tester.getRect(popover);
    // Popover left edge aligns near the search bar's left edge (not pinned to far right corner).
    expect((popoverRect.left - searchRect.left).abs(), lessThan(48));
    expect(popoverRect.top, greaterThanOrEqualTo(searchRect.bottom - 2));
  });
}
