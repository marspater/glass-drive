import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/state/file_selection.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/file_list_view.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/rubber_band.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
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
    addTearDown(sel.dispose);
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
    expect(
      find.descendant(
        of: find.byKey(const Key('list_row_b')),
        matching: find.byType(AnimatedContainer),
      ),
      findsNothing,
    );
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

  testWidgets('a quick ⌘-click toggles; a press on a selected row keeps the '
      'selection for a drag', (tester) async {
    final sel = FileSelection()..order = <String>['a', 'b', 'c'];
    addTearDown(sel.dispose);
    await tester.pumpWidget(
      host(
        FileListView(
          files: files,
          selection: sel,
          sort: VideoSort.nameAsc,
          onSortChanged: (_) {},
          onOpen: (_) {},
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('list_row_a')));
    await tester.pump(const Duration(milliseconds: 400));
    // The modifier is up again before the double-tap window ends.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(find.byKey(const Key('list_row_b')));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 400));
    expect(sel.ids, {'a', 'b'});

    final press = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list_row_a'))),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(sel.ids, {'a', 'b'});
    await press.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(sel.ids, {'a'});
  });

  testWidgets('header click toggles sort direction', (tester) async {
    final sel = FileSelection();
    addTearDown(sel.dispose);
    final calls = <VideoSort>[];
    var sort = VideoSort.modifiedDesc;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, set) => FileListView(
            files: files,
            selection: sel,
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
    addTearDown(sel.dispose);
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
    final sel = FileSelection();
    addTearDown(sel.dispose);
    VideoSort? sorted;
    await tester.pumpWidget(
      host(
        FileListView(
          files: files,
          selection: sel,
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
    addTearDown(sel.dispose);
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

  group('keyboard navigation reveal', () {
    final many = <DriveFile>[
      for (var i = 0; i < 60; i++) file('f$i', 'file $i.mp4'),
    ];
    FileSelection sel() {
      final s = FileSelection()..order = <String>[for (final f in many) f.id];
      addTearDown(s.dispose);
      return s;
    }

    // The gallery's scope, as the shell provides it.
    late KeyboardReveal reveal;
    setUp(() => reveal = KeyboardReveal());

    Widget list(FileSelection s, ScrollController c, int epoch) => host(
      KeyboardRevealScope(
        reveal: reveal,
        child: SizedBox(
          height: 200,
          child: FileListView(
            files: many,
            selection: s,
            sort: VideoSort.nameAsc,
            onSortChanged: (_) {},
            onOpen: (_) {},
            controller: c,
            keyboardFocusEpoch: epoch,
          ),
        ),
      ),
    );

    bool rowFocused(WidgetTester tester, String id) =>
        Focus.of(tester.element(find.byKey(Key('list_row_$id'))))
            .hasPrimaryFocus;

    testWidgets('a row mounted after the navigation epoch takes focus', (
      tester,
    ) async {
      final s = sel()..click('f50');
      final c = ScrollController();
      addTearDown(c.dispose);
      // f50 is far outside the cache extent when the epoch changes.
      await tester.pumpWidget(list(s, c, 101));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('list_row_f50')), findsNothing);
      // The shell scrolls the target in; the row mounts and takes focus.
      reveal.arm(101);
      c.jumpTo(48 * FileListView.rowHeight);
      await tester.pumpAndSettle();
      expect(rowFocused(tester, 'f50'), isTrue);

      // Scrolled away and back for the same epoch: no focus grab, no jump.
      c.jumpTo(0);
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      c.jumpTo(48 * FileListView.rowHeight);
      await tester.pumpAndSettle();
      expect(c.offset, 48 * FileListView.rowHeight);
      expect(rowFocused(tester, 'f50'), isFalse);
    });

    testWidgets('a row the user scrolls in by hand never takes focus', (
      tester,
    ) async {
      final s = sel()..click('f50');
      final c = ScrollController();
      addTearDown(c.dispose);
      await tester.pumpWidget(list(s, c, 1));
      await tester.pumpAndSettle();
      // Navigation epoch 1 is pending, but no keyboard scroll is under way.
      c.jumpTo(48 * FileListView.rowHeight);
      await tester.pumpAndSettle();
      expect(c.offset, 48 * FileListView.rowHeight);
      expect(rowFocused(tester, 'f50'), isFalse);
    });

    testWidgets('a reveal lands the row clear of the scope insets', (
      tester,
    ) async {
      reveal.insets = const EdgeInsets.only(top: 50, bottom: 30);
      final s = sel()..click('f11');
      final c = ScrollController();
      addTearDown(c.dispose);
      await tester.pumpWidget(list(s, c, 1));
      await tester.pumpAndSettle();
      c.jumpTo(10 * FileListView.rowHeight);
      await tester.pumpAndSettle();
      // f10 sits at the viewport top, under the 50pt of chrome.
      s.click('f10');
      await tester.pumpWidget(list(s, c, 2));
      await tester.pumpAndSettle();
      expect(c.offset, 10 * FileListView.rowHeight - 50);
      // f20's bottom edge would end under the 30pt bottom chrome.
      s.click('f20');
      await tester.pumpWidget(list(s, c, 3));
      await tester.pumpAndSettle();
      final viewport = tester.getSize(find.byType(Scrollable).last).height;
      expect(c.offset, 21 * FileListView.rowHeight + 30 - viewport);
    });

    testWidgets('a click after arrow navigation does not scroll', (
      tester,
    ) async {
      final s = sel()..click('f11');
      final c = ScrollController();
      addTearDown(c.dispose);
      await tester.pumpWidget(list(s, c, 1));
      await tester.pumpAndSettle();
      c.jumpTo(10.5 * FileListView.rowHeight);
      await tester.pumpAndSettle();
      // f10, half hidden, becomes the focus by a click: same epoch.
      s.click('f10');
      await tester.pumpWidget(list(s, c, 1));
      await tester.pumpAndSettle();
      expect(c.offset, 10.5 * FileListView.rowHeight);
    });

    testWidgets('moving up to a row clipped at the top reveals its top edge', (
      tester,
    ) async {
      final s = sel()..click('f11');
      final c = ScrollController();
      addTearDown(c.dispose);
      await tester.pumpWidget(list(s, c, 200));
      await tester.pumpAndSettle();
      // f10 half above the viewport.
      c.jumpTo(10.5 * FileListView.rowHeight);
      await tester.pumpAndSettle();
      s.click('f10');
      await tester.pumpWidget(list(s, c, 201));
      await tester.pumpAndSettle();
      expect(c.offset, 10 * FileListView.rowHeight);
      expect(rowFocused(tester, 'f10'), isTrue);

      // A fully visible row leaves the scroll position alone.
      s.click('f11');
      await tester.pumpWidget(list(s, c, 202));
      await tester.pumpAndSettle();
      expect(c.offset, 10 * FileListView.rowHeight);
    });
  });

  testWidgets('a grid card first built as the navigated item takes focus', (
    tester,
  ) async {
    // The gallery is scrolling navigation 300's target in.
    await tester.pumpWidget(
      host(
        KeyboardRevealScope(
          reveal: KeyboardReveal()..arm(300),
          child: SizedBox(
            width: 240,
            height: 260,
            child: VideoGridCard(
              video: file('v', 'v.mov'),
              thumbsDirPath: '/tmp',
              targetCardWidth: 220,
              selected: true,
              showFolderPath: false,
              isFocusedItem: true,
              keyboardFocusEpoch: 300,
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
    await tester.pumpAndSettle();
    final focus = FocusManager.instance.primaryFocus?.context;
    expect(focus, isNotNull);
    expect(focus!.findAncestorWidgetOfExactType<VideoGridCard>(), isNotNull);
  });
}
