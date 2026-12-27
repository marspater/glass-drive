import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/bulk_rename_engine.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/commands/command_registry.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/bulk_rename_dialog.dart';
import 'package:drive_glass/ui/widgets/custom_thumbnail_sheet.dart';
import 'package:drive_glass/ui/widgets/move_to_sheet.dart';
import 'package:drive_glass/ui/widgets/smart_folder_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

DriveFile file(String id, String name, {int durationMs = 0}) => DriveFile(
  id: id,
  name: name,
  parentId: null,
  relPath: name,
  inMyDrive: true,
  mimeType: 'video/mp4',
  size: 2048,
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

void main() {
  group('Return is the default button', () {
    testWidgets('Bulk Rename renames from a field', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final executed = <List<({String fileId, String newName})>>[];
      final host = FakeHostPlatformBridge();
      addTearDown(host.dispose);
      final a = file('a', 'a.mov');
      await tester.pumpWidget(
        wrap(
          BulkRenameDialog(
            files: <DriveFile>[a],
            hostBridge: host,
            onLoadSiblingNames: (_) async => const {},
            onPreview: (files, rule, _) => <BulkRenamePreviewItem>[
              for (final f in files)
                BulkRenamePreviewItem(
                  file: f,
                  oldName: f.name,
                  newName: '${rule.prefix}${f.name}',
                ),
            ],
            onExecute: (rule) async {
              executed.add(rule);
              return true;
            },
            onUndo: () async => true,
            canUndo: false,
            onClose: () {},
          ),
        ),
      );
      await tester.enterText(
        find.byKey(const Key('bulk_rename_prefix_field')),
        'new_',
      );
      // The preview is debounced; Return lands after it has run.
      await tester.pump(const Duration(milliseconds: 250));
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(executed, hasLength(1));
      expect(executed.single.single.newName, 'new_a.mov');
    });

    testWidgets('Smart Folder saves from the name field', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final saved = <SmartFolder>[];
      final host = FakeHostPlatformBridge();
      addTearDown(host.dispose);
      await tester.pumpWidget(
        wrap(
          SmartFolderDialog(
            hostBridge: host,
            onSave: (folder) async => saved.add(folder),
            onClose: () {},
          ),
        ),
      );
      // The dialog starts with one empty rule: give it a value, then Return
      // in the name field saves, which is the default-button convention.
      await tester.enterText(
        find.descendant(
          of: find.byKey(const Key('smart_folder_rule_0')),
          matching: find.byType(TextField),
        ),
        'Reds',
      );
      await tester.enterText(
        find.byKey(const Key('smart_folder_name_field')),
        'Reds',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(saved.single.name, 'Reds');
    });

    testWidgets('Choose Thumbnail applies the chosen frame', (tester) async {
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final applied = <String>[];
      final host = FakeHostPlatformBridge();
      addTearDown(host.dispose);
      await tester.pumpWidget(
        wrap(
          CustomThumbnailSheet(
            hostBridge: host,
            file: file('v', 'v.mov', durationMs: 60000),
            thumbsDirPath: '/tmp',
            onSampleCandidates: () async => const <ThumbnailCandidateFrame>[
              ThumbnailCandidateFrame(
                position: 0.5,
                timestampMs: 30000,
                imagePath: '/tmp/f.jpg',
                score: 0.8,
                isBest: true,
              ),
            ],
            onApplyThumbnail: (path) async {
              applied.add(path);
              return true;
            },
            onClose: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(applied, <String>['/tmp/f.jpg']);
    });
  });

  group('Move To', () {
    const root = FolderNode(
      id: 'root',
      name: 'My Drive',
      children: <FolderNode>[
        FolderNode(id: 'a', name: 'A'),
        FolderNode(id: 'b', name: 'B'),
      ],
    );

    testWidgets('arrow keys work on open and Return moves into the pick', (
      tester,
    ) async {
      final moved = <String>[];
      final host = FakeHostPlatformBridge();
      addTearDown(host.dispose);
      await tester.pumpWidget(
        wrap(
          MoveToSheet(
            hostBridge: host,
            root: root,
            parentFolderIds: const <String?>{'root'},
            onMove: moved.add,
            onCancel: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The sheet focuses its tree on open, so Down reaches the first child
      // without a click, and Return confirms it.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(moved, <String>['a']);
    });
  });

  group('Checked menu items', () {
    test('a checked entry serialises its state, not a label prefix', () {
      const checked = NativeMenuEntry(
        id: 's',
        title: 'Name A–Z',
        checked: true,
      );
      const plain = NativeMenuEntry(id: 't', title: 'Newest');
      expect(checked.toMap()['checked'], isTrue);
      expect(plain.toMap().containsKey('checked'), isFalse);
      expect(checked.title, 'Name A–Z');
      expect(plain.title, 'Newest');
    });

    test('a submenu serialises its children with their checks', () {
      const entry = NativeMenuEntry(
        id: 'sort_by',
        title: 'Sort By',
        children: <NativeMenuEntry>[
          NativeMenuEntry(
            id: 'sort:name_asc',
            title: 'Name A–Z',
            checked: true,
          ),
          NativeMenuEntry(id: 'sort:created_desc', title: 'Newest'),
        ],
      );
      final map = entry.toMap();
      final children = map['children']! as List<dynamic>;
      expect(children, hasLength(2));
      expect((children.first as Map<String, dynamic>)['checked'], isTrue);
      expect(
        (children.last as Map<String, dynamic>).containsKey('checked'),
        isFalse,
      );
    });

    testWidgets('menu-bar check labels keep one column', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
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
      final registry = CommandRegistry(
        controller: c,
        hostBridge: host,
        onFocusSearch: () {},
        isEditingText: () => false,
      );
      List<PlatformMenuItem> itemsOf(PlatformMenu menu) => menu.menus;
      final viewMenu = registry.getPlatformMenus().firstWhere(
        (m) => m.label == 'View',
      );
      final sortBy = itemsOf(viewMenu)
          .whereType<PlatformMenu>()
          .firstWhere((m) => m.label == 'Sort By');
      final labels = itemsOf(sortBy).map((i) => i.label).toList();
      expect(labels, hasLength(VideoSort.values.length));
      // Exactly one is checked, and every label starts with the same-width
      // two-character column, so titles never shift between states.
      final checked = labels.where((l) => l.startsWith('✓ ')).toList();
      expect(checked, hasLength(1));
      expect(checked.single.substring(2), c.query.sort.label);
      for (final label in labels) {
        expect(
          label.startsWith('✓ ') || label.startsWith('\u2007 '),
          isTrue,
          reason: '"$label" must start with the check column',
        );
        expect(label.length, greaterThan(2));
      }
    });
  });

  testWidgets(
    'an error toast outlives notes, resists note eviction, and auto-dismisses',
    (tester) async {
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
      await tester.pumpWidget(const SizedBox.shrink());

      c.showToast('Could not save the rename', isError: true);
      c.showToast('Copied link');
      await tester.pump(const Duration(seconds: 6));
      // The note went away on its timer; the failure outlives it.
      expect(c.app.toasts.value.map((t) => t.message), <String>[
        'Could not save the rename',
      ]);

      // Further notes never evict it.
      for (var i = 0; i < 5; i++) {
        c.showToast('note $i');
      }
      expect(c.app.toasts.value.first.message, 'Could not save the rename');

      // Auto-dismisses once its error dwell passes.
      await tester.pump(const Duration(seconds: 4));
      expect(c.app.toasts.value.where((t) => t.isError), isEmpty);

      c.showToast('Another failure', isError: true);
      expect(c.app.toasts.value.where((t) => t.isError), hasLength(1));
      c.app.dismissIssues();
      expect(c.app.toasts.value.where((t) => t.isError), isEmpty);
    },
  );
}
