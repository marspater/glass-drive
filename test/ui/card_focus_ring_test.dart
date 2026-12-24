import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/subfolder_card.dart';
import 'package:drive_glass/ui/widgets/video_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _accent = Color(0xFF007AFF);

Widget _wrap(Widget child) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: _accent,
  ),
  home: Scaffold(
    body: Center(child: SizedBox(width: 240, height: 240, child: child)),
  ),
);

const _video = DriveFile(
  id: 'v',
  name: 'v.mov',
  parentId: null,
  relPath: 'v.mov',
  inMyDrive: true,
  mimeType: 'video/mp4',
  size: 2048,
  modifiedTime: '2026-11-03T10:00:00Z',
  durationMs: 0,
  width: 0,
  height: 0,
  thumbStatus: 'none',
  lastOpened: 0,
);

const _folder = SubfolderCard(
  id: 'f',
  name: 'Trips',
  relPath: 'Trips',
  videoCount: 2,
);

Widget _videoCard({required bool selected}) => VideoGridCard(
  video: _video,
  thumbsDirPath: '/tmp',
  targetCardWidth: 220,
  selected: selected,
  showFolderPath: false,
  onPlay: () {},
  onDownload: () {},
  onQuickLook: () {},
  onRevealInFinder: () {},
  onCopyPath: () {},
  onOpenInDriveWeb: () {},
  onSelect: () {},
);

Widget _folderCard({required bool selected}) => SubfolderMosaicCard(
  folder: _folder,
  thumbsDirPath: '/tmp',
  targetCardWidth: 240,
  selected: selected,
  onSelect: () {},
  onTap: () {},
);

/// True when the card paints the selection border (accent side).
bool _drawsSelection(WidgetTester tester, Type card) {
  final container = tester.widget<AnimatedContainer>(
    find
        .descendant(
          of: find.byType(card),
          matching: find.byType(AnimatedContainer),
        )
        .first,
  );
  final shape =
      ((container.foregroundDecoration ?? container.decoration)!
              as ShapeDecoration)
          .shape;
  return (shape as RoundedSuperellipseBorder).side.color == _accent;
}

bool _drawsFocusRing(WidgetTester tester, Type card) => tester
    .widgetList<CustomPaint>(
      find.descendant(
        of: find.byType(card),
        matching: find.byType(CustomPaint),
      ),
    )
    .any((p) => p.foregroundPainter is GlassFocusRingPainter);

void _focusByKeyboard(WidgetTester tester, Type card) {
  Focus.of(
    tester.element(
      find
          .descendant(of: find.byType(card), matching: find.byType(MouseRegion))
          .first,
    ),
  ).requestFocus();
}

void main() {
  for (final (card, build)
      in <(Type, Widget Function({required bool selected}))>[
        (VideoGridCard, _videoCard),
        (SubfolderMosaicCard, _folderCard),
      ]) {
    group('$card', () {
      testWidgets('a clicked but unselected card does not look selected', (
        tester,
      ) async {
        await tester.pumpWidget(_wrap(build(selected: false)));
        await tester.tap(find.byType(card));
        await tester.pump(const Duration(seconds: 1));
        expect(_drawsSelection(tester, card), isFalse);
        expect(_drawsFocusRing(tester, card), isFalse);
      });

      testWidgets('keyboard focus draws a ring, not the selection look', (
        tester,
      ) async {
        // macOS is a traditional-highlight platform; the test host is not.
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );
        await tester.pumpWidget(_wrap(build(selected: false)));
        _focusByKeyboard(tester, card);
        await tester.pump(const Duration(seconds: 1));
        expect(_drawsFocusRing(tester, card), isTrue);
        expect(_drawsSelection(tester, card), isFalse);
      });

      testWidgets('selection draws the selection look', (tester) async {
        await tester.pumpWidget(_wrap(build(selected: true)));
        await tester.pump(const Duration(seconds: 1));
        expect(_drawsSelection(tester, card), isTrue);
        expect(_drawsFocusRing(tester, card), isFalse);
      });
    });
  }
}
