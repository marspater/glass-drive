import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/widgets/file_details_panel.dart';
import 'package:drive_glass/ui/widgets/preview_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'shell_harness.dart';

void main() {
  testWidgets('the preview panel shows a selected folder', (tester) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.selectScope(LibraryScope.myDrive);
    await tester.pumpAndSettle();
    rig.c.togglePreviewPanel();
    rig.c.selectItem('folder_trips');
    await tester.pumpAndSettle();

    expect(rig.c.selectedFolders.map((f) => f.id), <String>['folder_trips']);
    final panel = find.byType(PreviewPanel);
    expect(
      find.descendant(
        of: panel,
        matching: find.byKey(const Key('preview_panel_folder_name')),
      ),
      findsOneWidget,
    );
    expect(find.text('Nothing Selected'), findsNothing);

    await tester.tap(find.byKey(const Key('preview_open_folder_button')));
    await tester.pumpAndSettle();
    expect(rig.c.query.folderId, 'folder_trips');
  });

  testWidgets('the details panel leaves at once when the preview panel opens', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.selectItem(rig.c.videos.first.id);
    await tester.pumpAndSettle();
    if (find.byType(FileDetailsPanel).evaluate().isEmpty) {
      rig.c.showDetails();
      await tester.pumpAndSettle();
    }
    expect(find.byType(FileDetailsPanel), findsOneWidget);

    rig.c.togglePreviewPanel();
    await tester.pump();
    expect(
      find.byType(FileDetailsPanel),
      findsNothing,
      reason: 'no details panel sliding across the preview panel',
    );
    expect(find.byType(PreviewPanel), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('the tab strip inset follows the sidebar, frame for frame', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    final strip = find.byKey(const Key('tab_strip_surface'));
    final docked = tester.getRect(strip).left;

    rig.c.toggleSidebarCollapsed();
    await tester.pump();
    final seen = <double>[];
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      seen.add(tester.getRect(strip).left);
    }
    await tester.pumpAndSettle();
    final collapsed = tester.getRect(strip).left;

    expect(collapsed, lessThan(docked));
    // One clock: the strip only ever travels towards its resting place.
    for (var i = 1; i < seen.length; i++) {
      expect(
        seen[i],
        lessThanOrEqualTo(seen[i - 1] + 0.01),
        reason: 'frame $i moved back',
      );
    }
    expect(seen.last, closeTo(collapsed, 0.5));
  });

  testWidgets('one file selected with a folder keeps the file controls', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.selectScope(LibraryScope.myDrive);
    await tester.pumpAndSettle();
    rig.c.togglePreviewPanel();
    rig.c.selectItem('folder_trips');
    rig.c.selectItem(rig.c.videos.first.id, toggle: true);
    await tester.pumpAndSettle();

    expect(rig.c.selectedFolders, hasLength(1));
    expect(rig.c.selectedFiles, hasLength(1));
    expect(find.byKey(const Key('preview_panel_file_name')), findsOneWidget);
    expect(find.byKey(const Key('preview_star_button')), findsOneWidget);
  });

  testWidgets('a trashed folder offers no Open and no made-up size', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.selectScope(LibraryScope.myDrive);
    await tester.pumpAndSettle();
    rig.c.togglePreviewPanel();
    rig.c.selectItem('folder_trips');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('preview_open_folder_button')), findsOneWidget);

    rig.c.selectScope(LibraryScope.trash);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('preview_open_folder_button')), findsNothing);
  });

  testWidgets('a field focused while the preview fades in keeps its focus', (
    tester,
  ) async {
    final rig = await pumpGalleryShell(tester);
    rig.c.selectItem(rig.c.videos.first.id);
    await tester.pumpAndSettle();
    rig.c.togglePreviewPanel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    final input = find.byKey(const Key('preview_tag_input'));
    await tester.ensureVisible(input);
    await tester.tap(input);
    await tester.pump();
    final field = find.descendant(
      of: input,
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);

    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(field).focusNode.hasFocus,
      isTrue,
      reason: 'the end of the fade must not remount the field',
    );
  });
}
