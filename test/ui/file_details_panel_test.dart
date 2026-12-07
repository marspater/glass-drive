import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/file_details_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  const item = FileDetailsData(
    id: 'a',
    name: 'Trip.mov',
    location: 'My Drive / Films',
    modified: 'Nov 26, 2026',
    sizeBytes: 2048,
    sync: FileSyncState.uploading,
    uploadPercent: 40,
  );

  Future<void> pump(
    WidgetTester tester, {
    FileDetailsData? data = item,
    int count = 1,
    bool inTrash = false,
    ValueChanged<String>? onRename,
    VoidCallback? onTrash,
    VoidCallback? onRestore,
  }) {
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    return tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: FileDetailsPanel(
            hostBridge: host,
            preview: const SizedBox(),
            item: data,
            count: count,
            totalBytes: 3072,
            inTrash: inTrash,
            onRename: onRename,
            onTrash: onTrash,
            onRestore: onRestore,
          ),
        ),
      ),
    );
  }

  testWidgets('shows rows and upload status', (tester) async {
    await pump(tester);
    expect(find.text('My Drive / Films'), findsOneWidget);
    expect(find.text('Uploading 40%'), findsOneWidget);
    expect(find.byKey(const Key('details_trash')), findsOneWidget);
    expect(find.textContaining('elete'), findsNothing);
  });

  testWidgets('rename preselects stem, Enter commits, Esc cancels', (
    tester,
  ) async {
    final names = <String>[];
    await pump(tester, onRename: names.add);
    await tester.tap(find.byKey(const Key('details_rename')));
    await tester.pump();
    final field = tester.widget<TextField>(
      find.byKey(const Key('details_name_field')),
    );
    expect(
      field.controller!.selection,
      const TextSelection(baseOffset: 0, extentOffset: 4),
    );
    await tester.enterText(
      find.byKey(const Key('details_name_field')),
      'Beach.mov',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(names, <String>['Beach.mov']);

    await tester.tap(find.byKey(const Key('details_rename')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byKey(const Key('details_name_field')), findsNothing);
    expect(names, hasLength(1));
  });

  testWidgets('rename commits when focus leaves the field', (tester) async {
    final names = <String>[];
    await pump(tester, onRename: names.add);
    await tester.tap(find.byKey(const Key('details_rename')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('details_name_field')),
      'Beach.mov',
    );
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    expect(names, <String>['Beach.mov']);
    expect(find.byKey(const Key('details_name_field')), findsNothing);
  });

  testWidgets('multi selection summary and restore in Trash', (tester) async {
    var restored = 0;
    await pump(
      tester,
      data: null,
      count: 3,
      inTrash: true,
      onRestore: () => restored++,
    );
    expect(find.text('3 items · 3.0 KB'), findsOneWidget);
    expect(find.byKey(const Key('details_rename')), findsNothing);
    await tester.tap(find.byKey(const Key('details_restore')));
    expect(restored, 1);
    expect(find.byKey(const Key('details_trash')), findsNothing);
  });

  testWidgets('V-10: no size shows a dash; values are selectable', (
    tester,
  ) async {
    await pump(
      tester,
      data: const FileDetailsData(
        id: 'd',
        name: 'Notes',
        location: 'My Drive',
        modified: 'Nov 26, 2026',
        sizeBytes: 0,
        sync: FileSyncState.webOnly,
      ),
    );
    expect(
      tester
          .widget<SelectableText>(find.byKey(const Key('details_value_Size')))
          .data,
      '—',
    );
    expect(find.byKey(const Key('details_value_Location')), findsOneWidget);
    expect(
      tester.widget(find.byKey(const Key('details_value_Location'))),
      isA<SelectableText>(),
    );
    expect(
      tester.widget(find.byKey(const Key('details_name'))),
      isA<SelectableText>(),
    );
  });
}
