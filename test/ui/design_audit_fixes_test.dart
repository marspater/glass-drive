import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:drive_glass/ui/widgets/settings_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  group('Prominent button contrast (DriveGlassPalette.accentFill)', () {
    test(
      'dark mode Apple Blue (#0A84FF) produces white ink with >=4.5:1 ratio',
      () {
        final palette = DriveGlassPalette.dark(const Color(0xFF0A84FF));
        expect(palette.onFill(palette.accentFill), palette.onAccent);
        expect(
          wcagContrastRatio(palette.onAccent, palette.accentFill),
          greaterThanOrEqualTo(4.5),
        );
      },
    );

    test(
      'light mode Apple Blue (#007AFF) produces white ink with >=4.5:1 ratio',
      () {
        final palette = DriveGlassPalette.light(const Color(0xFF007AFF));
        expect(palette.onFill(palette.accentFill), palette.onAccent);
        expect(
          wcagContrastRatio(palette.onAccent, palette.accentFill),
          greaterThanOrEqualTo(4.5),
        );
      },
    );

    test('very bright yellow accent keeps dark ink for legibility', () {
      final palette = DriveGlassPalette.dark(const Color(0xFFFFD60A));
      expect(palette.accentFill, const Color(0xFFFFD60A));
      expect(palette.onFill(palette.accentFill), DriveGlassPalette.darkInk);
    });

    testWidgets(
      'prominent GlassPill on dark #0A84FF accent renders crisp white text',
      (tester) async {
        final palette = DriveGlassPalette.dark(const Color(0xFF0A84FF));
        await tester.pumpWidget(
          MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.dark,
              accentColor: const Color(0xFF0A84FF),
            ),
            home: Scaffold(
              body: Center(
                child: GlassPill(
                  key: const Key('prominent_blue_pill'),
                  prominent: true,
                  icon: Icons.refresh_rounded,
                  label: 'Restart / Remount',
                  onTap: () {},
                ),
              ),
            ),
          ),
        );

        final labelEl = tester.element(find.text('Restart / Remount'));
        final iconEl = tester.element(find.byIcon(Icons.refresh_rounded));
        expect(DefaultTextStyle.of(labelEl).style.color, palette.onAccent);
        expect(IconTheme.of(iconEl).color, palette.onAccent);
      },
    );
  });

  group('Sidebar collapsible STORAGE and SMART FOLDERS categories', () {
    Future<
      ({
        FakeDriveLibraryService lib,
        FakeHostPlatformBridge host,
        GalleryController controller,
      })
    >
    pumpShell(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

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
      return (lib: lib, host: host, controller: controller);
    }

    testWidgets(
      'STORAGE section rolls up to hide Duplicates/Analytics/Cleanup and unhides on click',
      (tester) async {
        final env = await pumpShell(tester);

        expect(find.byKey(const Key('nav_duplicates')), findsOneWidget);
        expect(find.byKey(const Key('nav_analytics')), findsOneWidget);
        expect(find.byKey(const Key('nav_cleanup')), findsOneWidget);
        expect(find.text('DRIVE QUOTA'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('sidebar_storage_section_toggle')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('nav_duplicates')), findsNothing);
        expect(find.byKey(const Key('nav_analytics')), findsNothing);
        expect(find.byKey(const Key('nav_cleanup')), findsNothing);
        expect(env.controller.storageSectionCollapsed, isTrue);
        expect(
          env.lib.savedUiPreferencesCalls.last.storageSectionCollapsed,
          isTrue,
        );

        await tester.tap(
          find.byKey(const Key('sidebar_storage_section_toggle')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('nav_duplicates')), findsOneWidget);
        expect(find.byKey(const Key('nav_analytics')), findsOneWidget);
        expect(find.byKey(const Key('nav_cleanup')), findsOneWidget);
        expect(env.controller.storageSectionCollapsed, isFalse);
      },
    );

    testWidgets(
      'SMART FOLDERS section hides empty state on click and auto-expands on save',
      (tester) async {
        final env = await pumpShell(tester);

        expect(find.text('No smart folders yet'), findsOneWidget);

        // Collapse SMART FOLDERS — hides the empty-state message.
        await tester.tap(find.byKey(const Key('sidebar_smart_folders_toggle')));
        await tester.pumpAndSettle();

        expect(find.text('No smart folders yet'), findsNothing);
        expect(env.controller.smartFoldersCollapsed, isTrue);
        expect(
          env.lib.savedUiPreferencesCalls.last.smartFoldersCollapsed,
          isTrue,
        );

        // Uncollapse SMART FOLDERS — restores the empty-state message.
        await tester.tap(find.byKey(const Key('sidebar_smart_folders_toggle')));
        await tester.pumpAndSettle();
        expect(find.text('No smart folders yet'), findsOneWidget);

        // Collapse again, then save a smart folder — must auto-expand!
        await tester.tap(find.byKey(const Key('sidebar_smart_folders_toggle')));
        await tester.pumpAndSettle();
        expect(env.controller.smartFoldersCollapsed, isTrue);

        await env.controller.saveSmartFolder(
          const SmartFolder(name: '4K Clips', rules: SmartFolderGroup()),
        );
        await tester.pumpAndSettle();

        expect(env.controller.smartFoldersCollapsed, isFalse);
        expect(find.text('4K Clips'), findsOneWidget);
      },
    );
  });

  group('SettingsSheet mount status and action buttons layout', () {
    Future<void> pumpSettingsSheet(
      WidgetTester tester, {
      required Size size,
      required bool mounted,
      double textScale = 1.0,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final lib = FakeDriveLibraryService();
      final host = FakeHostPlatformBridge();
      final mountCtrl = FakeMountController(
        initialStatus: MountStatus(
          mounted: mounted,
          mountDir: '/Users/marspater/RcloneDrive',
          mountHost: 'totally-homework.localhost',
          vfsCacheBytes: 512 * 1024 * 1024,
          vfsCachePolicy: '24h sliding',
          launchAgentLoaded: mounted,
          freeDiskBytes: 128 * 1024 * 1024 * 1024,
        ),
      );
      final centre = TaskCentre(runners: const []);
      final controller = GalleryController(
        libraryService: lib,
        hostBridge: host,
        mountController: mountCtrl,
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
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: MotionScope(
            child: Scaffold(
              body: Center(
                child: SettingsSheet(controller: controller, hostBridge: host),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Restart / Remount and Eject sit on the right side of the same row as the green status pills',
      (tester) async {
        // Flutter's test Ahem font uses 1em square glyphs (~1.8x wider than
        // proportional SF Pro Text); scaling by 0.65 approximates macOS SF Pro
        // horizontal advance widths inside the 740pt SettingsSheet.
        await pumpSettingsSheet(
          tester,
          size: const Size(1280, 820),
          mounted: true,
          textScale: 0.65,
        );

        final actionRow = tester.widget<Wrap>(
          find.byKey(const Key('settings_mount_status_action_row')),
        );
        expect(actionRow.alignment, WrapAlignment.spaceBetween);

        final binaryBadge = find.text('rclone binary OK');
        final configBadge = find.text('rclone.conf OK');
        final remountBtn = find.byKey(const Key('settings_remount_button'));
        final ejectBtn = find.byKey(const Key('settings_eject_button'));

        expect(binaryBadge, findsOneWidget);
        expect(configBadge, findsOneWidget);
        expect(remountBtn, findsOneWidget);
        expect(ejectBtn, findsOneWidget);

        final binaryCenter = tester.getCenter(binaryBadge);
        final configCenter = tester.getCenter(configBadge);
        final remountCenter = tester.getCenter(remountBtn);
        final ejectCenter = tester.getCenter(ejectBtn);

        // Same horizontal row (centers aligned vertically).
        expect((binaryCenter.dy - remountCenter.dy).abs(), lessThan(6.0));
        expect((configCenter.dy - ejectCenter.dy).abs(), lessThan(6.0));
        expect((remountCenter.dy - ejectCenter.dy).abs(), lessThan(2.0));

        // Action buttons sit to the right of the green status badges.
        expect(remountCenter.dx, greaterThan(configCenter.dx));
        expect(ejectCenter.dx, greaterThan(remountCenter.dx));
      },
    );

    testWidgets(
      'Mount button sits on the right side of the same row when unmounted',
      (tester) async {
        await pumpSettingsSheet(
          tester,
          size: const Size(1280, 820),
          mounted: false,
        );

        final configBadge = find.text('rclone.conf OK');
        final mountBtn = find.byKey(const Key('settings_remount_button'));
        expect(find.text('Mount'), findsOneWidget);
        expect(find.byKey(const Key('settings_eject_button')), findsNothing);

        final configCenter = tester.getCenter(configBadge);
        final mountCenter = tester.getCenter(mountBtn);
        expect((configCenter.dy - mountCenter.dy).abs(), lessThan(6.0));
        expect(mountCenter.dx, greaterThan(configCenter.dx));
      },
    );

    testWidgets(
      'wraps gracefully without overflow on narrow 640x480 at 1.5x text scale',
      (tester) async {
        await pumpSettingsSheet(
          tester,
          size: const Size(640, 480),
          mounted: true,
          textScale: 1.5,
        );

        expect(tester.takeException(), isNull);
        expect(find.text('rclone binary OK'), findsOneWidget);
        expect(
          find.byKey(const Key('settings_remount_button')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('settings_eject_button')), findsOneWidget);
      },
    );
  });
}
