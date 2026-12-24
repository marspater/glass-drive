import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/subfolder_card.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';

import 'fakes.dart';

/// Download progress ticks must reach the HUD only: no grid card rebuilds and
/// no menu re-sends. The full app is pumped, with no controller-wide wrapper.
void main() {
  const videoId = 'vid_root_4k';
  late int setMenus;
  late int cardBuilds;

  /// Pumps the app, selects [videoId] and starts its download (50%), counting
  /// card rebuilds from the start on.
  Future<(FakeDriveLibraryService, GalleryController)> startDownload(
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    setMenus = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.menu,
      (call) async {
        if (call.method == 'Menu.setMenus') setMenus++;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.menu,
        null,
      ),
    );
    final lib = FakeDriveLibraryService();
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
    await tester.pumpAndSettle();
    final controller = tester
        .widget<DriveGlassShell>(find.byType(DriveGlassShell))
        .controller;

    await tester.tap(find.byKey(const Key('video_card_$videoId')));
    await tester.pumpAndSettle();
    expect(controller.selectedVideo?.id, videoId);

    // The start changes the transfer rows and shows the HUD (chrome and
    // hudVisible notify) but neither the grid's inputs nor the menu key.
    setMenus = 0;
    cardBuilds = 0;
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget is VideoGridCard || e.widget is SubfolderMosaicCard) {
        cardBuilds++;
      }
    };
    await controller.startDownload(controller.selectedVideo!);
    await tester.pumpAndSettle();
    expect(find.text('50%'), findsOneWidget);
    expect(setMenus, 0);
    return (lib, controller);
  }

  /// 20 ticks from 51% to 70%.
  Future<void> tick(WidgetTester tester, FakeDriveLibraryService lib) async {
    final size = lib.currentDownloads.single.totalBytes;
    for (var pct = 51; pct <= 70; pct++) {
      lib.emitDownloadProgress(videoId, size * pct ~/ 100);
      await tester.pump();
    }
    await tester.pump(TaskCentre.progressCoalesce);
    expect(find.text('70%'), findsOneWidget, reason: 'the ticks landed');
  }

  tearDown(() => debugOnRebuildDirtyWidget = null);

  testWidgets('download progress ticks rebuild no grid card', (tester) async {
    try {
      final (lib, _) = await startDownload(tester);
      await tick(tester, lib);
      expect(cardBuilds, 0);

      // Positive control: a selection change does rebuild cards.
      await tester.tap(find.byKey(const Key('video_card_vid_root_portrait')));
      await tester.pump();
      expect(cardBuilds, greaterThan(0));
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    await tester.pumpAndSettle();
  });

  testWidgets(
    'menus are re-sent when a selection ends, not on ticks or moves',
    (tester) async {
      final GalleryController controller;
      try {
        final FakeDriveLibraryService lib;
        (lib, controller) = await startDownload(tester);
        await tick(tester, lib);
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      expect(setMenus, 0);

      await tester.tap(find.byKey(const Key('video_card_vid_root_portrait')));
      await tester.pumpAndSettle();
      expect(controller.selectedVideo?.id, 'vid_root_portrait');
      // Another file, same enabled items: nothing to send.
      expect(setMenus, 0);

      controller.clearSelection();
      await tester.pumpAndSettle();
      expect(setMenus, 1);
    },
  );
}
