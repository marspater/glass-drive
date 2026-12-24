import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_overlay_scrollbar.dart';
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

  Future<
    ({
      FakeDriveLibraryService library,
      FakeHostPlatformBridge host,
      FakeMountController mount,
      int Function() materialAppBuilds,
    })
  >
  pumpGlassDrive(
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
    var rootBuilds = 0;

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
        onMaterialAppBuild: () => rootBuilds++,
      ),
    );
    await tester.pumpAndSettle();
    return (
      library: lib,
      host: bridge,
      mount: mountCtrl,
      materialAppBuilds: () => rootBuilds,
    );
  }

  group('Glass Drive Core Chrome, P3 Theme, Single Scrollbar & Root Isolation', () {
    testWidgets(
      'configures bounded image cache, enforces single GlassOverlayScrollbar, isolates MaterialApp rebuilds, and updates Display P3 accent',
      (tester) async {
        final env = await pumpGlassDrive(tester);

        // Verify memory-bounded image cache tuning.
        final cache = PaintingBinding.instance.imageCache;
        expect(cache.maximumSize, 600);
        expect(cache.maximumSizeBytes, 64 << 20);

        // Verify concentric traffic-light clearance (~50-52pt), prism emblem,
        // top scroll scrim, and Glass Drive rebrand.
        final spacer = tester.widget<SizedBox>(
          find.byKey(const Key('sidebar_traffic_light_spacer')),
        );
        expect(spacer.height, GlassSidebar.trafficLightTopClearance);
        expect(spacer.height, greaterThanOrEqualTo(50.0));
        expect(find.byKey(const Key('sidebar_prism_emblem')), findsOneWidget);
        expect(find.text('Glass Drive'), findsOneWidget);
        expect(find.text('Drive Glass'), findsNothing);
        expect(
          find.byKey(const Key('content_top_scroll_scrim')),
          findsOneWidget,
        );

        // Verify single sleek overlay scrollbar (zero implicit Scrollbar/RawScrollbar).
        expect(find.byType(Scrollbar), findsNothing);
        expect(find.byType(RawScrollbar), findsNothing);
        expect(find.byType(GlassOverlayScrollbar), findsNWidgets(2));
        expect(
          find.byKey(const Key('sidebar_overlay_scrollbar')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('main_overlay_scrollbar')), findsOneWidget);

        // Verify MaterialApp NEVER rebuilds on selection, scope changes, or sync ticks.
        final buildsBeforeInteractions = env.materialAppBuilds();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('scope_allVideos')));
        await tester.pumpAndSettle();
        env.library.emitSyncStatus(
          const SyncStatus(
            running: true,
            phase: SyncPhase.downloading,
            message: 'Syncing 1/4…',
            totalToFetch: 4,
            fetched: 1,
          ),
        );
        await tester.pump();
        expect(env.materialAppBuilds(), buildsBeforeInteractions);

        // Emitting a Display P3 accent update rebuilds MaterialApp once with P3 color space.
        env.library.emitSyncStatus(const SyncStatus());
        await tester.pumpAndSettle();
        env.host.clearRecordedGlassBuilds();
        env.host.emitAccentColorP3(
          const P3ColorData(r: 0.78, g: 0.26, b: 0.96),
        );
        await tester.pumpAndSettle();

        expect(env.materialAppBuilds(), greaterThan(buildsBeforeInteractions));
        expect(
          env.host.builtGlassVariants.toSet(),
          equals(<GlassVariant>{GlassVariant.sidebar, GlassVariant.toolbar}),
        );
        final context = tester.element(find.byType(GlassSidebar));
        final accent = DriveGlassPalette.of(context).accent;
        expect(accent.colorSpace, ColorSpace.displayP3);
        expect(accent.r, closeTo(0.78, 0.01));
      },
    );

    testWidgets(
      'mounts full native macOS PlatformMenuBar branded as Glass Drive',
      (tester) async {
        await pumpGlassDrive(tester);
        final menuBar = tester.widget<PlatformMenuBar>(
          find.byType(PlatformMenuBar),
        );
        final labels = menuBar.menus.map((m) => m.label).toList();
        expect(
          labels,
          containsAll(<String>[
            'Glass Drive',
            'File',
            'View',
            'Library',
            'Window',
          ]),
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('renders Light theme cleanly', (tester) async {
      await pumpGlassDrive(tester, themeMode: ThemeMode.light);
      final lightContext = tester.element(find.byType(GlassSidebar));
      expect(DriveGlassPalette.of(lightContext).brightness, Brightness.light);
      expect(find.text('Glass Drive'), findsOneWidget);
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

        await tester.tap(find.byKey(const Key('sidebar_settings_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_sheet_surface')), findsOneWidget);
      },
    );
  });

  group(
    'Smart Search UX — Popover, Chips, All Drive Toggle, History & Highlights',
    () {
      testWidgets(
        '⌘F opens SearchPopover with quick-filter chips, This Folder vs All Drive toggle, timing pill, history Clear, and highlighted matches',
        (tester) async {
          final env = await pumpGlassDrive(tester);

          // Trigger ⌘F to focus search and open SearchPopover.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('search_popover_surface')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('search_chip_4K')), findsOneWidget);
          expect(find.byKey(const Key('search_chip_1080p')), findsOneWidget);
          expect(find.byKey(const Key('search_chip_Portrait')), findsOneWidget);
          expect(find.byKey(const Key('search_chip_>10m')), findsOneWidget);
          expect(find.byKey(const Key('search_chip_>500MB')), findsOneWidget);
          expect(find.byKey(const Key('search_chip_Watched')), findsOneWidget);

          // Toggle 'All Drive' scope.
          await tester.tap(find.byKey(const Key('search_scope_all_drive')));
          await tester.pumpAndSettle();
          expect(env.library.recordedQueries.last.searchAllDrive, isTrue);

          // Tap 4K chip -> filters immediately and shows live timing pill.
          await tester.tap(find.byKey(const Key('search_chip_4K')));
          await tester.pumpAndSettle();
          expect(env.library.recordedQueries.last.searchQuery, '4k');
          expect(find.byKey(const Key('search_timing_pill')), findsOneWidget);
          expect(find.textContaining('4ms'), findsWidgets);

          // Clear recent search history.
          expect(
            find.byKey(const Key('search_clear_history_button')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('search_clear_history_button')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('search_clear_history_button')),
            findsNothing,
          );

          // Type 'Sunrise' -> verifies highlighted matching span inside video title.
          await tester.enterText(
            find.byKey(const Key('toolbar_search_field')),
            'Sunrise',
          );
          await tester.pump(const Duration(milliseconds: 220));
          await tester.pumpAndSettle();

          final titleWidget = tester.widget<Text>(
            find.byKey(const Key('video_title_vid_root_4k')),
          );
          final rootSpan = titleWidget.textSpan! as TextSpan;
          final children = rootSpan.children ?? const <InlineSpan>[];
          final highlighted = children
              .whereType<TextSpan>()
              .where(
                (s) =>
                    s.text == 'Sunrise' &&
                    s.style?.fontWeight == FontWeight.w700,
              )
              .toList();
          expect(highlighted, hasLength(1));

          // Esc clears search and closes popover.
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('search_popover_surface')), findsNothing);
          expect(env.library.recordedQueries.last.searchQuery, isEmpty);
        },
      );
    },
  );

  group('Expanded 4-Tab rclone Settings, Validation, Reset & Rollback', () {
    testWidgets(
      'navigates all 4 tabs, displays free disk space, clears VFS cache, validates, applies, handles rollback, and resets defaults',
      (tester) async {
        final env = await pumpGlassDrive(tester);

        // Open Settings via ⌘,
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('settings_sheet_surface')), findsOneWidget);
        expect(find.text('Glass Drive Settings'), findsOneWidget);

        // Tab 0 (Mount & Paths): Remount button works with checkmark feedback.
        await tester.tap(find.byKey(const Key('settings_remount_button')));
        await tester.pumpAndSettle();
        expect(env.mount.startOrRestartCalls, 1);
        expect(find.text('Remounted'), findsOneWidget);

        // Eject unmounts without remounting: the main button becomes Mount
        // and Eject goes away until the drive is mounted again.
        await tester.pump(
          const Duration(seconds: 3),
        ); // "Remounted" feedback ends
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('settings_eject_button')));
        await tester.pumpAndSettle();
        expect(env.mount.unmountCalls, 1);
        expect(env.mount.startOrRestartCalls, 1);
        expect(find.text('Mount'), findsOneWidget);
        expect(find.byKey(const Key('settings_eject_button')), findsNothing);
        await tester.tap(find.byKey(const Key('settings_remount_button')));
        await tester.pumpAndSettle();
        expect(env.mount.startOrRestartCalls, 2);
        expect(find.byKey(const Key('settings_eject_button')), findsOneWidget);

        // Switch to Tab 1 (VFS Streaming Cache): free disk space + storage bar + clear flow.
        await tester.tap(find.byKey(const Key('settings_tab_vfsCache')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('settings_storage_comparison_bar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings_free_disk_space')),
          findsOneWidget,
        );
        expect(find.text('128 GB free on Mac'), findsOneWidget);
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

        await tester.tap(find.byKey(const Key('settings_clear_vfs_button')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('settings_confirm_clear_vfs_button')),
        );
        await tester.pumpAndSettle();
        expect(env.mount.clearVfsCalls, 1);
        expect(find.text('Cache Cleared'), findsOneWidget);

        // Change VFS cache mode to 'writes'.
        final writesPill = find.byKey(const Key('settings_vfs_mode_writes'));
        await tester.ensureVisible(writesPill);
        await tester.tap(writesPill);
        await tester.pumpAndSettle();

        // Tab 2 (Transfers & Sync): edit bwLimit.
        await tester.tap(
          find.byKey(const Key('settings_tab_transfersAndSync')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('settings_bwlimit_field')),
          '50M',
        );
        await tester.pumpAndSettle();

        // Tab 3 (Command & Logs): preview reflects updated flags & logs render.
        await tester.tap(find.byKey(const Key('settings_tab_commandAndLogs')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings_command_preview')),
          findsOneWidget,
        );
        expect(find.textContaining('--vfs-cache-mode writes'), findsOneWidget);
        expect(find.textContaining('--bwlimit 50M'), findsOneWidget);
        expect(find.textContaining('NFS server ready'), findsOneWidget);

        // Apply & Remount persists settings and updates libraryService.
        await tester.tap(
          find.byKey(const Key('settings_apply_remount_button')),
        );
        await tester.pumpAndSettle();
        expect(env.mount.appliedSettings, hasLength(1));
        expect(env.mount.appliedSettings.last.vfsCacheMode, 'writes');
        expect(env.mount.appliedSettings.last.bwLimit, '50M');
        expect(env.library.lastUpdatedSettings?.bwLimit, '50M');
        expect(find.text('Applied'), findsOneWidget);

        // Simulate rollback failure on next apply -> displays rollback banner.
        env.mount.simulateRollbackOnApply = true;
        await tester.tap(
          find.byKey(const Key('settings_apply_remount_button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('settings_rollback_banner')),
          findsOneWidget,
        );

        // Reset to Defaults loads the defaults into the draft.
        await tester.tap(
          find.byKey(const Key('settings_reset_defaults_button')),
        );
        await tester.pumpAndSettle();
        expect(env.mount.resetDefaultsCalls, 0); // F-02: only the draft changes

        // Esc asks before discarding the reset draft.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_discard_bar')), findsOneWidget);
        await tester.tap(find.byKey(const Key('settings_discard_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('settings_sheet_surface')), findsNothing);
      },
    );
  });

  group('Actionable Recovery UI — OAuth Expired, Player Fallback & Download Retry', () {
    testWidgets(
      'shows OAuth expired banner with Copy & Open Terminal, retries failed downloads in HUD, and falls back when preferred player missing',
      (tester) async {
        final env = await pumpGlassDrive(tester);

        // Emit OAuth expired sync error -> shows recovery banner.
        env.library.emitSyncStatus(
          const SyncStatus(
            phase: SyncPhase.error,
            errorKind: SyncErrorKind.oauthExpired,
            error: 'OAuth refresh token expired (invalid_grant)',
            recoveryCommand: 'rclone config reconnect gdrive:',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('oauth_recovery_banner')), findsOneWidget);
        await tester.tap(find.byKey(const Key('oauth_copy_command_button')));
        await tester.pumpAndSettle();
        // Built from the configured binary and config path, not the bare command.
        final reconnect = env.host.copiedTexts.single;
        expect(reconnect, contains("config reconnect 'gdrive:'"));
        expect(reconnect, contains(' --config '));

        await tester.tap(find.byKey(const Key('oauth_open_terminal_button')));
        await tester.pumpAndSettle();
        expect(env.host.openedTerminalCommands, <String>[reconnect]);

        // Download runs as a task-centre transfer (legacy path on the fake
        // service): start -> progress -> cancel -> retry -> fail -> retry.
        const cardKey = Key('video_card_vid_root_4k');
        const cancelKey = Key('hud_cancel_download_vid_root_4k');
        const retryKey = Key('hud_retry_download_vid_root_4k');
        env.host.nextContextMenuResult = 'fast_download';
        // The copy and terminal toasts carry the full command and cover the
        // card: let them time out first.
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
        // Right-click near the card's top-left: the "Copied" toast covers its centre.
        await tester.tapAt(
          tester.getTopLeft(find.byKey(cardKey)) + const Offset(24, 24),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        env.host.nextContextMenuResult = null;
        expect(env.library.startedDownloadVideoIds, <String>['vid_root_4k']);
        expect(find.byKey(const Key('floating_hud_surface')), findsOneWidget);
        expect(find.text('50%'), findsOneWidget);
        // A lone download carries its own strip; no overall strip repeats it.
        expect(find.byKey(const Key('hud_aggregate_progress')), findsNothing);
        final sem = tester.ensureSemantics();
        await tester.pump();
        final strip = tester.getSemantics(
          find.descendant(
            of: find.byKey(const Key('hud_job_progress_vid_root_4k')),
            matching: find.byKey(
              const ValueKey<String>('progress_strip_visible'),
            ),
          ),
        );
        // Progress is a value, never live; only the start is announced.
        expect(strip.value, contains('50%'));
        expect(strip.flagsCollection.isLiveRegion, isFalse);
        final announced = find.bySemanticsLabel(RegExp(r'^Downloading '));
        expect(announced, findsOneWidget);
        expect(
          tester.getSemantics(announced).flagsCollection.isLiveRegion,
          isTrue,
        );
        // Bytes, speed and ETA are readable, and not live.
        final detail = find.bySemanticsLabel(
          RegExp(r'^Alpine Sunrise 4K.mov: .*ETA'),
        );
        expect(detail, findsOneWidget);
        expect(
          tester.getSemantics(detail).flagsCollection.isLiveRegion,
          isFalse,
        );
        sem.dispose();

        await tester.tap(find.byKey(cancelKey));
        await tester.pumpAndSettle();
        expect(env.library.cancelledDownloadIds, <String>['vid_root_4k']);
        expect(find.text('Cancelled'), findsOneWidget);
        expect(find.byKey(cancelKey), findsNothing);

        await tester.tap(find.byKey(retryKey));
        await tester.pumpAndSettle();
        expect(env.library.startedDownloadVideoIds, hasLength(2));
        expect(find.byKey(cancelKey), findsOneWidget);

        env.library.emitDownloads(<DownloadJob>[
          DownloadJob(
            id: 'vid_root_4k',
            name: 'Alpine Sunrise 4K.mov',
            relPath: 'Alpine Sunrise 4K.mov',
            destPath: '/Users/marspater/Downloads/Alpine Sunrise 4K.mov',
            state: DownloadState.error,
            startedAt: DateTime(2026, 11, 26, 20),
            error: 'Connection reset',
          ),
        ]);
        await tester.pumpAndSettle();
        expect(find.text('Connection reset'), findsOneWidget);
        await tester.tap(find.byKey(retryKey));
        await tester.pumpAndSettle();
        expect(env.library.startedDownloadVideoIds, hasLength(3));
        expect(find.byKey(cancelKey), findsOneWidget);

        // Missing preferred player triggers fallback to system default + toast.
        env.host.failPreferredPlayer = true;
        // Scroll the card clear of the floating HUD/toast stack (taller chrome with TabStrip).
        await tester.drag(
          find.byKey(const Key('gallery_scroll_view')),
          const Offset(0, -100),
        );
        await tester.pumpAndSettle();
        final top =
            tester.getTopLeft(find.byKey(cardKey)) + const Offset(40, 40);
        await tester.tapAt(top);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(top);
        await tester.pumpAndSettle();
        expect(env.host.openedInPlayerCalls, hasLength(2));
        expect(env.host.openedInPlayerCalls.first.$2, '/Applications/IINA.app');
        expect(env.host.openedInPlayerCalls.last.$2, isNull);
        expect(find.textContaining('system default player'), findsOneWidget);
      },
    );
  });

  group(
    'Navigation, Playback, Context Menu, Keyboard & Polish Regressions',
    () {
      testWidgets(
        'navigates folders & breadcrumbs, plays videos, opens context menu, supports keyboard ergonomics, window drag, and empty states',
        (tester) async {
          final env = await pumpGlassDrive(tester);

          // Watched dot & frosted subfolder video count pills.
          expect(
            find.byKey(const Key('video_watched_dot_vid_root_4k')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('video_watched_dot_vid_root_portrait')),
            findsNothing,
          );
          expect(find.text('2 videos'), findsOneWidget);

          // Window dragging from sidebar header & toolbar.
          await tester.drag(
            find.byKey(const Key('sidebar_drag_region')),
            const Offset(24, 8),
          );
          await tester.drag(
            find.byKey(const Key('toolbar_drag_region')),
            const Offset(24, 6),
          );
          await tester.pump();
          expect(env.host.windowDragCalls, greaterThanOrEqualTo(2));

          // Expand folder tree and navigate via sidebar + breadcrumbs.
          await tester.tap(find.byKey(const Key('folder_expand_folder_trips')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('folder_row_folder_kyoto')));
          await tester.pumpAndSettle();
          expect(find.text('Arashiyama Bamboo Grove.mov'), findsOneWidget);
          expect(env.host.windowTitles.last, 'Glass Drive — Kyoto 2026');

          // Return to My Drive root via the main pane breadcrumb.
          expect(
            tester.widget<Text>(find.byKey(const Key('header_title'))).data,
            'Kyoto 2026',
          );
          await tester.tap(find.byKey(const Key('breadcrumb_0')));
          await tester.pumpAndSettle();
          expect(
            tester.widget<Text>(find.byKey(const Key('header_title'))).data,
            'My Drive',
          );

          // A click selects only; details opens only when manually invoked; a double-click opens in the player.
          final card = find.byKey(const Key('video_card_vid_root_4k'));
          await tester.tap(card);
          await tester.pumpAndSettle();
          expect(env.mount.ensureMountedCalls, 0);
          expect(find.byKey(const Key('file_details_panel')), findsNothing);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('file_details_panel')), findsOneWidget);
          await tester.tap(card);
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tap(card);
          await tester.pumpAndSettle();
          expect(env.mount.ensureMountedCalls, 1);
          expect(env.library.markedOpenedIds, <String>['vid_root_4k']);

          // Right-click native context menu -> Reveal in Finder.
          env.host.nextContextMenuResult = 'reveal_in_finder';
          final cardFinder = find.byKey(const Key('video_card_vid_root_4k'));
          await tester.tap(cardFinder, buttons: kSecondaryMouseButton);
          await tester.pumpAndSettle();
          expect(env.host.contextMenuCalls, hasLength(1));
          expect(
            env.host.contextMenuCalls.single.items.map((e) => e.id),
            contains('reveal_in_finder'),
          );
          expect(env.host.revealedPaths, <String>[
            '/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov',
          ]);
          env.host.nextContextMenuResult = null;

          // Keyboard ⌃⌘6 -> Shared scope -> Space shows the web-only file in
          // the docked details panel; Esc clears the selection and empties it.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.digit6);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('file_details_panel')), findsOneWidget);
          expect(
            tester
                .widget<SelectableText>(
                  find.byKey(const Key('details_value_Sync status')),
                )
                .data,
            'Web only',
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          // 1440 wide: the panel stays docked, so the grid does not reflow.
          expect(find.byKey(const Key('file_details_empty')), findsOneWidget);
          expect(
            find.byKey(const Key('details_value_Sync status')),
            findsNothing,
          );

          // Empty state with Browse My Drive action.
          await tester.enterText(
            find.byKey(const Key('toolbar_search_field')),
            'no-such-clip',
          );
          await tester.testTextInput.receiveAction(TextInputAction.done);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('empty_gallery_state')), findsOneWidget);
          await tester.tap(
            find.byKey(const Key('empty_browse_mydrive_button')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('video_card_vid_root_4k')),
            findsOneWidget,
          );
        },
      );
    },
  );

  group('Library scopes, non-video cards and quiet sync', () {
    DriveFile file(String id, String name, String mime, {int dur = 0}) =>
        DriveFile(
          id: id,
          name: name,
          parentId: 'root',
          relPath: name,
          inMyDrive: true,
          mimeType: mime,
          size: 2048,
          modifiedTime: '2026-11-24T10:15:00Z',
          durationMs: dur,
          width: dur > 0 ? 3840 : 0,
          height: dur > 0 ? 2160 : 0,
          thumbStatus: 'none',
          lastOpened: 0,
        );

    testWidgets('each sidebar section selects its scope', (tester) async {
      final env = await pumpGlassDrive(tester);
      for (final scope in LibraryScope.values) {
        await tester.tap(find.byKey(Key('scope_${scope.name}')));
        await tester.pumpAndSettle();
        expect(env.library.recordedQueries.last.scope, scope);
      }
    });

    testWidgets('ctrl+cmd+digits switch scopes and cmd+1 does not', (
      tester,
    ) async {
      final env = await pumpGlassDrive(tester);
      await tester.tap(find.byKey(const Key('scope_allVideos')));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit7);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();
      expect(env.library.recordedQueries.last.scope, LibraryScope.trash);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.meta);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.meta);
      await tester.pumpAndSettle();
      expect(env.library.recordedQueries.last.scope, LibraryScope.trash);
    });

    testWidgets('image card has no video badges, pdf card shows a glyph', (
      tester,
    ) async {
      final env = await pumpGlassDrive(
        tester,
        library: FakeDriveLibraryService(
          videos: <DriveFile>[
            file('img1', 'photo.jpg', 'image/jpeg', dur: 185000),
            file('pdf1', 'paper.pdf', 'application/pdf'),
          ],
        ),
      );
      await tester.tap(find.byKey(const Key('scope_allFiles')));
      await tester.pumpAndSettle();
      expect(env.library.recordedQueries.last.scope, LibraryScope.allFiles);
      expect(find.byKey(const Key('video_card_img1')), findsOneWidget);
      expect(find.text('3:05'), findsNothing);
      expect(find.text('4K'), findsNothing);
      expect(find.byKey(const Key('file_glyph_pdf1')), findsOneWidget);
      expect(find.byKey(const Key('file_glyph_img1')), findsNothing);
    });

    testWidgets('quiet sync with no rows shows no HUD and no re-query', (
      tester,
    ) async {
      final env = await pumpGlassDrive(tester);
      final before = env.library.recordedQueries.length;
      env.library.emitSyncStatus(
        const SyncStatus(
          running: true,
          phase: SyncPhase.downloading,
          quiet: true,
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('floating_hud_surface')), findsNothing);
      env.library.emitSyncStatus(
        const SyncStatus(phase: SyncPhase.done, quiet: true),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('floating_hud_surface')), findsNothing);
      expect(env.library.recordedQueries.length, before);

      env.library.emitSyncStatus(
        const SyncStatus(
          running: true,
          phase: SyncPhase.downloading,
          quiet: true,
        ),
      );
      await tester.pump();
      env.library.emitSyncStatus(
        const SyncStatus(phase: SyncPhase.done, quiet: true, rowsWritten: 3),
      );
      await tester.pumpAndSettle();
      expect(env.library.recordedQueries.length, greaterThan(before));
    });

    testWidgets(
      'repeated quiet errors are surfaced once until the kind changes',
      (tester) async {
        final env = await pumpGlassDrive(tester);
        SyncStatus quietError(SyncErrorKind kind) => SyncStatus(
          phase: SyncPhase.error,
          errorKind: kind,
          error: 'offline',
          quiet: true,
        );
        const poll = SyncStatus(
          running: true,
          phase: SyncPhase.listing,
          quiet: true,
        );
        final banner = find.byKey(const Key('sync_recovery_banner'));

        env.library.emitSyncStatus(quietError(SyncErrorKind.networkOffline));
        await tester.pumpAndSettle();
        expect(banner, findsOneWidget);
        await tester.tap(
          find.descendant(
            of: banner,
            matching: find.byIcon(Icons.close_rounded),
          ),
        );
        await tester.pumpAndSettle();
        expect(banner, findsNothing);

        for (var i = 0; i < 2; i++) {
          env.library.emitSyncStatus(poll);
          env.library.emitSyncStatus(quietError(SyncErrorKind.networkOffline));
          await tester.pumpAndSettle();
          expect(banner, findsNothing);
        }

        env.library.emitSyncStatus(quietError(SyncErrorKind.rateLimited));
        await tester.pumpAndSettle();
        expect(banner, findsOneWidget);
      },
    );
  });
}
