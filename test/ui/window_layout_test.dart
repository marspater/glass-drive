import 'dart:async';

import 'package:drive_glass/core/platform/glass_tokens.dart';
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
        expect(find.byType(GlassSidebar), findsOneWidget);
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
