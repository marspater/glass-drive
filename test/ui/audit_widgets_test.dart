import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/ui/state/tab_state.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/data/bulk_rename_engine.dart';
import 'package:drive_glass/ui/widgets/bulk_rename_dialog.dart';
import 'package:drive_glass/ui/widgets/cleanup_view.dart';
import 'package:drive_glass/ui/widgets/custom_thumbnail_sheet.dart';
import 'package:drive_glass/ui/widgets/duplicates_view.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/smart_folder_dialog.dart';
import 'package:drive_glass/ui/widgets/tab_strip.dart';
import 'package:drive_glass/ui/widgets/thumbnail_image.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

DriveFile file(String id, String name, {int size = 2048, int durationMs = 0}) =>
    DriveFile(
      id: id,
      name: name,
      parentId: null,
      relPath: name,
      inMyDrive: true,
      mimeType: 'video/mp4',
      size: size,
      modifiedTime: '2026-11-03T10:00:00Z',
      durationMs: durationMs,
      width: 0,
      height: 0,
      thumbStatus: 'none',
      lastOpened: 0,
    );

Widget wrap(Widget child) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: const Color(0xFF007AFF),
  ),
  home: Scaffold(body: Center(child: child)),
);

const renamedA = 'new_a.mov';

void main() {
  group('Smart Folder dialog', () {
    Future<List<SmartFolder>> pumpDialog(
      WidgetTester tester, {
      SmartFolder? existing,
      Future<void> Function(int id)? onDelete,
    }) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final saved = <SmartFolder>[];
      await tester.pumpWidget(
        wrap(
          SmartFolderDialog(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            existingFolder: existing,
            onSave: (f) async => saved.add(f),
            onDelete: onDelete,
            onClose: () {},
          ),
        ),
      );
      await tester.enterText(
        find.byKey(const Key('smart_folder_name_field')),
        'Reds',
      );
      return saved;
    }

    void setField(WidgetTester tester, SmartRuleField field) {
      tester
          .widget<GlassDropdown<SmartRuleField>>(
            find.descendant(
              of: find.byKey(const Key('smart_folder_rule_0')),
              matching: find.byType(GlassDropdown<SmartRuleField>),
            ),
          )
          .onChanged!(field);
    }

    testWidgets('F-04: a field change stores the value the dropdown shows', (
      tester,
    ) async {
      final saved = await pumpDialog(tester);
      setField(tester, SmartRuleField.colorLabel);
      await tester.pump();
      await tester.tap(find.byKey(const Key('smart_folder_save_button')));
      await tester.pumpAndSettle();
      expect(saved.single.rules.rules.single.value, 'red');
    });

    testWidgets('F-04: an invalid rule is refused with its message', (
      tester,
    ) async {
      final saved = await pumpDialog(tester);
      setField(tester, SmartRuleField.sizeBytes);
      await tester.pump();
      await tester.enterText(
        find.descendant(
          of: find.byKey(const Key('smart_folder_rule_0')),
          matching: find.byType(TextField),
        ),
        'huge',
      );
      await tester.tap(find.byKey(const Key('smart_folder_save_button')));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      expect(find.textContaining('enter a size'), findsOneWidget);
    });

    testWidgets('F-10: Delete asks for confirmation first', (tester) async {
      final deleted = <int>[];
      await pumpDialog(
        tester,
        existing: const SmartFolder(
          id: 7,
          name: 'Reds',
          rules: SmartFolderGroup(
            rules: <SmartFolderRule>[
              SmartFolderRule(
                field: SmartRuleField.name,
                operator: SmartRuleOperator.contains,
                value: 'x',
              ),
            ],
          ),
        ),
        onDelete: (id) async => deleted.add(id),
      );
      await tester.tap(find.byKey(const Key('smart_folder_delete_button')));
      await tester.pumpAndSettle();
      expect(deleted, isEmpty);
      await tester.tap(
        find.byKey(const Key('smart_folder_confirm_delete_button')),
      );
      await tester.pumpAndSettle();
      expect(deleted, <int>[7]);
    });
  });

  group('Bulk Rename dialog', () {
    final fileA = file('a', 'a.mov');
    var previewCalls = 0;
    var previewSiblings = <String, Set<String>>{};
    List<BulkRenamePreviewItem> preview(
      List<DriveFile> files,
      BulkRenameRule rule,
      Map<String, Set<String>> siblingNames,
    ) {
      previewCalls++;
      previewSiblings = siblingNames;
      return <BulkRenamePreviewItem>[
        for (final f in files)
          BulkRenamePreviewItem(
            file: f,
            oldName: f.name,
            newName: '${rule.prefix}${f.name}',
          ),
      ];
    }

    Widget dialog({
      List<DriveFile>? files,
      Future<bool> Function()? onUndo,
      Future<Map<String, Set<String>>> Function()? load,
      List<Object>? executed,
      Object? revision,
    }) => wrap(
      BulkRenameDialog(
        files: files ?? <DriveFile>[fileA],
        hostBridge: (() {
          final h = FakeHostPlatformBridge();
          addTearDown(h.dispose);
          return h;
        })(),
        onLoadSiblingNames: (_) => load?.call() ?? Future.value(const {}),
        onPreview: preview,
        onExecute: (renames) async {
          executed?.add(renames);
          return true;
        },
        onUndo: onUndo ?? () async => true,
        canUndo: true,
        onClose: () {},
        libraryRevision: revision,
      ),
    );

    setUp(() => previewCalls = 0);

    testWidgets('a library change rereads sibling names, typing does not', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var loads = 0;
      var siblings = <String, Set<String>>{
        '': {renamedA},
      };
      Widget open(Object revision) => dialog(
        revision: revision,
        load: () async {
          loads++;
          return siblings;
        },
      );
      final before = Object();
      await tester.pumpWidget(open(before));
      await tester.enterText(
        find.byKey(const Key('bulk_rename_prefix_field')),
        'new_',
      );
      await tester.pumpAndSettle(const Duration(seconds: 1));
      await tester.pumpWidget(open(before));
      expect(loads, 1);
      expect(previewSiblings[''], {renamedA});

      siblings = <String, Set<String>>{};
      await tester.pumpWidget(open(Object()));
      await tester.pump();
      expect(loads, 2);
      expect(previewSiblings, isEmpty);
    });

    testWidgets(
      'no rename until sibling names load, and Retry after a failure',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var gate = Completer<Map<String, Set<String>>>();
        final executed = <Object>[];
        await tester.pumpWidget(
          dialog(load: () => gate.future, executed: executed),
        );
        await tester.enterText(
          find.byKey(const Key('bulk_rename_prefix_field')),
          'new_',
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Checking existing names…'), findsOneWidget);
        expect(executed, isEmpty);

        gate.completeError(StateError('worker died'));
        await tester.pumpAndSettle();
        expect(find.text('Could not check existing names.'), findsOneWidget);

        gate = Completer<Map<String, Set<String>>>();
        await tester.tap(find.byKey(const Key('bulk_rename_retry_button')));
        gate.complete(const {});
        await tester.pumpAndSettle();
        expect(find.text(renamedA), findsOneWidget);
        await tester.tap(find.byKey(const Key('bulk_rename_execute_button')));
        await tester.pumpAndSettle();
        expect(executed, hasLength(1));
      },
    );

    testWidgets('no rename while names reload after a library change', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var gate = Completer<Map<String, Set<String>>>()..complete(const {});
      final executed = <Object>[];
      Widget at(Object revision) => dialog(
        load: () => gate.future,
        executed: executed,
        revision: revision,
      );
      await tester.pumpWidget(at(1));
      await tester.enterText(
        find.byKey(const Key('bulk_rename_prefix_field')),
        'new_',
      );
      await tester.pumpAndSettle();

      gate = Completer<Map<String, Set<String>>>();
      await tester.pumpWidget(at(2));
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.tap(find.byKey(const Key('bulk_rename_execute_button')));
      await tester.pump();
      expect(executed, isEmpty);

      gate.complete(const {});
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('bulk_rename_execute_button')));
      await tester.pumpAndSettle();
      expect(executed, hasLength(1));
    });

    testWidgets('F-11: a failed undo is reported, not announced as done', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(dialog(onUndo: () async => false));
      await tester.tap(find.byKey(const Key('bulk_rename_undo_button')));
      await tester.pumpAndSettle();
      expect(find.text('Reverted last bulk rename.'), findsNothing);
      expect(find.textContaining('Could not undo'), findsOneWidget);
    });

    testWidgets('F-05: the preview is debounced out of build', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(dialog());
      final initial = previewCalls;
      for (final text in <String>['x', 'xy', 'xyz']) {
        await tester.enterText(
          find.byKey(const Key('bulk_rename_prefix_field')),
          text,
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(previewCalls, initial);
      await tester.pump(const Duration(milliseconds: 200));
      expect(previewCalls, initial + 1);
      expect(find.text('xyza.mov'), findsOneWidget);

      await tester.pumpWidget(
        dialog(files: <DriveFile>[fileA, file('b', 'b.mov')]),
      );
      await tester.pump(); // other files reload their sibling names
      expect(find.text('xyzb.mov'), findsOneWidget);
    });
  });

  testWidgets('the thumbnail sheet samples candidate frames when it opens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var sampled = 0;
    await tester.pumpWidget(
      wrap(
        CustomThumbnailSheet(
          hostBridge: (() {
            final h = FakeHostPlatformBridge();
            addTearDown(h.dispose);
            return h;
          })(),
          file: file('v', 'v.mov', durationMs: 60000),
          thumbsDirPath: '/tmp',
          onSampleCandidates: () async {
            sampled++;
            return const <ThumbnailCandidateFrame>[
              ThumbnailCandidateFrame(
                position: 0.5,
                timestampMs: 30000,
                imagePath: '/tmp/f.jpg',
                score: 0.8,
                isBest: true,
              ),
            ];
          },
          onApplyThumbnail: (_) async => true,
          onClose: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(sampled, 1);
    expect(find.text('Best'), findsOneWidget);
  });

  testWidgets('F-13: a slow frame extraction does not override a later pick', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final extract = Completer<String?>();
    final applied = <String>[];
    var discarded = 0;
    await tester.pumpWidget(
      wrap(
        CustomThumbnailSheet(
          hostBridge: (() {
            final h = FakeHostPlatformBridge();
            addTearDown(h.dispose);
            return h;
          })(),
          file: file('v', 'v.mov', durationMs: 60000),
          thumbsDirPath: '/tmp',
          onExtractFrameAt: (_) => extract.future,
          onPickCustomImage: () async => '/tmp/picked.jpg',
          onApplyThumbnail: (path) async {
            applied.add(path);
            return false;
          },
          onDiscardCandidates: () => discarded++,
          onClose: () {},
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('thumb_extract_frame')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('thumb_pick_image')));
    await tester.pump();
    extract.complete('/tmp/frame.jpg');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('thumb_apply')));
    await tester.pumpAndSettle();
    expect(applied, <String>['/tmp/picked.jpg']);

    await tester.pumpWidget(const SizedBox());
    expect(discarded, 1, reason: 'closed without a successful Apply');
  });

  group('V-04: Shift-Tab onto a card', () {
    Future<List<String>> focusCardWithShift(
      WidgetTester tester, {
      required bool withFocusSelect,
    }) async {
      final calls = <String>[];
      await tester.pumpWidget(
        wrap(
          SizedBox(
            width: 240,
            height: 240,
            child: VideoGridCard(
              video: file('v', 'v.mov'),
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
              onSelect: () => calls.add('click'),
              onFocusSelect: withFocusSelect ? () => calls.add('focus') : null,
            ),
          ),
        ),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      Focus.of(
        tester.element(
          find
              .descendant(
                of: find.byType(VideoGridCard),
                matching: find.byType(Listener),
              )
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      return calls;
    }

    testWidgets('uses the modifier-free select', (tester) async {
      expect(await focusCardWithShift(tester, withFocusSelect: true), <String>[
        'focus',
      ]);
    });

    testWidgets('without it, does not range-select', (tester) async {
      expect(await focusCardWithShift(tester, withFocusSelect: false), isEmpty);
    });
  });

  testWidgets('V-03: eviction removes the ResizeImage keys actually cached', (
    tester,
  ) async {
    final cache = PaintingBinding.instance.imageCache;
    final keys = <Object>[];
    for (final w in ThumbnailImage.decodeBuckets) {
      final key = await ResizeImage(
        FileImage(File('/thumbs/v3.jpg')),
        width: w,
      ).obtainKey(ImageConfiguration.empty);
      cache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(Completer<ImageInfo>().future),
      );
      keys.add(key);
    }
    expect(keys.every(cache.containsKey), isTrue);
    ThumbnailImage.evictFromCache(thumbsDirPath: '/thumbs', videoId: 'v3');
    await tester.pump();
    expect(keys.where(cache.containsKey), isEmpty);
  });

  group('V-07/V-08: trash actions', () {
    DuplicateGroupItem group({required bool verified}) => DuplicateGroupItem(
      id: 'g',
      tier: DuplicateTier.confirmedIdentical,
      reclaimableBytes: 10,
      canVerifyHash: !verified,
      files: const <DuplicateFileItem>[
        DuplicateFileItem(
          id: 'k',
          name: 'keep.mov',
          relPath: 'keep.mov',
          sizeBytes: 10,
          isRecommendedKeeper: true,
        ),
        DuplicateFileItem(
          id: 'd',
          name: 'dup.mov',
          relPath: 'dup.mov',
          sizeBytes: 10,
        ),
      ],
    );

    GlassPill pill(WidgetTester tester, String key) =>
        tester.widget<GlassPill>(find.byKey(Key(key)));

    testWidgets('V-07: an unverified identical group cannot be trashed', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        wrap(
          DuplicatesView(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            groups: <DuplicateGroupItem>[group(verified: false)],
            onMoveToTrash: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(pill(tester, 'dup_trash_group_g').onTap, isNull);
      await tester.tap(find.byKey(const Key('dup_select_d')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('duplicates_trash_selected')), findsNothing);
    });

    testWidgets('a failed duplicate trash keeps the checked rows', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var fail = true;
      await tester.pumpWidget(
        wrap(
          DuplicatesView(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            groups: <DuplicateGroupItem>[group(verified: true)],
            onMoveToTrash: (_) async {
              if (fail) throw const DuplicateTrashFailed();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = find.byKey(const Key('duplicates_trash_selected'));
      await tester.tap(find.byKey(const Key('dup_select_d')));
      await tester.pumpAndSettle();
      await tester.tap(bar);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('trash_confirm_submit')));
      await tester.pumpAndSettle();
      expect(bar, findsOneWidget);

      fail = false;
      await tester.tap(bar);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('trash_confirm_submit')));
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
    });

    testWidgets('V-08: Duplicates trash is disabled while it runs', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final gate = Completer<void>();
      var calls = 0;
      await tester.pumpWidget(
        wrap(
          DuplicatesView(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            groups: <DuplicateGroupItem>[group(verified: true)],
            onMoveToTrash: (_) {
              calls++;
              return gate.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('dup_trash_group_g')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('trash_confirm_submit')));
      await tester.pump();
      expect(calls, 1);
      expect(pill(tester, 'dup_trash_group_g').onTap, isNull);
      expect(find.text('Moving to Trash…'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(pill(tester, 'dup_trash_group_g').onTap, isNotNull);
    });

    testWidgets('V-08: Cleanup trash is disabled while it runs', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final gate = Completer<void>();
      await tester.pumpWidget(
        wrap(
          CleanupView(
            hostBridge: (() {
              final h = FakeHostPlatformBridge();
              addTearDown(h.dispose);
              return h;
            })(),
            data: const CleanupAssistantData(
              duplicateGroupCount: 0,
              duplicateRedundantCount: 0,
              duplicateReclaimableBytes: 0,
              vfsCacheBytes: 0,
              thumbCacheBytes: 0,
              driveTrashBytes: 0,
              emptyFolders: <EmptyFolderEntry>[
                EmptyFolderEntry(id: 'e', name: 'Empty', relPath: 'Empty'),
              ],
            ),
            onMoveToTrash: (_) => gate.future,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = find.byKey(const Key('cleanup_trash_empty_folders'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('trash_confirm_submit')));
      await tester.pump();
      expect(pill(tester, 'cleanup_trash_empty_folders').onTap, isNull);
      expect(find.text('Moving to Trash…'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(pill(tester, 'cleanup_trash_empty_folders').onTap, isNotNull);
    });
  });

  testWidgets('U-14: the active tab scrolls into view', (tester) async {
    tester.view.physicalSize = const Size(500, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tabs = <BrowserTabState>[
      for (var i = 0; i < 14; i++)
        BrowserTabState(id: 't$i', title: 'A fairly long tab title $i'),
    ];
    Widget strip(int active) => wrap(
      SizedBox(
        width: 500,
        child: TabStrip(
          tabs: tabs,
          activeTabIndex: active,
          canReopenClosedTab: false,
          hostBridge: (() {
            final h = FakeHostPlatformBridge();
            addTearDown(h.dispose);
            return h;
          })(),
          onSelectTab: (_) {},
          onNewTab: () {},
          onCloseTab: (_) {},
          onDuplicateTab: (_) {},
          onReorderTab: (_, _) {},
          onReopenClosedTab: () {},
        ),
      ),
    );
    await tester.pumpWidget(strip(0));
    await tester.pumpWidget(strip(13));
    await tester.pumpAndSettle();
    final last = tester.getRect(find.byKey(const Key('tab_item_t13')));
    expect(last.right, lessThanOrEqualTo(500));
    expect(last.left, greaterThanOrEqualTo(0));
  });

  testWidgets('U-09: a GlassPill is reachable by Tab and activates on Enter', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      wrap(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const GlassPill(key: Key('off'), label: 'Disabled'),
            GlassPill(key: const Key('on'), label: 'Go', onTap: () => taps++),
          ],
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final focused = FocusManager.instance.primaryFocus?.context;
    expect(
      focused?.findAncestorWidgetOfExactType<GlassPill>()?.key,
      const Key('on'),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(taps, 2);
  });

  testWidgets('the card menu offers bulk move, trash and fix for a selection', (
    tester,
  ) async {
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    final calls = <String>[];
    await tester.pumpWidget(
      wrap(
        SizedBox(
          width: 220,
          height: 260,
          child: VideoGridCard(
            video: file('v', 'v.mov'),
            thumbsDirPath: '/tmp',
            targetCardWidth: 220,
            selected: true,
            selectedCount: 3,
            showFolderPath: false,
            hostBridge: host,
            onPlay: () {},
            onDownload: () {},
            onQuickLook: () {},
            onRevealInFinder: () {},
            onCopyPath: () {},
            onOpenInDriveWeb: () {},
            onSelect: () {},
            onFixThumbnail: () => calls.add('fix'),
            onMoveTo: () => calls.add('move'),
            onTrash: () => calls.add('trash'),
          ),
        ),
      ),
    );
    for (final id in <String>['fix_thumbnail', 'move_to', 'trash']) {
      host.nextContextMenuResult = id;
      await tester.tap(
        find.byType(VideoGridCard),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
    }
    expect(calls, <String>['fix', 'move', 'trash']);
    final titles = <String>[
      for (final e in host.contextMenuCalls.last.items) e.title,
    ];
    expect(titles, contains('Fix Thumbnails (3 items)'));
    expect(titles, contains('Move 3 Items…'));
    expect(titles, contains('Move 3 Items to Trash'));
  });

  testWidgets('the menu of an unselected item counts only that item', (
    tester,
  ) async {
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    final selects = <String>[];
    await tester.pumpWidget(
      wrap(
        SizedBox(
          width: 220,
          height: 260,
          child: VideoGridCard(
            video: file('v', 'v.mov'),
            thumbsDirPath: '/tmp',
            targetCardWidth: 220,
            selected: false,
            selectedCount: 3,
            showFolderPath: false,
            hostBridge: host,
            onPlay: () {},
            onDownload: () {},
            onQuickLook: () {},
            onRevealInFinder: () {},
            onCopyPath: () {},
            onOpenInDriveWeb: () {},
            onSelect: () => selects.add('select'),
            onFocusSelect: () => selects.add('focus'),
            onBulkRename: () {},
            onFixThumbnail: () {},
            onMoveTo: () {},
            onTrash: () {},
          ),
        ),
      ),
    );
    await tester.tap(
      find.byType(VideoGridCard),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(selects, contains('focus'));
    final titles = <String>[
      for (final e in host.contextMenuCalls.last.items) e.title,
    ];
    expect(titles, containsAll(<String>['Fix Thumbnail', 'Move to…']));
    expect(titles, contains('Move to Trash'));
    expect(
      titles.where((t) => t.contains('items') || t.contains('Items')),
      isEmpty,
    );
  });

  testWidgets('a double-click opens on release; a drag or a ⌃-click does not', (
    tester,
  ) async {
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    final calls = <String>[];
    await tester.pumpWidget(
      wrap(
        SizedBox(
          width: 220,
          height: 260,
          child: VideoGridCard(
            video: file('v', 'v.mov'),
            thumbsDirPath: '/tmp',
            targetCardWidth: 220,
            selected: true,
            showFolderPath: false,
            hostBridge: host,
            onPlay: () => calls.add('play'),
            onStartDrag: () => calls.add('drag'),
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
    final card = tester.getCenter(find.byType(VideoGridCard));
    Future<void> outlastDoubleClick() =>
        tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 1));

    await tester.tapAt(card);
    var press = await tester.startGesture(card);
    expect(calls, isEmpty);
    await press.up();
    expect(calls, <String>['play']);
    await outlastDoubleClick();

    calls.clear();
    await tester.tapAt(card);
    press = await tester.startGesture(card);
    await press.moveBy(const Offset(60, 0));
    await press.up();
    expect(calls, <String>['drag']);
    await outlastDoubleClick();

    calls.clear();
    await tester.tapAt(card); // the press after a drag is a plain one
    await outlastDoubleClick();
    await tester.tapAt(card);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(card);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(host.contextMenuCalls, hasLength(1));
    await outlastDoubleClick();
  });

  testWidgets('a prominent GlassPill without onTap is dimmed', (tester) async {
    await tester.pumpWidget(
      wrap(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const GlassPill(key: Key('off'), label: 'Apply', prominent: true),
            GlassPill(
              key: const Key('on'),
              label: 'Apply',
              prominent: true,
              onTap: () {},
            ),
          ],
        ),
      ),
    );
    double alphaOf(String key) => tester
        .widget<DefaultTextStyle>(
          find
              .descendant(
                of: find.byKey(Key(key)),
                matching: find.byType(DefaultTextStyle),
              )
              .first,
        )
        .style
        .color!
        .a;
    expect(alphaOf('off'), 0.45);
    expect(alphaOf('on'), 1.0);
  });
}
