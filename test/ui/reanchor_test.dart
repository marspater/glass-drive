import 'dart:async';

import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/data/task_centre.dart';
import 'package:drive_glass/ui/state/gallery_controller.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/drive_glass_shell.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

void main() {
  testWidgets('closing and opening the details panel keeps the same videos '
      'in view', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = FakeDriveLibraryService(
      videos: <DriveFile>[
        for (var i = 0; i < 300; i++)
          DriveFile(
            id: 'v$i',
            name: 'clip ${i.toString().padLeft(3, '0')}.mp4',
            parentId: 'root',
            relPath: 'clip $i.mp4',
            inMyDrive: true,
            mimeType: 'video/mp4',
            size: 1000,
            modifiedTime: '2026-11-01T00:00:00Z',
            durationMs: 1000,
            width: 1920,
            height: 1080,
            thumbStatus: 'ok',
            lastOpened: 0,
          ),
      ],
    );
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
      MaterialApp(
        theme: DriveGlassTheme.build(
          brightness: Brightness.dark,
          accentColor: const Color(0xFF007AFF),
        ),
        home: DriveGlassShell(controller: c, hostBridge: host),
      ),
    );
    await tester.pumpAndSettle();

    final scroll = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const Key('gallery_scroll_view')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    scroll.position.jumpTo(scroll.position.maxScrollExtent * 0.6);
    await tester.pumpAndSettle();

    // A card in the middle of the viewport before the panel changes.
    String midCard() {
      final cards = tester
          .widgetList(
            find.byWidgetPredicate((w) {
              final k = w.key;
              return k is ValueKey<String> &&
                  k.value.startsWith('video_card_v');
            }),
          )
          .map((w) => (w.key! as ValueKey<String>).value)
          .where((k) {
            final y = tester.getCenter(find.byKey(Key(k))).dy;
            return y > 300 && y < 600;
          })
          .toList();
      expect(cards, isNotEmpty);
      return cards.first;
    }

    final before = midCard();
    c.closeDetails(); // more columns
    await tester.pumpAndSettle();
    expect(find.byKey(Key(before)), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(Key(before))).dy,
      inInclusiveRange(0, 900),
    );

    final wide = midCard();
    c.showDetails(); // fewer columns
    await tester.pumpAndSettle();
    expect(find.byKey(Key(wide)), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(Key(wide))).dy,
      inInclusiveRange(0, 900),
    );
  });
}
