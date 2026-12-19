import 'package:drive_glass/core/platform/glass_environment.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/analytics_view.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/glass_sidebar.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:drive_glass/ui/widgets/native_menu_trigger.dart';
import 'package:drive_glass/ui/widgets/tab_strip.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../tasks/fakes.dart';
import 'fakes.dart';

void main() {
  group('toast action contrast', () {
    final accents = <Color>[
      DriveGlassPalette.defaultAccentP3,
      const Color(0xFF0A84FF),
      const Color(0xFF1A237E),
      const Color(0xFFFFD60A),
    ];

    for (final brightness in Brightness.values) {
      for (final accent in accents) {
        test(
          'toastActionText meets 4.5:1 on overlaySurface ($brightness, $accent)',
          () {
            final palette = brightness == Brightness.dark
                ? DriveGlassPalette.dark(accent)
                : DriveGlassPalette.light(accent);
            final backdrop = Color.alphaBlend(
              palette.overlaySurface,
              (palette.isDark
                      ? palette.canvasBackground
                      : const Color(0xFFFFFFFF))
                  .withValues(colorSpace: palette.overlaySurface.colorSpace),
            );
            expect(
              wcagContrastRatio(palette.toastActionText, backdrop),
              greaterThanOrEqualTo(4.5),
            );
            expect(
              wcagContrastRatio(GlassMedia.onMedia, backdrop),
              greaterThanOrEqualTo(4.5),
            );
          },
        );
      }
    }
  });

  group('semantics & focus regressions', () {
    testWidgets('GlassBadge(liveRegion: true) excludes duplicate child text', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.dark,
              accentColor: const Color(0xFF007AFF),
            ),
            home: const Scaffold(
              body: Center(
                child: GlassBadge(
                  label: '4K',
                  color: Color(0xFFFFD60A),
                  liveRegion: true,
                ),
              ),
            ),
          ),
        );

        final node = tester.getSemantics(find.byType(GlassBadge));
        expect(node.label, '4K');
        expect(node.flagsCollection.isLiveRegion, isTrue);
        expect(node.childrenCount, 0);
      } finally {
        handle.dispose();
      }
    });

    testWidgets('NativeMenuTrigger suppresses redundant tooltip semantics', (
      tester,
    ) async {
      final host = FakeHostPlatformBridge();
      addTearDown(host.dispose);
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.dark,
              accentColor: const Color(0xFF007AFF),
            ),
            home: Scaffold(
              body: Center(
                child: NativeMenuTrigger(
                  hostBridge: host,
                  semanticLabel: 'Sort videos',
                  tooltip: 'Sort options',
                  items: const [],
                  onSelected: (_) {},
                  child: const Text('Sort'),
                ),
              ),
            ),
          ),
        );

        final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
        expect(tooltip.excludeFromSemantics, isTrue);
        final node = tester.getSemantics(find.byType(NativeMenuTrigger));
        expect(node.label, contains('Sort videos'));
        expect(node.label, isNot(contains('Sort options')));
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
      'TabStrip exposes custom semantics actions and scales height with text',
      (tester) async {
        final host = FakeHostPlatformBridge();
        addTearDown(host.dispose);
        final handle = tester.ensureSemantics();
        try {
          final tabs = <BrowserTabState>[
            const BrowserTabState(id: 't1', title: 'My Drive'),
            const BrowserTabState(id: 't2', title: 'Trips'),
          ];

          Widget buildStrip(double textScale) => MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.dark,
              accentColor: const Color(0xFF007AFF),
            ),
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
              child: Scaffold(
                body: TabStrip(
                  tabs: tabs,
                  activeTabIndex: 0,
                  canReopenClosedTab: true,
                  hostBridge: host,
                  onSelectTab: (_) {},
                  onNewTab: () {},
                  onCloseTab: (_) {},
                  onDuplicateTab: (_) {},
                  onReorderTab: (_, _) {},
                  onReopenClosedTab: () {},
                ),
              ),
            ),
          );

          await tester.pumpWidget(buildStrip(1.0));
          final baseHeight = tester
              .getSize(find.byKey(const Key('tab_item_t1')))
              .height;
          final node = tester.getSemantics(
            find.bySemanticsLabel(RegExp('Tab 1 of 2')),
          );
          final actionLabels = node
              .getSemanticsData()
              .customSemanticsActionIds!
              .map((id) => CustomSemanticsAction.getAction(id)?.label)
              .toSet();
          expect(
            actionLabels,
            containsAll(<String>[
              'Duplicate Tab',
              'Move Tab Right',
              'Close Tab',
              'Reopen Closed Tab',
            ]),
          );

          await tester.pumpWidget(buildStrip(1.5));
          await tester.pumpAndSettle();
          final scaledHeight = tester
              .getSize(find.byKey(const Key('tab_item_t1')))
              .height;
          expect(scaledHeight, greaterThan(baseHeight));
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'AnalyticsView pairs quota warnings with icon and text when differentiating without color',
      (tester) async {
        final host = FakeHostPlatformBridge();
        addTearDown(host.dispose);
        const analytics = StorageAnalyticsData(
          totalIndexedBytes: 920,
          totalFiles: 10,
          totalFolders: 1,
          quota: StorageQuotaInfo(usedBytes: 920, limitBytes: 1000),
          categories: <StorageCategorySlice>[],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.dark,
              accentColor: const Color(0xFF007AFF),
            ),
            home: GlassEnvironment(
              differentiateWithoutColor: true,
              child: Scaffold(
                body: AnalyticsView(data: analytics, onRefresh: () {}),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Critical'), findsOneWidget);
        expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      },
    );

    testWidgets(
      'DriveGlassApp root MotionScope follows hostBridge.windowActive',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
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
            themeMode: ThemeMode.dark,
          ),
        );
        await tester.pumpAndSettle();

        // Single MotionScope driven by windowActive.
        expect(find.byType(MotionScope), findsOneWidget);
        expect(
          tester.widget<MotionScope>(find.byType(MotionScope)).isWindowActive,
          isTrue,
        );

        host.emitWindowActive(false);
        await tester.pump();
        expect(
          tester.widget<MotionScope>(find.byType(MotionScope)).isWindowActive,
          isFalse,
        );
      },
    );

    testWidgets('GlassFavoriteHeart settles on live Reduce Motion toggle', (
      tester,
    ) async {
      Widget buildHeart({required bool reduced, required bool starred}) =>
          MaterialApp(
            home: GlassEnvironment(
              motion: reduced ? GlassMotionData.none : GlassMotionData.full,
              child: Scaffold(
                body: Center(
                  child: GlassFavoriteHeart(
                    starred: starred,
                    activeColor: Colors.red,
                    inactiveColor: Colors.grey,
                    burstColor: Colors.amber,
                    size: 24,
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(buildHeart(reduced: false, starred: false));
      await tester.pumpWidget(buildHeart(reduced: false, starred: true));
      await tester.pump(const Duration(milliseconds: 50));

      // Live toggle to Reduce Motion settles without error.
      await tester.pumpWidget(buildHeart(reduced: true, starred: true));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'sidebar meets text contrast and labeled tap target guidelines',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final lib = FakeDriveLibraryService();
        final host = FakeHostPlatformBridge();
        final centre = TaskCentre(runners: [FakeRunner('download')]);
        final controller = GalleryController(
          libraryService: lib,
          hostBridge: host,
          mountController: FakeMountController(),
          taskCentre: centre,
        );
        await controller.initialize();
        addTearDown(() async {
          controller.dispose();
          centre.dispose();
          await lib.dispose();
          await host.dispose();
        });

        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: DriveGlassTheme.build(
                brightness: Brightness.dark,
                accentColor: const Color(0xFF007AFF),
              ),
              home: Scaffold(
                body: GlassSidebar(controller: controller, hostBridge: host),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        } finally {
          handle.dispose();
        }
      },
    );
  });

  test('BrowserState.dispose cancels pending search debounce timer', () async {
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    final centre = TaskCentre(runners: [FakeRunner('download')]);
    final controller = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    await controller.initialize();
    await Future<void>.delayed(Duration.zero);

    final queriesBefore = lib.recordedQueries.length;
    controller.browser.setSearchQueryDebounced('pending query');
    controller.dispose();

    await Future<void>.delayed(
      BrowserState.searchDebounceDuration + const Duration(milliseconds: 80),
    );
    expect(lib.recordedQueries.length, queriesBefore);

    centre.dispose();
    await lib.dispose();
    await host.dispose();
  });
}
