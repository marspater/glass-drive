import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/glass_tokens.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/floating_hud.dart';
import 'package:drive_glass/ui/widgets/main_pane_header.dart';
import 'package:drive_glass/ui/widgets/preview_panel.dart';
import 'package:drive_glass/ui/widgets/rubber_band.dart';
import 'package:drive_glass/ui/widgets/tab_strip.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';
import 'shell_harness.dart';

/// Shell behaviour the 2026-12-24 UI audit found broken; the numbers are its
/// finding numbers.
void main() {
  testWidgets('14: selecting a file rebuilds only the cards that change', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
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
      ),
    );
    await tester.pumpAndSettle();
    final c = tester
        .widget<DriveGlassShell>(find.byType(DriveGlassShell))
        .controller;
    c.setRecursive(true);
    await tester.pumpAndSettle();
    expect(find.byType(VideoGridCard).evaluate().length, greaterThan(3));
    c.selectItem('vid_root_4k');
    await tester.pumpAndSettle();

    final rebuilt = <String>{};
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case final VideoGridCard card) rebuilt.add(card.video.id);
    };
    try {
      c.selectItem('vid_root_portrait');
      await tester.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    expect(rebuilt, <String>{'vid_root_4k', 'vid_root_portrait'});
  });

  testWidgets('20: in list view the arrows step folder rows, then files', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    final c = rig.c;
    c.setViewMode(GalleryViewMode.list);
    await tester.pumpAndSettle();
    final folders = c.subfolders;
    expect(folders, isNotEmpty);
    c.selectItem(folders.first.id);
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(c.selection.focus, c.videos.first.id);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(c.selection.focus, folders.last.id);
  });

  testWidgets('21: a slow folder shows its own name at once', (tester) async {
    final rig = await pumpGalleryShell(tester);
    final gate = rig.lib.queryGate = Completer<void>();
    rig.c.navigateToFolder('folder_trips');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final headers = tester.widgetList<MainPaneHeader>(
      find.byType(MainPaneHeader),
    );
    expect(headers.last.title, 'Trips');
    expect(headers.last.itemCount, isNull);
    gate.complete();
    rig.lib.queryGate = null;
    await tester.pumpAndSettle();
  });

  testWidgets('8: an empty filtered view blames the filters and clears them', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.navigateToFolder('folder_kyoto');
    await tester.pumpAndSettle();
    rig.c.setModifiedFilter(HeaderModifiedFilter.today);
    await tester.pumpAndSettle();
    expect(find.text('No files match these filters'), findsOneWidget);

    await tester.tap(find.byKey(const Key('empty_clear_filters_button')));
    await tester.pumpAndSettle();
    expect(rig.c.browser.hasFilters, isFalse);
    expect(rig.c.videos, isNotEmpty);
  });

  testWidgets('8: a folder that fails to load keeps its name and retries', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    final gate = rig.lib.queryGate = Completer<void>();
    rig.c.navigateToFolder('folder_trips');
    gate.completeError(StateError('raw database text'));
    await tester.pumpAndSettle();
    expect(find.textContaining('raw database text'), findsNothing);
    expect(
      tester.widget<MainPaneHeader>(find.byType(MainPaneHeader)).title,
      'Trips',
    );

    rig.lib.queryGate = null;
    await tester.tap(find.byKey(const Key('load_error_retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('load_error_retry')), findsNothing);
    expect(rig.c.videos, isNotEmpty);
  });

  testWidgets('24: a sync failure reads plainly, the raw text on request', (
    tester,
  ) async {
    const raw = 'dial tcp: lookup www.example.com';
    final rig = await pumpGalleryShell(tester);
    rig.lib.emitSyncStatus(
      const SyncStatus(
        phase: SyncPhase.error,
        error: raw,
        errorKind: SyncErrorKind.networkOffline,
      ),
    );
    await tester.pumpAndSettle();
    final banner = find.byKey(const Key('sync_recovery_banner'));
    final shown = find.descendant(of: banner, matching: find.text(raw));
    expect(banner, findsOneWidget);
    expect(shown, findsNothing);
    await tester.tap(find.byKey(const Key('recovery_details_button')));
    await tester.pumpAndSettle();
    expect(shown, findsOneWidget);
  });

  testWidgets('25: a half-typed tag survives the panel floating', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.selectItem('vid_root_4k');
    rig.c.togglePreviewPanel();
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byKey(const Key('preview_tag_input')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, 'half');
    tester.view.physicalSize = const Size(1000, 900);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('preview_panel_overlay')), findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, 'half');
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field).controller.text, 'half');
    expect(tester.takeException(), isNull);
  });

  for (final width in <double>[1440, 1000]) {
    testWidgets('25: the preview animates out at $width pt', (tester) async {
      final rig = await pumpGalleryShell(tester, size: Size(width, 900));
      rig.c.togglePreviewPanel();
      await tester.pumpAndSettle();
      rig.c.togglePreviewPanel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(PreviewPanel), findsOneWidget);
      // Reversed mid-flight, it comes back rather than doubling up.
      rig.c.togglePreviewPanel();
      await tester.pumpAndSettle();
      expect(find.byType(PreviewPanel), findsOneWidget);
      rig.c.togglePreviewPanel();
      await tester.pumpAndSettle();
      expect(find.byType(PreviewPanel), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('26: rating a file does not move the stars', (tester) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.selectItem('vid_root_4k');
    rig.c.togglePreviewPanel();
    await tester.pumpAndSettle();
    final star = find.byKey(const Key('preview_rating_star_3'));
    await tester.ensureVisible(star);
    await tester.pumpAndSettle();
    final before = tester.getTopLeft(star);
    await tester.tap(star);
    await tester.pumpAndSettle();
    expect(rig.c.selectedVideo?.rating, 3);
    expect(tester.getTopLeft(star), before);
  });

  testWidgets('27: the target shows while files hover, not after', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    final overlay = find.byKey(const Key('drop_target_overlay'));
    rig.host.hoveringFiles.value = 2;
    await tester.pumpAndSettle();
    expect(overlay, findsOneWidget);
    expect(find.textContaining('Drop to add 2 files to'), findsOneWidget);
    rig.host.hoveringFiles.value = 0;
    await tester.pumpAndSettle();
    expect(overlay, findsNothing);
  });

  testWidgets('a held right-click on an item opens only its own menu', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    final titles = <String>[];
    Future<void> hold(Offset at) async {
      rig.host.contextMenuCalls.clear();
      final press = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      // Past the delay after which every waiting tap handler reports a press.
      await tester.pump(kPressTimeout * 2);
      await press.up();
      await tester.pumpAndSettle();
      titles
        ..clear()
        ..addAll(rig.host.contextMenuCalls.single.items.map((e) => e.title));
    }

    for (final mode in GalleryViewMode.values) {
      rig.c.setViewMode(mode);
      await tester.pumpAndSettle();
      final items = find.byType(RubberBandItem);
      expect(items, findsWidgets);
      for (final item in <Finder>[items.first, items.last]) {
        await hold(tester.getCenter(item));
        expect(titles, isNot(contains('Paste Files')), reason: '$mode');
      }
      final pane = tester.getRect(find.byKey(const Key('gallery_scroll_view')));
      await hold(pane.bottomRight - const Offset(4, 4));
      expect(titles, contains('Paste Files'));
    }
  });

  testWidgets('11: Download on a selected card takes the whole selection', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.setRecursive(true);
    await tester.pumpAndSettle();
    rig.c.selectItem('vid_root_4k');
    rig.c.selectItem('vid_root_portrait', toggle: true);
    await tester.pumpAndSettle();
    VideoGridCard card(String id) => tester.widget<VideoGridCard>(
      find.byWidgetPredicate((w) => w is VideoGridCard && w.video.id == id),
    );
    card('vid_root_4k').onDownload();
    await tester.pump();
    expect(find.textContaining('Downloading 2 files'), findsOneWidget);
    card('vid_trips_main').onDownload();
    await tester.pump();
    expect(
      find.textContaining('"${card('vid_trips_main').video.name}"'),
      findsWidgets,
    );
  });

  testWidgets('19: toasts clear the activity card', (tester) async {
    final rig = await pumpGalleryShell(tester, size: const Size(843, 700));
    rig.lib.emitSyncStatus(
      const SyncStatus(running: true, phase: SyncPhase.listing),
    );
    await rig.c.startDownload(rig.c.videos.first);
    rig.c.showToast('A toast');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    final card = tester.getRect(find.byKey(const Key('floating_hud_surface')));
    final toast = tester.getRect(find.text('A toast'));
    expect(find.byType(FloatingHud), findsOneWidget);
    expect(toast.bottom, lessThanOrEqualTo(card.top));
  });

  testWidgets('1: full screen gives the traffic-light gap back to the tabs', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.toggleSidebarCollapsed();
    await tester.pumpAndSettle();
    final strip = find.byType(TabStrip);
    expect(tester.getTopLeft(strip).dx, greaterThan(80));
    await rig.host.toggleWindowFullScreen();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(strip).dx, GlassSpace.mdPlus);
  });
}
