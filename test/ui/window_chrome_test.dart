import 'dart:async';

import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/commands/command_registry.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late GalleryController c;

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    lib = FakeDriveLibraryService();
    host = FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () =>
          (ops: FakeFileOps(), uploads: FakeUploads(), drive: FakeShareDrive()),
      chooseUploadItems: () async => <String>[],
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    unawaited(c.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: ListenableBuilder(
          listenable: c,
          builder: (context, _) =>
              DriveGlassShell(controller: c, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  List<PlatformMenuItem> windowMenu(WidgetTester tester) {
    final bar = tester.widget<PlatformMenuBar>(find.byType(PlatformMenuBar));
    return bar.menus
        .whereType<PlatformMenu>()
        .firstWhere((menu) => menu.label == 'Window')
        .menus;
  }

  PlatformMenuItem? menuItem(WidgetTester tester, String label) {
    PlatformMenuItem? search(List<PlatformMenuItem> items) {
      for (final item in items) {
        switch (item) {
          case PlatformMenu(:final List<PlatformMenuItem> menus):
            final hit = search(menus);
            if (hit != null) return hit;
          case PlatformMenuItemGroup(:final List<PlatformMenuItem> members):
            final hit = search(members);
            if (hit != null) return hit;
          case PlatformMenuItem() when item.label == label:
            return item;
          default:
            break;
        }
      }
      return null;
    }

    return search(windowMenu(tester));
  }

  testWidgets(
    'the Window menu offers the green button set and drives the bridge',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      await pumpShell(tester);

      for (final label in <String>[
        'Zoom',
        'Fill',
        'Return to Previous Size',
        'Tile Window to Left of Screen',
        'Tile Window to Right of Screen',
        'Enter Full Screen',
      ]) {
        expect(menuItem(tester, label), isNotNull, reason: 'missing $label');
      }
      expect(
        menuItem(tester, 'Tile Window to Left of Screen')?.shortcut,
        const SingleActivator(
          LogicalKeyboardKey.arrowLeft,
          meta: true,
          control: true,
        ),
      );

      menuItem(tester, 'Fill')?.onSelected?.call();
      menuItem(tester, 'Return to Previous Size')?.onSelected?.call();
      menuItem(tester, 'Tile Window to Left of Screen')?.onSelected?.call();
      menuItem(tester, 'Enter Full Screen')?.onSelected?.call();
      await tester.pumpAndSettle();
      expect(host.windowCommands, <String>[
        'arrange:fill',
        'restore',
        'arrange:tileLeft',
        'fullScreen',
      ]);
    },
  );

  testWidgets(
    'the window state decides the full screen title',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      await pumpShell(tester);
      expect(menuItem(tester, 'Enter Full Screen'), isNotNull);

      host.windowChromeNotifier.value = const WindowChromeState(
        isFullScreen: true,
      );
      await tester.pumpAndSettle();

      expect(menuItem(tester, 'Exit Full Screen'), isNotNull);
      expect(menuItem(tester, 'Enter Full Screen'), isNull);
      expect(
        (tester.widget<PlatformMenuBar>(find.byType(PlatformMenuBar)).menus)
            .where((menu) => menu is PlatformMenu && menu.label == 'Window'),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'Control-Command-Left tiles the window through the Dart shortcut',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      await pumpShell(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(host.windowCommands, contains('arrange:tileLeft'));
    },
  );

  testWidgets(
    'double-clicking a Flutter drag region asks for the title bar action',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      await pumpShell(tester);
      final region = find.byKey(const Key('sidebar_double_click_region'));
      expect(region, findsOneWidget);
      // The sidebar header's own controls take their own presses, so the
      // double-click is aimed at the empty band above them.
      final target = tester.getTopRight(region) - const Offset(8, -8);
      await tester.tapAt(target);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(target);
      await tester.pumpAndSettle();
      expect(host.windowCommands, contains('titlebarDoubleClick'));
    },
  );

  testWidgets(
    'double-clicking the preview panel title asks for the title bar action',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      await pumpShell(tester);
      c.togglePreviewPanel();
      await tester.pumpAndSettle();
      for (final part in [
        find.text('Preview & Organize'),
        find.byIcon(Icons.info_outline_rounded),
      ]) {
        host.windowCommands.clear();
        final target = tester.getCenter(part);
        await tester.tapAt(target);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(target);
        await tester.pumpAndSettle();
        expect(host.windowCommands, <String>['titlebarDoubleClick']);
      }
      await tester.tap(find.byKey(const Key('preview_panel_close_button')));
      await tester.pumpAndSettle();
      expect(c.previewPanelOpen, isFalse);
    },
  );

  test('the registry reads the arrangement for its own titles', () {
    final bridge = FakeHostPlatformBridge();
    addTearDown(bridge.dispose);
    final library = FakeDriveLibraryService();
    final taskCentre = TaskCentre(runners: const []);
    final controller = GalleryController(
      libraryService: library,
      hostBridge: bridge,
      mountController: FakeMountController(),
      taskCentre: taskCentre,
      createFileServices: () =>
          (ops: FakeFileOps(), uploads: FakeUploads(), drive: FakeShareDrive()),
      chooseUploadItems: () async => <String>[],
    );
    addTearDown(() async {
      controller.dispose();
      taskCentre.dispose();
      await library.dispose();
    });
    final registry = CommandRegistry(
      controller: controller,
      onFocusSearch: () {},
      isEditingText: () => false,
      hostBridge: bridge,
    );

    String label() => registry
        .getCommands()
        .firstWhere((command) => command.id == 'window.toggleFullScreen')
        .label;

    expect(label(), 'Enter Full Screen');
    bridge.windowChromeNotifier.value = const WindowChromeState(
      isFullScreen: true,
    );
    expect(label(), 'Exit Full Screen');
  });
}
