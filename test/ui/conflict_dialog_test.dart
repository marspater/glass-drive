import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/conflict_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  Future<List<(ConflictDialogAction, bool)>> pump(
    WidgetTester tester, {
    int remaining = 2,
  }) async {
    final out = <(ConflictDialogAction, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: ConflictDialog(
            hostBridge: FakeHostPlatformBridge(),
            name: 'a.txt',
            remaining: remaining,
            onChoose: (a, all) => out.add((a, all)),
            onCancel: () {},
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
}
