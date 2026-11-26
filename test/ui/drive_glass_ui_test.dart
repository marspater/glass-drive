import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_sidebar.dart';

import 'fakes.dart';

void main() {
  Future<void> setDesktopViewport(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Future<({
    FakeDriveLibraryService library,
    FakeHostPlatformBridge host,
    FakeMountController mount,
  })> pumpDriveGlass(
    WidgetTester tester, {
    FakeDriveLibraryService? library,
    FakeHostPlatformBridge? host,
    FakeMountController? mount,
    ThemeMode themeMode = ThemeMode.dark,
  }) async {
    await setDesktopViewport(tester);
    final lib = library ?? FakeDriveLibraryService();
    final bridge = host ?? FakeHostPlatformBridge();
    final mountCtrl = mount ?? FakeMountController();

    addTearDown(() async {
      await lib.dispose();
      await bridge.dispose();
    });

    await tester.pumpWidget(
      DriveGlassApp(
        libraryService: lib,
        hostBridge: bridge,
        mountController: mountCtrl,
        themeMode: themeMode,
      ),
    );
    await tester.pumpAndSettle();
    return (library: lib, host: bridge, mount: mountCtrl);
  }

  group('Drive Glass UI — Core Chrome, Image Cache & Hybrid Liquid Glass', () {
    testWidgets(
      'configures bounded image cache and strictly restricts GlassSurface to structural chrome',
      (tester) async {
        final env = await pumpDriveGlass(tester);

        // Verify memory-bounded image cache tuning.
        final cache = PaintingBinding.instance.imageCache;
        expect(cache.maximumSize, 600);
        expect(cache.maximumSizeBytes, 180 << 20);

        // Verify 44px traffic-light safe top padding in sidebar and custom prism emblem.
        final spacer = tester.widget<SizedBox>(
          find.byKey(const Key('sidebar_traffic_light_spacer')),
        );
        expect(spacer.height, GlassSidebar.trafficLightTopClearance);
        expect(spacer.height, greaterThanOrEqualTo(44.0));
        expect(find.byKey(const Key('sidebar_prism_emblem')), findsOneWidget);
        expect(
          find.byKey(const Key('content_top_scroll_scrim')),
          findsOneWidget,
        );

        // Verify Hybrid Liquid Glass Rule: ONLY structural chrome mounts
        // buildGlassSurface (1 sidebar + 1 toolbar when HUD/Settings closed),
        // NEVER per-card AppKitViews!
        expect(find.byKey(const Key('glass_surface_sidebar')), findsOneWidget);
        expect(find.byKey(const Key('glass_surface_toolbar')), findsOneWidget);
        expect(find.byKey(const Key('glass_surface_hud')), findsNothing);
        expect(find.byKey(const Key('glass_surface_popover')), findsNothing);

        env.host.clearRecordedGlassBuilds();
        env.host.emitAccentColor(0xFFBF5AF2); // trigger dynamic accent update
        await tester.pumpAndSettle();

        expect(
          env.host.builtGlassVariants.toSet(),
          equals(<GlassVariant>{GlassVariant.sidebar, GlassVariant.toolbar}),
        );
        expect(find.byKey(const Key('glass_surface_sidebar')), findsOneWidget);
        expect(find.byKey(const Key('glass_surface_toolbar')), findsOneWidget);

        // Verify dynamic macOS accent color updated the palette.
        final context = tester.element(find.byType(GlassSidebar));
        expect(DriveGlassPalette.of(context).accent, const Color(0xFFBF5AF2));
      },
    );

    testWidgets(
      'mounts full native macOS PlatformMenuBar menus cleanly',
      (tester) async {
        await pumpDriveGlass(tester);
        final menuBar = tester.widget<PlatformMenuBar>(
          find.byType(PlatformMenuBar),
        );
        final labels = menuBar.menus.map((m) => m.label).toList();
        expect(
          labels,
          containsAll(<String>['Drive Glass', 'File', 'View', 'Library', 'Window']),
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('renders Light and Dark themes cleanly', (tester) async {
      await pumpDriveGlass(tester, themeMode: ThemeMode.light);
      final lightContext = tester.element(find.byType(GlassSidebar));
      expect(DriveGlassPalette.of(lightContext).brightness, Brightness.light);
      expect(find.text('Drive Glass'), findsOneWidget);
    });

    testWidgets(
      'renders cleanly without overflow at minimum macOS window size (960x640)',
      (tester) async {
        tester.view.physicalSize = const Size(960, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final lib = FakeDriveLibraryService();
        final bridge = FakeHostPlatformBridge();
        final mount = FakeMountController();
        addTearDown(() async {
          await lib.dispose();
          await bridge.dispose();
        });

        await tester.pumpWidget(
          DriveGlassApp(
            libraryService: lib,
            hostBridge: bridge,
            mountController: mount,
            themeMode: ThemeMode.dark,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('toolbar_size_slider')), findsOneWidget);
        expect(find.byKey(const Key('video_card_vid_root_4k')), findsOneWidget);

        // Open Settings at 960x640 to confirm zero layout overflow.
        await tester.tap(find.byKey(const Key('sidebar_settings_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_sheet_surface')), findsOneWidget);
      },
    );
  });

  group('Sidebar, Scopes, Folder Tree & Breadcrumbs', () {
    testWidgets(
      'displays live counts, expands collapsible folder tree, and navigates via folders and breadcrumbs',
      (tester) async {
        await pumpDriveGlass(tester);

        // Smart scopes visible with live counts.
        expect(find.byKey(const Key('scope_myDrive')), findsOneWidget);
        expect(find.byKey(const Key('scope_allVideos')), findsOneWidget);
        expect(find.byKey(const Key('scope_recentlyWatched')), findsOneWidget);
        expect(find.byKey(const Key('scope_sharedWebOnly')), findsOneWidget);

        // Root subfolder mosaic cards + root videos rendered.
        expect(find.byKey(const Key('subfolder_card_folder_trips')),
            findsOneWidget);
        expect(find.byKey(const Key('video_card_vid_root_4k')), findsOneWidget);
        expect(find.byKey(const Key('video_card_vid_root_portrait')),
            findsOneWidget);

        // Resolution, portrait indicator, and duration pills visible.
        expect(find.text('4K'), findsOneWidget);
        expect(find.text('1080p ▯'), findsOneWidget);
        expect(find.text('3:05'), findsOneWidget);
        expect(find.text('0:42'), findsOneWidget);

        // Expand 'Trips' folder in sidebar tree -> reveals nested 'Kyoto 2026'.
        expect(find.byKey(const Key('folder_row_folder_kyoto')), findsNothing);
        await tester.tap(find.byKey(const Key('folder_expand_folder_trips')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('folder_row_folder_kyoto')), findsOneWidget);

        // Click 'Kyoto 2026' in sidebar -> navigates and updates breadcrumbs.
        await tester.tap(find.byKey(const Key('folder_row_folder_kyoto')));
        await tester.pumpAndSettle();

        expect(find.text('Arashiyama Bamboo Grove.mov'), findsOneWidget);
        final breadcrumbs = find.byKey(const Key('toolbar_breadcrumbs'));
        expect(
          find.descendant(of: breadcrumbs, matching: find.text('My Drive')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: breadcrumbs, matching: find.text('Trips')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: breadcrumbs, matching: find.text('Kyoto 2026')),
          findsOneWidget,
        );

        // Click 'Trips' breadcrumb to navigate up.
        await tester.tap(
          find.descendant(of: breadcrumbs, matching: find.text('Trips')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Shinkansen Arrival.mp4'), findsOneWidget);
      },
    );
  });

  group('Top Toolbar — Search, Recursive Toggle, 10 Sorts, Size Slider & Sync',
      () {
    testWidgets(
      'supports debounced search, Esc clear, Include Subfolders, all 10 sorts, slider, and Sync',
      (tester) async {
        final env = await pumpDriveGlass(tester);

        // Include Subfolders toggle queries recursive=true.
        await tester.tap(find.byKey(const Key('toolbar_recursive_toggle')));
        await tester.pumpAndSettle();
        expect(env.library.recordedQueries.last.recursive, isTrue);
        expect(find.text('Arashiyama Bamboo Grove.mov'), findsOneWidget);

        // Sort menu exposes all 10 VideoSort options.
        await tester.tap(find.byKey(const Key('toolbar_sort_button')));
        await tester.pumpAndSettle();
        for (final sortOption in VideoSort.values) {
          expect(find.text(sortOption.label), findsWidgets);
        }
        await tester.tap(find.text(VideoSort.durationDesc.label).last);
        await tester.pumpAndSettle();
        expect(
          env.library.recordedQueries.last.sort,
          VideoSort.durationDesc,
        );

        // Thumbnail size slider adjusts smoothly between 160 and 360.
        final sliderFinder = find.byKey(const Key('toolbar_size_slider'));
        final slider = tester.widget<Slider>(sliderFinder);
        expect(slider.min, 160.0);
        expect(slider.max, 360.0);
        await tester.drag(sliderFinder, const Offset(30, 0));
        await tester.pumpAndSettle();

        // Debounced search query + Esc clear.
        await tester.tap(find.byKey(const Key('toolbar_search_field')));
        await tester.enterText(
          find.byKey(const Key('toolbar_search_field')),
          'Bamboo',
        );
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pumpAndSettle();
        expect(env.library.recordedQueries.last.searchQuery, 'Bamboo');
        expect(find.text('Arashiyama Bamboo Grove.mov'), findsOneWidget);
        expect(find.text('Alpine Sunrise 4K.mov'), findsNothing);

        // Press Esc to clear search immediately.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(env.library.recordedQueries.last.searchQuery, isEmpty);

        // Incremental Sync button starts sync and displays progress HUD.
        await tester.tap(find.byKey(const Key('toolbar_sync_button')));
        await tester.pump();
        expect(env.library.startSyncCalls, 1);
        expect(find.byKey(const Key('floating_hud_surface')), findsOneWidget);
        expect(find.text('Fetching 2 new thumbnails…'), findsOneWidget);

        // Complete sync -> HUD shows done message.
        env.library.emitSyncStatus(
          const SyncStatus(
            running: false,
            phase: SyncPhase.done,
            message: 'Up to date — 6 videos indexed',
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Up to date — 6 videos indexed'), findsOneWidget);
      },
    );
  });

  group('Playback, Context Menu, Quick Look & Keyboard Ergonomics', () {
    testWidgets(
      'clicking My Drive video ensures mounted, opens in IINA, and marks opened; clicking Shared opens Web URL',
      (tester) async {
        final env = await pumpDriveGlass(tester);

        // Click My Drive video card.
        await tester.tap(find.byKey(const Key('video_card_vid_root_4k')));
        await tester.pumpAndSettle();

        expect(env.mount.ensureMountedCalls, 1);
        expect(
          env.host.openedInIinaPaths,
          <String>['/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov'],
        );
        expect(env.library.markedOpenedIds, <String>['vid_root_4k']);

        // Switch to Shared (Web Only) scope and click shared video.
        await tester.tap(find.byKey(const Key('scope_sharedWebOnly')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('video_card_vid_shared_web')),
            findsOneWidget);

        await tester.tap(find.byKey(const Key('video_card_vid_shared_web')));
        await tester.pumpAndSettle();

        expect(
          env.host.openedUrls,
          <String>['https://drive.google.com/file/d/vid_shared_web/view'],
        );
      },
    );

    testWidgets(
      'right-click context menu triggers Download, Quick Look, Reveal, Copy Path, and Drive Web',
      (tester) async {
        final env = await pumpDriveGlass(tester);
        final cardFinder = find.byKey(const Key('video_card_vid_root_4k'));

        // Right-click -> Fast Download to ~/Downloads
        await tester.tap(cardFinder, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(find.text('Play in IINA'), findsOneWidget);
        expect(find.text('Fast Download to ~/Downloads'), findsOneWidget);
        expect(find.text('Quick Look'), findsOneWidget);
        expect(find.text('Reveal in Finder'), findsOneWidget);
        expect(find.text('Copy Path'), findsOneWidget);
        expect(find.text('Open in Google Drive Web'), findsOneWidget);

        await tester.tap(find.text('Fast Download to ~/Downloads'));
        await tester.pump();
        expect(env.library.startedDownloadVideoIds, <String>['vid_root_4k']);
        expect(find.byKey(const Key('floating_hud_surface')), findsOneWidget);
        expect(find.textContaining('42.0 MB/s'), findsOneWidget);
        expect(find.textContaining('ETA 18s'), findsOneWidget);

        // Cancel active download from HUD pill.
        await tester.tap(
          find.byKey(const Key('hud_cancel_download_vid_root_4k')),
        );
        await tester.pumpAndSettle();
        expect(env.library.cancelledDownloadIds, <String>['vid_root_4k']);

        // Right-click -> Reveal in Finder
        await tester.tap(cardFinder, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Reveal in Finder'));
        await tester.pumpAndSettle();
        expect(
          env.host.revealedPaths,
          <String>['/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov'],
        );

        // Right-click -> Copy Path
        await tester.tap(cardFinder, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy Path'));
        await tester.pumpAndSettle();
        expect(
          env.host.copiedTexts,
          <String>['/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov'],
        );
      },
    );

    testWidgets(
      'keyboard shortcuts navigate selection, play on Enter, Quick Look on Space, and fall back to Inspector when offline/shared',
      (tester) async {
        final env = await pumpDriveGlass(tester);

        // ArrowRight selects first video, ArrowRight selects second video.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(
          env.host.quickLookPaths,
          <String>['/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov'],
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(
          env.host.openedInIinaPaths,
          <String>['/Users/marspater/RcloneDrive/Vertical Espresso Pour.mp4'],
        );

        // ⌘4 switches to Shared (Web Only), ArrowRight selects shared video,
        // Space opens fallback metadata inspector sheet instead of native QL.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit4);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('video_inspector_sheet')), findsOneWidget);
        expect(find.text('Video Inspector'), findsOneWidget);
        expect(
          find.text('Shared (Web Only) — streams via Google Drive Web.'),
          findsOneWidget,
        );

        // Esc closes inspector.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('video_inspector_sheet')), findsNothing);
      },
    );
  });

  group('Settings Popover — Mount, VFS Cache, Clear Confirmation & MOUNT_HOST',
      () {
    testWidgets(
      'opens via ⌘, shows Permanent Thumbnail Store vs 24h VFS Cache, safely clears VFS cache, remounts, and updates MOUNT_HOST',
      (tester) async {
        final env = await pumpDriveGlass(tester);

        // Open Settings via ⌘,
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('settings_sheet_surface')), findsOneWidget);
        expect(
          find.byKey(const Key('settings_storage_comparison_bar')),
          findsOneWidget,
        );
        expect(find.text('Permanent Thumbnail Store'), findsOneWidget);
        expect(find.text('VFS Streaming Cache'), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('settings_thumb_store_size')))
              .data,
          '148 MB',
        );
        expect(
          tester
              .widget<Text>(find.byKey(const Key('settings_vfs_cache_size')))
              .data,
          '512 MB',
        );
        expect(find.text('Policy: 24h sliding'), findsOneWidget);

        // Restart / Remount button calls MountController.startOrRestartMount
        // and displays tactile completion feedback.
        await tester.tap(find.byKey(const Key('settings_remount_button')));
        await tester.pumpAndSettle();
        expect(env.mount.startOrRestartCalls, 1);
        expect(find.text('Remounted'), findsOneWidget);

        // Clear Streaming Cache requires explicit confirmation before deleting.
        await tester.tap(find.byKey(const Key('settings_clear_vfs_button')));
        await tester.pumpAndSettle();
        expect(env.mount.clearVfsCalls, 0);
        expect(
          find.textContaining('Permanent thumbnails are untouched'),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('settings_confirm_clear_vfs_button')),
        );
        await tester.pumpAndSettle();
        expect(env.mount.clearVfsCalls, 1);
        expect(find.text('Cache Cleared'), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('settings_vfs_cache_size')))
              .data,
          '0 B',
        );
        // Permanent thumbnail store remains untouched.
        expect(
          tester
              .widget<Text>(find.byKey(const Key('settings_thumb_store_size')))
              .data,
          '148 MB',
        );

        // Update MOUNT_HOST validates and submits cleanly with completion state.
        final hostField = find.byKey(const Key('settings_mount_host_field'));
        final saveHostBtn = find.byKey(const Key('settings_save_host_button'));
        await tester.ensureVisible(hostField);
        await tester.pumpAndSettle();
        await tester.enterText(hostField, 'drive-glass.localhost');
        await tester.ensureVisible(saveHostBtn);
        await tester.pumpAndSettle();
        await tester.tap(saveHostBtn);
        await tester.pumpAndSettle();
        expect(env.mount.updatedHosts, <String>['drive-glass.localhost']);
        expect(find.text('Saved'), findsOneWidget);

        // Esc closes Settings popover.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_sheet_surface')), findsNothing);
      },
    );
  });

  group('Visual Polish — Window Drag, Watched Dot, Auto-Dismiss HUD & Empty States',
      () {
    testWidgets(
      'triggers native window drag from sidebar header and toolbar empty regions',
      (tester) async {
        final env = await pumpDriveGlass(tester);

        await tester.drag(
          find.byKey(const Key('sidebar_drag_region')),
          const Offset(24, 8),
        );
        await tester.pump();
        expect(env.host.windowDragCalls, greaterThanOrEqualTo(1));

        final afterSidebarDrag = env.host.windowDragCalls;
        await tester.drag(
          find.byKey(const Key('toolbar_drag_region')),
          const Offset(24, 6),
        );
        await tester.pump();
        expect(env.host.windowDragCalls, greaterThan(afterSidebarDrag));
      },
    );

    testWidgets(
      'displays watched dot only for opened videos and frosted subfolder video count pill',
      (tester) async {
        await pumpDriveGlass(tester);

        // vid_root_4k has lastOpened > 0; vid_root_portrait has lastOpened == 0.
        expect(
          find.byKey(const Key('video_watched_dot_vid_root_4k')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('video_watched_dot_vid_root_portrait')),
          findsNothing,
        );

        // Subfolder mosaic cards show frosted video count pills.
        expect(find.text('2 videos'), findsOneWidget);
        expect(find.text('1 video'), findsOneWidget);
      },
    );

    testWidgets(
      'auto-dismisses completed sync HUD after 4s while keeping sync errors pinned until dismissed',
      (tester) async {
        final env = await pumpDriveGlass(tester);

        await tester.tap(find.byKey(const Key('toolbar_sync_button')));
        await tester.pump();
        expect(find.byKey(const Key('floating_hud_surface')), findsOneWidget);

        // Complete sync -> HUD visible immediately, then auto-dismisses after 4s.
        env.library.emitSyncStatus(
          const SyncStatus(
            running: false,
            phase: SyncPhase.done,
            message: 'Up to date — 6 videos indexed',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Up to date — 6 videos indexed'), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('floating_hud_surface')), findsNothing);

        // Sync error stays pinned even after 5 seconds until manually dismissed.
        env.library.emitSyncStatus(
          const SyncStatus(
            running: false,
            phase: SyncPhase.error,
            error: 'Network timeout',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('floating_hud_surface')), findsOneWidget);
        expect(find.text('Network timeout'), findsOneWidget);

        await tester.tap(find.byKey(const Key('hud_dismiss_sync_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('floating_hud_surface')), findsNothing);
      },
    );

    testWidgets(
      'renders refined empty states with Clear Search and Browse My Drive quick actions',
      (tester) async {
        await pumpDriveGlass(tester);

        // Switch to Shared scope and search for nonexistent query -> empty state
        // offers both Clear Search and Browse My Drive.
        await tester.tap(find.byKey(const Key('scope_sharedWebOnly')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('toolbar_search_field')));
        await tester.enterText(
          find.byKey(const Key('toolbar_search_field')),
          'does-not-exist-xyz',
        );
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('empty_gallery_state')), findsOneWidget);
        expect(find.text('No matching videos'), findsOneWidget);
        expect(
          find.byKey(const Key('empty_clear_search_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('empty_browse_mydrive_button')),
          findsOneWidget,
        );

        // Click Browse My Drive -> clears search and returns to My Drive root.
        await tester.tap(find.byKey(const Key('empty_browse_mydrive_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('video_card_vid_root_4k')), findsOneWidget);
      },
    );
  });
}
