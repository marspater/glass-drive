import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/duplicates_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  testWidgets('double-clicking a duplicate row opens that file; '
      'the checkbox still toggles on one tap', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final opened = <String>[];
    final host = FakeHostPlatformBridge();
    addTearDown(host.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: Scaffold(
          body: DuplicatesView(
            hostBridge: host,
            groups: const <DuplicateGroupItem>[
              DuplicateGroupItem(
                id: 'g',
                tier: DuplicateTier.confirmedIdentical,
                reclaimableBytes: 10,
                files: <DuplicateFileItem>[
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
              ),
            ],
            onMoveToTrash: (_) async {},
            onOpenFile: opened.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final row = find.byKey(const Key('dup_open_d'));
    await tester.tap(row);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(opened, <String>['d']);

    // One tap on the checkbox selects at once, with no double-tap wait.
    await tester.tap(find.byKey(const Key('dup_select_d')));
    await tester.pump();
    expect(find.byKey(const Key('duplicates_trash_selected')), findsOneWidget);
    expect(opened, <String>['d']);
  });
}
