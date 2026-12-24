import 'dart:async';

import 'package:drive_glass/ui/commands/command_registry.dart';
import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/core/platform/host_platform_bridge.dart';
import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/core/models/smart_folder_rules.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/bulk_rename_dialog.dart';
import 'package:drive_glass/ui/widgets/conflict_dialog.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:drive_glass/ui/widgets/settings_sheet.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  late FakeDriveLibraryService lib;
  late FakeHostPlatformBridge host;
  late TaskCentre centre;
  late FakeFileOps ops;
  late FakeUploads uploads;
  late GalleryController c;
  String clipboard = '';

  Future<void> pumpShell(WidgetTester tester, {List<DriveFile>? videos}) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        switch (call.method) {
          case 'Clipboard.getData':
            return <String, Object?>{'text': clipboard};
          case 'Clipboard.hasStrings':
            return <String, Object?>{'value': clipboard.isNotEmpty};
          case 'Clipboard.setData':
            clipboard =
                (call.arguments as Map<Object?, Object?>)['text']! as String;
            return null;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    lib = FakeDriveLibraryService(videos: videos);
    host = FakeHostPlatformBridge();
    centre = TaskCentre(runners: const []);
    ops = FakeFileOps();
    uploads = FakeUploads();
    c = GalleryController(
      libraryService: lib,
      hostBridge: host,
      mountController: FakeMountController(),
      taskCentre: centre,
      createFileServices: () =>
          (ops: ops, uploads: uploads, drive: FakeShareDrive()),
      chooseUploadItems: () async => <String>['/tmp/clip.mov'],
    );
    addTearDown(() async {
      c.dispose();
      centre.dispose();
      await lib.dispose();
      await host.dispose();
    });
    unawaited(c.initialize());
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: ListenableBuilder(
          listenable: c,
          builder: (context, _) =>
              DriveGlassShell(controller: c, hostBridge: host),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> cmd(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
  }

  EditableText searchField(WidgetTester tester) => tester.widget<EditableText>(
    find.descendant(
      of: find.byKey(const Key('toolbar_search_field')),
      matching: find.byType(EditableText),
    ),
  );

  testWidgets(
    'U-01: Cmd+V and Cmd+A reach a focused text field',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      await pumpShell(tester);
      await tester.tap(find.byKey(const Key('toolbar_search_field')));
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'search');
      clipboard = 'sunrise';
      await cmd(tester, LogicalKeyboardKey.keyV);
      expect(searchField(tester).controller.text, 'sunrise');

      await cmd(tester, LogicalKeyboardKey.keyA);
      final sel = searchField(tester).controller.selection;
      expect((sel.start, sel.end), (0, 'sunrise'.length));
      expect(c.selection.isEmpty, isTrue);
    },
  );

  PlatformMenuItem? menuItem(WidgetTester tester, String label) {
    PlatformMenuItem? find0(List<PlatformMenuItem> items) {
      for (final i in items) {
        if (i is PlatformMenu) {
          final hit = find0(i.menus);
          if (hit != null) return hit;
        } else if (i is PlatformMenuItemGroup) {
          final hit = find0(i.members);
          if (hit != null) return hit;
        } else if (i.label.replaceFirst(RegExp('^(✓|\u2007) '), '') == label) {
          return i;
        }
      }
      return null;
    }

    return find0(
      tester.widget<PlatformMenuBar>(find.byType(PlatformMenuBar)).menus,
    );
  }

  Future<void> key(
    WidgetTester tester,
    LogicalKeyboardKey k, {
    bool meta = false,
    bool shift = false,
    bool alt = false,
  }) async {
    if (meta) await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(k);
    if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    if (meta) await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
  }

  testWidgets('U-02: Bulk Rename keeps its files; Cmd+2 does not switch '
      'tabs behind it', (tester) async {
    await pumpShell(tester);
    c.newTab();
    c.selectTab(0);
    await tester.pumpAndSettle();
    c.selectItem('vid_root_4k');
    c.selectItem('vid_root_portrait', toggle: true);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('preview_bulk_rename_button')));
    await tester.pumpAndSettle();
    expect(find.text('Bulk Rename (2 items)'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.digit2, meta: true);
    expect(c.activeTabIndex, 0);

    c.selectItem('vid_root_4k');
    await tester.pumpAndSettle();
    expect(find.text('Bulk Rename (2 items)'), findsOneWidget);
  });

  testWidgets('U-02: menu items do nothing while a modal is open', (
    tester,
  ) async {
    await pumpShell(tester);
    await key(tester, LogicalKeyboardKey.keyT, meta: true, alt: true);
    expect(find.byKey(const Key('task_panel')), findsOneWidget);
    menuItem(tester, 'Select All')!.onSelected!();
    await tester.pumpAndSettle();
    expect(c.selection.isEmpty, isTrue);
    // The shortcut that closes the open modal still works.
    await key(tester, LogicalKeyboardKey.keyT, meta: true, alt: true);
    expect(find.byKey(const Key('task_panel')), findsNothing);
  });

  testWidgets('U-03: palette runs commands after it lets go of focus and '
      'does not list itself', (tester) async {
    await pumpShell(tester);
    await key(tester, LogicalKeyboardKey.keyK, meta: true);
    await tester.enterText(
      find.byKey(const Key('command_palette_search_field')),
      'Command Palette',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('command_palette_item_app.commandPalette')),
      findsNothing,
    );
    await tester.enterText(
      find.byKey(const Key('command_palette_search_field')),
      'Select All',
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('command_palette_surface')), findsNothing);
    expect(c.selection.length, 4);
  });

  testWidgets('U-08: held Return opens once; arrows go to a focused control', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(host.openedInPlayerCalls, hasLength(1));

    Focus.of(tester.element(find.byKey(const Key('sidebar_resize_handle'))))
        .requestFocus();
    await tester.pump();
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(c.selectedIds, <String>['vid_root_4k']);
  });

  testWidgets('S-13: Cmd+A selects folders too and stays put; Shift+Cmd+A '
      'deselects', (tester) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    c.selectItem('vid_root_portrait', toggle: true);
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.keyA, meta: true);
    expect(c.selection.length, 4);
    // Finder's Select All is idempotent: a second press keeps everything.
    await key(tester, LogicalKeyboardKey.keyA, meta: true);
    expect(c.selection.length, 4);
    await key(tester, LogicalKeyboardKey.keyA, meta: true, shift: true);
    expect(c.selection.isEmpty, isTrue);
  });

  testWidgets('S-11: a lone folder can be opened but not bulk renamed', (
    tester,
  ) async {
    await pumpShell(tester);
    final registry = CommandRegistry(
      controller: c,
      onFocusSearch: () {},
      isEditingText: () => false,
      onOpenBulkRename: () {},
      hostBridge: host,
    );
    AppCommand command(String id) =>
        registry.getCommands().firstWhere((x) => x.id == id);
    c.selectItem('folder_trips');
    await tester.pumpAndSettle();
    expect(command('edit.bulkRename').enabled, isFalse);
    expect(command('file.toggleStar').enabled, isFalse);
    expect(command('file.download').enabled, isFalse);
    expect(command('edit.copyPath').enabled, isFalse);
    await key(tester, LogicalKeyboardKey.keyO, meta: true);
    expect(c.query.folderId, 'folder_trips');
  });

  testWidgets('S-10: Cmd+Backspace trashes, Cmd+Z undoes, Shift+Cmd+Z redoes, '
      'Shift+Cmd+N adds a folder', (tester) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.backspace, meta: true);
    expect(ops.calls.last, 'trash vid_root_4k');
    expect(menuItem(tester, 'Undo Rename'), isNotNull);
    await key(tester, LogicalKeyboardKey.keyZ, meta: true);
    expect(ops.calls.last, 'undo');
    await key(tester, LogicalKeyboardKey.keyZ, meta: true, shift: true);
    expect(ops.calls.last, 'redo');
    await key(tester, LogicalKeyboardKey.keyN, meta: true, shift: true);
    expect(ops.calls.last, startsWith('newFolder '));
  });

  testWidgets('S-10: Cmd+Z in a text field stays with the field', (
    tester,
  ) async {
    await pumpShell(tester);
    ops.canUndo = true;
    await tester.tap(find.byKey(const Key('toolbar_search_field')));
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.keyZ, meta: true);
    expect(ops.calls, isNot(contains('undo')));
  });

  NameConflict conflictFor(String name) => NameConflict(
    name: name,
    destFolderId: 'root',
    existingId: 'vid_root_4k',
    existingIsFolder: false,
    incomingIsFolder: false,
    remaining: 0,
  );

  testWidgets('F-06: a second conflict waits for the first; the open modal '
      'survives', (tester) async {
    await pumpShell(tester);
    c.toggleSettings();
    await tester.pumpAndSettle();
    final settings = tester.state(find.byType(SettingsSheet));

    ConflictResolution? first;
    var firstDone = false;
    unawaited(
      c.resolveConflict(conflictFor('a.mov')).then((v) {
        first = v;
        firstDone = true;
      }),
    );
    await tester.pumpAndSettle();
    final second = c.resolveConflict(conflictFor('b.mov'));
    await tester.pumpAndSettle();
    expect(
      firstDone,
      isFalse,
      reason: 'the first prompt must not be cancelled',
    );
    expect(find.text('"a.mov" already exists'), findsOneWidget);

    await tester.tap(find.byKey(const Key('conflict_replace')));
    await tester.pumpAndSettle();
    expect(first?.action, ConflictAction.replace);
    expect(first?.applyToAll, isFalse);
    expect(find.text('"b.mov" already exists'), findsOneWidget);
    await tester.tap(find.byKey(const Key('conflict_skip')));
    await tester.pumpAndSettle();
    expect((await second)?.action, ConflictAction.skip);

    expect(find.byKey(const Key('conflict_dialog')), findsNothing);
    expect(
      identical(tester.state(find.byType(SettingsSheet)), settings),
      isTrue,
    );
  });

  testWidgets('a conflict dialog fading out cannot answer the next prompt', (
    tester,
  ) async {
    await pumpShell(tester);
    unawaited(c.resolveConflict(conflictFor('a.mov')));
    await tester.pumpAndSettle();
    var secondDone = false;
    final second = c.resolveConflict(conflictFor('b.mov'));
    unawaited(second.then((_) => secondDone = true));
    await tester.pumpAndSettle();

    final outgoing = tester.widget<ConflictDialog>(find.byType(ConflictDialog));
    await tester.tap(find.byKey(const Key('conflict_replace')));
    await tester.pump(const Duration(milliseconds: 16));
    // The first dialog is still on screen fading out; a late click on it
    // carries its own request and must be ignored.
    outgoing.onChoose(ConflictDialogAction.replace, false);
    outgoing.onCancel();
    await tester.pumpAndSettle();
    expect(secondDone, isFalse);
    expect(find.text('"b.mov" already exists'), findsOneWidget);

    await tester.tap(find.byKey(const Key('conflict_skip')));
    await tester.pumpAndSettle();
    expect((await second)?.action, ConflictAction.skip);
  });

  testWidgets('a workspace view fading out takes no pointer or focus', (
    tester,
  ) async {
    await pumpShell(tester);
    c.app.selectWorkspaceSection(WorkspaceSection.cleanup);
    await tester.pumpAndSettle();
    c.app.selectWorkspaceSection(WorkspaceSection.browser);
    await tester.pump(const Duration(milliseconds: 16));
    final cleanup = find.byKey(const Key('workspace_cleanup_view'));
    expect(cleanup, findsOneWidget, reason: 'still fading out');
    bool blocked<T extends Widget>(bool Function(T) test) => tester
        .widgetList<T>(find.ancestor(of: cleanup, matching: find.byType(T)))
        .any(test);
    expect(blocked<IgnorePointer>((w) => w.ignoring), isTrue);
    expect(blocked<ExcludeFocus>((w) => w.excluding), isTrue);
    await tester.pumpAndSettle();
    expect(cleanup, findsNothing);
  });

  testWidgets('closing File Details disables Trash while the panel fades', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    c.showDetails();
    await tester.pumpAndSettle();

    final trash = find.byKey(const Key('details_trash'));
    final point = tester.getCenter(trash);
    await tester.tap(find.byKey(const Key('file_details_close')));
    await tester.pump();
    expect(trash, findsOneWidget);

    await tester.tapAt(point);
    await tester.pump();
    expect(ops.calls, isEmpty);
    await tester.pumpAndSettle();
    expect(trash, findsNothing);
  });

  testWidgets('F-08: toasts paint above the modal scrim', (tester) async {
    await pumpShell(tester);
    c.toggleSettings();
    await tester.pumpAndSettle();
    c.showToast('Apply failed', isError: true);
    await tester.pumpAndSettle();
    // Render children are visited in paint order.
    final order = <RenderObject>[];
    void walk(RenderObject r) {
      order.add(r);
      r.visitChildren(walk);
    }

    walk(tester.binding.renderViews.first);
    final scrim = order.indexOf(
      tester.renderObject(find.byKey(const Key('modal_scrim'))),
    );
    final toast = order.indexOf(tester.renderObject(find.text('Apply failed')));
    expect(scrim, isNonNegative);
    expect(toast, greaterThan(scrim));
    expect(c.settingsOpen, isTrue);
  });

  testWidgets('F-08: toast action is clickable while a modal is open', (
    tester,
  ) async {
    await pumpShell(tester);
    c.toggleSettings();
    await tester.pumpAndSettle();
    var ran = false;
    c.showToast(
      'Moved to Trash',
      actionLabel: 'Undo',
      onAction: () => ran = true,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(ran, isTrue);
    expect(find.text('Moved to Trash'), findsNothing);
    expect(c.settingsOpen, isTrue);
  });

  testWidgets('S-04: drops and pastes go through the upload service', (
    tester,
  ) async {
    await pumpShell(tester);
    host.emitDroppedFiles(<String>['/tmp/new.mov']);
    await tester.pumpAndSettle();
    expect(uploads.plans.single.$1, <String>['/tmp/new.mov']);

    host.pasteboardFiles = <String>['/tmp/pasted.mov'];
    await c.pasteFilesFromPasteboard();
    await tester.pumpAndSettle();
    expect(uploads.plans.last.$1, <String>['/tmp/pasted.mov']);
    // A plain drop and a paste copy; only a Command-drag moves.
    expect(uploads.planMoves, <bool>[false, false]);
    host.emitDroppedFiles(<String>[
      '/tmp/moved.mov',
    ], operation: DropOperation.move);
    await tester.pumpAndSettle();
    expect(uploads.planMoves.last, isTrue);

    // Trash has no destination: refused, nothing copied into My Drive.
    c.selectScope(LibraryScope.trash);
    await tester.pumpAndSettle();
    host.emitDroppedFiles(<String>['/tmp/trash.mov']);
    await tester.pumpAndSettle();
    expect(uploads.plans, hasLength(3));
    expect(lib.uploadedFileBatches, isEmpty);
    expect(find.textContaining('to upload'), findsOneWidget);
  });

  testWidgets('F-10: a failed Smart Folder save keeps the dialog open', (
    tester,
  ) async {
    await pumpShell(tester);
    menuItem(tester, 'New Smart Folder…')!.onSelected!();
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('smart_folder_name_field')),
      'Clips',
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('smart_folder_rule_0')),
        matching: find.byType(TextField),
      ),
      'clip',
    );
    lib.failSaveSmartFolder = true;
    await tester.tap(find.byKey(const Key('smart_folder_save_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('smart_folder_name_field')), findsOneWidget);
    expect(find.text('Clips'), findsWidgets);
  });

  testWidgets('F-11: Bulk Rename undo reports the real result', (tester) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    c.selectItem('vid_root_portrait', toggle: true);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('preview_bulk_rename_button')));
    await tester.pumpAndSettle();
    final dialog = tester.widget<BulkRenameDialog>(
      find.byType(BulkRenameDialog),
    );
    // Nothing to undo yet: the shell must hand the dialog `false`.
    final Object? result = await (dialog.onUndo() as Future<Object?>);
    expect(result, isFalse);
  });

  testWidgets('U-05: the mount dot does not pulse while simply mounted', (
    tester,
  ) async {
    await pumpShell(tester);
    await c.app.refreshMountStatus();
    await tester.pumpAndSettle();
    expect(c.mountStatus?.mounted, isTrue);
    final dot = tester.widget(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_BreathingStatusDot',
      ),
    );
    expect((dot as dynamic).pulsing, isFalse);
  });

  testWidgets('V-09: the tag draft does not follow a new selection', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('preview_tag_input')), 'Hero');
    c.selectItem('vid_root_portrait');
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.byKey(const Key('preview_tag_input')),
    );
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('V-11: a long tag chip ellipsises instead of overflowing', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('preview_tag_input')),
      'An extremely long tag name that keeps going well past the panel edge',
    );
    await tester.tap(find.byKey(const Key('preview_add_tag_button')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('U-12: deleting a smart folder offers Undo', (tester) async {
    await pumpShell(tester);
    final saved = await c.saveSmartFolder(
      const SmartFolder(name: 'Clips', rules: SmartFolderGroup()),
    );
    await tester.pumpAndSettle();
    await c.deleteSmartFolder(saved!.id!);
    await tester.pumpAndSettle();
    expect(c.smartFolders, isEmpty);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(c.smartFolders.map((f) => f.name), <String>['Clips']);
  });

  testWidgets('F-06: Esc answers the conflict, not the dialog under it', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    c.selectItem('vid_root_portrait', toggle: true);
    await tester.tap(find.byKey(const Key('toolbar_preview_toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('preview_bulk_rename_button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('bulk_rename_prefix_field')),
      'draft_',
    );
    await tester.pumpAndSettle();
    final answer = c.resolveConflict(conflictFor('a.mov'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(await answer, isNull);
    expect(find.byKey(const Key('conflict_dialog')), findsNothing);
    expect(find.byKey(const Key('bulk_rename_prefix_field')), findsOneWidget);
    expect(find.text('draft_'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<BulkRenameDialog>(),
      isNotNull,
      reason: 'focus goes back to the dialog underneath',
    );
  });

  testWidgets('S-10: menu Undo and Move to Trash leave a focused text field '
      'alone; palette menu item waits behind a modal', (tester) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    ops.canUndo = true;
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('toolbar_search_field')));
    await tester.pumpAndSettle();
    menuItem(tester, 'Move to Trash')!.onSelected!();
    menuItem(tester, 'Undo Rename')!.onSelected!();
    await tester.pumpAndSettle();
    expect(ops.calls, isEmpty);

    await key(tester, LogicalKeyboardKey.keyT, meta: true, alt: true);
    expect(find.byKey(const Key('task_panel')), findsOneWidget);
    menuItem(tester, 'Command Palette…')!.onSelected!();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('command_palette_surface')), findsNothing);
    expect(find.byKey(const Key('task_panel')), findsOneWidget);
  });
  testWidgets('Cmd+Backspace cannot trash a selection from a hidden browser', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    await tester.pumpAndSettle();
    for (final section in [
      WorkspaceSection.duplicates,
      WorkspaceSection.analytics,
      WorkspaceSection.cleanup,
    ]) {
      c.app.selectWorkspaceSection(section);
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.backspace, meta: true);
      expect(ops.calls.where((x) => x.startsWith('trash')), isEmpty);
    }
  });

  testWidgets('deselecting the only file leaves no command target', (
    tester,
  ) async {
    await pumpShell(tester);
    c.selectItem('vid_root_4k');
    c.browser.selection.toggle('vid_root_4k');
    await tester.pumpAndSettle();
    expect(c.selectedVideo, isNull);
  });

  testWidgets('dirty settings guard scrim, Escape and settings shortcut', (
    tester,
  ) async {
    await pumpShell(tester);
    c.openSettings();
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('settings_mount_host_field')),
      'edited-host',
    );
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings_discard_bar')), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(c.settingsOpen, isTrue);
    await key(tester, LogicalKeyboardKey.comma, meta: true);
    expect(c.settingsOpen, isTrue);
    expect(find.byKey(const Key('settings_discard_bar')), findsOneWidget);
  });

  group('toast exit', () {
    Finder dismiss(int id) => find.byKey(Key('toast_dismiss_$id'));

    testWidgets('a dismissed toast fades out, taking no input, then goes', (
      tester,
    ) async {
      await pumpShell(tester);
      c.showToast('Copied');
      await tester.pumpAndSettle();
      final id = c.app.toasts.value.single.id;
      await tester.tap(dismiss(id));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      // Still drawn while it fades, but out of focus and hit testing.
      expect(find.text('Copied'), findsOneWidget);
      expect(c.app.toasts.value, isEmpty);
      expect(
        find.ancestor(
          of: find.text('Copied'),
          matching: find.byWidgetPredicate(
            (w) => w is ExcludeFocus && w.excluding,
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.text('Copied'),
          matching: find.byWidgetPredicate(
            (w) => w is IgnorePointer && w.ignoring,
          ),
        ),
        findsWidgets,
      );
      await tester.pumpAndSettle();
      expect(find.text('Copied'), findsNothing);
    });

    testWidgets('under Reduce Motion a dismissed toast goes at once', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await pumpShell(tester);
      c.showToast('Copied');
      await tester.pumpAndSettle();
      await tester.tap(dismiss(c.app.toasts.value.single.id));
      await tester.pump();
      expect(find.text('Copied'), findsNothing);
    });
  });

  testWidgets('the empty state fades in, and settles', (tester) async {
    await pumpShell(tester, videos: const <DriveFile>[]);
    c.navigateToFolder('folder_trips');
    await tester.pumpAndSettle();
    Finder fade() => find.descendant(
      of: find.byType(SliverFillRemaining),
      matching: find.byType(FadeTransition),
    );
    expect(fade(), findsNothing);
    c.navigateToFolder('folder_kyoto');
    var lowest = 1.0;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (fade().evaluate().isNotEmpty) {
        final o = tester.widget<FadeTransition>(fade().first).opacity.value;
        if (o < lowest) lowest = o;
      }
    }
    await tester.pumpAndSettle();
    expect(lowest, lessThan(1.0));
    expect(tester.widget<FadeTransition>(fade().first).opacity.value, 1.0);
  });

  group('keyboard reveal in the shell', () {
    /// Enough root files that the first rows sit far outside the cache.
    final manyVideos = <DriveFile>[
      for (var i = 0; i < 240; i++)
        DriveFile(
          id: 'vid_many_${i.toString().padLeft(3, '0')}',
          name: 'Many ${i.toString().padLeft(3, '0')}.mp4',
          parentId: 'root',
          relPath: 'Many $i.mp4',
          inMyDrive: true,
          mimeType: 'video/mp4',
          size: 1000000,
          modifiedTime: '2026-11-01T00:00:00Z',
          durationMs: 10000,
          width: 1920,
          height: 1080,
          thumbStatus: 'ok',
          lastOpened: 0,
        ),
    ];

    ScrollPosition grid(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const Key('gallery_scroll_view')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;

    /// The bottom edge of the toolbar and tab strip floating over the grid.
    double chromeBottom(WidgetTester tester) =>
        tester.getRect(find.byKey(const Key('toolbar_drag_region'))).bottom;

    Finder card(String id, {required bool list}) =>
        find.byKey(Key(list ? 'list_row_$id' : 'video_card_$id'));

    /// A list row's Focus wraps its keyed body; a card's sits inside it.
    bool hasFocus(WidgetTester tester, Finder f, {required bool list}) {
      if (list) return Focus.of(tester.element(f)).hasPrimaryFocus;
      final primary = FocusManager.instance.primaryFocus?.context;
      return primary != null &&
          find
              .descendant(
                of: f,
                matching: find.byElementPredicate((e) => e == primary),
              )
              .evaluate()
              .isNotEmpty;
    }

    for (final list in <bool>[false, true]) {
      final mode = list ? 'list' : 'grid';

      testWidgets('$mode: Return opens the selected file that Tab focuses', (
        tester,
      ) async {
        await pumpShell(tester);
        if (list) c.setViewMode(GalleryViewMode.list);
        await tester.pumpAndSettle();
        const first = 'vid_root_4k';
        const second = 'vid_root_portrait';
        await tester.tap(card(first, list: list));
        await tester.pump(kDoubleTapTimeout);
        c.selection.restore([first, second], focus: first);
        await tester.pumpAndSettle();

        await key(tester, LogicalKeyboardKey.tab);
        expect(hasFocus(tester, card(second, list: list), list: list), isTrue);
        expect(c.selection.ids, {first, second});
        await key(tester, LogicalKeyboardKey.enter);
        expect(
          host.openedInPlayerCalls.single.$1,
          endsWith('Vertical Espresso Pour.mp4'),
        );
      });

      testWidgets('$mode: an item far outside the cache is scrolled in by '
          'index, takes focus and lands below the chrome', (tester) async {
        await pumpShell(tester, videos: manyVideos);
        if (list) c.setViewMode(GalleryViewMode.list);
        final first = c.videos.first.id;
        c.selectItem(first);
        await tester.pumpAndSettle();
        final position = grid(tester);
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(card(first, list: list), findsNothing);

        await key(tester, LogicalKeyboardKey.arrowDown);
        final target = c.selection.focus!;
        expect(target, isNot(first));
        final found = card(target, list: list);
        expect(found, findsOneWidget);
        expect(hasFocus(tester, found, list: list), isTrue);
        final rect = tester.getRect(found);
        expect(rect.top, greaterThanOrEqualTo(chromeBottom(tester)));
        expect(rect.bottom, lessThanOrEqualTo(900));
      });

      testWidgets('$mode: moving up reveals the item below the toolbar, not '
          'under it', (tester) async {
        await pumpShell(tester, videos: manyVideos);
        if (list) c.setViewMode(GalleryViewMode.list);
        final position = grid(tester);
        position.jumpTo(position.maxScrollExtent / 2);
        await tester.pumpAndSettle();
        // The first item whose top is clear of the chrome; the row above it
        // is (at least partly) hidden under the toolbar.
        final chrome = chromeBottom(tester);
        final start = c.videos.map((v) => v.id).firstWhere((id) {
          final f = card(id, list: list);
          return f.evaluate().isNotEmpty && tester.getRect(f).top >= chrome;
        });
        c.selectItem(start);
        await tester.pumpAndSettle();
        await key(tester, LogicalKeyboardKey.arrowUp);
        final target = c.selection.focus!;
        expect(target, isNot(start));
        final found = card(target, list: list);
        expect(hasFocus(tester, found, list: list), isTrue);
        expect(tester.getRect(found).top, greaterThanOrEqualTo(chrome));
      });

      testWidgets('$mode: a click after arrow navigation does not scroll the '
          'clicked item into view', (tester) async {
        await pumpShell(tester, videos: manyVideos);
        if (list) c.setViewMode(GalleryViewMode.list);
        final position = grid(tester);
        position.jumpTo(position.maxScrollExtent / 2);
        await tester.pumpAndSettle();
        final ids = c.videos.map((v) => v.id).toList();
        // Built cards in the cache extent count too.
        Rect? rectOf(String id) {
          final f = find.byKey(
            Key(list ? 'list_row_$id' : 'video_card_$id'),
            skipOffstage: false,
          );
          return f.evaluate().isEmpty ? null : tester.getRect(f);
        }

        // Scroll so one item sits half under the viewport's bottom edge.
        final bottom = tester
            .getRect(find.byKey(const Key('gallery_scroll_view')))
            .bottom;
        final partly = ids.firstWhere((id) {
          final r = rectOf(id);
          return r != null && r.bottom > bottom;
        });
        final pr = rectOf(partly)!;
        position.jumpTo(position.pixels + pr.bottom - bottom - pr.height / 2);
        await tester.pumpAndSettle();

        final chrome = chromeBottom(tester);
        final visible = ids.where((id) {
          final r = rectOf(id);
          return r != null && r.top >= chrome && r.bottom <= bottom;
        }).toList();
        // Mid-way: the topmost row sits under the list's pinned header.
        c.selectItem(visible[visible.length ~/ 2]);
        await tester.pumpAndSettle();
        await key(tester, LogicalKeyboardKey.arrowRight);
        final offset = position.pixels;
        final r = rectOf(partly)!;
        expect(r.bottom, greaterThan(bottom));
        await tester.tapAt(Offset(r.left + 20, r.top + 8));
        // A list row's single tap is delivered after the double-tap deadline.
        await tester.pump(kDoubleTapTimeout);
        await tester.pumpAndSettle();
        expect(c.selection.focus, partly);
        expect(position.pixels, offset);
      });
    }
  });
}
