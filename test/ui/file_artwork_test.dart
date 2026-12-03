import 'package:drive_glass/core/models/drive_models.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/file_artwork.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

DriveFile _file(String name, String mimeType) => DriveFile(
  id: name,
  name: name,
  parentId: 'root',
  relPath: name,
  inMyDrive: true,
  mimeType: mimeType,
  size: 1024,
  modifiedTime: '2026-12-01T00:00:00Z',
  durationMs: 0,
  width: 0,
  height: 0,
  thumbStatus: 'none',
  lastOpened: 0,
);

void main() {
  // One file per artwork kind, so every painter branch draws once per theme.
  const cases = <(String, String, FileArtworkKind)>[
    (
      'Notes',
      'application/vnd.google-apps.document',
      FileArtworkKind.googleDoc,
    ),
    (
      'Budget',
      'application/vnd.google-apps.spreadsheet',
      FileArtworkKind.googleSheet,
    ),
    (
      'Pitch',
      'application/vnd.google-apps.presentation',
      FileArtworkKind.googleSlides,
    ),
    ('Survey', 'application/vnd.google-apps.form', FileArtworkKind.googleForm),
    ('Sketch', 'application/vnd.google-apps.drawing', FileArtworkKind.drawing),
    ('Report.pdf', 'application/pdf', FileArtworkKind.pdf),
    ('Data.csv', 'text/csv', FileArtworkKind.spreadsheet),
    ('Deck.pptx', 'application/octet-stream', FileArtworkKind.presentation),
    ('Letter.docx', 'application/octet-stream', FileArtworkKind.wordDoc),
    ('Song.mp3', 'audio/mpeg', FileArtworkKind.audio),
    ('Backup.zip', 'application/zip', FileArtworkKind.archive),
    ('Logo.svg', 'image/svg+xml', FileArtworkKind.drawing),
    ('Photo.png', 'image/png', FileArtworkKind.image),
    ('main.dart', 'application/octet-stream', FileArtworkKind.code),
    ('README', 'text/plain', FileArtworkKind.generic),
  ];

  test('resolve maps each sample file to its artwork kind', () {
    for (final (name, mime, kind) in cases) {
      expect(
        FileArtworkSpec.resolve(mimeType: mime, fileName: name).kind,
        kind,
        reason: name,
      );
    }
  });

  for (final dark in <bool>[true, false]) {
    testWidgets(
      'every artwork kind paints in ${dark ? 'dark' : 'light'} mode',
      (tester) async {
        final palette = dark
            ? DriveGlassPalette.dark(const Color(0xFF0A84FF))
            : DriveGlassPalette.light(const Color(0xFF007AFF));
        for (final (name, mime, _) in cases) {
          for (final compact in <bool>[false, true]) {
            await tester.pumpWidget(
              Directionality(
                textDirection: TextDirection.ltr,
                child: Center(
                  child: SizedBox(
                    width: 220,
                    height: 160,
                    child: GlassFileArtwork(
                      file: _file(name, mime),
                      palette: palette,
                      compact: compact,
                    ),
                  ),
                ),
              ),
            );
            expect(tester.takeException(), isNull, reason: name);
            expect(
              find.byType(GlassFileTypeBadge),
              compact ? findsNothing : findsOneWidget,
              reason: name,
            );
          }
        }
      },
    );
  }
}
