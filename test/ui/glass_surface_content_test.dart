import 'dart:ui' as ui;

import 'package:drive_glass/core/platform/glass_environment.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/core/platform/macos_host_bridge.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Every glass variant must paint what it is given. Only the material may
/// change with Reduce Transparency; the content is composed either way. The
/// dark sidebar keeps the bare AppKit material, so a surface that forgets the
/// content leaves a large blank panel where the navigation should be.
void main() {
  const contentKey = Key('surface_content');
  const rootKey = Key('surface_root');
  const contentColor = Color(0xFFFF0000);

  void mockChannels(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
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
  }

  Future<MacosHostBridge> pumpSurface(
    WidgetTester tester, {
    required GlassVariant variant,
    required Brightness brightness,
    required bool reduceTransparency,
    Widget? child,
  }) async {
    mockChannels(tester);
    final bridge = MacosHostBridge();
    addTearDown(bridge.dispose);
    await tester.pumpWidget(
      GlassEnvironment(
        reduceTransparency: reduceTransparency,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: RepaintBoundary(
                key: rootKey,
                child: SizedBox(
                  width: 264,
                  height: 400,
                  child: bridge.buildGlassSurface(
                    variant: variant,
                    borderRadius: BorderRadius.circular(18),
                    brightness: brightness,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return bridge;
  }

  /// Red pixels painted by the child inside the surface region.
  Future<int> contentPixels(WidgetTester tester) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(rootKey),
    );
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    if (data == null) return 0;
    var red = 0;
    for (var i = 0; i + 3 < data.lengthInBytes; i += 4) {
      if (data.getUint8(i) > 200 &&
          data.getUint8(i + 1) < 60 &&
          data.getUint8(i + 2) < 60) {
        red++;
      }
    }
    return red;
  }

  Widget colouredChild(List<String> taps) => SizedBox.expand(
    child: GestureDetector(
      key: contentKey,
      behavior: HitTestBehavior.opaque,
      onTap: () => taps.add('tap'),
      child: const ColoredBox(color: contentColor),
    ),
  );

  for (final variant in GlassVariant.values) {
    for (final brightness in Brightness.values) {
      for (final reduceTransparency in <bool>[false, true]) {
        testWidgets('$variant keeps its content ($brightness, '
            'reduce transparency $reduceTransparency)', (tester) async {
          final taps = <String>[];
          await pumpSurface(
            tester,
            variant: variant,
            brightness: brightness,
            reduceTransparency: reduceTransparency,
            child: colouredChild(taps),
          );

          expect(find.byKey(contentKey), findsOneWidget);
          await tester.tap(find.byKey(contentKey));
          expect(taps, ['tap'], reason: 'the content must be hit-testable');
          expect(
            await contentPixels(tester),
            greaterThan(100),
            reason: 'the content must be painted, not just present',
          );
        });
      }
    }
  }

  testWidgets('a childless surface still paints its material', (tester) async {
    await pumpSurface(
      tester,
      variant: GlassVariant.sidebar,
      brightness: Brightness.dark,
      reduceTransparency: true,
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(DecoratedBox), findsWidgets);
  });
}
