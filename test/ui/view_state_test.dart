import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/glass_tokens.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/main_pane_header.dart';
import 'package:drive_glass/ui/widgets/subfolder_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

/// Scroll restoration, skeletons, display density and saved view options.
void main() {
  /// Enough root files to scroll at 1440x900.
  final manyVideos = <DriveFile>[
    ...FakeDriveLibraryService.sampleVideos,
    for (var i = 0; i < 60; i++)
      DriveFile(
        id: 'vid_clip_$i',
        name: 'Clip $i.mp4',
        parentId: 'root',
        relPath: 'Clip $i.mp4',
        inMyDrive: true,
        mimeType: 'video/mp4',
        size: 1000000,
        modifiedTime: '2026-11-01T00:00:00Z',
        durationMs: 10000,
        width: 1920,
        height: 1080,
        thumbStatus: 'ok',
        lastOpened: 0,
      ),
  ];

  Future<GalleryController> pumpApp(
    WidgetTester tester,
    FakeDriveLibraryService lib, {
    bool settle = true,
  }) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final host = FakeHostPlatformBridge();
    addTearDown(() async {
      await lib.dispose();
      await host.dispose();
    });
    await tester.pumpWidget(
      DriveGlassApp(
        libraryService: lib,
        hostBridge: host,
        mountController: FakeMountController(),
        themeMode: ThemeMode.dark,
      ),
    );
    if (settle) await tester.pumpAndSettle();
    return tester
        .widget<DriveGlassShell>(find.byType(DriveGlassShell))
        .controller;
  }

  ScrollPosition gridPosition(WidgetTester tester) => tester
      .state<ScrollableState>(
        find.descendant(
          of: find.byKey(const Key('gallery_scroll_view')),
          matching: find.byType(Scrollable),
        ),
      )
      .position;

  final skeleton = find.byKey(const Key('gallery_skeleton'));

  testWidgets('scroll offset comes back after opening a folder and going '
      'back through the breadcrumb', (tester) async {
    final lib = FakeDriveLibraryService(videos: manyVideos);
    final controller = await pumpApp(tester, lib);

    await tester.drag(
      find.byKey(const Key('gallery_scroll_view')),
      const Offset(0, -900),
    );
    await tester.pumpAndSettle();
    final saved = gridPosition(tester).pixels;
    expect(saved, greaterThan(300));

    controller.navigateToFolder('folder_trips');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('video_card_vid_trips_main')), findsOneWidget);
    expect(gridPosition(tester).pixels, 0);

    await tester.tap(
      find.descendant(
        of: find.byType(MainPaneHeader),
        matching: find.text('My Drive'),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.query.folderId, isEmpty);
    expect(gridPosition(tester).pixels, saved);
  });

  testWidgets(
    'a folder last scrolled in the other view mode opens at the top',
    (tester) async {
      final lib = FakeDriveLibraryService(videos: manyVideos);
      final controller = await pumpApp(tester, lib);
      await tester.drag(
        find.byKey(const Key('gallery_scroll_view')),
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
      expect(gridPosition(tester).pixels, greaterThan(300));

      controller.navigateToFolder('folder_trips');
      await tester.pumpAndSettle();
      controller.setViewMode(GalleryViewMode.list);
      await tester.pumpAndSettle();
      controller.goBack();
      await tester.pumpAndSettle();
      expect(gridPosition(tester).pixels, 0);
    },
  );

  testWidgets('icons to list keeps the top video with enlarged text', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final lib = FakeDriveLibraryService(videos: manyVideos);
    final controller = await pumpApp(tester, lib);
    final viewportTop = tester
        .getTopLeft(find.byKey(const Key('gallery_scroll_view')))
        .dy;

    // Put a row well down the grid at the top of the viewport.
    final id = controller.videos[controller.browser.gridCrossAxisCount * 7].id;
    final card = find.byKey(Key('video_card_$id'));
    await tester.scrollUntilVisible(
      card,
      300,
      scrollable: find.descendant(
        of: find.byKey(const Key('gallery_scroll_view')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    final position = gridPosition(tester);
    position.jumpTo(position.pixels + tester.getTopLeft(card).dy - viewportTop);
    await tester.pumpAndSettle();

    controller.setViewMode(GalleryViewMode.list);
    await tester.pumpAndSettle();
    final row = find.byKey(Key('list_row_$id'));
    expect(row, findsOneWidget);
    expect(
      tester.getTopLeft(row).dy,
      closeTo(viewportTop, tester.getSize(row).height),
    );
  });

  testWidgets('a resized grid saves where the resize left it', (tester) async {
    final lib = FakeDriveLibraryService(videos: manyVideos);
    final controller = await pumpApp(tester, lib);
    await tester.drag(
      find.byKey(const Key('gallery_scroll_view')),
      const Offset(0, -900),
    );
    await tester.pumpAndSettle();
    final scrolled = gridPosition(tester).pixels;
    final key = controller.browser.viewKey;

    controller.browser.setCardMinWidth(BrowserState.minCardWidth);
    await tester.pumpAndSettle();
    final resized = gridPosition(tester).pixels;
    expect(resized, isNot(closeTo(scrolled, 1)));

    controller.selectWorkspaceSection(WorkspaceSection.analytics);
    await tester.pumpAndSettle();
    expect(controller.browser.scrollOffsets[key], resized);
  });

  testWidgets('a search does not overwrite the folder offset', (tester) async {
    final lib = FakeDriveLibraryService(videos: manyVideos);
    final controller = await pumpApp(tester, lib);
    await tester.drag(
      find.byKey(const Key('gallery_scroll_view')),
      const Offset(0, -900),
    );
    await tester.pumpAndSettle();
    final saved = gridPosition(tester).pixels;
    final key = controller.browser.viewKey;

    controller.setSearchQueryImmediate('Clip');
    await tester.pumpAndSettle();
    gridPosition(tester).jumpTo(0);
    await tester.pumpAndSettle();
    expect(controller.browser.scrollOffsets[key], saved);
  });

  testWidgets('skeleton shows while the first and a new view query are held', (
    tester,
  ) async {
    final lib = FakeDriveLibraryService()..queryGate = Completer<void>();
    final controller = await pumpApp(tester, lib, settle: false);
    await tester.pump();
    expect(skeleton, findsOneWidget);

    lib.queryGate!.complete();
    await tester.pumpAndSettle();
    expect(skeleton, findsNothing);
    expect(find.byKey(const Key('video_card_vid_root_4k')), findsOneWidget);

    // A requery of the same view keeps its results up.
    lib.queryGate = Completer<void>();
    controller.setSort(VideoSort.nameAsc);
    await tester.pump();
    expect(skeleton, findsNothing);
    lib.queryGate!.complete();
    await tester.pumpAndSettle();

    // A new view shows skeletons, not the previous view's cards.
    lib.queryGate = Completer<void>();
    controller.navigateToFolder('folder_trips');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(skeleton, findsOneWidget);
    expect(find.byKey(const Key('video_card_vid_root_4k')), findsNothing);

    lib.queryGate!.complete();
    await tester.pumpAndSettle();
    expect(skeleton, findsNothing);
    expect(find.byKey(const Key('video_card_vid_trips_main')), findsOneWidget);
  });

  testWidgets('density changes card meta height and list row height', (
    tester,
  ) async {
    final lib = FakeDriveLibraryService();
    final controller = await pumpApp(tester, lib);
    final card = find.byKey(const Key('video_card_vid_root_4k'));

    double metaHeight() {
      final size = tester.getSize(card);
      return size.height - size.width * 9 / 16;
    }

    expect(metaHeight(), closeTo(GlassDensity.comfortable.metaHeight, 0.5));
    controller.setDensity(GlassDensity.compact);
    await tester.pumpAndSettle();
    expect(metaHeight(), closeTo(GlassDensity.compact.metaHeight, 0.5));

    // Compact with the folder path line (search) still fits.
    controller.setSearchQueryImmediate('Shinkansen');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    controller.clearSearchImmediately();
    await tester.pumpAndSettle();

    controller.setViewMode(GalleryViewMode.list);
    await tester.pumpAndSettle();
    final row = find.byKey(const Key('list_row_vid_root_4k'));
    expect(tester.getSize(row).height, GlassDensity.compact.listRowHeight);
    controller.setDensity(GlassDensity.comfortable);
    await tester.pumpAndSettle();
    expect(tester.getSize(row).height, GlassDensity.comfortable.listRowHeight);
  });

  testWidgets('density sizes folder cards and the folder grid gap', (
    tester,
  ) async {
    final lib = FakeDriveLibraryService();
    final controller = await pumpApp(tester, lib);
    final cards = find.byKey(const Key('subfolder_card_folder_trips'));
    expect(cards, findsOneWidget);
    final others = find.byWidgetPredicate(
      (w) =>
          w is SubfolderMosaicCard &&
          w.key != const Key('subfolder_card_folder_trips'),
    );

    double meta() {
      final size = tester.getSize(cards);
      return size.height - size.width * 9 / 16;
    }

    double gap() {
      final first = tester.getRect(cards);
      final next = tester.getRect(others.first);
      return next.left - first.right;
    }

    for (final d in GlassDensity.values.reversed) {
      controller.setDensity(d);
      await tester.pumpAndSettle();
      // Label row plus the density's inset, above and below.
      expect(meta(), closeTo(22 + 2 * d.metaInset, 0.5));
      // The name row's own padding follows the density too, so the label
      // fits the height the grid reserves for it.
      final rowPad = tester
          .widgetList<Padding>(
            find.ancestor(
              of: find.byIcon(Icons.folder_rounded).first,
              matching: find.byType(Padding),
            ),
          )
          .map((w) => w.padding)
          .whereType<EdgeInsets>()
          .firstWhere((e) => e.left == GlassSpace.md);
      expect(rowPad.vertical / 2, d.metaInset);
      if (others.evaluate().isNotEmpty) {
        expect(gap(), closeTo(d.gridSpacing, 0.5));
      }
    }
  });

  testWidgets('view options are restored at launch and saved on change', (
    tester,
  ) async {
    final lib = FakeDriveLibraryService()
      ..viewPrefs = <String, Object?>{
        'density': 'compact',
        'cardMinWidth': 300.0,
        'viewMode': 'list',
      };
    final controller = await pumpApp(tester, lib);
    expect(controller.density.value, GlassDensity.compact);
    expect(controller.cardMinWidth, 300.0);
    expect(controller.viewMode, GalleryViewMode.list);
    expect(
      tester.getSize(find.byKey(const Key('list_row_vid_root_4k'))).height,
      GlassDensity.compact.listRowHeight,
    );

    controller.setViewMode(GalleryViewMode.grid);
    controller.browser.setCardMinWidth(BrowserState.minCardWidth);
    await tester.pump(const Duration(seconds: 1));
    expect(lib.viewPrefs, <String, Object?>{
      'density': 'compact',
      'cardMinWidth': BrowserState.minCardWidth,
      'viewMode': 'grid',
    });

    // The settings sheet's segmented control applies at once.
    controller.openSettings();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings_tab_transfersAndSync')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const Key('settings_density_comfortable')),
    );
    await tester.tap(find.byKey(const Key('settings_density_comfortable')));
    await tester.pump(const Duration(seconds: 1));
    expect(controller.density.value, GlassDensity.comfortable);
    expect(lib.viewPrefs['density'], 'comfortable');
  });
  // H-1: the old grid's dispose must not write its offset under the new view.
  testWidgets('H-1 new folder view keeps no inherited scroll offset', (
    tester,
  ) async {
    final lib = FakeDriveLibraryService(videos: manyVideos);
    final controller = await pumpApp(tester, lib);
    await tester.drag(
      find.byKey(const Key('gallery_scroll_view')),
      const Offset(0, -900),
    );
    await tester.pumpAndSettle();
    final saved = gridPosition(tester).pixels;
    expect(saved, greaterThan(0));
    controller.navigateToFolder('folder_trips');
    await tester.pumpAndSettle();
    final folderKey = controller.browser.viewKey;
    expect(controller.browser.scrollOffsets[folderKey] ?? 0, 0);
  });

  // H-2: the search field should follow the query when navigation clears it.
  testWidgets('H-2 search field clears when navigation clears the query', (
    tester,
  ) async {
    final lib = FakeDriveLibraryService(videos: manyVideos);
    final controller = await pumpApp(tester, lib);
    controller.navigateToFolder('folder_trips');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Clip');
    await tester.pumpAndSettle(const Duration(seconds: 1));
    controller.goBack();
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.controller?.text, controller.query.searchQuery);
  });
}
