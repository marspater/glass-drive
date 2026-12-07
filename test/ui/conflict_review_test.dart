import 'package:drive_glass/data/file_operations_service.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/conflict_review.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../tool/conflict_review_mock/app.dart';
import '../../tool/conflict_review_mock/fixtures.dart';
import 'fakes.dart';

void main() {
  late List<(String, bool)> opened;
  Map<String, ConflictAction>? resolved;

  Future<void> pump(
    WidgetTester tester, {
    List<NameConflict>? conflicts,
    Size size = const Size(900, 800),
  }) async {
    opened = [];
    resolved = null;
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: Center(
            child: ConflictReview(
              hostBridge: host,
              conflicts: conflicts ?? Scenario.nested.conflicts,
              onCancel: () {},
              onResolve: (a) => resolved = a,
              onOpen: (c, {required existing}) =>
                  opened.add((c.name, existing)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder pill(String id, ConflictAction a) =>
      find.byKey(ValueKey('${id}_${a.name}'));
  Future<void> resolve(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('conflict_review_resolve')));
    await tester.pumpAndSettle();
  }

  testWidgets('bulk rules reach nested files and leave folders alone', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('conflict_rule_keepNewer')));
    await resolve(tester);
    expect(resolved, {
      'Holiday 2025': ConflictAction.merge,
      'IMG_0412.heic': ConflictAction.replace,
      'IMG_0413.heic': ConflictAction.skip,
      'Raw': ConflictAction.merge,
      'DSC_1180.arw': ConflictAction.replace,
      'Edits': ConflictAction.merge,
      'sunset-final.psd': ConflictAction.replace,
      'Invoices': ConflictAction.merge,
      '2025-11.pdf': ConflictAction.skip,
      'notes.txt': ConflictAction.replace,
    });
  });

  testWidgets('a folder slides shut, keeps the dialog still, and its choices '
      'return', (tester) async {
    await pump(tester);
    final dialog = find.byKey(const Key('conflict_review'));
    final rect = tester.getRect(dialog);
    final below = pill('Invoices', ConflictAction.skip);
    final openY = tester.getCenter(below).dy;

    await tester.tap(pill('sunset-final.psd', ConflictAction.replace));
    await tester.tap(pill('Raw', ConflictAction.skip));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final midY = tester.getCenter(below).dy;
    await tester.pumpAndSettle();
    final closedY = tester.getCenter(below).dy;
    expect(midY, allOf(lessThan(openY), greaterThan(closedY)));
    expect(tester.getRect(dialog), rect);
    expect(find.text('sunset-final.psd'), findsNothing);

    await tester.tap(pill('Raw', ConflictAction.merge));
    await tester.pumpAndSettle();
    expect(tester.getCenter(below).dy, openY);
    await resolve(tester);
    expect(resolved!['sunset-final.psd'], ConflictAction.replace);
  });

  testWidgets('a second change mid-slide lands correctly', (tester) async {
    await pump(tester);
    await tester.tap(pill('Holiday 2025', ConflictAction.skip));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(pill('Holiday 2025', ConflictAction.merge));
    await tester.pumpAndSettle();
    expect(find.text('Review 10 conflicts'), findsOneWidget);
    expect(find.text('sunset-final.psd'), findsOneWidget);
  });

  testWidgets('a click on a choice does not wait for a double-click', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(pill('DSC_1180.arw', ConflictAction.replace));
    await tester.pump();
    expect(find.text('4 keep both · 1 replace · 1 skip · 4 merge'), findsOne);
  });

  testWidgets('double-click or Return opens a file; ⌥ opens the existing one', (
    tester,
  ) async {
    await pump(tester);
    Future<void> doubleClick(String name) async {
      await tester.tap(find.text(name));
      await tester.pump(kDoubleTapMinTime);
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    await doubleClick('notes.txt');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await doubleClick('notes.txt');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await doubleClick('Invoices');
    Focus.of(tester.element(find.text('2025-11.pdf'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(opened, [
      ('notes.txt', false),
      ('notes.txt', true),
      ('2025-11.pdf', false),
    ]);
    expect(resolved, isNull);
  });

  testWidgets('a 5,000-file folder builds only the rows on screen', (
    tester,
  ) async {
    await pump(tester, conflicts: Scenario.large.conflicts);
    Finder rows() => find.textContaining('IMG_');
    expect(rows().evaluate().length, lessThan(30));
    await tester.tap(pill('Camera Roll', ConflictAction.skip));
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(rows().evaluate().length, lessThan(30));
    }
    await tester.pumpAndSettle();
    expect(rows(), findsNothing);
    expect(find.text('Review 2 conflicts'), findsOneWidget);
  });

  testWidgets('offers Resume, and no Replace in a read-only folder', (
    tester,
  ) async {
    await pump(
      tester,
      conflicts: const [
        NameConflict(
          id: 'r',
          name: 'r',
          destFolderId: 'd',
          existingId: 'e',
          existingIsFolder: false,
          incomingIsFolder: false,
          incomingSize: 9,
          existingSize: 1,
          canResumePartial: true,
          isReadOnlyDestination: true,
          remaining: 0,
        ),
      ],
    );
    expect(pill('r', ConflictAction.replace), findsNothing);
    await tester.tap(find.byKey(const Key('conflict_rule_keepLarger')));
    await resolve(tester);
    expect(resolved, {'r': ConflictAction.resume});
  });

  testWidgets('fits a narrow window', (tester) async {
    await pump(tester, size: const Size(420, 600));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the mock routes to a review and back', (tester) async {
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    final router = createMockRouter(host);
    addTearDown(router.dispose);
    await tester.pumpWidget(ConflictReviewMockApp(router: router));
    await tester.tap(find.text('Nested folders'));
    await tester.pumpAndSettle();
    await resolve(tester);
    expect(find.text('Would apply: 5 keep both · 1 skip · 4 merge'), findsOne);
  });
}
