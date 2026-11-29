import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/move_to_sheet.dart';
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
            hostBridge: FakeHostPlatformBridge(),
            root: root,
            currentFolderId: 'root',
            movingFolderIds: const <String>{'a'},
            onMove: moved.add,
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('move_to_toggle_a')));
    await tester.pumpAndSettle(); // AnimatedSize must finish before rows are tapped.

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
}
