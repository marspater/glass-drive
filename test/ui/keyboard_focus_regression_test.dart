import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/state/file_selection.dart';
import 'package:drive_glass/ui/state/tab_state.dart';
import 'package:drive_glass/ui/widgets/file_list_view.dart';
import 'package:drive_glass/ui/widgets/subfolder_card.dart';
import 'package:drive_glass/ui/widgets/tab_strip.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

const file = DriveFile(
  id: 'v',
  name: 'v.mp4',
  parentId: null,
  relPath: 'v.mp4',
  inMyDrive: true,
  mimeType: 'video/mp4',
  size: 0,
  modifiedTime: '',
  durationMs: 0,
  width: 0,
  height: 0,
  thumbStatus: 'none',
  lastOpened: 0,
);
const folder = SubfolderCard(
  id: 'f',
  name: 'Folder',
  relPath: 'Folder',
  videoCount: 0,
);

void main() {
  testWidgets(
    'Tab aligns selected card focus without discarding multiselection',
    (tester) async {
      final selection = FileSelection()..order = ['f', 'v'];
      addTearDown(selection.dispose);
      selection.selectAll();
      selection.focusItem('v');
      var opened = '';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                SizedBox(
                  width: 220,
                  child: SubfolderMosaicCard(
                    folder: folder,
                    thumbsDirPath: '/tmp',
                    targetCardWidth: 220,
                    selected: true,
                    onFocusSelect: () => selection.focusItem('f'),
                    onTap: () => opened = 'f',
                  ),
                ),
                SizedBox(
                  width: 220,
                  child: VideoGridCard(
                    video: file,
                    thumbsDirPath: '/tmp',
                    targetCardWidth: 220,
                    selected: true,
                    showFolderPath: false,
                    onFocusSelect: () => selection.focusItem('v'),
                    onSelect: () {},
                    onPlay: () {},
                    onDownload: () {},
                    onQuickLook: () {},
                    onRevealInFinder: () {},
                    onCopyPath: () {},
                    onOpenInDriveWeb: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(selection.focus, 'f');
      expect(selection.ids, {'f', 'v'});
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(opened, 'f');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(selection.focus, 'v');
      expect(selection.ids, {'f', 'v'});
    },
  );

  testWidgets('Tab onto an already selected list row moves selection focus', (
    tester,
  ) async {
    final selection = FileSelection()..order = ['v', 'other'];
    addTearDown(selection.dispose);
    selection.restore(['v', 'other'], focus: 'other');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FileListView(
            files: const [file],
            selection: selection,
            sort: VideoSort.nameAsc,
            onSortChanged: (_) {},
            onOpen: (_) {},
          ),
        ),
      ),
    );
    final row = find.byKey(const Key('list_row_v'));
    Focus.of(tester.element(row)).requestFocus();
    await tester.pump();
    expect(selection.focus, 'v');
    expect(selection.ids, {'v', 'other'});
  });

  testWidgets('tab arrow and boundary keys move focus with selection', (
    tester,
  ) async {
    final tabs = [
      for (var i = 0; i < 3; i++) BrowserTabState(id: 't$i', title: 'Tab $i'),
    ];
    var selected = 0;
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => TabStrip(
              tabs: tabs,
              activeTabIndex: selected,
              canReopenClosedTab: false,
              hostBridge: host,
              onSelectTab: (i) => setState(() => selected = i),
              onNewTab: () {},
              onCloseTab: (_) {},
              onDuplicateTab: (_) {},
              onReorderTab: (_, _) {},
              onReopenClosedTab: () {},
            ),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    for (final step in [
      (LogicalKeyboardKey.arrowRight, 1),
      (LogicalKeyboardKey.arrowRight, 2),
      (LogicalKeyboardKey.home, 0),
      (LogicalKeyboardKey.arrowLeft, 2),
      (LogicalKeyboardKey.end, 2),
    ]) {
      await tester.sendKeyEvent(step.$1);
      await tester.pump();
      expect(selected, step.$2);
      final context = FocusManager.instance.primaryFocus!.context!;
      expect(context.findAncestorWidgetOfExactType<TabStrip>(), isNotNull);
      expect(
        find.ancestor(
          of: find.byWidget(context.widget),
          matching: find.byKey(Key('tab_item_t${step.$2}')),
        ),
        findsOneWidget,
      );
    }
  });
}
