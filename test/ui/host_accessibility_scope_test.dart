import 'package:drive_glass/core/platform/glass_environment.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:drive_glass/ui/drive_glass_app.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/host_accessibility_scope.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  group('HostAccessibilityScope', () {
    late ValueNotifier<HostAccessibility> host;
    late int appBuilds;

    setUp(() {
      host = ValueNotifier<HostAccessibility>(HostAccessibility.none);
      appBuilds = 0;
    });
    tearDown(() => host.dispose());

    Future<void> pumpScope(WidgetTester tester) => tester.pumpWidget(
      HostAccessibilityScope(
        accessibility: host,
        child: Builder(
          builder: (context) {
            appBuilds++;
            return MaterialApp(
              theme: ThemeData(focusColor: const Color(0xFF000001)),
              highContrastTheme: ThemeData(focusColor: const Color(0xFF000002)),
              builder: (context, child) => MotionScope(child: child!),
              home: const SizedBox(key: Key('home')),
            );
          },
        ),
      ),
    );

    BuildContext home(WidgetTester tester) =>
        tester.element(find.byKey(const Key('home')));

    testWidgets('Increase Contrast reaches MediaQuery and the theme', (
      tester,
    ) async {
      await pumpScope(tester);
      expect(MediaQuery.highContrastOf(home(tester)), isFalse);
      expect(Theme.of(home(tester)).focusColor, const Color(0xFF000001));

      host.value = const HostAccessibility(increaseContrast: true);
      await tester.pumpAndSettle();

      expect(MediaQuery.highContrastOf(home(tester)), isTrue);
      expect(Theme.of(home(tester)).focusColor, const Color(0xFF000002));
      expect(appBuilds, 1);
    });

    testWidgets('Reduce Motion reaches MediaQuery and MotionScope', (
      tester,
    ) async {
      await pumpScope(tester);
      expect(MotionScope.isReduced(home(tester)), isFalse);

      host.value = const HostAccessibility(reduceMotion: true);
      await tester.pump();

      expect(MediaQuery.disableAnimationsOf(home(tester)), isTrue);
      expect(MotionScope.isReduced(home(tester)), isTrue);
      expect(GlassEnvironment.motionOf(home(tester)).reduced, isTrue);
      expect(GlassEnvironment.motionOf(home(tester)).base, Duration.zero);
    });

    testWidgets('Reduce Transparency reaches GlassEnvironment', (tester) async {
      await pumpScope(tester);
      expect(GlassEnvironment.reduceTransparencyOf(home(tester)), isFalse);

      host.value = const HostAccessibility(reduceTransparency: true);
      await tester.pump();

      expect(GlassEnvironment.reduceTransparencyOf(home(tester)), isTrue);
      expect(MediaQuery.highContrastOf(home(tester)), isFalse);
      expect(MediaQuery.disableAnimationsOf(home(tester)), isFalse);
    });
  });

  testWidgets('Increase Contrast from the host channel raises glass tint', (
    tester,
  ) async {
    const channel = EventChannel('drive_glass/accessibility');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (_, events) => events.success(<String, bool>{
          'increaseContrast': true,
          'reduceMotion': false,
          'reduceTransparency': false,
          'differentiateWithoutColor': false,
        }),
      ),
    );
    MacosHostBridge.debugForceNativePlatformViews = true;
    addTearDown(() {
      MacosHostBridge.debugForceNativePlatformViews = false;
      messenger.setMockStreamHandler(channel, null);
    });
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);

    late GlassMaterialSpec spec;
    late bool highContrast;
    await tester.pumpWidget(
      HostAccessibilityScope(
        accessibility: bridge.accessibility,
        child: MaterialApp(
          home: Builder(
            builder: (context) {
              highContrast = MediaQuery.highContrastOf(context);
              spec = GlassMaterialSpec.resolve(
                variant: GlassVariant.toolbar,
                brightness: Brightness.light,
                highContrast: highContrast,
              );
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    await tester.pump();

    expect(highContrast, isTrue);
    expect(spec.tintOpacity, greaterThanOrEqualTo(0.9));
  });

  group('buildGlassSurface', () {
    Future<void> pumpSurface(
      WidgetTester tester, {
      required bool reduceTransparency,
      required GlassVariant variant,
    }) async {
      final bridge = MacosHostBridge();
      addTearDown(bridge.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: GlassEnvironment(
            reduceTransparency: reduceTransparency,
            child: Center(
              child: SizedBox.square(
                dimension: 120,
                child: bridge.buildGlassSurface(
                  variant: variant,
                  borderRadius: BorderRadius.circular(12),
                  brightness: Brightness.dark,
                  child: const SizedBox.expand(key: Key('content')),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Iterable<ShapeDecoration> fills(WidgetTester tester) => tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((box) => box.decoration)
        .whereType<ShapeDecoration>();

    testWidgets('frosts the backdrop by default', (tester) async {
      await pumpSurface(
        tester,
        reduceTransparency: false,
        variant: GlassVariant.toolbar,
      );
      expect(
        tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled,
        isTrue,
      );
      expect(fills(tester).single.color!.a, lessThan(1));
    });

    for (final variant in GlassVariant.values) {
      testWidgets('Reduce Transparency paints ${variant.name} opaque', (
        tester,
      ) async {
        await pumpSurface(tester, reduceTransparency: true, variant: variant);
        final spec = GlassMaterialSpec.resolve(
          variant: variant,
          brightness: Brightness.dark,
        );
        expect(
          tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled,
          isFalse,
        );
        expect(find.byKey(const Key('content')), findsOneWidget);
        final fill = fills(tester).single;
        expect(fill.color, spec.tintColor.withValues(alpha: 1));
        final shape = fill.shape as RoundedSuperellipseBorder;
        expect(shape.side.color, spec.borderColor);
        expect(shape.side.width, spec.borderWidth);
      });
    }
  });

  testWidgets('Reduce Transparency drops the native glass view', (
    tester,
  ) async {
    final created = <String?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') {
        final args = call.arguments! as Map<Object?, Object?>;
        created.add(args['viewType'] as String?);
      }
      return null;
    });
    const a11yChannel = EventChannel('drive_glass/accessibility');
    messenger.setMockStreamHandler(
      a11yChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    MacosHostBridge.debugForceNativePlatformViews = true;
    addTearDown(() {
      MacosHostBridge.debugForceNativePlatformViews = false;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      messenger.setMockStreamHandler(a11yChannel, null);
    });
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);

    Widget surface({required bool reduceTransparency, Widget? child}) =>
        GlassEnvironment(
          reduceTransparency: reduceTransparency,
          child: Center(
            child: SizedBox(
              width: 240,
              height: 80,
              child: bridge.buildGlassSurface(
                variant: GlassVariant.toolbar,
                borderRadius: BorderRadius.circular(12),
                brightness: Brightness.dark,
                child: child,
              ),
            ),
          ),
        );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: surface(
          reduceTransparency: true,
          child: const SizedBox.expand(key: Key('content')),
        ),
      ),
    );
    await tester.pump();
    expect(created, isEmpty);
    final opaque = tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((box) => box.decoration)
        .whereType<ShapeDecoration>()
        .single;
    expect(opaque.color!.a, 1);
    expect(
      tester.widget<BackdropFilter>(find.byType(BackdropFilter)).enabled,
      isFalse,
    );
    expect(find.byType(AppKitView), findsNothing);

    // No child: the opaque fill is still painted.
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: surface(reduceTransparency: true),
      ),
    );
    await tester.pump();
    expect(created, isEmpty);
    expect(
      tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .map((box) => box.decoration)
          .whereType<ShapeDecoration>()
          .single
          .color!
          .a,
      1,
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: surface(
          reduceTransparency: false,
          child: const SizedBox.expand(key: Key('content')),
        ),
      ),
    );
    await tester.pump();
    expect(created, isNotEmpty);
    expect(find.byType(AppKitView), findsOneWidget);
  });

  testWidgets('toggling Reduce Transparency keeps the chrome and its focus', (
    tester,
  ) async {
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    final reduce = ValueNotifier<bool>(false);
    addTearDown(reduce.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<bool>(
          valueListenable: reduce,
          builder: (context, reduceTransparency, _) => GlassEnvironment(
            reduceTransparency: reduceTransparency,
            child: Center(
              child: SizedBox(
                width: 360,
                height: 72,
                child: bridge.buildGlassSurface(
                  variant: GlassVariant.toolbar,
                  borderRadius: BorderRadius.circular(12),
                  brightness: Brightness.dark,
                  child: Material(
                    type: MaterialType.transparency,
                    child: TextField(focusNode: focusNode),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isTrue);
    final chrome = tester.element(find.byType(TextField));

    for (final opaque in <bool>[true, false]) {
      reduce.value = opaque;
      await tester.pumpAndSettle();
      expect(tester.element(find.byType(TextField)), same(chrome));
      expect(focusNode.hasFocus, isTrue);
    }
  });

  testWidgets('DriveGlassApp applies the host preferences', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    addTearDown(() async {
      await lib.dispose();
      await host.dispose();
    });
    var materialAppBuilds = 0;
    await tester.pumpWidget(
      DriveGlassApp(
        libraryService: lib,
        hostBridge: host,
        mountController: FakeMountController(),
        themeMode: ThemeMode.dark,
        onMaterialAppBuild: () => materialAppBuilds++,
      ),
    );
    await tester.pumpAndSettle();
    final buildsBefore = materialAppBuilds;
    BuildContext shell() => tester.element(find.byType(DriveGlassShell));
    final accent = DriveGlassPalette.of(shell()).accent;
    expect(MediaQuery.highContrastOf(shell()), isFalse);

    host.accessibilityNotifier.value = const HostAccessibility(
      increaseContrast: true,
      reduceMotion: true,
      reduceTransparency: true,
    );
    await tester.pumpAndSettle();

    expect(MediaQuery.highContrastOf(shell()), isTrue);
    expect(
      Theme.of(shell()).focusColor,
      DriveGlassTheme.build(
        brightness: Brightness.dark,
        accentColor: accent,
        highContrast: true,
      ).focusColor,
    );
    expect(MotionScope.isReduced(shell()), isTrue);
    expect(GlassEnvironment.reduceTransparencyOf(shell()), isTrue);
    expect(materialAppBuilds, buildsBefore);
  });
}
