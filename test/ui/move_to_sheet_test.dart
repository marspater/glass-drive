import 'dart:ui' show Tristate;

import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/move_to_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  const root = FolderNode(
    id: 'root',
    name: 'My Drive',
    children: <FolderNode>[
      FolderNode(
        id: 'a',
        name: 'A',
        children: <FolderNode>[FolderNode(id: 'a1', name: 'A1')],
      ),
      FolderNode(id: 'b', name: 'B'),
    ],
  );

  testWidgets('disables own folder, moving folder and descendants', (
    tester,
  ) async {
    final moved = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: MoveToSheet(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            root: root,
            parentFolderIds: const <String?>{'root'},
            movingFolderIds: const <String>{'a'},
            onMove: moved.add,
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('move_to_toggle_a')));
    await tester
        .pumpAndSettle(); // AnimatedSize must finish before rows are tapped.

    Future<void> tapNode(String id) async {
      await tester.tap(find.byKey(Key('move_to_node_$id')));
      await tester.pump();
    }

    for (final id in <String>['root', 'a', 'a1']) {
      await tapNode(id);
    }
    await tester.tap(find.byKey(const Key('move_to_confirm')));
    expect(moved, isEmpty);

    await tapNode('b');
    await tester.tap(find.byKey(const Key('move_to_confirm')));
    expect(moved, <String>['b']);
  });

  Future<void> pumpSheet(WidgetTester tester, {String? currentFolderId}) =>
      tester.pumpWidget(
        MaterialApp(
          theme: DriveGlassTheme.build(
            brightness: Brightness.dark,
            accentColor: const Color(0xFF007AFF),
          ),
          home: Scaffold(
            body: MoveToSheet(
              hostBridge: (() {
                final h = FakeHostPlatformBridge();
                addTearDown(h.dispose);
                return h;
              })(),
              root: root,
              parentFolderIds: <String?>{?currentFolderId},
              onMove: (_) {},
              onCancel: () {},
            ),
          ),
        ),
      );

  testWidgets('Home reveals the root after End scrolls a long tree', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MoveToSheet(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            root: FolderNode(
              id: 'root',
              name: 'My Drive',
              children: [
                for (var i = 0; i < 40; i++)
                  FolderNode(id: 'folder_$i', name: 'Folder $i'),
              ],
            ),
            onMove: (_) {},
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('move_to_node_root')));
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(scroll.pixels, greaterThan(0));

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(scroll.pixels, 0);
  });

  testWidgets('tree rows expose their expanded state to VoiceOver', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpSheet(tester);
    Tristate expanded(String id) => tester
        .getSemantics(find.byKey(Key('move_to_node_$id')))
        .flagsCollection
        .isExpanded;

    expect(expanded('root'), Tristate.isTrue);
    expect(expanded('a'), Tristate.isFalse);
    expect(expanded('b'), Tristate.none); // a leaf has no expanded state
    await tester.tap(find.byKey(const Key('move_to_toggle_a')));
    await tester.pumpAndSettle();
    expect(expanded('a'), Tristate.isTrue);
    handle.dispose();
  });

  testWidgets('a disabled tree row still exposes its expanded state', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpSheet(tester, currentFolderId: 'root');
    final node = tester.getSemantics(
      find.byKey(const Key('move_to_node_root')),
    );
    expect(node.flagsCollection.isExpanded, Tristate.isTrue);
    expect(node.label, 'My Drive');
    handle.dispose();
  });

  testWidgets('an enabled row draws a focus ring under keyboard focus', (
    tester,
  ) async {
    await pumpSheet(tester);
    bool ringed(String id) => tester
        .widgetList<CustomPaint>(
          find.descendant(
            of: find.byKey(Key('move_to_node_$id')),
            matching: find.byType(CustomPaint),
          ),
        )
        .any((p) => p.foregroundPainter != null);

    await tester.tap(find.byKey(const Key('move_to_node_b')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(ringed('a'), isTrue);
    expect(ringed('b'), isFalse);
  });
}
