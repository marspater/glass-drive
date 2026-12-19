import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/models/drive_models.dart';
import '../theme/drive_glass_theme.dart';
import '../../core/platform/glass_environment.dart';

/// Visual archetype for bespoke Liquid Glass file-type artwork.
enum FileArtworkKind {
  googleDoc,
  wordDoc,
  googleSheet,
  spreadsheet,
  googleSlides,
  presentation,
  googleForm,
  drawing,
  pdf,
  audio,
  archive,
  code,
  image,
  generic,
}

/// Visual spec resolved from a file's MIME type and filename extension.
class FileArtworkSpec {
  const FileArtworkSpec({
    required this.kind,
    required this.badgeLabel,
    required this.primary,
    required this.secondary,
    required this.glow,
  });

  final FileArtworkKind kind;
  final String badgeLabel;
  final Color primary;
  final Color secondary;
  final Color glow;

  static FileArtworkSpec resolve({
    required String mimeType,
    required String fileName,
  }) {
    final mime = mimeType.toLowerCase();
    final ext = p
        .extension(fileName)
        .toLowerCase()
        .replaceFirst(RegExp(r'^\.'), '');

    String badgeOr(String fallback) =>
        ext.isNotEmpty && ext.length <= 5 ? ext.toUpperCase() : fallback;

    // Google Workspace native MIME types first.
    if (mime == 'application/vnd.google-apps.document') {
      return FileArtworkSpec(
        kind: FileArtworkKind.googleDoc,
        badgeLabel: 'DOCS',
        primary: p3Color(0.20, 0.52, 1.0),
        secondary: p3Color(0.11, 0.34, 0.88),
        glow: p3Color(0.38, 0.68, 1.0),
      );
    }
    if (mime == 'application/vnd.google-apps.spreadsheet') {
      return FileArtworkSpec(
        kind: FileArtworkKind.googleSheet,
        badgeLabel: 'SHEETS',
        primary: p3Color(0.12, 0.72, 0.42),
        secondary: p3Color(0.06, 0.50, 0.30),
        glow: p3Color(0.28, 0.88, 0.56),
      );
    }
    if (mime == 'application/vnd.google-apps.presentation') {
      return FileArtworkSpec(
        kind: FileArtworkKind.googleSlides,
        badgeLabel: 'SLIDES',
        primary: p3Color(0.96, 0.66, 0.14),
        secondary: p3Color(0.86, 0.44, 0.10),
        glow: p3Color(1.0, 0.80, 0.32),
      );
    }
    if (mime == 'application/vnd.google-apps.form') {
      return FileArtworkSpec(
        kind: FileArtworkKind.googleForm,
        badgeLabel: 'FORMS',
        primary: p3Color(0.54, 0.32, 0.96),
        secondary: p3Color(0.38, 0.18, 0.80),
        glow: p3Color(0.70, 0.50, 1.0),
      );
    }
    if (mime == 'application/vnd.google-apps.drawing') {
      return FileArtworkSpec(
        kind: FileArtworkKind.drawing,
        badgeLabel: 'DRAW',
        primary: p3Color(0.94, 0.32, 0.48),
        secondary: p3Color(0.76, 0.16, 0.36),
        glow: p3Color(1.0, 0.50, 0.64),
      );
    }

    // PDF
    if (mime == 'application/pdf' || ext == 'pdf') {
      return FileArtworkSpec(
        kind: FileArtworkKind.pdf,
        badgeLabel: 'PDF',
        primary: p3Color(0.92, 0.28, 0.25),
        secondary: p3Color(0.72, 0.14, 0.16),
        glow: p3Color(1.0, 0.46, 0.42),
      );
    }

    // Spreadsheets (Excel / Numbers / CSV / ODS)
    if (mime.contains('spreadsheet') ||
        mime.contains('excel') ||
        mime == 'text/csv' ||
        const <String>{
          'xls',
          'xlsx',
          'xlsm',
          'csv',
          'tsv',
          'ods',
          'numbers',
        }.contains(ext)) {
      return FileArtworkSpec(
        kind: FileArtworkKind.spreadsheet,
        badgeLabel: badgeOr('SHEET'),
        primary: p3Color(0.14, 0.70, 0.46),
        secondary: p3Color(0.08, 0.48, 0.38),
        glow: p3Color(0.30, 0.86, 0.62),
      );
    }

    // Presentations (PowerPoint / Keynote / ODP)
    if (mime.contains('presentation') ||
        mime.contains('powerpoint') ||
        const <String>{'ppt', 'pptx', 'key', 'odp'}.contains(ext)) {
      return FileArtworkSpec(
        kind: FileArtworkKind.presentation,
        badgeLabel: badgeOr('SLIDE'),
        primary: p3Color(0.95, 0.48, 0.20),
        secondary: p3Color(0.80, 0.28, 0.14),
        glow: p3Color(1.0, 0.66, 0.36),
      );
    }

    // Word / Rich Text / Pages
    if (mime.contains('wordprocessing') ||
        mime == 'application/msword' ||
        mime == 'application/rtf' ||
        mime.contains('opendocument.text') ||
        const <String>{'doc', 'docx', 'rtf', 'odt', 'pages'}.contains(ext)) {
      return FileArtworkSpec(
        kind: FileArtworkKind.wordDoc,
        badgeLabel: badgeOr('DOC'),
        primary: p3Color(0.22, 0.48, 0.96),
        secondary: p3Color(0.14, 0.32, 0.78),
        glow: p3Color(0.42, 0.66, 1.0),
      );
    }

    // Audio
    if (mime.startsWith('audio/') ||
        const <String>{
          'mp3',
          'wav',
          'flac',
          'm4a',
          'aac',
          'ogg',
          'aiff',
          'opus',
        }.contains(ext)) {
      return FileArtworkSpec(
        kind: FileArtworkKind.audio,
        badgeLabel: badgeOr('AUDIO'),
        primary: p3Color(0.36, 0.42, 0.98),
        secondary: p3Color(0.14, 0.68, 0.88),
        glow: p3Color(0.52, 0.62, 1.0),
      );
    }

    // Archives & Disk Images
    if (mime.contains('zip') ||
        mime.contains('compressed') ||
        mime.contains('tar') ||
        mime.contains('gzip') ||
        const <String>{
          'zip',
          'tar',
          'gz',
          'tgz',
          '7z',
          'rar',
          'dmg',
          'pkg',
          'iso',
        }.contains(ext)) {
      return FileArtworkSpec(
        kind: FileArtworkKind.archive,
        badgeLabel: badgeOr('ZIP'),
        primary: p3Color(0.46, 0.56, 0.70),
        secondary: p3Color(0.84, 0.60, 0.22),
        glow: p3Color(0.64, 0.74, 0.88),
      );
    }

    // Vector / Design files
    if (mime == 'image/svg+xml' ||
        const <String>{
          'svg',
          'ai',
          'eps',
          'fig',
          'sketch',
          'psd',
        }.contains(ext)) {
      return FileArtworkSpec(
        kind: FileArtworkKind.drawing,
        badgeLabel: badgeOr('ART'),
        primary: p3Color(0.92, 0.30, 0.62),
        secondary: p3Color(0.58, 0.24, 0.88),
        glow: p3Color(1.0, 0.48, 0.76),
      );
    }

    // Images (fallback when thumbnail isn't available yet)
    if (mime.startsWith('image/') ||
        const <String>{
          'png',
          'jpg',
          'jpeg',
          'webp',
          'heic',
          'gif',
          'tiff',
          'raw',
          'dng',
        }.contains(ext)) {
      return FileArtworkSpec(
        kind: FileArtworkKind.image,
        badgeLabel: badgeOr('IMG'),
        primary: p3Color(0.24, 0.64, 1.0),
        secondary: p3Color(0.48, 0.40, 0.96),
        glow: p3Color(0.46, 0.78, 1.0),
      );
    }

    // Code / Markup / Config / Markdown
    if (mime.contains('json') ||
        mime.contains('xml') ||
        mime.contains('javascript') ||
        mime == 'text/html' ||
        mime == 'text/css' ||
        mime == 'text/markdown' ||
        const <String>{
          'dart',
          'swift',
          'py',
          'js',
          'ts',
          'tsx',
          'jsx',
          'json',
          'yaml',
          'yml',
          'toml',
          'xml',
          'html',
          'css',
          'md',
          'sh',
          'sql',
          'c',
          'cpp',
          'h',
          'rs',
          'go',
          'kt',
          'java',
        }.contains(ext)) {
      return FileArtworkSpec(
        kind: FileArtworkKind.code,
        badgeLabel: badgeOr('CODE'),
        primary: p3Color(0.10, 0.74, 0.68),
        secondary: p3Color(0.08, 0.46, 0.60),
        glow: p3Color(0.28, 0.88, 0.82),
      );
    }

    // Generic text / unknown files
    return FileArtworkSpec(
      kind: FileArtworkKind.generic,
      badgeLabel: badgeOr(mime.startsWith('text/') ? 'TXT' : 'FILE'),
      primary: p3Color(0.42, 0.54, 0.74),
      secondary: p3Color(0.28, 0.38, 0.56),
      glow: p3Color(0.58, 0.70, 0.88),
    );
  }
}

/// Bespoke Display P3 Liquid Glass file-type artwork for documents, sheets,
/// slides, PDFs, audio, archives, code, and other non-video files whenever a
/// Drive preview JPEG is unavailable.
class GlassFileArtwork extends StatelessWidget {
  const GlassFileArtwork({
    super.key,
    required this.file,
    required this.palette,
    this.compact = false,
  });

  final DriveFile file;
  final DriveGlassPalette palette;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final spec = FileArtworkSpec.resolve(
      mimeType: file.mimeType,
      fileName: file.name,
    );
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        CustomPaint(
          painter: _GlassFileArtworkPainter(spec: spec, isDark: palette.isDark),
        ),
        if (!compact && spec.badgeLabel.isNotEmpty)
          Positioned(
            right: GlassSpace.sm,
            bottom: GlassSpace.sm,
            child: GlassFileTypeBadge(spec: spec, palette: palette),
          ),
      ],
    );
  }
}

/// Compact frosted badge identifying a document/sheet/slide/PDF over either
/// its rendered Drive preview thumbnail or generic artwork.
class GlassFileTypeBadge extends StatelessWidget {
  const GlassFileTypeBadge({
    super.key,
    required this.spec,
    required this.palette,
  });

  final FileArtworkSpec spec;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final bg = Color.lerp(
      palette.isDark
          ? GlassFolderArtPalette.fileBadgeDarkBase
          : GlassFolderArtPalette.fileBadgeLightBase,
      spec.primary,
      palette.isDark ? 0.34 : 0.16,
    )!;
    final fg = palette.isDark
        ? GlassFolderArtPalette.specular
        : Color.lerp(spec.secondary, GlassFolderArtPalette.fileBadgeInk, 0.35)!;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: GlassSpace.xsPlus,
        vertical: GlassSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.90),
        borderRadius: BorderRadius.circular(GlassRadii.badge),
        border: Border.all(
          color: spec.primary.withValues(alpha: palette.isDark ? 0.55 : 0.42),
          width: GlassEnvironment.hairlineOf(context),
        ),
      ),
      child: Text(
        spec.badgeLabel,
        style: GlassText.micro(color: fg, tabular: true),
      ),
    );
  }
}

class _GlassFileArtworkPainter extends CustomPainter {
  const _GlassFileArtworkPainter({required this.spec, required this.isDark});

  final FileArtworkSpec spec;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final primary = spec.primary;
    final secondary = spec.secondary;
    final glow = spec.glow;
    const specular = GlassFolderArtPalette.specular;

    // 1. Display P3 Liquid Glass backdrop.
    final bgTop = Color.lerp(
      isDark
          ? GlassFolderArtPalette.darkBaseTop
          : GlassFolderArtPalette.lightBaseTop,
      primary,
      isDark ? 0.22 : 0.14,
    )!;
    final bgBottom = Color.lerp(
      isDark
          ? GlassFolderArtPalette.darkBaseBottom
          : GlassFolderArtPalette.lightBaseBottom,
      secondary,
      isDark ? 0.14 : 0.08,
    )!;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[bgTop, bgBottom],
        ).createShader(rect),
    );

    // 2. Radial chromatic glow behind the artwork glyph.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0, -0.06),
          radius: 0.76,
          colors: <Color>[
            glow.withValues(alpha: isDark ? 0.34 : 0.22),
            Colors.transparent,
          ],
        ).createShader(rect),
    );

    // 3. Subtle diagonal refractive sheen.
    final sheen = Path()
      ..moveTo(size.width * 0.14, 0)
      ..lineTo(size.width * 0.52, 0)
      ..lineTo(size.width * 0.26, size.height)
      ..lineTo(-size.width * 0.04, size.height)
      ..close();
    canvas.drawPath(
      sheen,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            specular.withValues(alpha: isDark ? 0.07 : 0.24),
            Colors.transparent,
          ],
        ).createShader(rect),
    );

    // 4. Centerpiece frosted document / media illustration.
    switch (spec.kind) {
      case FileArtworkKind.googleSlides || FileArtworkKind.presentation:
        _paintSlideDeck(canvas, size, primary, secondary);
      case FileArtworkKind.googleSheet || FileArtworkKind.spreadsheet:
        _paintSpreadsheet(canvas, size, primary, secondary);
      case FileArtworkKind.audio:
        _paintWaveform(canvas, size, primary, secondary);
      case FileArtworkKind.archive:
        _paintArchive(canvas, size, primary, secondary);
      case FileArtworkKind.code:
        _paintCodeCard(canvas, size, primary, secondary);
      case FileArtworkKind.drawing:
        _paintDrawingCard(canvas, size, primary, secondary);
      case FileArtworkKind.image:
        _paintImageFrame(canvas, size, primary, secondary);
      case FileArtworkKind.googleForm:
        _paintFormCard(canvas, size, primary, secondary);
      case FileArtworkKind.pdf:
        _paintDocumentSheet(canvas, size, primary, secondary, isPdf: true);
      case FileArtworkKind.googleDoc ||
          FileArtworkKind.wordDoc ||
          FileArtworkKind.generic:
        _paintDocumentSheet(canvas, size, primary, secondary, isPdf: false);
    }
  }

  static const _documentCard = _CardSpec(0.72, 0.56, 0.78, 4.0, 0.11);
  static const _spreadsheetCard = _CardSpec(0.68, 0.56, 1.18, 4.0, 0.10);
  static const _slideDeckCard = _CardSpec(0.62, 0.48, 1.48, 4.0, 0.11);
  static const _formCard = _CardSpec(0.72, 0.56, 0.82, 4.0, 0.11);
  static const _waveformCard = _CardSpec(0.60, 0.48, 1.44, 6.0, 0.16);
  static const _archiveCard = _CardSpec(0.68, 0.52, 0.92, 5.0, 0.14);
  static const _codeCard = _CardSpec(0.64, 0.50, 1.40, 5.0, 0.12);
  static const _drawingCard = _CardSpec(0.64, 0.50, 1.32, 5.0, 0.12);
  static const _imageCard = _CardSpec(0.64, 0.50, 1.36, 5.0, 0.12);

  /// Paints the frosted card for [spec], centred in [size].
  RRect _paintCard(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary,
    _CardSpec spec,
  ) {
    final h = math.min(
      size.height * spec.maxHeight,
      size.width * spec.maxWidth,
    );
    final w = h * spec.aspect;
    final rect = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: w,
      height: h,
    );
    final radius = math.max(spec.minRadius, math.min(w, h) * spec.radiusFrac);
    return _paintFrostedCard(canvas, rect, primary, secondary, radius: radius);
  }

  RRect _paintFrostedCard(
    Canvas canvas,
    Rect cardRect,
    Color primary,
    Color secondary, {
    double radius = 8,
  }) {
    final rrect = RRect.fromRectAndRadius(cardRect, Radius.circular(radius));
    // Soft ambient shadow
    canvas.drawRRect(
      rrect.shift(Offset(0, cardRect.height * 0.06)),
      Paint()
        ..color = GlassFolderArtPalette.shade.withValues(
          alpha: isDark ? 0.36 : 0.14,
        )
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, cardRect.width * 0.09),
    );
    // Card glass fill
    canvas.drawRRect(
      rrect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? <Color>[
                  Color.lerp(
                    GlassFolderArtPalette.fileCardDarkTop,
                    primary,
                    0.22,
                  )!.withValues(alpha: 0.92),
                  Color.lerp(
                    GlassFolderArtPalette.fileCardDarkBottom,
                    secondary,
                    0.18,
                  )!.withValues(alpha: 0.94),
                ]
              : <Color>[
                  GlassFolderArtPalette.specular.withValues(alpha: 0.95),
                  Color.lerp(
                    GlassFolderArtPalette.fileCardLightBottom,
                    primary,
                    0.08,
                  )!.withValues(alpha: 0.92),
                ],
        ).createShader(cardRect),
    );
    // Specular rim
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            GlassFolderArtPalette.specular.withValues(
              alpha: isDark ? 0.34 : 0.95,
            ),
            primary.withValues(alpha: isDark ? 0.28 : 0.30),
          ],
        ).createShader(cardRect),
    );
    return rrect;
  }

  void _paintDocumentSheet(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary, {
    required bool isPdf,
  }) {
    final card = _paintCard(canvas, size, primary, secondary, _documentCard);
    final rect = card.outerRect;
    final h = rect.height;
    final w = rect.width;
    final r = card.tlRadiusX;

    // Top accent bar / header ribbon
    final padX = w * 0.14;
    final padY = h * 0.14;
    final barPaint = Paint()
      ..color = primary.withValues(alpha: isDark ? 0.88 : 0.85);
    final lineColor = GlassFolderArtPalette.docMarkFor(isDark)
        .withValues(alpha: isDark ? 0.32 : 0.22);
    final linePaint = Paint()..color = lineColor;

    if (isPdf) {
      // Crimson header strip
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            rect.left + padX,
            rect.top + padY,
            w - padX * 2,
            h * 0.14,
          ),
          Radius.circular(r * 0.45),
        ),
        barPaint,
      );
      // Diagram box + lines
      final boxTop = rect.top + padY + h * 0.22;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            rect.left + padX,
            boxTop,
            (w - padX * 2) * 0.45,
            h * 0.24,
          ),
          Radius.circular(r * 0.4),
        ),
        Paint()..color = primary.withValues(alpha: isDark ? 0.28 : 0.18),
      );
      final rightX = rect.left + padX + (w - padX * 2) * 0.54;
      final rightW = (w - padX * 2) * 0.46;
      for (var i = 0; i < 3; i++) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              rightX,
              boxTop + i * h * 0.09,
              rightW * (i == 2 ? 0.7 : 1.0),
              h * 0.045,
            ),
            const Radius.circular(2),
          ),
          linePaint,
        );
      }
      for (var i = 0; i < 2; i++) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              rect.left + padX,
              boxTop + h * 0.32 + i * h * 0.10,
              (w - padX * 2) * (i == 1 ? 0.68 : 1.0),
              h * 0.045,
            ),
            const Radius.circular(2),
          ),
          linePaint,
        );
      }
    } else {
      // Title bar + paragraph lines
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            rect.left + padX,
            rect.top + padY,
            (w - padX * 2) * 0.62,
            h * 0.08,
          ),
          const Radius.circular(2.5),
        ),
        barPaint,
      );
      const widths = <double>[1.0, 0.92, 0.96, 0.74, 0.88];
      for (var i = 0; i < widths.length; i++) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              rect.left + padX,
              rect.top + padY + h * 0.17 + i * h * 0.11,
              (w - padX * 2) * widths[i],
              h * 0.048,
            ),
            const Radius.circular(2),
          ),
          linePaint,
        );
      }
    }
  }

  void _paintSpreadsheet(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary,
  ) {
    final card = _paintCard(canvas, size, primary, secondary, _spreadsheetCard);
    final rect = card.outerRect;
    final h = rect.height;
    final r = card.tlRadiusX;

    final pad = h * 0.12;
    final gridRect = rect.deflate(pad);
    final headerH = gridRect.height * 0.24;

    // Header row fill
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(gridRect.left, gridRect.top, gridRect.width, headerH),
        Radius.circular(r * 0.4),
      ),
      Paint()..color = primary.withValues(alpha: isDark ? 0.72 : 0.78),
    );

    // Grid lines
    final gridPaint = Paint()
      ..color = GlassFolderArtPalette.docMarkFor(isDark)
          .withValues(alpha: isDark ? 0.18 : 0.14)
      ..strokeWidth = 1.0;

    for (var row = 1; row <= 3; row++) {
      final y =
          gridRect.top + headerH + (gridRect.height - headerH) * (row / 3);
      canvas.drawLine(
        Offset(gridRect.left, y),
        Offset(gridRect.right, y),
        gridPaint,
      );
    }
    for (var col = 1; col <= 2; col++) {
      final x = gridRect.left + gridRect.width * (col / 3);
      canvas.drawLine(
        Offset(x, gridRect.top + headerH),
        Offset(x, gridRect.bottom),
        gridPaint,
      );
    }

    // Highlighted data cell
    final cellW = gridRect.width / 3;
    final cellH = (gridRect.height - headerH) / 3;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          gridRect.left + cellW + 2,
          gridRect.top + headerH + cellH + 2,
          cellW - 4,
          cellH - 4,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = primary.withValues(alpha: isDark ? 0.35 : 0.24),
    );
  }

  void _paintSlideDeck(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary,
  ) {
    final card = _paintCard(canvas, size, primary, secondary, _slideDeckCard);
    final rect = card.outerRect;
    final h = rect.height;
    final r = card.tlRadiusX;

    final pad = h * 0.14;
    final inner = rect.deflate(pad);

    // Slide headline
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          inner.left,
          inner.top,
          inner.width * 0.58,
          inner.height * 0.16,
        ),
        const Radius.circular(2.5),
      ),
      Paint()..color = primary.withValues(alpha: 0.88),
    );

    // Left bullet rows
    final linePaint = Paint()
      ..color = GlassFolderArtPalette.docMarkFor(isDark)
          .withValues(alpha: isDark ? 0.32 : 0.22);
    for (var i = 0; i < 3; i++) {
      final y = inner.top + inner.height * (0.34 + i * 0.20);
      canvas.drawCircle(
        Offset(inner.left + 3, y + inner.height * 0.04),
        2.0,
        Paint()..color = primary.withValues(alpha: 0.85),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            inner.left + 9,
            y,
            inner.width * (i == 2 ? 0.30 : 0.40),
            inner.height * 0.08,
          ),
          const Radius.circular(2),
        ),
        linePaint,
      );
    }

    // Right chart preview box
    final chartBox = Rect.fromLTWH(
      inner.left + inner.width * 0.58,
      inner.top + inner.height * 0.28,
      inner.width * 0.42,
      inner.height * 0.68,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(chartBox, Radius.circular(r * 0.45)),
      Paint()..color = primary.withValues(alpha: isDark ? 0.22 : 0.15),
    );
    const bars = <double>[0.42, 0.78, 0.58];
    final barW = chartBox.width / 5.2;
    for (var i = 0; i < bars.length; i++) {
      final bh = chartBox.height * 0.68 * bars[i];
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            chartBox.left + barW * (0.65 + i * 1.45),
            chartBox.bottom - chartBox.height * 0.14 - bh,
            barW,
            bh,
          ),
          const Radius.circular(2),
        ),
        Paint()..color = primary.withValues(alpha: i == 1 ? 0.92 : 0.62),
      );
    }
  }

  void _paintFormCard(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary,
  ) {
    final card = _paintCard(canvas, size, primary, secondary, _formCard);
    final rect = card.outerRect;
    final h = rect.height;
    final w = rect.width;
    final r = card.tlRadiusX;

    // Top purple stripe
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTWH(rect.left, rect.top, w, h * 0.14),
        topLeft: Radius.circular(r),
        topRight: Radius.circular(r),
      ),
      Paint()..color = primary.withValues(alpha: 0.86),
    );

    final padX = w * 0.14;
    final linePaint = Paint()
      ..color = GlassFolderArtPalette.docMarkFor(isDark)
          .withValues(alpha: isDark ? 0.30 : 0.22);
    for (var i = 0; i < 3; i++) {
      final y = rect.top + h * (0.30 + i * 0.21);
      canvas.drawCircle(
        Offset(rect.left + padX + 4, y + h * 0.04),
        3.2,
        Paint()
          ..color = primary.withValues(alpha: i == 0 ? 0.92 : 0.45)
          ..style = i == 0 ? PaintingStyle.fill : PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            rect.left + padX + 13,
            y,
            (w - padX * 2 - 13) * (i == 2 ? 0.72 : 1.0),
            h * 0.075,
          ),
          const Radius.circular(2),
        ),
        linePaint,
      );
    }
  }

  void _paintWaveform(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary,
  ) {
    final card = _paintCard(canvas, size, primary, secondary, _waveformCard);
    final rect = card.outerRect;
    final h = rect.height;
    final w = rect.width;

    const heights = <double>[
      0.24,
      0.52,
      0.78,
      0.42,
      0.92,
      0.64,
      0.84,
      0.46,
      0.28,
    ];
    final innerW = w * 0.72;
    final step = innerW / heights.length;
    final barW = step * 0.52;
    final startX = rect.center.dx - innerW / 2 + (step - barW) / 2;
    for (var i = 0; i < heights.length; i++) {
      final bh = h * 0.58 * heights[i];
      final t = i / (heights.length - 1);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(startX + i * step + barW / 2, rect.center.dy),
            width: barW,
            height: bh,
          ),
          Radius.circular(barW / 2),
        ),
        Paint()
          ..color = Color.lerp(primary, secondary, t)!.withValues(alpha: 0.92),
      );
    }
  }

  void _paintArchive(Canvas canvas, Size size, Color primary, Color secondary) {
    final card = _paintCard(canvas, size, primary, secondary, _archiveCard);
    final rect = card.outerRect;
    final h = rect.height;
    final w = rect.width;

    // Vertical zipper seam down the middle
    final cx = rect.center.dx;
    final toothW = w * 0.10;
    final toothH = h * 0.065;
    final toothPaint = Paint()..color = secondary.withValues(alpha: 0.85);
    for (var i = 0; i < 6; i++) {
      final y = rect.top + h * (0.14 + i * 0.11);
      final leftOffset = i.isEven ? -toothW : 0.0;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(cx + leftOffset, y, toothW, toothH),
          const Radius.circular(1.5),
        ),
        toothPaint,
      );
    }
    // Pull tab ring
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx, rect.top + h * 0.78),
          width: w * 0.22,
          height: h * 0.16,
        ),
        const Radius.circular(3.5),
      ),
      Paint()
        ..color = secondary.withValues(alpha: 0.92)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );
  }

  void _paintCodeCard(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary,
  ) {
    final card = _paintCard(canvas, size, primary, secondary, _codeCard);
    final rect = card.outerRect;
    final h = rect.height;

    final pad = h * 0.14;
    final inner = rect.deflate(pad);
    // Window dots
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(
        Offset(inner.left + i * 7.5 + 2.5, inner.top + 3),
        2.1,
        Paint()..color = primary.withValues(alpha: 0.55 + i * 0.15),
      );
    }
    // Indented syntax lines
    const specs = <(double indent, double width, bool accent)>[
      (0.0, 0.45, true),
      (0.12, 0.68, false),
      (0.22, 0.52, true),
      (0.12, 0.58, false),
      (0.0, 0.30, false),
    ];
    for (var i = 0; i < specs.length; i++) {
      final (indent, width, accent) = specs[i];
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            inner.left + inner.width * indent,
            inner.top + inner.height * (0.22 + i * 0.16),
            inner.width * width,
            inner.height * 0.085,
          ),
          const Radius.circular(2),
        ),
        Paint()
          ..color = accent
              ? primary.withValues(alpha: 0.85)
              : GlassFolderArtPalette.docMarkFor(isDark)
                    .withValues(alpha: isDark ? 0.30 : 0.22),
      );
    }
  }

  void _paintDrawingCard(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary,
  ) {
    final card = _paintCard(canvas, size, primary, secondary, _drawingCard);
    final rect = card.outerRect;
    final h = rect.height;
    final w = rect.width;

    // Overlapping translucent geometric shapes
    canvas.drawCircle(
      Offset(rect.center.dx - w * 0.14, rect.center.dy - h * 0.04),
      h * 0.24,
      Paint()..color = primary.withValues(alpha: 0.72),
    );
    final tri = Path()
      ..moveTo(rect.center.dx + w * 0.12, rect.center.dy - h * 0.26)
      ..lineTo(rect.center.dx + w * 0.30, rect.center.dy + h * 0.22)
      ..lineTo(rect.center.dx - w * 0.06, rect.center.dy + h * 0.22)
      ..close();
    canvas.drawPath(tri, Paint()..color = secondary.withValues(alpha: 0.75));
  }

  void _paintImageFrame(
    Canvas canvas,
    Size size,
    Color primary,
    Color secondary,
  ) {
    final card = _paintCard(canvas, size, primary, secondary, _imageCard);
    final rect = card.outerRect;
    final h = rect.height;

    final inner = rect.deflate(h * 0.13);
    // Sun disc
    canvas.drawCircle(
      Offset(inner.left + inner.width * 0.24, inner.top + inner.height * 0.28),
      inner.height * 0.15,
      Paint()..color = primary.withValues(alpha: 0.85),
    );
    // Twin mountain peaks
    final peaks = Path()
      ..moveTo(inner.left, inner.bottom)
      ..lineTo(inner.left + inner.width * 0.32, inner.top + inner.height * 0.42)
      ..lineTo(
        inner.left + inner.width * 0.56,
        inner.bottom - inner.height * 0.24,
      )
      ..lineTo(inner.left + inner.width * 0.76, inner.top + inner.height * 0.26)
      ..lineTo(inner.right, inner.bottom)
      ..close();
    canvas.drawPath(
      peaks,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            primary.withValues(alpha: 0.72),
            secondary.withValues(alpha: 0.55),
          ],
        ).createShader(inner),
    );
  }

  @override
  bool shouldRepaint(_GlassFileArtworkPainter old) =>
      old.isDark != isDark ||
      old.spec.kind != spec.kind ||
      old.spec.primary != spec.primary;
}

/// Card geometry: height is the smaller of [maxHeight] × size.height and
/// [maxWidth] × size.width, width is height × [aspect], and the corner radius
/// is [radiusFrac] of the short side but never below [minRadius].
class _CardSpec {
  const _CardSpec(
    this.maxHeight,
    this.maxWidth,
    this.aspect,
    this.minRadius,
    this.radiusFrac,
  );

  final double maxHeight;
  final double maxWidth;
  final double aspect;
  final double minRadius;
  final double radiusFrac;
}
