import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/main_pane_header.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final now = DateTime(2026, 11, 27, 12);

  Widget app(MainPaneHeader h) => MaterialApp(
    theme: DriveGlassTheme.build(
      brightness: Brightness.dark,
      accentColor: const Color(0xFF007AFF),
    ),
    home: Scaffold(body: h),
  );

  MainPaneHeader header({
    HeaderSyncStatus status = HeaderSyncStatus.synced,
    int pending = 0,
    int count = 12,
    VoidCallback? onRoot,
    ValueChanged<HeaderModifiedFilter>? onModified,
  }) => MainPaneHeader(
    breadcrumb: <BreadcrumbSegment>[
      BreadcrumbSegment('My Drive', onTap: onRoot),
      const BreadcrumbSegment('Films'),
    ],
    title: 'Films',
    itemCount: count,
    status: status,
    lastSynced: now.subtract(const Duration(seconds: 10)),
    pendingChanges: pending,
    now: now,
    onTypeChanged: (_) {},
    onModifiedChanged: onModified ?? (_) {},
  );

  String line(WidgetTester t) =>
      t.widget<Text>(find.byKey(const Key('header_status'))).data!;

  testWidgets('status line variants', (tester) async {
    await tester.pumpWidget(app(header()));
    expect(line(tester), '12 items · Synced just now');
    // The line cross-fades, so the old Text stays mounted until it settles.
    await tester.pumpWidget(
      app(header(status: HeaderSyncStatus.syncing, pending: 1, count: 1)),
    );
    await tester.pumpAndSettle();
    expect(line(tester), '1 item · Syncing… · 1 change pending');
    await tester.pumpWidget(
      app(header(status: HeaderSyncStatus.offline, pending: 3)),
    );
    await tester.pumpAndSettle();
    expect(line(tester), '12 items · Offline · 3 changes pending');
  });

  testWidgets('status line is one live region, also mid-fade', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(app(header()));
    await tester.pumpWidget(
      app(header(status: HeaderSyncStatus.offline, pending: 3)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    final live = find.semantics.byPredicate(
      (n) => n.flagsCollection.isLiveRegion,
    );
    expect(live, findsOne);
    expect(
      live.evaluate().single.label,
      '12 items · Offline · 3 changes pending',
    );
    handle.dispose();
  });

  testWidgets('breadcrumb tap and Modified menu', (tester) async {
    var root = 0;
    final picked = <HeaderModifiedFilter>[];
    await tester.pumpWidget(
      app(header(onRoot: () => root++, onModified: picked.add)),
    );
    await tester.tap(find.byKey(const Key('breadcrumb_0')));
    expect(root, 1);
    await tester.tap(find.byKey(const Key('chip_modified')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('7 days'));
    await tester.pumpAndSettle();
    expect(picked, <HeaderModifiedFilter>[HeaderModifiedFilter.last7]);
  });

  testWidgets('Added, Length and Quality chips pick; All files resets them', (
    tester,
  ) async {
    final picks = <Object>[];
    Widget build({bool filtered = false}) => app(
      MainPaneHeader(
        breadcrumb: const <BreadcrumbSegment>[BreadcrumbSegment('Films')],
        title: 'Films',
        itemCount: 1,
        now: now,
        quality: filtered ? QualityFilter.uhd : QualityFilter.any,
        onTypeChanged: (_) {},
        onModifiedChanged: (_) {},
        onAddedChanged: picks.add,
        onDurationChanged: picks.add,
        onQualityChanged: picks.add,
      ),
    );
    await tester.pumpWidget(build());
    for (final (chip, option) in const [
      ('chip_added', 'Today'),
      ('chip_length', 'Over 1 hour'),
      ('chip_quality', '4K'),
    ]) {
      await tester.tap(find.byKey(Key(chip)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }
    expect(picks, <Object>[
      HeaderModifiedFilter.today,
      DurationFilter.feature,
      QualityFilter.uhd,
    ]);

    await tester.pumpWidget(build(filtered: true));
    expect(find.text('4K'), findsOneWidget); // the chip names its pick
    picks.clear();
    await tester.tap(find.byKey(const Key('chip_all_files')));
    expect(picks, <Object>[
      HeaderModifiedFilter.any,
      DurationFilter.any,
      QualityFilter.any,
    ]);
  });
}
