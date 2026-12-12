import 'dart:async';

import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/glass_sidebar.dart';
import 'package:drive_glass/ui/widgets/preview_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// How the shell arranges itself as the window shrinks. Assertions are on
/// layout states — docked or floating, column count, widths — never pixels.
void main() {
  late GalleryController controller;
  late TaskCentre centre;
  late FakeDriveLibraryService library;
  late FakeHostPlatformBridge host;

  Future<void> pumpShell(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    library = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    controller = GalleryController(
      libraryService: library,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    addTearDown(() async {
      controller.dispose();
      centre.dispose();
      await library.dispose();
      await host.dispose();
    });
    unawaited(controller.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: DriveGlassShell(controller: controller, hostBridge: host),
      ),
    );
    await tester.pumpAndSettle();
    controller.togglePreviewPanel();
    await tester.pumpAndSettle();
  }

  double gridWidth(WidgetTester tester) =>
      tester.getSize(find.byType(CustomScrollView).first).width;

  double searchFieldWidth(WidgetTester tester) =>
      tester.getSize(find.byKey(const Key('toolbar_search_field'))).width;

  for (final size in <Size>[const Size(843, 525), const Size(960, 648)]) {
    testWidgets(
      '${size.width.toInt()}x${size.height.toInt()}: the preview floats and '
      'the grid keeps its column',
      (tester) async {
        await pumpShell(tester, size);

        expect(find.byType(PreviewPanel), findsOneWidget);
        expect(
          find.byKey(const Key('preview_panel_overlay')),
          findsOneWidget,
          reason:
              'below ${GlassWindow.panelDockMinWidth} the preview must not '
              'take a column from the grid',
        );
        // The sidebar yields to the preview at this width, so the grid keeps
        // the whole window (asserted below on its own).
        expect(find.byType(GlassSidebar), findsNothing);
        // A docked preview used to leave ~290 pt here: under one card.
        expect(
          gridWidth(tester),
          greaterThanOrEqualTo(controller.cardMinWidth + GlassSpace.lgPlus * 2),
        );
        expect(controller.gridCrossAxisCount, greaterThanOrEqualTo(1));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('1440x900: the preview docks and the grid keeps both columns', (
    tester,
  ) async {
    await pumpShell(tester, const Size(1440, 900));

    expect(find.byType(PreviewPanel), findsOneWidget);
    expect(
      find.byKey(const Key('preview_panel_overlay')),
      findsNothing,
      reason: 'above ${GlassWindow.panelDockMinWidth} the preview docks',
    );
    expect(controller.gridCrossAxisCount, greaterThanOrEqualTo(2));
    expect(tester.takeException(), isNull);
  });

  for (final size in <Size>[
    const Size(843, 525),
    const Size(960, 648),
    const Size(1440, 900),
  ]) {
    testWidgets(
      '${size.width.toInt()}x${size.height.toInt()}: the search field stays '
      'usable',
      (tester) async {
        await pumpShell(tester, size);

        expect(find.byKey(const Key('toolbar_search_field')), findsOneWidget);
        expect(
          searchFieldWidth(tester),
          greaterThanOrEqualTo(GlassWindow.searchFieldMinWidth),
          reason: 'a narrower field truncates every query',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  group('sidebar auto-collapse', () {
    for (final size in <Size>[const Size(843, 525), const Size(960, 648)]) {
      testWidgets(
        '${size.width.toInt()}x${size.height.toInt()}: the sidebar yields to '
        'the preview, and comes back when it closes',
        (tester) async {
          await pumpShell(tester, size);

          expect(
            controller.sidebarCollapsed,
            isTrue,
            reason:
                'below ${GlassWindow.sidebarAutoCollapseWidth} with the '
                'preview open the sidebar yields',
          );
          // The toggle stays, so the sidebar is one click away.
          expect(
            find.byKey(const Key('toolbar_sidebar_toggle')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('sidebar_settings_button')),
            findsNothing,
          );

          controller.togglePreviewPanel();
          await tester.pumpAndSettle();
          expect(
            controller.sidebarCollapsed,
            isFalse,
            reason: 'closing the preview restores the sidebar',
          );
          expect(
            find.byKey(const Key('sidebar_settings_button')),
            findsOneWidget,
          );
        },
      );
    }

    testWidgets('above the threshold both panels keep their place', (
      tester,
    ) async {
      await pumpShell(tester, const Size(1440, 900));
      expect(controller.sidebarCollapsed, isFalse);
      expect(find.byKey(const Key('sidebar_settings_button')), findsOneWidget);
    });

    testWidgets('a manual collapse survives a resize', (tester) async {
      await pumpShell(tester, const Size(1440, 900));
      controller.toggleSidebarCollapsed();
      await tester.pumpAndSettle();
      expect(controller.sidebarCollapsed, isTrue);

      tester.view.physicalSize = const Size(843, 525);
      await tester.pumpAndSettle();
      expect(controller.sidebarCollapsed, isTrue);

      tester.view.physicalSize = const Size(1440, 900);
      await tester.pumpAndSettle();
      expect(
        controller.sidebarCollapsed,
        isTrue,
        reason: 'a manual choice is not undone by a resize',
      );
    });

    testWidgets('the auto-collapse does not overwrite the stored preference', (
      tester,
    ) async {
      await pumpShell(tester, const Size(843, 525));
      expect(controller.sidebarCollapsed, isTrue);
      // Widening restores what the user last chose, not what the rule did.
      tester.view.physicalSize = const Size(1440, 900);
      await tester.pumpAndSettle();
      expect(controller.sidebarCollapsed, isFalse);
    });
  });

  group('at launch width, 843x918', () {
    testWidgets('with the preview closed the sidebar is whole', (tester) async {
      // pumpShell opens the preview; closing it must give the whole panel back.
      await pumpShell(tester, const Size(843, 918));
      controller.togglePreviewPanel();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('glass_sidebar_container')), findsOneWidget);
      expect(find.byKey(const Key('sidebar_folder_tree')), findsOneWidget);
      expect(find.byKey(const Key('sidebar_storage_meter')), findsOneWidget);
      expect(controller.sidebarCollapsed, isFalse);
    });

    testWidgets('with the preview open the panel is gone, not hollow', (
      tester,
    ) async {
      await pumpShell(tester, const Size(843, 918));

      // Nothing of the panel may survive the yield: a glass shell with only a
      // resize handle in it is the bug this pins.
      expect(find.byKey(const Key('glass_sidebar_container')), findsNothing);
      expect(find.byKey(const Key('sidebar_resize_handle')), findsNothing);
      expect(find.byKey(const Key('sidebar_folder_tree')), findsNothing);
      expect(find.byKey(const Key('preview_panel_overlay')), findsOneWidget);
    });
  });

  testWidgets('the minimum window fits without overflowing', (tester) async {
    await pumpShell(tester, const Size(843, 525));
    await tester.enterText(
      find.byKey(const Key('toolbar_search_field')),
      'alpine',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
