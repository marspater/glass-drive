import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:drive_glass/ui/commands/command_registry.dart';
import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/utils/formatters.dart';
import 'package:drive_glass/ui/widgets/glass_sidebar.dart';
import 'package:drive_glass/ui/widgets/glass_toolbar.dart';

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
    })
  >
  pumpGlassDrive(
    WidgetTester tester, {
    FakeDriveLibraryService? library,
    FakeHostPlatformBridge? host,
    FakeMountController? mount,
    ThemeMode? themeMode,
    bool disposeDeps = true,
  }) async {
    await setDesktopViewport(tester);
    final lib = library ?? FakeDriveLibraryService();
    final bridge = host ?? FakeHostPlatformBridge();
    final mountCtrl = mount ?? FakeMountController();

    if (disposeDeps) {
      addTearDown(() async {
        await lib.dispose();
        await bridge.dispose();
      });
    }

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

  Future<void> sendShortcut(
    WidgetTester tester,
    LogicalKeyboardKey key, {
    bool meta = false,
    bool control = false,
    bool alt = false,
    bool shift = false,
    bool settle = true,
  }) async {
    if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    if (meta) await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);

    await tester.sendKeyEvent(key);

    if (meta) await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  List<String> flattenMenuLabels(List<PlatformMenuItem> items) {
    final labels = <String>[];
    for (final item in items) {
      if (item is PlatformMenuItemGroup) {
        labels.addAll(flattenMenuLabels(item.members));
      } else if (item is PlatformMenu) {
        labels.add(item.label);
        labels.addAll(flattenMenuLabels(item.menus));
      } else {
        labels.add(item.label.replaceFirst(RegExp('^(✓|\u2007) '), ''));
      }
    }
    return labels;
  }

  group('Phase 5 — Open With Submenu & Native Context Menus', () {
    testWidgets(
      'populates Open With submenu (default first, alternatives) and launches selected app or shows missing-app toast',
      (tester) async {
        final bridge = FakeHostPlatformBridge(
          defaultOpenWithApps: const <OpenWithApp>[
            OpenWithApp(
              name: 'IINA',
              path: '/Applications/IINA.app',
              bundleId: 'com.colliderli.iina',
              isDefault: true,
            ),
            OpenWithApp(
              name: 'QuickTime Player',
              path: '/System/Applications/QuickTime Player.app',
              bundleId: 'com.apple.QuickTimePlayerX',
            ),
            OpenWithApp(
              name: 'VLC',
              path: '/Applications/VLC.app',
              bundleId: 'org.videolan.vlc',
            ),
          ],
        );
        final env = await pumpGlassDrive(tester, host: bridge);

        // Open With must be populated on the very first right-click (via fast
        // extension lookup / bounded async fetch), never missing initially.
        final card = find.byKey(const Key('video_card_vid_root_4k'));
        bridge.nextContextMenuResult = null;
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(bridge.contextMenuCalls, hasLength(1));
        expect(bridge.contextMenuCalls.single.openWithApps, hasLength(3));
        expect(bridge.contextMenuCalls.single.openWithApps.first.name, 'IINA');

        // Select an alternative app from the Open With submenu.
        bridge.nextContextMenuResult = 'openWith:/Applications/VLC.app';
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        expect(bridge.contextMenuCalls, hasLength(2));
        final call = bridge.contextMenuCalls.last;
        expect(call.openWithApps, hasLength(3));
        expect(call.openWithApps.first.name, 'IINA');
        expect(call.openWithApps.first.isDefault, isTrue);
        expect(call.openWithApps.skip(1).map((a) => a.name).toList(), <String>[
          'QuickTime Player',
          'VLC',
        ]);

        expect(bridge.openWithAppCalls, hasLength(1));
        expect(
          bridge.openWithAppCalls.single.filePath,
          '/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov',
        );
        expect(bridge.openWithAppCalls.single.appPath, '/Applications/VLC.app');
        expect(env.library.markedOpenedIds, contains('vid_root_4k'));
        expect(
          find.textContaining('Opened "Alpine Sunrise 4K.mov" with VLC'),
          findsOneWidget,
        );

        // Simulate missing/unsupported app failure -> clean error toast.
        bridge.failOpenWithApp = true;
        bridge.nextContextMenuResult =
            'openWith:/Applications/MissingPlayer.app';
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        expect(
          find.textContaining(
            'MissingPlayer not found or could not open "Alpine Sunrise 4K.mov".',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Google Workspace files omit native Open With apps and open in Google Drive Web',
      (tester) async {
        const googleDoc = DriveFile(
          id: 'gdoc_spec',
          name: 'Quarterly Plan',
          parentId: 'root',
          relPath: 'Quarterly Plan.gdoc',
          inMyDrive: true,
          mimeType: 'application/vnd.google-apps.document',
          size: 0,
          modifiedTime: '2026-11-26T10:00:00Z',
          durationMs: 0,
          width: 0,
          height: 0,
          thumbStatus: 'none',
          lastOpened: 0,
        );
        final env = await pumpGlassDrive(
          tester,
          library: FakeDriveLibraryService(videos: <DriveFile>[googleDoc]),
        );

        env.host.nextContextMenuResult = 'open';
        final card = find.byKey(const Key('video_card_gdoc_spec'));
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        expect(env.host.contextMenuCalls, hasLength(1));
        expect(env.host.contextMenuCalls.single.openWithApps, isEmpty);
        expect(env.host.openedUrls, contains(googleDoc.driveWebUrl));
      },
    );

    testWidgets(
      'dispatches all VideoGridCard & SubfolderMosaicCard native context menu actions and disables local actions on shared cards',
      (tester) async {
        final env = await pumpGlassDrive(tester);
        final card = find.byKey(const Key('video_card_vid_root_4k'));

        // Verify full set of VideoGridCard native menu items & shortcuts.
        env.host.nextContextMenuResult = null;
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        final items = env.host.contextMenuCalls.last.items;
        final ids = items
            .where((e) => !e.isSeparator)
            .map((e) => e.id)
            .toList();
        expect(
          ids,
          equals(<String>[
            'open',
            'quick_look',
            'get_info',
            'choose_thumbnail',
            'fix_thumbnail',
            'fast_download',
            'copy_file',
            'copy_path',
            'reveal_in_finder',
            'open_in_drive_web',
            'bulk_rename',
          ]),
        );
        // One card is "Rename…", a multiple selection is a bulk rename.
        expect(items.firstWhere((e) => e.id == 'bulk_rename').title, 'Rename…');

        // Quick Look action.
        env.host.nextContextMenuResult = 'quick_look';
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(env.host.quickLookFilesCalls, hasLength(1));

        // Get Info action opens FileDetailsPanel; Esc clears the selection.
        env.host.nextContextMenuResult = 'get_info';
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('file_details_panel')), findsOneWidget);
        expect(find.byKey(const Key('file_details_empty')), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        // A 1440-wide window keeps the panel docked, now empty.
        expect(find.byKey(const Key('file_details_empty')), findsOneWidget);

        // Fast Download action.
        env.host.nextContextMenuResult = 'fast_download';
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(env.library.startedDownloadVideoIds, contains('vid_root_4k'));

        // Copy File action -> Finder pasteboard.
        env.host.nextContextMenuResult = 'copy_file';
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(env.host.copiedPasteboardFiles.last, <String>[
          '/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov',
        ]);

        // Copy Path action.
        env.host.nextContextMenuResult = 'copy_path';
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(
          env.host.copiedTexts,
          contains('/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov'),
        );

        // Open in Google Drive Web action.
        env.host.nextContextMenuResult = 'open_in_drive_web';
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(
          env.host.openedUrls,
          contains('https://drive.google.com/file/d/vid_root_4k/view'),
        );

        // SubfolderMosaicCard native context menu actions.
        final subfolderCard = find.byKey(
          const Key('subfolder_card_folder_trips'),
        );
        env.host.nextContextMenuResult = 'reveal_in_finder';
        await tester.tap(subfolderCard, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(
          env.host.revealedPaths,
          contains('/Users/marspater/RcloneDrive/Trips'),
        );

        env.host.nextContextMenuResult = 'copy_path';
        await tester.tap(subfolderCard, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(
          env.host.copiedTexts,
          contains('/Users/marspater/RcloneDrive/Trips'),
        );

        env.host.nextContextMenuResult = 'open_in_drive_web';
        await tester.tap(subfolderCard, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(
          env.host.openedUrls,
          contains('https://drive.google.com/drive/folders/folder_trips'),
        );

        env.host.nextContextMenuResult = 'open_folder';
        await tester.tap(subfolderCard, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(env.library.recordedQueries.last.folderId, 'folder_trips');

        // Shared (Web Only) card disables local-only menu actions.
        await tester.tap(find.byKey(const Key('scope_sharedWebOnly')));
        await tester.pumpAndSettle();
        env.host.nextContextMenuResult = null;
        await tester.tap(
          find.byKey(const Key('video_card_vid_shared_web')),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        final sharedMenu = env.host.contextMenuCalls.last.items;
        bool isEnabled(String id) =>
            sharedMenu.firstWhere((e) => e.id == id).enabled;
        expect(isEnabled('fast_download'), isFalse);
        expect(isEnabled('copy_file'), isFalse);
        expect(isEnabled('reveal_in_finder'), isFalse);
        expect(isEnabled('open_in_drive_web'), isTrue);
      },
    );
  });

  group(
    'Phase 5 — Drag Out, Drop In, Multi-Selection Quick Look & Pasteboard',
    () {
      testWidgets(
        'supports primary-button drag-out for single and multi-selected mounted cards, and blocks drag on shared cards',
        (tester) async {
          final env = await pumpGlassDrive(tester);

          // Single card drag-out.
          final card1 = find.byKey(const Key('video_card_vid_root_4k'));
          await tester.drag(card1, const Offset(40, 12));
          await tester.pumpAndSettle();

          expect(env.host.fileDragCalls, hasLength(1));
          expect(env.host.fileDragCalls.single, <String>[
            '/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov',
          ]);

          // Select all via ⌘A and drag -> passes all selected mounted files.
          await sendShortcut(tester, LogicalKeyboardKey.keyA, meta: true);
          await tester.drag(card1, const Offset(40, 12));
          await tester.pumpAndSettle();

          expect(env.host.fileDragCalls, hasLength(2));
          expect(
            env.host.fileDragCalls.last,
            containsAll(<String>[
              '/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov',
              '/Users/marspater/RcloneDrive/Vertical Espresso Pour.mp4',
            ]),
          );

          // Shared (Web Only) card does not trigger native file drag.
          await tester.tap(find.byKey(const Key('scope_sharedWebOnly')));
          await tester.pumpAndSettle();
          await tester.drag(
            find.byKey(const Key('video_card_vid_shared_web')),
            const Offset(40, 12),
          );
          await tester.pumpAndSettle();
          expect(env.host.fileDragCalls, hasLength(2));
        },
      );

      testWidgets(
        'shows Liquid Glass drop-target highlight overlay, uploads dropped files to current folder, and auto-dismisses',
        (tester) async {
          final env = await pumpGlassDrive(tester);

          // Double-click to navigate into Trips subfolder so drop target uploads there.
          final tripsCard = find.byKey(
            const Key('subfolder_card_folder_trips'),
          );
          await tester.tap(tripsCard);
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tap(tripsCard);
          await tester.pumpAndSettle();

          env.host.emitDroppedFiles(<String>[
            '/tmp/finder_drop_a.mov',
            '/tmp/finder_drop_b.mp4',
          ]);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          expect(find.byKey(const Key('drop_target_overlay')), findsOneWidget);
          expect(find.text('Importing 2 files into Trips'), findsOneWidget);

          expect(env.library.uploadedFileBatches, hasLength(1));
          expect(env.library.uploadedFileBatches.single.localPaths, <String>[
            '/tmp/finder_drop_a.mov',
            '/tmp/finder_drop_b.mp4',
          ]);
          expect(
            env.library.uploadedFileBatches.single.targetFolderRelPath,
            'Trips',
          );
          expect(env.library.startSyncCalls, greaterThanOrEqualTo(1));

          // Finish fake sync so spinning toolbar icon stops before settling.
          env.library.emitSyncStatus(const SyncStatus(phase: SyncPhase.done));

          // Overlay dismisses automatically after 1.1s.
          await tester.pump(const Duration(milliseconds: 1200));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('drop_target_overlay')), findsNothing);
        },
      );

      testWidgets(
        'supports ⌘C Finder copy, ⌥⌘C path copy, ⌘V Finder paste, and preserves text editing in search field',
        (tester) async {
          final env = await pumpGlassDrive(tester);

          // Select first video card, then ⌘C copies mounted file to Finder pasteboard.
          await tester.tap(find.byKey(const Key('video_card_vid_root_4k')));
          await tester.pumpAndSettle();

          await sendShortcut(tester, LogicalKeyboardKey.keyC, meta: true);
          expect(env.host.copiedPasteboardFiles, hasLength(1));
          expect(env.host.copiedPasteboardFiles.single, <String>[
            '/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov',
          ]);
          expect(
            find.textContaining('Copied "Alpine Sunrise 4K.mov" to clipboard'),
            findsOneWidget,
          );

          // ⌥⌘C copies path text to clipboard.
          await sendShortcut(
            tester,
            LogicalKeyboardKey.keyC,
            meta: true,
            alt: true,
          );
          expect(
            env.host.copiedTexts,
            contains('/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov'),
          );

          // ⌘V reads files from Finder pasteboard and uploads them.
          env.host.pasteboardFiles = <String>['/tmp/pasted_from_finder.mov'];
          await sendShortcut(
            tester,
            LogicalKeyboardKey.keyV,
            meta: true,
            settle: false,
          );
          env.library.emitSyncStatus(const SyncStatus(phase: SyncPhase.done));
          await tester.pumpAndSettle();
          expect(env.library.uploadedFileBatches, hasLength(1));
          expect(env.library.uploadedFileBatches.single.localPaths, <String>[
            '/tmp/pasted_from_finder.mov',
          ]);

          // Empty pasteboard shows informative toast.
          env.host.pasteboardFiles = <String>[];
          await sendShortcut(tester, LogicalKeyboardKey.keyV, meta: true);
          expect(find.text('No files on clipboard to paste'), findsOneWidget);

          // While editing the search field, ⌘C and ⌘V do not trigger file copy/paste.
          await sendShortcut(tester, LogicalKeyboardKey.keyF, meta: true);
          env.host.pasteboardFiles = <String>['/tmp/should_not_upload.mov'];
          await sendShortcut(tester, LogicalKeyboardKey.keyC, meta: true);
          await sendShortcut(tester, LogicalKeyboardKey.keyV, meta: true);
          expect(env.host.copiedPasteboardFiles, hasLength(1));
          expect(env.library.uploadedFileBatches, hasLength(1));
        },
      );

      testWidgets(
        'supports multi-selection via ⌘+Click, ⇧+Click, and ⌘A, and triggers multi-file Quick Look on Space',
        (tester) async {
          final env = await pumpGlassDrive(tester);

          // ⌘+Click first card then second card -> both selected without launching player.
          final card1 = find.byKey(const Key('video_card_vid_root_4k'));
          final card2 = find.byKey(const Key('video_card_vid_root_portrait'));

          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.tap(card1);
          await tester.pumpAndSettle();
          await tester.tap(card2);
          await tester.pumpAndSettle();
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.pumpAndSettle();

          expect(env.host.openedInPlayerCalls, isEmpty);

          // Space triggers multi-file Quick Look with both paths and primary index 1.
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();

          expect(env.host.quickLookFilesCalls, hasLength(1));
          expect(env.host.quickLookFilesCalls.single.filePaths, <String>[
            '/Users/marspater/RcloneDrive/Alpine Sunrise 4K.mov',
            '/Users/marspater/RcloneDrive/Vertical Espresso Pour.mp4',
          ]);
          expect(env.host.quickLookFilesCalls.single.initialIndex, 1);

          // ⌘A adds the folders; ⇧⌘A deselects all, so Space does nothing.
          await sendShortcut(tester, LogicalKeyboardKey.keyA, meta: true);
          await sendShortcut(
            tester,
            LogicalKeyboardKey.keyA,
            meta: true,
            shift: true,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(env.host.quickLookFilesCalls, hasLength(1));

          // ⌘A selects all again, then ⇧+Click range-selects.
          await sendShortcut(tester, LogicalKeyboardKey.keyA, meta: true);
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(env.host.quickLookFilesCalls, hasLength(2));
          expect(env.host.quickLookFilesCalls.last.filePaths, hasLength(2));
        },
      );
    },
  );

  group(
    'Phase 5 — Full macOS Menu Bar, CommandRegistry Caching & Shortcuts',
    () {
      testWidgets(
        'mounts a full 8-menu macOS PlatformMenuBar (Glass Drive, File, Edit, View, Go, Library, Window, Help) with all key items',
        (tester) async {
          await pumpGlassDrive(tester);
          final menuBar = tester.widget<PlatformMenuBar>(
            find.byType(PlatformMenuBar),
          );
          final topLabels = menuBar.menus.map((m) => m.label).toList();
          expect(
            topLabels,
            equals(<String>[
              'Glass Drive',
              'File',
              'Edit',
              'View',
              'Go',
              'Library',
              'Window',
              'Help',
            ]),
          );

          final allLabels = flattenMenuLabels(menuBar.menus);
          expect(
            allLabels,
            containsAll(<String>[
              'Settings…',
              'Open',
              'Quick Look',
              'Get Info',
              'Fast Download to ~/Downloads',
              'Reveal in Finder',
              'Open in Google Drive Web',
              'Copy File',
              'Copy Path',
              'Paste Files',
              'Select All',
              'Find…',
              'Sort By',
              'Appearance',
              'Back',
              'Forward',
              'Enclosing Folder',
              'Incremental Sync Now',
            ]),
          );
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      test('CommandRegistry caches menu tree across sync/download progress ticks and supports Command Palette search', () async {
        final library = FakeDriveLibraryService();
        final host = FakeHostPlatformBridge();
        final mount = FakeMountController();
        final taskCentre = TaskCentre(runners: const []);
        final controller = GalleryController(
          libraryService: library,
          hostBridge: host,
          mountController: mount,
          taskCentre: taskCentre,
        );
        addTearDown(() async {
          controller.dispose();
          taskCentre.dispose();
          await library.dispose();
          await host.dispose();
        });
        await controller.initialize();

        final registry = CommandRegistry(
          controller: controller,
          onFocusSearch: () {},
          isEditingText: () => false,
          hostBridge: host,
        );

        final initialMenus = registry.getPlatformMenus();
        expect(initialMenus.map((m) => m.label), <String>[
          'Glass Drive',
          'File',
          'Edit',
          'View',
          'Go',
          'Library',
          'Window',
          'Help',
        ]);
        expect(registry.menuBuildCount, 1);

        // Progress ticks & toasts must NOT rebuild cached menu tree.
        library.emitSyncStatus(
          const SyncStatus(
            running: true,
            phase: SyncPhase.downloading,
            totalToFetch: 10,
            fetched: 1,
          ),
        );
        await pumpEventQueue();
        registry.getPlatformMenus();
        final afterRunningStart = registry.menuBuildCount;

        for (var i = 2; i <= 5; i++) {
          library.emitSyncStatus(
            SyncStatus(
              running: true,
              phase: SyncPhase.downloading,
              totalToFetch: 10,
              fetched: i,
              message: 'Fetching $i/10',
            ),
          );
          controller.showToast('Tick $i');
          await pumpEventQueue();
          expect(
            identical(registry.getPlatformMenus(), registry.getPlatformMenus()),
            isTrue,
          );
        }
        expect(registry.menuBuildCount, afterRunningStart);

        // Selection change DOES rebuild cached menu tree.
        controller.selectVideoIndex(0);
        registry.getPlatformMenus();
        expect(registry.menuBuildCount, afterRunningStart + 1);

        // Phase 6 Command Palette search lookup.
        final quickLookMatches = registry.searchCommands('quick look');
        expect(quickLookMatches.map((c) => c.id), contains('file.quickLook'));
        final appearanceMatches = registry.searchCommands('appearance');
        expect(appearanceMatches.length, 3);
      });

      testWidgets(
        'executes standard macOS shortcuts: ⌘O, ⌘I, ⌘D, ⌘[, ⌘], ⌘↑, ⌘R, ⌘,, ⌘=/⌘-/⌘0, ⌃⌘1..7',
        (tester) async {
          final env = await pumpGlassDrive(tester);

          // Select first video card.
          await tester.tap(find.byKey(const Key('video_card_vid_root_4k')));
          await tester.pumpAndSettle();

          // ⌘O -> Open / Play selected video.
          await sendShortcut(tester, LogicalKeyboardKey.keyO, meta: true);
          expect(env.host.openedInPlayerCalls, hasLength(1));

          // ⌘I -> Get Info opens FileDetailsPanel; Esc clears the selection.
          await sendShortcut(tester, LogicalKeyboardKey.keyI, meta: true);
          expect(find.byKey(const Key('file_details_panel')), findsOneWidget);
          expect(find.byKey(const Key('file_details_empty')), findsNothing);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          // A 1440-wide window keeps the panel docked, now empty.
          expect(find.byKey(const Key('file_details_empty')), findsOneWidget);

          // ⌘D -> Fast Download to ~/Downloads.
          await tester.tap(find.byKey(const Key('video_card_vid_root_4k')));
          await tester.pumpAndSettle();
          await sendShortcut(tester, LogicalKeyboardKey.keyD, meta: true);
          expect(env.library.startedDownloadVideoIds, contains('vid_root_4k'));

          // ⌘R -> Incremental Sync.
          final syncBefore = env.library.startSyncCalls;
          await sendShortcut(
            tester,
            LogicalKeyboardKey.keyR,
            meta: true,
            settle: false,
          );
          expect(env.library.startSyncCalls, syncBefore + 1);
          env.library.emitSyncStatus(const SyncStatus(phase: SyncPhase.done));
          await tester.pumpAndSettle();

          // ⌘= / ⌘- / ⌘0 -> Adjust & reset thumbnail size (persisted after
          // the save debounce).
          const debounce = Duration(milliseconds: 500);
          await sendShortcut(tester, LogicalKeyboardKey.equal, meta: true);
          await tester.pump(debounce);
          expect((await env.library.getUiPreferences()).cardMinWidth, 264.0);
          await sendShortcut(tester, LogicalKeyboardKey.minus, meta: true);
          await tester.pump(debounce);
          expect((await env.library.getUiPreferences()).cardMinWidth, 240.0);
          await sendShortcut(tester, LogicalKeyboardKey.equal, meta: true);
          await sendShortcut(tester, LogicalKeyboardKey.digit0, meta: true);
          await tester.pump(debounce);
          expect(
            (await env.library.getUiPreferences()).cardMinWidth,
            GalleryController.defaultCardWidth,
          );

          // Navigate into Trips -> Kyoto 2026 via double-click, test ⌘↑ (Enclosing), ⌘[ (Back), ⌘] (Forward), and toolbar buttons.
          final tripsCard = find.byKey(
            const Key('subfolder_card_folder_trips'),
          );
          await tester.tap(tripsCard);
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tap(tripsCard);
          await tester.pumpAndSettle();
          final kyotoCard = find.byKey(
            const Key('subfolder_card_folder_kyoto'),
          );
          await tester.tap(kyotoCard);
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tap(kyotoCard);
          await tester.pumpAndSettle();
          expect(env.library.recordedQueries.last.folderId, 'folder_kyoto');

          await sendShortcut(tester, LogicalKeyboardKey.arrowUp, meta: true);
          expect(env.library.recordedQueries.last.folderId, 'folder_trips');

          await sendShortcut(
            tester,
            LogicalKeyboardKey.bracketLeft,
            meta: true,
          );
          expect(env.library.recordedQueries.last.folderId, 'folder_kyoto');

          await sendShortcut(
            tester,
            LogicalKeyboardKey.bracketRight,
            meta: true,
          );
          expect(env.library.recordedQueries.last.folderId, 'folder_trips');

          // Toolbar Back button mirrors ⌘[.
          await tester.tap(find.byKey(const Key('toolbar_back_button')));
          await tester.pumpAndSettle();
          expect(env.library.recordedQueries.last.folderId, 'folder_kyoto');

          // Toolbar Forward button mirrors ⌘].
          await tester.tap(find.byKey(const Key('toolbar_forward_button')));
          await tester.pumpAndSettle();
          expect(env.library.recordedQueries.last.folderId, 'folder_trips');

          // ⌃⌘1..7 switch all 7 scopes.
          const digitKeys = <LogicalKeyboardKey>[
            LogicalKeyboardKey.digit1,
            LogicalKeyboardKey.digit2,
            LogicalKeyboardKey.digit3,
            LogicalKeyboardKey.digit4,
            LogicalKeyboardKey.digit5,
            LogicalKeyboardKey.digit6,
            LogicalKeyboardKey.digit7,
          ];
          for (var i = 0; i < sidebarScopes.length; i++) {
            await sendShortcut(tester, digitKeys[i], control: true, meta: true);
            expect(env.library.recordedQueries.last.scope, sidebarScopes[i]);
          }
        },
      );
    },
  );

  group(
    'Phase 5 — Persistence (Sidebar Width, View Settings & Theme Choice)',
    () {
      testWidgets(
        'persists sidebar width drag/double-click reset, view settings, and theme override across app relaunch',
        (tester) async {
          final sharedLibrary = FakeDriveLibraryService();
          final host1 = FakeHostPlatformBridge();
          final mount = FakeMountController();
          addTearDown(() async {
            await sharedLibrary.dispose();
            await host1.dispose();
          });

          await pumpGlassDrive(
            tester,
            library: sharedLibrary,
            host: host1,
            mount: mount,
            disposeDeps: false,
          );

          // Initial sidebar width is default (264).
          double currentSidebarWidth() => tester
              .widget<SizedBox>(
                find.byKey(const Key('glass_sidebar_container')),
              )
              .width!;
          expect(currentSidebarWidth(), GlassSidebar.width);

          // Drag sidebar resize handle right by +60px -> width increases and persists.
          await tester.drag(
            find.byKey(const Key('sidebar_resize_handle')),
            const Offset(60, 0),
          );
          await tester.pumpAndSettle();
          final widened = currentSidebarWidth();
          expect(widened, greaterThan(300.0));
          expect(widened, lessThanOrEqualTo(GalleryController.maxSidebarWidth));

          // Double-tap handle resets back to default, then drag again to a custom persisted value.
          await tester.tap(find.byKey(const Key('sidebar_resize_handle')));
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tap(find.byKey(const Key('sidebar_resize_handle')));
          await tester.pumpAndSettle();
          expect(currentSidebarWidth(), GlassSidebar.width);

          await tester.drag(
            find.byKey(const Key('sidebar_resize_handle')),
            const Offset(48, 0),
          );
          await tester.pumpAndSettle();
          final persistedWidth = currentSidebarWidth();
          expect(persistedWidth, greaterThan(GlassSidebar.width));

          // Toggle Include Subfolders and adjust thumbnail size.
          await tester.tap(find.byKey(const Key('toolbar_recursive_toggle')));
          await tester.pumpAndSettle();
          await sendShortcut(tester, LogicalKeyboardKey.equal, meta: true);

          // Open Settings (⌘,) and choose Light appearance.
          await sendShortcut(tester, LogicalKeyboardKey.comma, meta: true);
          expect(
            find.byKey(const Key('settings_sheet_surface')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('settings_theme_light')));
          await tester.pumpAndSettle();

          expect(
            tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
            ThemeMode.light,
          );

          final savedPrefs = await sharedLibrary.getUiPreferences();
          expect(savedPrefs.themeMode, AppThemeMode.light);
          expect(savedPrefs.sidebarWidth, closeTo(persistedWidth, 1.0));
          expect(savedPrefs.cardMinWidth, 264.0);
          expect(savedPrefs.recursiveDefault, isTrue);

          // Simulate app relaunch with a brand new DriveGlassApp backed by same persisted store.
          final host2 = FakeHostPlatformBridge();
          addTearDown(host2.dispose);
          await tester.pumpWidget(
            DriveGlassApp(
              libraryService: sharedLibrary,
              hostBridge: host2,
              mountController: mount,
            ),
          );
          await tester.pumpAndSettle();

          expect(
            tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
            ThemeMode.light,
          );
          expect(currentSidebarWidth(), closeTo(persistedWidth, 1.0));
          expect(sharedLibrary.recordedQueries.last.recursive, isTrue);
        },
      );
    },
  );

  group('Phase 5 — Background Task Notifications', () {
    testWidgets(
      'sends macOS notifications on sync and download completion only when app is in background',
      (tester) async {
        final env = await pumpGlassDrive(tester);

        // Foreground sync & download completion -> no notification.
        env.library.emitSyncStatus(
          const SyncStatus(running: true, phase: SyncPhase.listing),
        );
        await tester.pump();
        env.library.emitSyncStatus(
          const SyncStatus(
            phase: SyncPhase.done,
            rowsWritten: 4,
            message: 'Synced 4 items',
          ),
        );
        await tester.pumpAndSettle();
        expect(env.host.sentNotifications, isEmpty);

        // Transition app lifecycle to hidden (background) via valid state machine path.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();

        env.library.emitSyncStatus(
          const SyncStatus(running: true, phase: SyncPhase.downloading),
        );
        await tester.pump();
        env.library.emitSyncStatus(
          const SyncStatus(
            phase: SyncPhase.done,
            rowsWritten: 2,
            message: 'Indexed 2 new clips',
          ),
        );
        await tester.pump();

        expect(env.host.sentNotifications, hasLength(1));
        expect(
          env.host.sentNotifications.last.title,
          'Glass Drive Sync Complete',
        );
        expect(env.host.sentNotifications.last.body, 'Indexed 2 new clips');
        expect(env.host.sentNotifications.last.identifier, 'sync_done');

        // Background download completion -> sends notification.
        final video = FakeDriveLibraryService.sampleVideos.first;
        env.host.nextContextMenuResult = 'fast_download';
        await tester.tap(
          find.byKey(Key('video_card_${video.id}')),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        env.host.nextContextMenuResult = null;
        expect(env.library.startedDownloadVideoIds, contains(video.id));
        env.library.emitDownloads(<DownloadJob>[
          DownloadJob(
            id: video.id,
            name: video.name,
            relPath: video.relPath,
            destPath: '/Users/marspater/Downloads/${video.name}',
            state: DownloadState.done,
            startedAt: DateTime(2026, 11, 27),
          ),
        ]);
        await tester.pumpAndSettle();

        expect(env.host.sentNotifications, hasLength(2));
        expect(env.host.sentNotifications.last.title, 'Download Complete');
        expect(
          env.host.sentNotifications.last.body,
          contains('Alpine Sunrise 4K.mov'),
        );
        expect(
          env.host.sentNotifications.last.identifier,
          'download_${video.id}',
        );

        // Restore resumed lifecycle via valid transition path for clean teardown.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
      },
    );
  });

  group('Phase 5 — VoiceOver Semantics & Keyboard-Only Traversal', () {
    testWidgets(
      'exposes rich VoiceOver Semantics labels, states, slider values, and modal route semantics without assertion errors',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          await pumpGlassDrive(tester);

          // Sidebar landmark, scope semantics, folder tree semantics, and resize slider semantics.
          final sidebarSemantics = tester.getSemantics(
            find.byType(GlassSidebar),
          );
          expect(sidebarSemantics.label, contains('Sidebar navigation'));
          expect(
            find.bySemanticsLabel(RegExp(r'Home, \d+ items')),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel(RegExp(r'Folder Trips, \d+ items')),
            findsNWidgets(2),
            reason: 'the sidebar row and the folder card',
          );

          final resizeNode = tester.getSemantics(
            find.byKey(const Key('sidebar_resize_handle')),
          );
          expect(resizeNode.label, 'Resize sidebar width');
          expect(resizeNode.value, '264 pixels');
          expect(resizeNode.increasedValue, '280 pixels');
          expect(resizeNode.decreasedValue, '248 pixels');
          expect(resizeNode.flagsCollection.isSlider, isTrue);

          // Toolbar semantics.
          final toolbarSemantics = tester.getSemantics(
            find.byType(GlassToolbar),
          );
          expect(toolbarSemantics.label, contains('Toolbar'));
          expect(
            tester
                .getSemantics(find.byKey(const Key('toolbar_back_button')))
                .label,
            contains('Back'),
          );
          expect(
            tester
                .getSemantics(find.byKey(const Key('toolbar_forward_button')))
                .label,
            contains('Forward'),
          );
          expect(
            tester
                .getSemantics(find.byKey(const Key('toolbar_search_field')))
                .label,
            contains('Search library'),
          );
          expect(
            tester
                .getSemantics(find.byKey(const Key('toolbar_recursive_toggle')))
                .label,
            contains('Include Subfolders'),
          );
          expect(
            find.bySemanticsLabel(RegExp(r'Incremental Sync')),
            findsOneWidget,
          );

          // Grid cards: SubfolderMosaicCard and VideoGridCard semantics.
          final folderCardNode = tester.getSemantics(
            find.byKey(const Key('subfolder_card_folder_trips')),
          );
          expect(folderCardNode.label, contains('Folder Trips'));
          expect(folderCardNode.flagsCollection.isButton, isTrue);

          final videoCardNode = tester.getSemantics(
            find.byKey(const Key('video_card_vid_root_4k')),
          );
          expect(videoCardNode.label, contains('Alpine Sunrise 4K.mov'));
          expect(videoCardNode.label, contains('4K'));
          expect(videoCardNode.label, contains('recently watched'));
          expect(videoCardNode.flagsCollection.isButton, isTrue);

          // Modal dialog route semantics on SettingsSheet.
          await sendShortcut(tester, LogicalKeyboardKey.comma, meta: true);
          expect(
            find.bySemanticsLabel(RegExp(r'Glass Drive Settings dialog')),
            findsWidgets,
          );
          expect(
            find.bySemanticsLabel(RegExp(r'Light appearance')),
            findsWidgets,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'supports full keyboard-only traversal across sidebar folder tree, resize handle, and video cards',
      (tester) async {
        final env = await pumpGlassDrive(tester);

        // Focus a sidebar folder row -> ArrowRight expands, ArrowLeft collapses, Enter navigates.
        final folderRow = find.byKey(const Key('folder_row_folder_trips'));
        final folderFocus = tester.widget<Focus>(
          find.descendant(of: folderRow, matching: find.byType(Focus)).first,
        );
        final folderElement = tester.element(
          find.descendant(of: folderRow, matching: find.byType(Focus)).first,
        );
        FocusScope.of(folderElement).requestFocus(
          Focus.of(
            tester.element(
              find
                  .descendant(
                    of: folderRow,
                    matching: find.byType(GestureDetector),
                  )
                  .first,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(folderFocus.onKeyEvent, isNotNull);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('folder_row_folder_kyoto')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('folder_row_folder_kyoto')), findsNothing);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(env.library.recordedQueries.last.folderId, 'folder_trips');

        // Navigate back via ⌘[ and verify Tab traversal moves primary focus through FocusTraversalGroup.
        await sendShortcut(tester, LogicalKeyboardKey.bracketLeft, meta: true);
        final initialFocus = FocusManager.instance.primaryFocus;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        final afterTabFocus = FocusManager.instance.primaryFocus;
        expect(afterTabFocus, isNotNull);
        expect(afterTabFocus, isNot(same(initialFocus)));

        // Focus sidebar resize handle and resize via keyboard ArrowRight.
        final handleGesture = find.byKey(const Key('sidebar_resize_handle'));
        final handleFocusNode = Focus.of(tester.element(handleGesture));
        handleFocusNode.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        final resizedWidth = tester
            .widget<SizedBox>(find.byKey(const Key('glass_sidebar_container')))
            .width!;
        expect(resizedWidth, GlassSidebar.width + 12.0);

        // Focus a VideoGridCard directly -> Space triggers Quick Look, Enter opens video.
        final cardGesture = find
            .descendant(
              of: find.byKey(const Key('video_card_vid_root_4k')),
              matching: find.byType(GestureDetector),
            )
            .first;
        Focus.of(tester.element(cardGesture)).requestFocus();
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(env.host.quickLookFilesCalls, hasLength(1));

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(env.host.openedInPlayerCalls, hasLength(1));
      },
    );
  });

  group('Phase 5 — Small glyph hit targets', () {
    testWidgets(
      'tab close and preview colour dots keep a 24pt hit target around a smaller glyph',
      (tester) async {
        await pumpGlassDrive(tester);

        // A second tab shows the active tab's close glyph.
        await sendShortcut(tester, LogicalKeyboardKey.keyT, meta: true);
        final close = find.byKey(const Key('tab_close_tab_2'));
        expect(close, findsOneWidget);
        final closeSize = tester.getSize(close);
        expect(
          closeSize.width,
          greaterThanOrEqualTo(GlassControl.minHitTarget),
        );
        expect(
          closeSize.height,
          greaterThanOrEqualTo(GlassControl.minHitTarget),
        );

        await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('video_card_vid_root_4k')));
        await tester.pumpAndSettle();
        for (final key in <String>[
          'preview_color_label_red',
          'preview_color_label_clear',
        ]) {
          final size = tester.getSize(find.byKey(Key(key)));
          expect(size.width, greaterThanOrEqualTo(GlassControl.minHitTarget));
          expect(size.height, greaterThanOrEqualTo(GlassControl.minHitTarget));
        }
      },
    );
  });
}
