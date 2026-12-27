import 'dart:async';
import 'dart:io';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/file_selection.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/analytics_view.dart';
import 'package:drive_glass/ui/widgets/bulk_rename_dialog.dart';
import 'package:drive_glass/ui/widgets/cleanup_view.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/duplicates_view.dart';
import 'package:drive_glass/ui/widgets/file_list_view.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/move_to_sheet.dart';
import 'package:drive_glass/ui/widgets/rubber_band.dart';
import 'package:drive_glass/ui/widgets/share_sheet.dart';
import 'package:drive_glass/ui/widgets/subfolder_card.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

Widget _wrap(Widget child) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: const Color(0xFF007AFF),
  ),
  home: Scaffold(body: child),
);

DriveFile _file(
  String id, {
  String? name,
  String mime = 'video/mp4',
  int rating = 0,
}) => DriveFile(
  id: id,
  name: name ?? '$id.mp4',
  parentId: null,
  relPath: id,
  inMyDrive: true,
  mimeType: mime,
  size: 2048,
  modifiedTime: '2026-11-03T10:00:00Z',
  durationMs: 0,
  width: 0,
  height: 0,
  thumbStatus: 'none',
  lastOpened: 0,
  rating: rating,
);

FakeHostPlatformBridge _bridge() {
  final bridge = FakeHostPlatformBridge();
  addTearDown(bridge.dispose);
  return bridge;
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

const _group = DuplicateGroupItem(
  id: 'g',
  tier: DuplicateTier.probable,
  reclaimableBytes: 0,
  files: <DuplicateFileItem>[
    DuplicateFileItem(id: 'x', name: 'x.mp4', relPath: 'x.mp4', sizeBytes: 1),
    DuplicateFileItem(id: 'y', name: 'y.mp4', relPath: 'y.mp4', sizeBytes: 1),
  ],
);

const _cleanup = CleanupAssistantData(
  duplicateGroupCount: 0,
  duplicateRedundantCount: 0,
  duplicateReclaimableBytes: 0,
  emptyFolders: <EmptyFolderEntry>[],
  vfsCacheBytes: 0,
  thumbCacheBytes: 3 * 1024 * 1024,
  thumbFileCount: 1234,
  driveTrashBytes: 0,
  largestFiles: <CleanupInfoFileEntry>[
    CleanupInfoFileEntry(
      id: 'big',
      name: 'big.mp4',
      relPath: 'big.mp4',
      sizeBytes: 9,
    ),
  ],
);

StorageAnalyticsData _analytics({
  List<AnalyticsMonthlyPoint> monthly = const <AnalyticsMonthlyPoint>[],
  List<DailySnapshotPoint> daily = const <DailySnapshotPoint>[],
}) => StorageAnalyticsData(
  totalIndexedBytes: 1,
  totalFiles: 1,
  totalFolders: 1,
  categories: const <StorageCategorySlice>[],
  monthlyGrowth: monthly,
  dailySnapshots: daily,
);

void main() {
  group('8: a failed load is named and offers Retry', () {
    final views =
        <String, (String, Widget Function(bool hasData, VoidCallback retry))>{
          'duplicates': (
            'Could not scan for duplicates',
            (hasData, retry) => DuplicatesView(
              hostBridge: _bridge(),
              groups: hasData ? const [_group] : const [],
              onMoveToTrash: (_) async {},
              loadFailed: true,
              onRescan: retry,
            ),
          ),
          'analytics': (
            'Could not load storage analytics',
            (hasData, retry) => AnalyticsView(
              data: hasData ? _analytics() : null,
              loadFailed: true,
              onRefresh: retry,
            ),
          ),
          'cleanup': (
            'Could not load cleanup suggestions',
            (hasData, retry) => CleanupView(
              hostBridge: _bridge(),
              data: hasData ? _cleanup : null,
              onMoveToTrash: (_) async {},
              loadFailed: true,
              onRefresh: retry,
            ),
          ),
        };
    for (final MapEntry(key: name, value: (message, build)) in views.entries) {
      testWidgets(name, (tester) async {
        _size(tester, const Size(1000, 900));
        var retries = 0;
        await tester.pumpWidget(_wrap(build(false, () => retries++)));
        await tester.pumpAndSettle();
        expect(find.text(message), findsOneWidget);
        expect(find.byIcon(Icons.verified_rounded), findsNothing);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(retries, 1);

        await tester.pumpWidget(_wrap(build(true, () => retries++)));
        await tester.pumpAndSettle();
        expect(find.text(message), findsNothing);
        expect(find.textContaining('Could not refresh'), findsOneWidget);
        expect(
          find.byKey(switch (name) {
            'duplicates' => const Key('dup_group_g'),
            'analytics' => const Key('analytics_quota_card'),
            _ => const Key('cleanup_duplicates_card'),
          }),
          findsOneWidget,
        );
      });
    }
  });

  testWidgets('15: selecting a folder card does not move its content', (
    tester,
  ) async {
    Widget card(bool selected) => _wrap(
      Center(
        child: SizedBox(
          width: 240,
          height: 200,
          child: SubfolderMosaicCard(
            folder: const SubfolderCard(
              id: 'f',
              name: 'Trips',
              relPath: 'Trips',
              videoCount: 1,
            ),
            thumbsDirPath: '/tmp',
            targetCardWidth: 220,
            selected: selected,
            onTap: () {},
          ),
        ),
      ),
    );
    await tester.pumpWidget(card(false));
    await tester.pumpAndSettle();
    expect(find.text('1 item'), findsOneWidget);
    final before = tester.getRect(find.text('Trips'));
    await tester.pumpWidget(card(true));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('Trips')), before);
  });

  testWidgets('36: a rating badge does not move the metadata line', (
    tester,
  ) async {
    Widget card(int rating) => _wrap(
      Center(
        child: SizedBox(
          width: 240,
          height: 211,
          child: VideoGridCard(
            video: _file('v', rating: rating),
            thumbsDirPath: '/tmp',
            targetCardWidth: 220,
            selected: false,
            showFolderPath: false,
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
    );
    await tester.pumpWidget(card(0));
    await tester.pumpAndSettle();
    final line = find.textContaining('2.0 KB');
    final before = tester.getTopLeft(line);
    await tester.pumpWidget(card(4));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('video_rating_v')), findsOneWidget);
    expect(tester.getTopLeft(line), before);
  });

  test('20: Google files use their badge name; no kind is long', () {
    String kind(String mime, [String name = 'Untitled']) =>
        fileKindLabel(_file('k', name: name, mime: mime));
    expect(kind('application/vnd.google-apps.spreadsheet'), 'SHEETS');
    expect(kind('application/vnd.google-apps.presentation'), 'SLIDES');
    expect(kind('video/quicktime'), 'VIDEO');
    expect(kind('application/octet-stream'), 'FILE');
    expect(kind('application/octet-stream', 'a.PSD'), 'PSD');
  });

  group('the list as a sliver', () {
    const chrome = 90.0;
    const lead = 300.0;
    final files = <DriveFile>[for (var i = 0; i < 60; i++) _file('f$i')];
    late FileSelection selection;
    late ScrollController scroll;
    late ValueNotifier<int> epoch;
    late List<VideoSort> sorts;
    final sliverKey = GlobalKey();

    /// The shell's shape: chrome spacer and folders, then the padded list.
    Future<void> pump(WidgetTester tester) async {
      _size(tester, const Size(800, 600));
      selection = FileSelection()
        ..order = <String>[for (final f in files) f.id];
      scroll = ScrollController();
      epoch = ValueNotifier<int>(0);
      sorts = <VideoSort>[];
      addTearDown(selection.dispose);
      addTearDown(scroll.dispose);
      addTearDown(epoch.dispose);
      await tester.pumpWidget(
        _wrap(
          KeyboardRevealScope(
            reveal: KeyboardReveal(
              insets: const EdgeInsets.only(top: chrome, bottom: 40),
            ),
            child: CustomScrollView(
              controller: scroll,
              slivers: <Widget>[
                const SliverToBoxAdapter(child: SizedBox(height: lead)),
                SliverPadding(
                  key: sliverKey,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  sliver: ValueListenableBuilder<int>(
                    valueListenable: epoch,
                    builder: (context, value, _) => FileListView(
                      asSliver: true,
                      files: files,
                      selection: selection,
                      sort: VideoSort.nameAsc,
                      keyboardFocusEpoch: value,
                      onSortChanged: sorts.add,
                      onOpen: (_) {},
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 900)),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final header = find.byKey(const Key('list_header_name'));
    double headerHeight(WidgetTester tester) => tester
        .getSize(
          find.ancestor(of: header, matching: find.byType(Container)).first,
        )
        .height;
    Finder row(int i) => find.byKey(Key('list_row_f$i'));

    testWidgets('20: the header stays below the chrome and still sorts', (
      tester,
    ) async {
      await pump(tester);
      final inHeader = tester.getTopLeft(header).dy - lead;
      expect(
        tester.getTopLeft(row(0)).dy,
        lead + headerHeight(tester),
        reason: 'the header takes its own height, no more',
      );

      // Between the chrome and the viewport edge, then far past it.
      for (final offset in <double>[250, 1000]) {
        scroll.jumpTo(offset);
        await tester.pump();
        expect(tester.getTopLeft(header).dy, chrome + inHeader);
      }
      await tester.tap(header);
      await tester.pumpAndSettle();
      expect(sorts, <VideoSort>[VideoSort.nameDesc]);
      expect(selection.isEmpty, isTrue, reason: 'no row under it was hit');

      // The shell's arithmetic: the extent of a row is where the row is.
      final i =
          files.indexWhere((f) => row(files.indexOf(f)).evaluate().isNotEmpty) +
          5;
      final (start, end) = KeyboardReveal.extentOf(
        sliverKey.currentContext!,
        i,
      )!;
      expect(start - scroll.offset, tester.getTopLeft(row(i)).dy);
      expect(end - start, FileListView.rowHeight);

      // It leaves with the last row instead of floating over what follows.
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      expect(header.hitTestable(), findsNothing);
    });

    testWidgets('20: arrow navigation lands a row clear of the header', (
      tester,
    ) async {
      await pump(tester);
      scroll.jumpTo(1000);
      await tester.pumpAndSettle();
      // The first row whose top is above the header's lower edge.
      final edge = chrome + headerHeight(tester);
      final hidden = <int>[
        for (var i = 0; i < files.length; i++)
          if (row(i).evaluate().isNotEmpty &&
              tester.getTopLeft(row(i)).dy < edge)
            i,
      ].last;
      selection.click('f$hidden');
      epoch.value++;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(row(hidden)).dy, edge);
    });

    testWidgets('14: selecting rebuilds only the rows that change', (
      tester,
    ) async {
      await pump(tester);
      selection.click('f0');
      epoch.value++;
      await tester.pumpAndSettle();
      final rebuilt = <String>[];
      debugOnRebuildDirtyWidget = (e, _) {
        if (e.widget.runtimeType.toString() == '_Row') {
          rebuilt.add(e.findAncestorWidgetOfExactType<RubberBandItem>()!.id);
        }
      };
      try {
        // An arrow step, as the shell sends it.
        selection.click('f1');
        epoch.value++;
        await tester.pumpAndSettle();
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      expect(rebuilt.toSet(), <String>{'f0', 'f1'});
    });

    testWidgets('44: a click draws no focus ring, the keyboard does', (
      tester,
    ) async {
      await pump(tester);
      Finder ring(int i) => find.descendant(
        of: row(i),
        matching: find.byWidgetPredicate(
          (w) =>
              w is CustomPaint && w.foregroundPainter is GlassFocusRingPainter,
        ),
      );
      await tester.tap(row(1), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(selection.focus, 'f1');
      expect(
        FocusManager.instance.highlightMode,
        FocusHighlightMode.traditional,
      );
      expect(ring(1), findsNothing);

      selection.click('f2');
      epoch.value++;
      await tester.pumpAndSettle();
      expect(ring(2), findsOneWidget);
      await tester.tap(row(2), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(ring(2), findsNothing);
    });
  });

  testWidgets('30: clearing thumbnails asks first, with count and size', (
    tester,
  ) async {
    _size(tester, const Size(1000, 2000));
    var cleared = 0;
    await tester.pumpWidget(
      _wrap(
        CleanupView(
          hostBridge: _bridge(),
          data: _cleanup,
          onMoveToTrash: (_) async {},
          onClearThumbnailCache: () => cleared++,
        ),
      ),
    );
    final clear = find.byKey(const Key('cleanup_clear_thumb_cache'));
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(cleared, 0);
    expect(
      find.text('Delete 1,234 cached thumbnails (3.0 MB)?'),
      findsOneWidget,
    );
    // Return right after the click cancels: Cancel holds the focus.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(cleared, 0);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const Key('cleanup_confirm_clear_thumb_cache')),
    );
    await tester.pumpAndSettle();
    expect(cleared, 1);
    expect(clear, findsOneWidget);
  });

  testWidgets('30: an info row lights up only when it does something', (
    tester,
  ) async {
    _size(tester, const Size(1000, 2000));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    for (final ValueChanged<String>? inspect in <ValueChanged<String>?>[
      null,
      (_) {},
    ]) {
      await mouse.moveTo(Offset.zero);
      await tester.pumpWidget(
        _wrap(
          CleanupView(
            hostBridge: _bridge(),
            data: _cleanup,
            onMoveToTrash: (_) async {},
            onInspectFile: inspect,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(find.text('big.mp4')));
      await tester.pumpAndSettle();
      final box = tester.widget<Container>(
        find
            .ancestor(
              of: find.text('big.mp4'),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(
        (box.decoration! as BoxDecoration).color == Colors.transparent,
        inspect == null,
      );
    }
  });

  group('31: a dialog opens with its first field focused', () {
    for (final (key, build)
        in <(String, Widget Function(FakeHostPlatformBridge))>[
          (
            'bulk_rename_find_field',
            (bridge) => BulkRenameDialog(
              files: <DriveFile>[_file('a')],
              hostBridge: bridge,
              onLoadSiblingNames: (_) async => const {},
              onPreview: (_, _, _) => const [],
              onExecute: (_) async => true,
              onUndo: () async => true,
              canUndo: false,
              onClose: () {},
            ),
          ),
          (
            'share_email_field',
            (bridge) => ShareSheet(
              hostBridge: bridge,
              itemName: 'a',
              people: const <SharePerson>[],
              onAddPerson: (_, _, _) {},
              onRemove: (_) {},
              onClose: () {},
            ),
          ),
        ]) {
      testWidgets(key, (tester) async {
        _size(tester, const Size(1200, 900));
        final bridge = _bridge();
        // The opener holds the focus, as a toolbar button would.
        Widget host(Widget? modal) => _wrap(
          Stack(
            fit: StackFit.expand,
            children: <Widget>[
              TextButton(
                autofocus: true,
                onPressed: () {},
                child: const Text('opener'),
              ),
              Positioned.fill(child: GlassModalHost(modal: modal)),
            ],
          ),
        );
        await tester.pumpWidget(host(null));
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          host(GlassModalScrim(onDismiss: () {}, child: build(bridge))),
        );
        await tester.pumpAndSettle();
        final field = find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(EditableText),
        );
        expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
      });
    }
  });

  testWidgets('32: a dropdown opens the native menu with the choice ticked', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final bridge = _bridge()..nextContextMenuResult = '1';
    final picked = <int?>[];
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 200,
          child: GlassDropdown<int>(
            key: const Key('dd'),
            hostBridge: bridge,
            value: 1,
            semanticLabel: 'Quality',
            items: const <DropdownMenuItem<int>>[
              DropdownMenuItem(value: 1, child: Text('High')),
              DropdownMenuItem(value: 2, child: Text('Low')),
            ],
            onChanged: picked.add,
          ),
        ),
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Quality: High')),
      isSemantics(isButton: true, isFocusable: true, hasTapAction: true),
    );
    await tester.tap(find.byKey(const Key('dd')));
    await tester.pumpAndSettle();
    expect(
      <(String, bool)>[
        for (final e in bridge.contextMenuCalls.single.items)
          (e.title, e.checked),
      ],
      <(String, bool)>[('High', true), ('Low', false)],
    );
    expect(picked, <int?>[2]);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(bridge.contextMenuCalls, hasLength(2));
    handle.dispose();
  });

  testWidgets('40: leaf rows and rows with subfolders line up', (tester) async {
    _size(tester, const Size(800, 700));
    await tester.pumpWidget(
      _wrap(
        MoveToSheet(
          hostBridge: _bridge(),
          root: const FolderNode(
            id: 'root',
            name: 'My Drive',
            children: <FolderNode>[
              FolderNode(id: 'leaf', name: 'Leaf'),
              FolderNode(
                id: 'branch',
                name: 'Branch',
                children: <FolderNode>[FolderNode(id: 'x', name: 'X')],
              ),
            ],
          ),
          title: 'Move',
          parentFolderIds: const <String>{},
          onMove: (_) {},
          onCancel: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (find.text('Leaf').evaluate().isEmpty) {
      await tester.tap(find.byKey(const Key('move_to_toggle_root')));
      await tester.pumpAndSettle();
    }
    Rect icon(String id) => tester.getRect(
      find.descendant(
        of: find.byKey(Key('move_to_node_$id')),
        matching: find.byIcon(Icons.folder_rounded),
      ),
    );
    double height(String id) =>
        tester.getSize(find.byKey(Key('move_to_node_$id'))).height;
    expect(icon('leaf').left, icon('branch').left);
    expect(height('leaf'), height('branch'));
  });

  testWidgets('43: the charts print their minimum and maximum', (tester) async {
    _size(tester, const Size(1000, 1200));
    const mb = 1024 * 1024;
    await tester.pumpWidget(
      _wrap(
        AnalyticsView(
          data: _analytics(
            monthly: const <AnalyticsMonthlyPoint>[
              AnalyticsMonthlyPoint(
                month: '2026-01',
                bytes: 2 * mb,
                fileCount: 1,
              ),
              AnalyticsMonthlyPoint(
                month: '2026-02',
                bytes: 5 * mb,
                fileCount: 1,
              ),
            ],
            daily: const <DailySnapshotPoint>[
              DailySnapshotPoint(
                date: '2026-01-01',
                totalBytes: 7 * mb,
                fileCount: 1,
              ),
              DailySnapshotPoint(
                date: '2026-01-02',
                totalBytes: 9 * mb,
                fileCount: 1,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    List<String?> labels(String key) => <String?>[
      for (final t in tester.widgetList<Text>(
        find.descendant(of: find.byKey(Key(key)), matching: find.byType(Text)),
      ))
        t.data,
    ];
    // Bars stand on zero.
    expect(labels('analytics_monthly_chart'), <String>['5.0 MB', '0 B']);
    expect(labels('analytics_snapshot_chart'), <String>['9.0 MB', '7.0 MB']);
  });

  // Last: a loaded font stays loaded for the tests after it.
  final systemFont = File('/System/Library/Fonts/SFNS.ttf');
  testWidgets('2: every Settings tab label fits in the system font', (
    tester,
  ) async {
    _size(tester, const Size(1440, 900));
    final bytes = systemFont.readAsBytesSync();
    await tester.runAsync(
      (FontLoader(
        DriveGlassTheme.textFont,
      )..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)))).load,
    );
    final lib = FakeDriveLibraryService();
    final host = FakeHostPlatformBridge();
    final centre = TaskCentre(runners: const []);
    final c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    unawaited(c.initialize());
    await tester.pumpWidget(
      _wrap(
        ListenableBuilder(
          listenable: c,
          builder: (context, _) =>
              DriveGlassShell(controller: c, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();
    c.openSettings();
    await tester.pumpAndSettle();
    for (final tab in <String>[
      'mountAndPaths',
      'vfsCache',
      'transfersAndSync',
      'commandAndLogs',
    ]) {
      // Selected is the widest weight.
      await tester.tap(find.byKey(Key('settings_tab_$tab')));
      await tester.pumpAndSettle();
      final label = tester.renderObject<RenderParagraph>(
        find
            .descendant(
              of: find.byKey(Key('settings_tab_$tab')),
              matching: find.byType(RichText),
            )
            .last,
      );
      expect(label.didExceedMaxLines, isFalse, reason: tab);
      expect(
        label.size.width,
        greaterThanOrEqualTo(label.getMaxIntrinsicWidth(double.infinity)),
        reason: tab,
      );
    }
  }, skip: !systemFont.existsSync());
}
