import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'thumbnail_image.dart';

/// Pure GPU-accelerated Flutter subfolder mosaic card (2x2 thumbnail preview).
///
/// Elevated with subtle hover micro-zoom, frosted video count pill, crisp
/// concentric borders, and specular top rim — never mounts an AppKitView.
class SubfolderMosaicCard extends StatefulWidget {
  const SubfolderMosaicCard({
    super.key,
    required this.folder,
    required this.thumbsDirPath,
    required this.targetCardWidth,
    required this.onTap,
  });

  final SubfolderCard folder;
  final String thumbsDirPath;
  final double targetCardWidth;
  final VoidCallback onTap;

  @override
  State<SubfolderMosaicCard> createState() => _SubfolderMosaicCardState();
}

class _SubfolderMosaicCardState extends State<SubfolderMosaicCard> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final previews = widget.folder.previewVideoIds;
    final scale = _pressed ? 0.985 : (_hovered ? 1.018 : 1.0);
    final liftY = _pressed ? 0.0 : (_hovered ? -2.0 : 0.0);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: scale,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            transform: Matrix4.translationValues(0, liftY, 0),
            decoration: BoxDecoration(
              color: _hovered ? palette.cardHoverSurface : palette.cardSurface,
              borderRadius: BorderRadius.circular(GlassRadii.card),
              border: Border.all(
                color: _hovered
                    ? (palette.isDark
                        ? Colors.white.withValues(alpha: 0.24)
                        : palette.accentBorder)
                    : palette.hairlineBorder,
                width: _hovered ? 1.05 : 0.8,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: palette.cardShadow.withValues(
                    alpha: _hovered ? 0.50 : 0.20,
                  ),
                  blurRadius: _hovered ? 20 : 9,
                  offset: Offset(0, _hovered ? 9 : 3),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(GlassRadii.card - 0.8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        AnimatedScale(
                          scale: _hovered ? 1.04 : 1.0,
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          child: _FolderMosaicGrid(
                            previews: previews,
                            thumbsDirPath: widget.thumbsDirPath,
                            tileWidth: previews.length <= 1
                                ? widget.targetCardWidth
                                : widget.targetCardWidth / 2,
                            palette: palette,
                          ),
                        ),
                        // Frosted video count pill overlaid bottom-right.
                        Positioned(
                          right: 7,
                          bottom: 7,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.68),
                              borderRadius: BorderRadius.circular(GlassRadii.pill),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.24),
                                width: 0.65,
                              ),
                            ),
                            child: Text(
                              '${formatIntWithCommas(widget.folder.videoCount)} ${widget.folder.videoCount == 1 ? 'video' : 'videos'}',
                              style: DriveGlassTheme.tabularStyle.copyWith(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                        if (_hovered)
                          IgnorePointer(
                            child: Align(
                              alignment: Alignment.topCenter,
                              child: Container(
                                height: 1,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: <Color>[
                                      Colors.white.withValues(alpha: 0.04),
                                      Colors.white.withValues(alpha: 0.34),
                                      Colors.white.withValues(alpha: 0.04),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 8,
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.folder_rounded,
                            size: 15,
                            color: _hovered
                                ? palette.accent
                                : palette.textSecondary,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Tooltip(
                              message: widget.folder.name,
                              waitDuration: const Duration(milliseconds: 600),
                              child: Text(
                                widget.folder.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: -0.1,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 15,
                            color: _hovered
                                ? palette.accent
                                : palette.textTertiary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FolderMosaicGrid extends StatelessWidget {
  const _FolderMosaicGrid({
    required this.previews,
    required this.thumbsDirPath,
    required this.tileWidth,
    required this.palette,
  });

  final List<String> previews;
  final String thumbsDirPath;
  final double tileWidth;
  final DriveGlassPalette palette;

  @override
  Widget build(BuildContext context) {
    final gutterColor = palette.isDark
        ? const Color(0xFF0A0C10)
        : const Color(0xFFDDE2EC);

    if (previews.isEmpty) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: palette.isDark
                ? const <Color>[Color(0xFF191D27), Color(0xFF10131A)]
                : const <Color>[Color(0xFFE9EDF5), Color(0xFFDADFEB)],
          ),
        ),
        child: Center(
          child: Icon(
            Icons.folder_rounded,
            size: 28,
            color: palette.textTertiary.withValues(alpha: 0.65),
          ),
        ),
      );
    }

    if (previews.length == 1) {
      return ThumbnailImage(
        thumbsDirPath: thumbsDirPath,
        videoId: previews[0],
        hasThumb: true,
        targetLogicalWidth: tileWidth,
      );
    }

    Widget buildSlot(int index) {
      if (index < previews.length) {
        return ThumbnailImage(
          thumbsDirPath: thumbsDirPath,
          videoId: previews[index],
          hasThumb: true,
          targetLogicalWidth: tileWidth,
          compact: true,
        );
      }
      return ColoredBox(
        color: palette.isDark
            ? const Color(0xFF12151D)
            : const Color(0xFFE5E9F1),
      );
    }

    if (previews.length == 2) {
      return ColoredBox(
        color: gutterColor,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: buildSlot(0)),
            const SizedBox(width: 1.5),
            Expanded(child: buildSlot(1)),
          ],
        ),
      );
    }

    return ColoredBox(
      color: gutterColor,
      child: Column(
        children: <Widget>[
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: buildSlot(0)),
                const SizedBox(width: 1.5),
                Expanded(child: buildSlot(1)),
              ],
            ),
          ),
          const SizedBox(height: 1.5),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: buildSlot(2)),
                const SizedBox(width: 1.5),
                Expanded(child: buildSlot(3)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
