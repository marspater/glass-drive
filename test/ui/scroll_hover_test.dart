import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../integration_test/support/synthetic_library.dart';

void main() {
  late List<String> hovers;

  Future<TestGesture> pumpList(WidgetTester tester) async {
    hovers = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ScrollMotionScope(
          child: ListView.builder(
            itemExtent: 100,
            itemCount: 200,
            itemBuilder: (_, i) => ScrollHoverRegion(
              onHoverChanged: (h) => hovers.add('$i $h'),
              child: ColoredBox(color: Colors.black, child: Text('$i')),
            ),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(400, 50));
    await tester.pump();
    expect(hovers, <String>['0 true']);
    return mouse;
  }

  testWidgets('a trackpad scroll under a still cursor hovers only the item '
      'it stops on', (tester) async {
    await pumpList(tester);
    final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    const at = Offset(400, 50);
    await pad.panZoomStart(at);
    for (var i = 1; i <= 20; i++) {
      await pad.panZoomUpdate(at, pan: Offset(0, -100.0 * i));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(hovers, <String>['0 true', '0 false']);

    // Fingers resting on the pad count as settled; no mouse move is needed.
    await tester.pump(ScrollMotionScope.settle);
    expect(hovers, hasLength(3));
    expect(hovers.last, endsWith(' true'));
    await pad.panZoomEnd();
  });

  testWidgets('wheel ticks do not flash hover between them', (tester) async {
    final mouse = await pumpList(tester);
    for (var i = 0; i < 10; i++) {
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 50),
          scrollDelta: Offset(0, 100),
        ),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(hovers, <String>['0 true', '0 false']);

    // Leaving before it settles must not hover the item later.
    await mouse.moveTo(const Offset(-10, -10));
    await tester.pump(ScrollMotionScope.settle);
    expect(hovers, hasLength(2));
  });

  testWidgets('a card builds its hover controls on first hover', (
    tester,
  ) async {
    final video = buildSyntheticLibrary().videos.first;
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 260,
            height: 220,
            child: VideoGridCard(
              video: video,
              thumbsDirPath: '',
              targetCardWidth: 260,
              selected: false,
              showFolderPath: false,
              onToggleStar: () {},
              onPlay: () {},
              onDownload: () {},
              onQuickLook: () {},
              onRevealInFinder: () {},
              onCopyPath: () {},
              onOpenInDriveWeb: () {},
              onSelect: () {},
            ),
          ),
        ),
      ),
    );
    final quickLook = find.byKey(Key('video_quicklook_${video.id}'));
    double opacity() => tester
        .widget<FadeTransition>(
          find
              .ancestor(of: quickLook, matching: find.byType(FadeTransition))
              .first,
        )
        .opacity
        .value;
    expect(quickLook, findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(
      location: tester.getCenter(find.byType(SizedBox).first),
    );
    await mouse.moveTo(tester.getCenter(find.byType(VideoGridCard)));
    await tester.pump();
    expect(opacity(), 0, reason: 'fades in rather than popping');
    await tester.pumpAndSettle();
    expect(opacity(), 1);

    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(opacity(), 0);
  });
}
