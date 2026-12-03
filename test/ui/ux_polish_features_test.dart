import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/library_database.dart';
import 'package:drive_glass/data/smart_search_parser.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/file_artwork.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/glass_sidebar.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:drive_glass/ui/widgets/preview_panel.dart';
import 'package:drive_glass/ui/widgets/settings_sheet.dart';
import 'package:drive_glass/ui/widgets/subfolder_card.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  Future<
    ({
      FakeDriveLibraryService lib,
      FakeHostPlatformBridge host,
      FakeFileOps ops,
      GalleryController controller,
    })
  >
  pumpShell(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
    FakeHostPlatformBridge? bridge,
    List<DriveFile>? videos,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final lib = FakeDriveLibraryService(videos: videos);
    final host = bridge ?? FakeHostPlatformBridge();
    final ops = FakeFileOps();
    final centre = TaskCentre(runners: const []);
    final controller = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () =>
          (ops: ops, uploads: FakeUploads(), drive: FakeShareDrive()),
    );
    addTearDown(() async {
      controller.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });

    unawaited(controller.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF0A84FF),
        ),
        home: MotionScope(
          child: DriveGlassShell(controller: controller, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (lib: lib, host: host, ops: ops, controller: controller);
  }

  group('Item 1: Open With visible on the very first right-click', () {
    testWidgets('uses fast extension lookup on first right-click', (
      tester,
    ) async {
      final host =
          FakeHostPlatformBridge(defaultOpenWithApps: const <OpenWithApp>[])
            ..openWithAppsByExtension = <String, List<OpenWithApp>>{
              'mov': const <OpenWithApp>[
                OpenWithApp(
                  name: 'IINA',
                  path: '/Applications/IINA.app',
                  bundleId: 'com.colliderli.iina',
                  isDefault: true,
                ),
                OpenWithApp(
                  name: 'VLC',
                  path: '/Applications/VLC.app',
                  bundleId: 'org.videolan.vlc',
                ),
              ],
            };
      await pumpShell(tester, bridge: host);

      final card = find.byKey(const Key('video_card_vid_root_4k'));
      await tester.tap(card, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();

      expect(host.contextMenuCalls, hasLength(1));
      expect(host.contextMenuCalls.single.openWithApps, hasLength(2));
      expect(host.contextMenuCalls.single.openWithApps.first.name, 'IINA');
    });
  });

  group('Item 2 & 5: Folder context menu (Open in New Tab, Get Info, Move to Trash) & Folder Details', () {
    testWidgets(
      'grid folder context menu offers Open in New Tab, Get Info, and Move to Trash',
      (tester) async {
        final env = await pumpShell(tester);
        final folderCard = find.byKey(const Key('subfolder_card_folder_trips'));
        expect(folderCard, findsOneWidget);

        // 1. Open in New Tab
        env.host.nextContextMenuResult = 'open_in_new_tab';
        await tester.tap(folderCard, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        final menuIds = env.host.contextMenuCalls.last.items
            .map((e) => e.id)
            .toList();
        expect(menuIds, contains('open_in_new_tab'));
        expect(menuIds, contains('get_info'));
        expect(menuIds, contains('trash'));
        expect(env.controller.tabs.length, 2);
        expect(env.controller.query.folderId, 'folder_trips');

        // Switch back to Tab 0 for Get Info + Trash assertions.
        env.controller.selectTab(0);
        await tester.pumpAndSettle();

        // 2. Get Info on folder shows Folder details + item count + Open in New Tab pill
        env.host.nextContextMenuResult = 'get_info';
        await tester.tap(folderCard, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('file_details_panel')), findsOneWidget);
        expect(find.text('Folder details'), findsOneWidget);
        expect(find.byKey(const Key('details_value_Items')), findsOneWidget);
        expect(find.byKey(const Key('details_open_new_tab')), findsOneWidget);

        // 3. Move to Trash on folder calls FileOperationsService.trash
        env.host.nextContextMenuResult = 'trash';
        await tester.tap(folderCard, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        expect(env.ops.calls, contains('trash folder_trips'));
      },
    );

    testWidgets(
      'sidebar folder right-click supports Get Info and Open in New Tab',
      (tester) async {
        final env = await pumpShell(tester);
        final sidebarFolder = find.byKey(const Key('folder_row_folder_trips'));
        expect(sidebarFolder, findsOneWidget);

        env.host.nextContextMenuResult = 'get_info';
        await tester.tap(sidebarFolder, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('file_details_panel')), findsOneWidget);
        expect(find.text('Folder details'), findsOneWidget);
        expect(find.byKey(const Key('details_name')), findsOneWidget);

        env.host.nextContextMenuResult = 'open_in_new_tab';
        await tester.tap(sidebarFolder, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        expect(env.controller.tabs.length, 2);
        expect(env.controller.query.folderId, 'folder_trips');
      },
    );
  });

  group('Item 3: File-type artwork & folder artwork variants', () {
    test('FileArtworkSpec resolves bespoke archetypes for popular formats', () {
      expect(
        FileArtworkSpec.resolve(
          mimeType: 'application/vnd.google-apps.document',
          fileName: 'Spec',
        ).kind,
        FileArtworkKind.googleDoc,
      );
      expect(
        FileArtworkSpec.resolve(
          mimeType: 'application/vnd.google-apps.spreadsheet',
          fileName: 'Budget',
        ).kind,
        FileArtworkKind.googleSheet,
      );
      expect(
        FileArtworkSpec.resolve(
          mimeType: 'application/vnd.google-apps.presentation',
          fileName: 'Deck',
        ).kind,
        FileArtworkKind.googleSlides,
      );
      expect(
        FileArtworkSpec.resolve(
          mimeType: 'application/pdf',
          fileName: 'Invoice.pdf',
        ).kind,
        FileArtworkKind.pdf,
      );
      expect(
        FileArtworkSpec.resolve(
          mimeType: 'application/zip',
          fileName: 'Release.zip',
        ).kind,
        FileArtworkKind.archive,
      );
      expect(
        FileArtworkSpec.resolve(
          mimeType: 'audio/mpeg',
          fileName: 'Track.mp3',
        ).kind,
        FileArtworkKind.audio,
      );
      expect(
        FileArtworkSpec.resolve(
          mimeType: 'text/plain',
          fileName: 'main.dart',
        ).kind,
        FileArtworkKind.code,
      );
    });

    test('GlassFolderArtPalette offers 12 tones and 6 motifs', () {
      expect(GlassFolderArtPalette.tones.length, greaterThanOrEqualTo(12));
      expect(FolderArtMotif.values.length, 6);
      expect(
        LiquidGlassFolderArt.motifFor(seed: 1, folderName: 'Work Docs'),
        FolderArtMotif.documentSheet,
      );
      expect(
        LiquidGlassFolderArt.motifFor(seed: 1, folderName: 'Film Clips'),
        FolderArtMotif.playLens,
      );
      expect(
        LiquidGlassFolderArt.motifFor(seed: 1, folderName: 'Camera Photos'),
        FolderArtMotif.apertureRings,
      );
      expect(
        LiquidGlassFolderArt.motifFor(seed: 1, folderName: 'Old Archive'),
        FolderArtMotif.stackedLayers,
      );
      // Whole-token matching must not false-match substrings like "old" in
      // "Folder 2", "work" in "Homework", "top" in "Desktop", "star" in "Start".
      final seed0Default = LiquidGlassFolderArt.motifFor(seed: 0);
      expect(
        LiquidGlassFolderArt.motifFor(seed: 0, folderName: 'Folder 2'),
        seed0Default,
      );
      expect(
        LiquidGlassFolderArt.motifFor(seed: 0, folderName: 'Homework'),
        seed0Default,
      );
      expect(
        LiquidGlassFolderArt.motifFor(seed: 0, folderName: 'Desktop'),
        seed0Default,
      );
      expect(
        LiquidGlassFolderArt.motifFor(seed: 0, folderName: 'Start'),
        seed0Default,
      );
      expect(
        LiquidGlassFolderArt.motifFor(seed: 0, folderName: 'Pasta'),
        seed0Default,
      );
    });

    testWidgets(
      'Google Docs/Sheets/Slides render GlassFileArtwork in All Files',
      (tester) async {
        DriveFile docFile(String id, String name, String mime) => DriveFile(
          id: id,
          name: name,
          parentId: 'root',
          relPath: name,
          inMyDrive: true,
          mimeType: mime,
          size: 0,
          modifiedTime: '2026-12-01T10:00:00Z',
          durationMs: 0,
          width: 0,
          height: 0,
          thumbStatus: 'none',
          lastOpened: 0,
        );

        await pumpShell(
          tester,
          videos: <DriveFile>[
            docFile(
              'gdoc_1',
              'Roadmap',
              'application/vnd.google-apps.document',
            ),
            docFile(
              'gsheet_1',
              'Q4 Budget',
              'application/vnd.google-apps.spreadsheet',
            ),
            docFile(
              'gslide_1',
              'Launch Deck',
              'application/vnd.google-apps.presentation',
            ),
          ],
        );

        await tester.tap(find.byKey(const Key('scope_allFiles')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('file_glyph_gdoc_1')), findsOneWidget);
        expect(find.byKey(const Key('file_glyph_gsheet_1')), findsOneWidget);
        expect(find.byKey(const Key('file_glyph_gslide_1')), findsOneWidget);
        expect(find.text('DOCS'), findsOneWidget);
        expect(find.text('SHEETS'), findsOneWidget);
        expect(find.text('SLIDES'), findsOneWidget);
      },
    );
  });

  group('Item 4: Circular-arrow refresh spin animation', () {
    testWidgets(
      'Settings Refresh Diagnostics button spins on press and settles cleanly',
      (tester) async {
        final lib = FakeDriveLibraryService();
        final host = FakeHostPlatformBridge();
        final centre = TaskCentre(runners: const []);
        final controller = GalleryController(
          libraryService: lib,
          hostBridge: host,
          mountController: FakeMountController(),
          taskCentre: centre,
        );
        addTearDown(() async {
          controller.dispose();
          centre.dispose();
          await lib.dispose();
          await host.dispose();
        });
        await controller.initialize();

        await tester.pumpWidget(
          MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.dark,
              accentColor: const Color(0xFF0A84FF),
            ),
            home: MotionScope(
              child: Scaffold(
                body: Center(
                  child: SettingsSheet(
                    controller: controller,
                    hostBridge: host,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final refreshBtn = find.byKey(
          const Key('settings_refresh_diagnostics_button'),
        );
        expect(refreshBtn, findsOneWidget);
        // Icon-only GlassSpinRefreshPill preserves square icon-only pill metrics.
        final refreshPill = tester.widget<GlassPill>(
          find.descendant(of: refreshBtn, matching: find.byType(GlassPill)),
        );
        expect(refreshPill.iconOnly, isTrue);
        await tester.tap(refreshBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));

        final rotation = tester.widget<RotationTransition>(
          find.descendant(
            of: refreshBtn,
            matching: find.byType(RotationTransition),
          ),
        );
        expect(rotation.turns.value, greaterThan(0.05));
        expect(rotation.turns.value, lessThan(1.0));

        await tester.pumpAndSettle();
        expect(rotation.turns.value, closeTo(0.0, 0.01));
      },
    );
  });

  group('Item 6: Favorite heart animation', () {
    testWidgets(
      'GlassFavoriteHeart animates add burst and remove recoil cleanly',
      (tester) async {
        var starred = false;
        late StateSetter setHostState;
        await tester.pumpWidget(
          MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.dark,
              accentColor: const Color(0xFF0A84FF),
            ),
            home: MotionScope(
              child: Scaffold(
                body: Center(
                  child: StatefulBuilder(
                    builder: (context, setState) {
                      setHostState = setState;
                      return GlassFavoriteHeart(
                        starred: starred,
                        size: 16,
                        activeColor: const Color(0xFFFF453A),
                        inactiveColor: const Color(0xFFFFFFFF),
                        burstColor: const Color(0xFFFF453A),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );

        expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

        // Add to favorites
        setHostState(() => starred = true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
        await tester.pumpAndSettle();

        // Remove from favorites
        setHostState(() => starred = false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 110));
        expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
        await tester.pumpAndSettle();
      },
    );
  });

  group('Item 7 & 8: Get Info gap matches Preview & Organize, and hides it when opened', () {
    testWidgets(
      'Get Info hides Preview & Organize when opened and uses the exact same tile-to-panel gap',
      (tester) async {
        final env = await pumpShell(tester);
        final grid = find.byKey(const Key('gallery_scroll_view'));
        final card = find.byKey(const Key('video_card_vid_root_4k'));

        await tester.tap(card);
        await tester.pumpAndSettle();

        // Open Preview & Organize first and record its grid-right-to-panel-left gap.
        env.controller.setPreviewPanelOpen(true);
        await tester.pumpAndSettle();
        expect(find.byType(PreviewPanel), findsOneWidget);
        final previewGap =
            tester.getTopLeft(find.byType(PreviewPanel)).dx -
            tester.getTopRight(grid).dx;

        // Pressing Get Info must hide Preview & Organize and reveal FileDetailsPanel.
        env.controller.openInspector(
          FakeDriveLibraryService.sampleVideos.first,
        );
        await tester.pumpAndSettle();
        expect(env.controller.previewPanelOpen, isFalse);
        expect(find.byType(PreviewPanel), findsNothing);
        expect(find.byKey(const Key('file_details_panel')), findsOneWidget);

        // The distance between the grid tiles and FileDetailsPanel must match PreviewPanel.
        final detailsGap =
            tester.getTopLeft(find.byKey(const Key('file_details_panel'))).dx -
            tester.getTopRight(grid).dx;
        expect(detailsGap, closeTo(previewGap, 1.0));
      },
    );
  });

  group('Item 9: Smooth sidebar collapse & reappear animation', () {
    testWidgets(
      'sidebar animates smoothly across intermediate widths and unmounts when closed',
      (tester) async {
        final env = await pumpShell(tester);
        expect(find.byType(GlassSidebar), findsOneWidget);

        final fullWidth = tester
            .getSize(
              find
                  .ancestor(
                    of: find.byType(GlassSidebar),
                    matching: find.byType(ClipRect),
                  )
                  .first,
            )
            .width;

        env.controller.toggleSidebarCollapsed();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // Mid-animation: sidebar is still visible and partially collapsed!
        expect(find.byType(GlassSidebar), findsOneWidget);
        final midWidth = tester
            .getSize(
              find
                  .ancestor(
                    of: find.byType(GlassSidebar),
                    matching: find.byType(ClipRect),
                  )
                  .first,
            )
            .width;
        expect(midWidth, greaterThan(1.0));
        expect(midWidth, lessThan(fullWidth - 1.0));

        await tester.pumpAndSettle();
        expect(find.byType(GlassSidebar), findsNothing);

        // Reappear animates smoothly back to full width.
        env.controller.toggleSidebarCollapsed();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.byType(GlassSidebar), findsOneWidget);
        await tester.pumpAndSettle();
      },
    );
  });

  group('Sidebar toggle reflows the grid once', () {
    testWidgets('the column count changes at the first frame only', (
      tester,
    ) async {
      final env = await pumpShell(tester);
      final pane = find.byKey(const Key('content_top_scroll_scrim'));
      final openColumns = env.controller.browser.gridCrossAxisCount;
      final openWidth = tester.getSize(pane).width;

      for (final collapsing in <bool>[true, false]) {
        env.controller.toggleSidebarCollapsed();
        await tester.pump();
        final first = env.controller.browser.gridCrossAxisCount;
        final firstWidth = tester.getSize(pane).width;
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(env.controller.browser.gridCrossAxisCount, first);
          expect(tester.getSize(pane).width, closeTo(firstWidth, 0.1));
        }
        await tester.pumpAndSettle();
        expect(env.controller.browser.gridCrossAxisCount, first);
        // Settled: the pane fills exactly the space beside the sidebar.
        expect(tester.getSize(pane).width, closeTo(firstWidth, 0.1));
        expect(tester.getTopRight(pane).dx, closeTo(1440, 0.1));
        if (collapsing) {
          expect(first, greaterThan(openColumns));
          expect(tester.getTopLeft(pane).dx, closeTo(0, 0.1));
        } else {
          expect(first, openColumns);
          expect(firstWidth, closeTo(openWidth, 0.1));
        }
      }
    });
  });

  group('Search popover opens in place', () {
    testWidgets('its left edge does not move while the capsule widens', (
      tester,
    ) async {
      final env = await pumpShell(tester);
      env.controller.openSearchPopover();
      await tester.tap(find.byType(EditableText).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final surface = find.byKey(const Key('search_popover_surface'));
      expect(surface, findsOneWidget);
      // Opaque from the first moving frame: glass cannot draw under a fade.
      final fade = tester.widget<FadeTransition>(
        find.ancestor(of: surface, matching: find.byType(FadeTransition)).first,
      );
      expect(fade.opacity.value, 1.0);
      final left = tester.getTopLeft(surface).dx;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getTopLeft(surface).dx, closeTo(left, 3.5));
      }
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(surface).dx, closeTo(left, 3.5));
    });
  });

  group('Item 10: Expanded search quick filters & SQLite execution', () {
    test('rating comparisons parse to a range', () {
      expect(SmartSearchParser.parse('rating:>3').minRating, 4);
      expect(SmartSearchParser.parse('rating:>=4').minRating, 4);
      expect(SmartSearchParser.parse('rating:5').minRating, 5);
      expect(SmartSearchParser.parse('rating:<3').maxRating, 2);
      expect(SmartSearchParser.parse('rating:<=3').maxRating, 3);
      expect(SmartSearchParser.parse('rating:<3').freeTerms, isEmpty);
    });

    test('SmartSearchParser parses all new quick filter tokens', () {
      final parsed = SmartSearchParser.parse(
        '4k landscape short fav 5star unwatched 7d type:pdf shared',
      );
      expect(parsed.resolutions, contains('4k'));
      expect(parsed.orientations, contains('landscape'));
      expect(parsed.maxDurationMs, 5 * 60 * 1000);
      expect(parsed.starredFilter, isTrue);
      expect(parsed.minRating, 5);
      expect(parsed.watchedFilter, isFalse);
      expect(parsed.modifiedWithinDays, 7);
      expect(parsed.fileKinds, contains('pdf'));
      expect(parsed.sharedOnly, isTrue);
    });

    test(
      'LibraryDatabase executes fav, 5star, type:pdf, and shared filters',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'gd_quickfilter_test_',
        );
        addTearDown(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
        final dbPath = '${dir.path}/index.sqlite';
        final raw = openLibraryDatabase(dbPath);
        ensureLibrarySchema(raw);

        final nowIso = DateTime.now().toUtc().toIso8601String();
        raw.execute(
          "INSERT INTO folders(id, name, parent_id, rel_path, in_my_drive, trashed) "
          "VALUES ('root', 'My Drive', NULL, '', 1, 0)",
        );
        raw.execute(
          "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, duration_ms, width, height, starred, shared, trashed) "
          "VALUES ('f_pdf', 'Report.pdf', 'root', 'Report.pdf', 1, 'application/pdf', 4096, ?, 0, 0, 0, 1, 1, 0)",
          [nowIso],
        );
        raw.execute(
          "INSERT INTO files(id, name, parent_id, rel_path, in_my_drive, mime_type, size, modified_time, duration_ms, width, height, starred, shared, trashed) "
          "VALUES ('f_vid', 'Clip.mp4', 'root', 'Clip.mp4', 1, 'video/mp4', 100000, ?, 120000, 3840, 2160, 0, 0, 0)",
          [nowIso],
        );
        raw.execute(
          "INSERT INTO file_local(file_id, thumb_status, last_opened, rating) VALUES ('f_pdf', 'none', 0, 5)",
        );
        raw.execute(
          "INSERT INTO file_local(file_id, thumb_status, last_opened, rating) VALUES ('f_vid', 'ok', 0, 2)",
        );
        raw.close();

        final db = LibraryDatabase(
          dbPath: dbPath,
          thumbsDirPath: '${dir.path}/thumbs',
        )..initialize();
        addTearDown(db.close);

        final favPdf = db.queryFiles(
          const FileQuery(
            scope: LibraryScope.allFiles,
            searchQuery: 'fav 5star type:pdf shared 7d',
          ),
        );
        expect(favPdf.files.map((f) => f.id).toList(), <String>['f_pdf']);

        final onlyVideos = db.queryFiles(
          const FileQuery(
            scope: LibraryScope.allFiles,
            searchQuery: 'type:video 4k short unwatched',
          ),
        );
        expect(onlyVideos.files.map((f) => f.id).toList(), <String>['f_vid']);
      },
    );

    testWidgets('a quick filter leaves a quoted phrase whole', (tester) async {
      final env = await pumpShell(tester);
      await tester.tap(find.byKey(const Key('toolbar_search_field')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('toolbar_search_field')),
        '"my 4k clip"',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('search_chip_4K')));
      await tester.pumpAndSettle();
      expect(env.controller.query.searchQuery, '"my 4k clip" 4k');
    });

    testWidgets(
      'SearchPopover renders expanded quick filters and toggles tokens smoothly',
      (tester) async {
        final env = await pumpShell(tester);
        await tester.tap(find.byKey(const Key('toolbar_search_field')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('search_chip_4K')), findsOneWidget);
        expect(find.byKey(const Key('search_chip_Landscape')), findsOneWidget);
        expect(
          find.byKey(const Key('search_chip_Short (<5m)')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('search_chip_>1GB')), findsOneWidget);
        expect(find.byKey(const Key('search_chip_Favorites')), findsOneWidget);
        expect(find.byKey(const Key('search_chip_5 Stars')), findsOneWidget);
        expect(find.byKey(const Key('search_chip_Unwatched')), findsOneWidget);
        expect(
          find.byKey(const Key('search_chip_Recent (7d)')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('search_chip_Docs')), findsOneWidget);
        expect(find.byKey(const Key('search_chip_PDFs')), findsOneWidget);
        expect(find.byKey(const Key('search_chip_Shared')), findsOneWidget);

        await tester.tap(find.byKey(const Key('search_chip_Favorites')));
        await tester.pumpAndSettle();
        expect(env.controller.query.searchQuery, 'fav');

        // Watched and Unwatched exclude each other.
        await tester.tap(find.byKey(const Key('search_chip_Watched')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('search_chip_Unwatched')));
        await tester.pumpAndSettle();
        expect(env.controller.query.searchQuery, 'fav unwatched');

        await tester.tap(find.byKey(const Key('search_clear_filters_button')));
        await tester.pumpAndSettle();
        expect(env.controller.query.searchQuery, isEmpty);
      },
    );
  });
}
