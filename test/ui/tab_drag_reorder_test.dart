import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'shell_harness.dart';

/// Dragging a tab reorders the strip live: the tab takes a neighbour's place
/// as soon as it is dragged over it, before the button is released.
void main() {
  testWidgets('a dragged tab takes each place it passes, live', (tester) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.newTab();
    rig.c.newTab();
    rig.c.selectTab(0);
    await tester.pumpAndSettle();
    final ids = rig.c.tabs.map((tab) => tab.id).toList();
    Finder pill(String id) => find.byKey(Key('tab_item_$id'));
    List<int> order() => rig.c.tabs.map((tab) => ids.indexOf(tab.id)).toList();

    final from = tester.getCenter(pill(ids[2]));
    final overMiddle = tester.getCenter(pill(ids[1]));
    final overFirst = tester.getCenter(pill(ids[0]));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: from);
    addTearDown(mouse.removePointer);
    await mouse.down(from);
    await tester.pump();
    expect(rig.c.activeTab.id, ids[2], reason: 'the press selects the tab');

    // A hand never travels straight: a few points of vertical wobble.
    await mouse.moveTo(overMiddle + const Offset(0, 3));
    await tester.pump();
    expect(order(), <int>[0, 2, 1], reason: 'reordered before release');

    await mouse.moveTo(overFirst - const Offset(0, 2));
    await tester.pump();
    expect(order(), <int>[2, 0, 1]);

    // Small moves inside the place it now holds change nothing.
    await mouse.moveTo(overFirst + const Offset(6, 1));
    await tester.pump();
    await mouse.moveTo(overFirst - const Offset(6, 1));
    await tester.pump();
    expect(order(), <int>[2, 0, 1]);

    await mouse.up();
    await tester.pumpAndSettle();
    expect(order(), <int>[2, 0, 1]);
    expect(rig.c.activeTab.id, ids[2], reason: 'the dragged tab stays active');
    expect(rig.host.windowDragCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the window stays put while the pointer is on the tabs', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    Offset tab() =>
        tester.getCenter(find.byKey(Key('tab_item_${rig.c.activeTab.id}')));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tab());
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(rig.host.windowMovable, isTrue, reason: 'one tab drags the window');

    rig.c.newTab();
    await tester.pumpAndSettle();
    expect(rig.host.windowMovable, isFalse);
    await mouse.moveTo(const Offset(700, 500));
    await tester.pump();
    expect(rig.host.windowMovable, isTrue);
  });

  testWidgets('two places crossed before a frame still move the dragged tab', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.newTab();
    rig.c.newTab();
    rig.c.selectTab(0);
    await tester.pumpAndSettle();
    final ids = rig.c.tabs.map((tab) => tab.id).toList();
    Finder pill(String id) => find.byKey(Key('tab_item_$id'));
    List<int> order() => rig.c.tabs.map((tab) => ids.indexOf(tab.id)).toList();

    final from = tester.getCenter(pill(ids[0]));
    final overMiddle = tester.getCenter(pill(ids[1]));
    final overLast = tester.getCenter(pill(ids[2]));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: from);
    addTearDown(mouse.removePointer);
    await mouse.down(from);
    await tester.pump();

    // No frame between the two: the second event sees the strip as it was.
    await mouse.moveTo(overMiddle);
    await mouse.moveTo(overLast);
    await tester.pump();
    expect(order(), <int>[
      1,
      2,
      0,
    ], reason: 'the dragged tab took both places, not a neighbour');
    await mouse.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
