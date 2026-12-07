import 'dart:io';

import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/conflict_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'fakes.dart';

void main() {
  Future<List<(ConflictDialogAction, bool)>> pump(
    WidgetTester tester, {
    int remaining = 2,
    int? remainingFiles,
    int? remainingFolders,
    bool existingIsFolder = false,
    bool incomingIsFolder = false,
    bool existingIsNonEmptyFolder = false,
    bool isIdentical = false,
    bool canResumePartial = false,
    bool isReadOnlyDestination = false,
    bool isCaseOnlyCollision = false,
    int? remainingQuotaBytes,
    List<String> destPathBreadcrumb = const <String>[],
    ConflictSideMetadata? incoming,
    ConflictSideMetadata? existing,
    String? thumbsDirPath,
    List<ConflictBatchItem> batchItems = const <ConflictBatchItem>[],
    FakeHostPlatformBridge? hostBridge,
    VoidCallback? onCancel,
    void Function(String newName, bool applyToAll)? onRename,
    ValueChanged<ConflictBulkRule>? onBulkRule,
    ValueChanged<Map<String, ConflictDialogAction>>? onResolveBatch,
  }) async {
    final out = <(ConflictDialogAction, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ConflictDialog(
              hostBridge:
                  hostBridge ??
                  (() {
                    final h = FakeHostPlatformBridge();
                    addTearDown(h.dispose);
                    return h;
                  })(),
              name: 'report.pdf',
              existingIsFolder: existingIsFolder,
              incomingIsFolder: incomingIsFolder,
              existingIsNonEmptyFolder: existingIsNonEmptyFolder,
              remaining: remaining,
              remainingFiles: remainingFiles,
              remainingFolders: remainingFolders,
              destPathBreadcrumb: destPathBreadcrumb,
              incoming: incoming,
              existing: existing,
              thumbsDirPath: thumbsDirPath,
              isIdentical: isIdentical,
              canResumePartial: canResumePartial,
              isReadOnlyDestination: isReadOnlyDestination,
              isCaseOnlyCollision: isCaseOnlyCollision,
              remainingQuotaBytes: remainingQuotaBytes,
              batchItems: batchItems,
              onChoose: (a, all) => out.add((a, all)),
              onCancel: onCancel ?? () {},
              onRename: onRename,
              onBulkRule: onBulkRule,
              onResolveBatch: onResolveBatch,
            ),
          ),
        ),
      ),
    );
    return out;
  }

  testWidgets('describes Replace as Trash and reports apply-to-all', (
    tester,
  ) async {
    final out = await pump(tester);
    expect(
      find.textContaining('moves the existing item to Trash'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('conflict_apply_all')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('conflict_replace')));
    expect(out, <(ConflictDialogAction, bool)>[
      (ConflictDialogAction.replace, true),
    ]);
  });

  testWidgets('apply to all announces and updates its checked state', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    final control = find.byKey(const Key('conflict_apply_all'));
    expect(tester.getSemantics(control).label, 'Apply to all (2 more)');
    expect(
      tester.getSemantics(control),
      isSemantics(hasCheckedState: true, isChecked: false),
    );
    await tester.tap(control);
    await tester.pump();
    expect(
      tester.getSemantics(control),
      isSemantics(hasCheckedState: true, isChecked: true),
    );
    semantics.dispose();
  });

  testWidgets('Return takes the prominent Keep both action', (tester) async {
    final out = await pump(tester);
    await tester.tap(find.byKey(const Key('conflict_apply_all')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(out.single, (ConflictDialogAction.keepBoth, true));
  });

  testWidgets('no apply-to-all when nothing remains', (tester) async {
    final out = await pump(tester, remaining: 0);
    expect(find.byKey(const Key('conflict_apply_all')), findsNothing);
    await tester.tap(find.byKey(const Key('conflict_skip')));
    expect(out.single, (ConflictDialogAction.skip, false));
  });

  testWidgets('side-by-side comparison shows metadata, diffs, and Quick Look', (
    tester,
  ) async {
    final bridge = FakeHostPlatformBridge();
    addTearDown(bridge.dispose);
    final now = DateTime(2026, 12, 6, 15);
    final out = await pump(
      tester,
      hostBridge: bridge,
      destPathBreadcrumb: const <String>['My Drive', 'Projects', '2026'],
      incoming: ConflictSideMetadata(
        localPath: '/tmp/incoming/report.pdf',
        sizeBytes: 15 * 1024 * 1024,
        modifiedAt: now,
        widthPx: 1920,
        heightPx: 1080,
        durationMs: 154000,
        isCloudOnly: false,
      ),
      existing: ConflictSideMetadata(
        fileId: 'drive_1',
        sizeBytes: 1 * 1024 * 1024,
        modifiedAt: now.subtract(const Duration(hours: 3)),
        isCloudOnly: true,
      ),
    );

    expect(find.byKey(const Key('conflict_side_incoming')), findsOneWidget);
    expect(find.byKey(const Key('conflict_side_existing')), findsOneWidget);
    expect(find.text('My Drive › Projects › 2026'), findsOneWidget);
    expect(find.text('Newer by 3 hours'), findsOneWidget);
    expect(find.text('Older by 3 hours'), findsOneWidget);
    expect(find.textContaining('Larger by'), findsOneWidget);
    expect(find.textContaining('Smaller by'), findsOneWidget);
    expect(find.text('1920×1080 • 02:34'), findsOneWidget);
    expect(find.text('Local'), findsOneWidget);
    expect(find.text('Cloud-only'), findsOneWidget);

    await tester.tap(find.byKey(const Key('conflict_quick_look_incoming')));
    await tester.pump();
    expect(bridge.quickLookPaths, <String>['/tmp/incoming/report.pdf']);

    // Held down: one preview, and the focused button is never pressed.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(bridge.quickLookPaths, <String>[
      '/tmp/incoming/report.pdf',
      '/tmp/incoming/report.pdf',
    ]);
    expect(out, isEmpty);
  });

  testWidgets('identical file shows badge and defaults Return to Skip', (
    tester,
  ) async {
    final out = await pump(tester, isIdentical: true);
    expect(find.byKey(const Key('conflict_identical_badge')), findsOneWidget);
    expect(find.text('Identical file'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(out.single, (ConflictDialogAction.skip, false));
  });

  testWidgets('inline rename pre-selects stem before extension and submits', (
    tester,
  ) async {
    String? renamed;
    bool? applyAll;
    final bridge = FakeHostPlatformBridge();
    addTearDown(bridge.dispose);
    await pump(
      tester,
      hostBridge: bridge,
      incoming: const ConflictSideMetadata(localPath: '/tmp/report.pdf'),
      onRename: (name, all) {
        renamed = name;
        applyAll = all;
      },
    );

    await tester.tap(find.byKey(const Key('conflict_rename_toggle')));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(
      find.byKey(const Key('conflict_rename_field')),
    );
    expect(
      field.controller?.selection,
      const TextSelection(baseOffset: 0, extentOffset: 6),
    );

    // Space while renaming must not trigger Quick Look.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(bridge.quickLookPaths, isEmpty);

    await tester.enterText(
      find.byKey(const Key('conflict_rename_field')),
      'report_v2.pdf',
    );
    await tester.tap(find.byKey(const Key('conflict_rename_submit')));
    await tester.pump();
    expect(renamed, 'report_v2.pdf');
    expect(applyAll, isFalse);
  });

  testWidgets('folder conflict exposes Merge; partial upload exposes Resume', (
    tester,
  ) async {
    final out = await pump(
      tester,
      existingIsFolder: true,
      incomingIsFolder: true,
      existingIsNonEmptyFolder: true,
      canResumePartial: true,
    );

    expect(find.byKey(const Key('conflict_merge')), findsOneWidget);
    expect(find.byKey(const Key('conflict_resume')), findsOneWidget);
    expect(
      find.byKey(const Key('conflict_non_empty_folder_warning')),
      findsOneWidget,
    );

    // Return never triggers Replace on a non-empty folder.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(out.single.$1, isNot(ConflictDialogAction.replace));
  });

  testWidgets('read-only, case-only collision, and quota warnings render', (
    tester,
  ) async {
    final out = await pump(
      tester,
      isReadOnlyDestination: true,
      isCaseOnlyCollision: true,
      remainingQuotaBytes: 100,
      incoming: const ConflictSideMetadata(sizeBytes: 500),
    );

    expect(find.byKey(const Key('conflict_readonly_warning')), findsOneWidget);
    expect(
      find.byKey(const Key('conflict_case_collision_warning')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('conflict_quota_warning')), findsOneWidget);

    // Replace is disabled when destination is read-only.
    await tester.tap(find.byKey(const Key('conflict_replace')));
    await tester.pump();
    expect(out, isEmpty);
  });

  testWidgets('separates file vs folder apply-to-all and supports bulk rules', (
    tester,
  ) async {
    ConflictBulkRule? chosenRule;
    await pump(
      tester,
      remaining: 4,
      remainingFiles: 3,
      remainingFolders: 1,
      onBulkRule: (r) => chosenRule = r,
    );

    expect(
      find.text('Apply to all 3 remaining file conflicts'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('conflict_bulk_keep_newer')));
    await tester.pump();
    expect(chosenRule, ConflictBulkRule.keepNewer);

    await tester.tap(find.byKey(const Key('conflict_bulk_skip_identical')));
    await tester.pump();
    expect(chosenRule, ConflictBulkRule.skipIdentical);
  });

  testWidgets('5+ conflicts show expandable review table and resolve batch', (
    tester,
  ) async {
    Map<String, ConflictDialogAction>? resolved;
    final items = List<ConflictBatchItem>.generate(
      5,
      (i) => ConflictBatchItem(
        id: 'c_$i',
        name: 'file_$i.txt',
        isIdentical: i == 0,
      ),
    );
    await pump(
      tester,
      remaining: 4,
      batchItems: items,
      onResolveBatch: (map) => resolved = map,
    );

    await tester.tap(find.byKey(const Key('conflict_review_table_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('conflict_review_table')), findsOneWidget);

    // Item 0 is identical so defaults to skip; toggle item 1 to replace.
    await tester.tap(find.byKey(const Key('conflict_row_c_1_replace')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('conflict_resolve_batch')));
    await tester.pump();
    expect(resolved?['c_0'], ConflictDialogAction.skip);
    expect(resolved?['c_1'], ConflictDialogAction.replace);
    expect(resolved?['c_2'], ConflictDialogAction.keepBoth);
  });

  testWidgets('Esc triggers Stop/Cancel', (tester) async {
    var cancelled = false;
    await pump(tester, onCancel: () => cancelled = true);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(cancelled, isTrue);
  });

  testWidgets('snaps hairline borders to 1px physical on 1x and 2x displays', (
    tester,
  ) async {
    for (final dpr in <double>[1.0, 2.0]) {
      tester.view.devicePixelRatio = dpr;
      addTearDown(tester.view.resetDevicePixelRatio);

      await pump(
        tester,
        isIdentical: true,
        isReadOnlyDestination: true,
        incoming: const ConflictSideMetadata(sizeBytes: 1024),
        existing: const ConflictSideMetadata(sizeBytes: 512),
      );

      final badge = tester.widget<Container>(
        find.byKey(const Key('conflict_identical_badge')),
      );
      final decoration = badge.decoration! as BoxDecoration;
      expect(decoration.border!.top.width, 1.0 / dpr);

      final sideCard = tester.widget<Container>(
        find
            .descendant(
              of: find.byKey(const Key('conflict_side_incoming')),
              matching: find.byType(Container),
            )
            .first,
      );
      final sideDecoration = sideCard.decoration! as BoxDecoration;
      expect(sideDecoration.border!.top.width, 1.0 / dpr);
    }
  });

  testWidgets(
    'long filenames, deep breadcrumbs, and 5+ batch rows fit narrow width without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final now = DateTime(2026, 12, 6, 15);
      final items = List<ConflictBatchItem>.generate(
        5,
        (i) => ConflictBatchItem(
          id: 'long_$i',
          name:
              'very_long_project_deliverable_archive_final_v${i}_2026_edited.mov',
          isFolder: i == 0,
          canResumePartial: i == 1,
          isIdentical: i == 2,
          incoming: ConflictSideMetadata(sizeBytes: 1024 * (i + 1)),
          existing: const ConflictSideMetadata(sizeBytes: 512),
        ),
      );

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            textScaler: TextScaler.linear(1.5),
            highContrast: true,
          ),
          child: MaterialApp(
            theme: DriveGlassTheme.build(
              brightness: Brightness.light,
              accentColor: const Color(0xFF007AFF),
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: ConflictDialog(
                  hostBridge: (() {
                    final h = FakeHostPlatformBridge();
                    addTearDown(h.dispose);
                    return h;
                  })(),
                  name: 'extremely_long_filename_without_spaces_final_render_2026.mp4',
                  remaining: 5,
                  isIdentical: true,
                  isReadOnlyDestination: true,
                  destPathBreadcrumb: const <String>[
                    'My Drive',
                    'Client Deliverables',
                    '2026 Q4',
                    'Marketing Campaigns',
                    'Final Masters',
                  ],
                  incoming: ConflictSideMetadata(
                    sizeBytes: 25 * 1024 * 1024,
                    modifiedAt: now,
                    isCloudOnly: false,
                  ),
                  existing: ConflictSideMetadata(
                    sizeBytes: 10 * 1024 * 1024,
                    modifiedAt: now.subtract(const Duration(days: 2)),
                    isCloudOnly: true,
                  ),
                  batchItems: items,
                  onChoose: (_, _) {},
                  onCancel: () {},
                  onBulkRule: (_) {},
                  onResolveBatch: (_) {},
                ),
              ),
            ),
          ),
        ),
      );

      final toggle = find.byKey(const Key('conflict_review_table_toggle'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('conflict_review_table')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'existing cloud-only item renders cached thumbnail from thumbsDirPath',
    (tester) async {
      final tmpDir = Directory.systemTemp.createTempSync('conflict_thumb_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final thumbPath = p.join(tmpDir.path, 'drive_cloud_1.jpg');
      // Minimal valid 1x1 PNG bytes (Image.file decodes by header, not extension).
      File(thumbPath).writeAsBytesSync(const <int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ]);

      await pump(
        tester,
        thumbsDirPath: tmpDir.path,
        incoming: const ConflictSideMetadata(
          localPath: '/tmp/incoming/photo.jpg',
          sizeBytes: 2048,
          isCloudOnly: false,
        ),
        existing: const ConflictSideMetadata(
          fileId: 'drive_cloud_1',
          sizeBytes: 2048,
          isCloudOnly: true,
        ),
      );

      final existingCard = find.byKey(const Key('conflict_side_existing'));
      final existingImage = find.descendant(
        of: existingCard,
        matching: find.byType(Image),
      );
      expect(existingImage, findsOneWidget);
      final imgWidget = tester.widget<Image>(existingImage);
      final provider = imgWidget.image as ResizeImage;
      final fileProvider = provider.imageProvider as FileImage;
      expect(fileProvider.file.path, thumbPath);
    },
  );

  testWidgets(
    'incoming and existing cards have identical height when metadata lines differ',
    (tester) async {
      final now = DateTime(2026, 12, 6, 15);
      await pump(
        tester,
        incoming: ConflictSideMetadata(
          localPath: '/tmp/incoming/photo.jpg',
          sizeBytes: 1024 * 1024,
          modifiedAt: now,
          isCloudOnly: false,
        ),
        existing: ConflictSideMetadata(
          fileId: 'drive_1',
          sizeBytes: 2 * 1024 * 1024,
          modifiedAt: now.subtract(const Duration(hours: 2)),
          widthPx: 760,
          heightPx: 1292,
          durationMs: 42000,
          isCloudOnly: true,
        ),
      );

      final incomingSize = tester.getSize(
        find.byKey(const Key('conflict_side_incoming')),
      );
      final existingSize = tester.getSize(
        find.byKey(const Key('conflict_side_existing')),
      );
      expect(incomingSize.height, equals(existingSize.height));
      expect(incomingSize.height, greaterThan(0));
    },
  );
}
