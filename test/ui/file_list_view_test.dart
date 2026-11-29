import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/state/file_selection.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/file_list_view.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/rubber_band.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

DriveFile file(String id, String name, {String mime = 'video/mp4'}) =>
    DriveFile(
      id: id,
      name: name,
      parentId: null,
      relPath: name,
      inMyDrive: true,
      mimeType: mime,
      size: 2048,
      modifiedTime: '2026-11-03T10:00:00Z',
      durationMs: 0,
      width: 0,
      height: 0,
      thumbStatus: 'none',
      lastOpened: 0,
    );

void main() {
  final files = <DriveFile>[
    file('a', 'one.mp4'),
    file('b', 'two.PNG', mime: 'image/png'),
    file('c', 'Notes', mime: 'application/vnd.google-apps.document'),
  ];

  Widget host(Widget child) => MaterialApp(
    theme: DriveGlassTheme.build(
      brightness: Brightness.dark,
      accentColor: const Color(0xFF007AFF),
    ),
    home: Scaffold(body: child),
  );

  test('fileKindLabel', () {
    expect(fileKindLabel(files[0]), 'MP4');
    expect(fileKindLabel(files[1]), 'PNG');
    expect(fileKindLabel(files[2]), 'DOCUMENT');
  });

  testWidgets('rows are 36px, select with taps and tint when selected', (
    tester,
  ) async {
    final sel = FileSelection()..order = <String>['a', 'b', 'c'];
    final opened = <String>[];
    await tester.pumpWidget(
      host(
        FileListView(
          files: files,
          selection: sel,
          sort: VideoSort.nameAsc,
          onSortChanged: (_) {},
          onOpen: (f) => opened.add(f.id),
        ),
      ),
    );
    expect(tester.getSize(find.byKey(const Key('list_row_a'))).height, 36);
    await tester.tap(find.byKey(const Key('list_row_b')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(sel.ids, {'b'});
    final deco =
        tester
                .widget<Container>(
                  find.descendant(
                    of: find.byKey(const Key('list_row_b')),
                    matching: find.byType(Container),
                  ),
                )
                .decoration!
            as BoxDecoration;
    expect(deco.color, isNotNull);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(find.byKey(const Key('list_row_c')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(sel.ids, {'b', 'c'});

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(find.byKey(const Key('list_row_b')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    expect(sel.ids, {'c'});

    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('list_row_a')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(const Key('list_row_a')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(opened, ['a']);
  });

  testWidgets('header click toggles sort direction', (tester) async {
    final calls = <VideoSort>[];
    var sort = VideoSort.modifiedDesc;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, set) => FileListView(
            files: files,
            selection: FileSelection(),
            sort: sort,
            onSortChanged: (s) => set(() {
              calls.add(s);
              sort = s;
            }),
            onOpen: (_) {},
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('list_header_name')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('list_header_name')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('list_header_kind')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('list_header_size')));
    expect(calls, [
      VideoSort.nameAsc,
      VideoSort.nameDesc,
      VideoSort.kindAsc,
      VideoSort.sizeAsc,
    ]);
  });

  testWidgets('right-click and Ctrl-click open the row menu, not a toggle', (
    tester,
  ) async {
    final sel = FileSelection()..order = <String>['a', 'b', 'c'];
    final menus = <String>[];
    await tester.pumpWidget(
      host(
        FileListView(
          files: files,
          selection: sel,
          sort: VideoSort.nameAsc,
          onSortChanged: (_) {},
          onOpen: (_) {},
          onContextMenu: (f, _) => menus.add(f.id),
        ),
      ),
    );
    final b = tester.getCenter(find.byKey(const Key('list_row_b')));
    await tester.tapAt(b, buttons: kSecondaryMouseButton);
    await tester.pump(const Duration(milliseconds: 400));
    expect(menus, <String>['b']);

    await tester.tap(find.byKey(const Key('list_row_a')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.tap(find.byKey(const Key('list_row_c')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    expect(menus, <String>['b', 'c']);
    expect(sel.ids, {'a'}, reason: 'Ctrl-click must not toggle selection');
  });

  testWidgets('header cells are buttons that sort', (tester) async {
    VideoSort? sorted;
    await tester.pumpWidget(
      host(
        FileListView(
          files: files,
          selection: FileSelection(),
          sort: VideoSort.nameAsc,
          onSortChanged: (s) => sorted = s,
          onOpen: (_) {},
        ),
      ),
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is GlassPressable && w.key == const Key('list_header_name'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('list_header_name')));
    expect(sorted, VideoSort.nameDesc);
  });

  testWidgets('rubber band reports the built rows it touches', (tester) async {
    final sel = FileSelection()..order = <String>['a', 'b', 'c'];
    await tester.pumpWidget(
      host(
        RubberBandArea(
          onHits: sel.rubberBand,
          onEnd: sel.endRubberBand,
          child: FileListView(
            files: files,
            selection: sel,
            sort: VideoSort.nameAsc,
            onSortChanged: (_) {},
            onOpen: (_) {},
          ),
        ),
      ),
    );
    // Start in the empty area under the three rows, drag up over rows b and c.
    final b = tester.getCenter(find.byKey(const Key('list_row_b')));
    final start = Offset(b.dx, 400);
    final g = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await g.moveTo(Offset(b.dx, b.dy));
    await tester.pump();
    expect(sel.ids, {'b', 'c'});
    expect(find.byKey(const Key('rubber_band_box')), findsOneWidget);
    await g.up();
    await tester.pump();
    expect(find.byKey(const Key('rubber_band_box')), findsNothing);
  });
}
