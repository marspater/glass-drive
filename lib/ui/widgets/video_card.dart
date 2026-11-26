import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../theme/drive_glass_theme.dart';
import '../utils/formatters.dart';
import 'thumbnail_image.dart';

enum _VideoContextAction {
  play,
  download,
  quickLook,
  revealInFinder,
  copyPath,
  openInDriveWeb,
}

/// Pure GPU-accelerated Flutter (Impeller) video grid card.
///
/// Features physics-driven hover/press choreography (`1.022` hover / `0.985`
/// press + `-2px` lift), luminous frosted glass play pill, bottom contrast
/// vignette, tiered tabular resolution badges, subtle watched indicator dot,
/// concentric macOS accent keyboard focus ring, and full right-click menu.
class VideoGridCard extends StatefulWidget {
  const VideoGridCard({
    super.key,
    required this.video,
    required this.thumbsDirPath,
    required this.targetCardWidth,
    required this.selected,
    required this.showFolderPath,
    required this.onPlay,
    required this.onDownload,
    required this.onQuickLook,
    required this.onRevealInFinder,
    required this.onCopyPath,
    required this.onOpenInDriveWeb,
    required this.onSelect,
  });

  final DriveVideo video;
  final String thumbsDirPath;
  final double targetCardWidth;
  final bool selected;
  final bool showFolderPath;
  final VoidCallback onPlay;
  final VoidCallback onDownload;
  final VoidCallback onQuickLook;
  final VoidCallback onRevealInFinder;
  final VoidCallback onCopyPath;
  final VoidCallback onOpenInDriveWeb;
  final VoidCallback onSelect;

  @override
  State<VideoGridCard> createState() => _VideoGridCardState();
}

class _VideoGridCardState extends State<VideoGridCard> {
  bool _hovered = false;
  bool _pressed = false;

  Future<void> _showContextMenu(Offset globalPosition) async {
    widget.onSelect();
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;

    final palette = DriveGlassPalette.of(context);
    final video = widget.video;
    final position = RelativeRect.fromRect(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
      Offset.zero & overlay.size,
    );

    final items = <PopupMenuEntry<_VideoContextAction>>[
      _menuItem(
        value: _VideoContextAction.play,
        icon: video.inMyDrive ? Icons.play_arrow_rounded : Icons.public_rounded,
        label: video.inMyDrive ? 'Play in IINA' : 'Open in Google Drive Web',
        trailing: '↵',
        palette: palette,
      ),
      if (video.inMyDrive)
        _menuItem(
          value: _VideoContextAction.download,
          icon: Icons.download_for_offline_outlined,
          label: 'Fast Download to ~/Downloads',
          palette: palette,
        ),
      _menuItem(
        value: _VideoContextAction.quickLook,
        icon: Icons.visibility_outlined,
        label: 'Quick Look',
        trailing: 'Space',
        palette: palette,
      ),
      const PopupMenuDivider(height: 8),
      if (video.inMyDrive)
        _menuItem(
          value: _VideoContextAction.revealInFinder,
          icon: Icons.folder_open_rounded,
          label: 'Reveal in Finder',
          palette: palette,
        ),
      _menuItem(
        value: _VideoContextAction.copyPath,
        icon: Icons.content_copy_rounded,
        label: 'Copy Path',
        palette: palette,
      ),
      _menuItem(
        value: _VideoContextAction.openInDriveWeb,
        icon: Icons.open_in_new_rounded,
        label: 'Open in Google Drive Web',
        palette: palette,
      ),
    ];

    final action = await showMenu<_VideoContextAction>(
      context: context,
      position: position,
      items: items,
    );
    if (!mounted || action == null) return;

    switch (action) {
      case _VideoContextAction.play:
        widget.onPlay();
      case _VideoContextAction.download:
        widget.onDownload();
      case _VideoContextAction.quickLook:
        widget.onQuickLook();
      case _VideoContextAction.revealInFinder:
        widget.onRevealInFinder();
      case _VideoContextAction.copyPath:
        widget.onCopyPath();
      case _VideoContextAction.openInDriveWeb:
        widget.onOpenInDriveWeb();
    }
  }

  PopupMenuItem<_VideoContextAction> _menuItem({
    required _VideoContextAction value,
    required IconData icon,
    required String label,
    required DriveGlassPalette palette,
    String? trailing,
  }) {
    return PopupMenuItem<_VideoContextAction>(
      value: value,
      height: 32,
      child: Row(
        children: <Widget>[
          Icon(icon, size: 14, color: palette.textSecondary),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 12.5, color: palette.textPrimary),
            ),
          ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: 12),
            Text(
              trailing,
              style: TextStyle(fontSize: 11, color: palette.textTertiary),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final video = widget.video;
    final showOverlays = _hovered || widget.selected;
    final resLabel = video.resolutionLabel;
    final duration = video.formattedDuration;
    final formattedDate = formatIsoDate(video.modifiedTime);
    final watched = video.lastOpened > 0;

    final scale = _pressed ? 0.985 : (_hovered ? 1.022 : 1.0);
    final liftY = _pressed ? 0.0 : (_hovered ? -2.0 : 0.0);
    final metadataLine = formattedDate.isNotEmpty
        ? '${video.formattedSize} · $formattedDate'
        : video.formattedSize;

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
        onTap: () {
          widget.onSelect();
          widget.onPlay();
        },
        onSecondaryTapDown: (details) =>
            _showContextMenu(details.globalPosition),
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
                color: widget.selected
                    ? palette.accent
                    : (_hovered
                        ? (palette.isDark
                            ? Colors.white.withValues(alpha: 0.24)
                            : palette.accentBorder)
                        : palette.hairlineBorder),
                width: widget.selected ? 2.0 : (_hovered ? 1.05 : 0.8),
              ),
              boxShadow: <BoxShadow>[
                if (widget.selected)
                  BoxShadow(
                    color: palette.accent.withValues(alpha: 0.32),
                    blurRadius: 16,
                    spreadRadius: 1.0,
                  ),
                BoxShadow(
                  color: palette.cardShadow.withValues(
                    alpha: _hovered ? 0.56 : 0.22,
                  ),
                  blurRadius: _hovered ? 22 : 10,
                  offset: Offset(0, _hovered ? 10 : 3),
                ),
                if (_hovered)
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: palette.isDark ? 0.30 : 0.06,
                    ),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(GlassRadii.card - 1.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        AnimatedScale(
                          scale: _hovered ? 1.035 : 1.0,
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          child: ThumbnailImage(
                            thumbsDirPath: widget.thumbsDirPath,
                            videoId: video.id,
                            hasThumb: video.hasThumb,
                            isPortrait: video.isPortrait,
                            targetLogicalWidth: widget.targetCardWidth,
                          ),
                        ),
                        // Gentle bottom vignette for duration & Web Only readability.
                        IgnorePointer(
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: FractionallySizedBox(
                              heightFactor: 0.45,
                              widthFactor: 1.0,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: <Color>[
                                      Colors.transparent,
                                      Colors.black.withValues(alpha: 0.56),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        // Top specular hairline highlight on card hover.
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
                        // Luminous frosted glass circular play pill on hover/select.
                        IgnorePointer(
                          child: AnimatedOpacity(
                            opacity: showOverlays ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 160),
                            curve: Curves.easeOut,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.16),
                              ),
                              child: Center(
                                child: AnimatedScale(
                                  scale: showOverlays ? 1.0 : 0.84,
                                  duration: const Duration(milliseconds: 180),
                                  curve: Curves.easeOutBack,
                                  child: _FrostedPlayPill(
                                    inMyDrive: video.inMyDrive,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        // Top-left tiered resolution & portrait badge.
                        if (resLabel.isNotEmpty)
                          Positioned(
                            top: 7,
                            left: 7,
                            child: _ResolutionBadge(
                              label: video.isPortrait
                                  ? '$resLabel ▯'
                                  : resLabel,
                              rawResolution: resLabel,
                            ),
                          ),
                        // Bottom-left Web Only pill for shared videos.
                        if (!video.inMyDrive)
                          const Positioned(
                            bottom: 7,
                            left: 7,
                            child: _TranslucentOverlayPill(
                              text: 'Web Only',
                              icon: Icons.public_rounded,
                            ),
                          ),
                        // Bottom-right duration pill.
                        if (duration.isNotEmpty)
                          Positioned(
                            bottom: 7,
                            right: 7,
                            child: _TranslucentOverlayPill(
                              text: duration,
                              tabular: true,
                            ),
                          ),
                        // Top-right hover quick actions.
                        Positioned(
                          top: 7,
                          right: 7,
                          child: AnimatedOpacity(
                            opacity: showOverlays ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 150),
                            child: IgnorePointer(
                              ignoring: !showOverlays,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  if (video.inMyDrive)
                                    _CardQuickActionButton(
                                      key: Key('video_download_${video.id}'),
                                      tooltip:
                                          'Fast multi-stream download to ~/Downloads',
                                      icon: Icons.download_rounded,
                                      accentColor: palette.accent,
                                      onTap: widget.onDownload,
                                    ),
                                  const SizedBox(width: 5),
                                  _CardQuickActionButton(
                                    key: Key('video_quicklook_${video.id}'),
                                    tooltip: 'Quick Look (Space)',
                                    icon: Icons.visibility_outlined,
                                    accentColor: palette.accent,
                                    onTap: widget.onQuickLook,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          Tooltip(
                            message: video.name,
                            waitDuration: const Duration(milliseconds: 700),
                            child: Text(
                              video.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                height: 1.28,
                                letterSpacing: -0.1,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  if (watched) ...<Widget>[
                                    Tooltip(
                                      message: 'Recently watched',
                                      child: Container(
                                        key: Key('video_watched_dot_${video.id}'),
                                        width: 6,
                                        height: 6,
                                        margin: const EdgeInsets.only(right: 6),
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: palette.accent,
                                          boxShadow: <BoxShadow>[
                                            BoxShadow(
                                              color: palette.accent
                                                  .withValues(alpha: 0.5),
                                              blurRadius: 4,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                  Expanded(
                                    child: Text(
                                      metadataLine,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: DriveGlassTheme.tabularStyle
                                          .copyWith(
                                        fontSize: 11,
                                        color: palette.textSecondary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (widget.showFolderPath &&
                                  video.relPath.isNotEmpty) ...<Widget>[
                                const SizedBox(height: 2),
                                Text(
                                  parentFolderLabel(video.relPath),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: palette.textTertiary,
                                  ),
                                ),
                              ],
                            ],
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

/// Luminous frosted glass circular play pill (replaces flat solid blue circle).
class _FrostedPlayPill extends StatelessWidget {
  const _FrostedPlayPill({required this.inMyDrive});

  final bool inMyDrive;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Colors.white.withValues(alpha: 0.34),
            Colors.white.withValues(alpha: 0.14),
            Colors.black.withValues(alpha: 0.32),
          ],
          stops: const <double>[0.0, 0.45, 1.0],
        ),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.56),
          width: 1.15,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.44),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
          BoxShadow(
            color: Colors.white.withValues(alpha: 0.18),
            blurRadius: 4,
            spreadRadius: -1,
          ),
        ],
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: 0.28),
        ),
        child: Center(
          child: Icon(
            inMyDrive ? Icons.play_arrow_rounded : Icons.public_rounded,
            size: inMyDrive ? 25 : 19,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}

/// Tiered resolution badge:
/// - `4K`: luminous warm amber-gold glass pill
/// - `1440p` / `1080p`: crisp high-clarity frosted pill
/// - `720p` / lower: understated muted translucent pill
class _ResolutionBadge extends StatelessWidget {
  const _ResolutionBadge({
    required this.label,
    required this.rawResolution,
  });

  final String label;
  final String rawResolution;

  @override
  Widget build(BuildContext context) {
    final is4k = rawResolution == '4K';
    final isHd = rawResolution == '1440p' || rawResolution == '1080p';

    final Color bgColor;
    final Color borderColor;
    final Color textColor;

    if (is4k) {
      bgColor = const Color(0xFF2B2108).withValues(alpha: 0.80);
      borderColor = const Color(0xFFFFD60A).withValues(alpha: 0.58);
      textColor = const Color(0xFFFFE04A);
    } else if (isHd) {
      bgColor = Colors.black.withValues(alpha: 0.68);
      borderColor = Colors.white.withValues(alpha: 0.30);
      textColor = Colors.white;
    } else {
      bgColor = Colors.black.withValues(alpha: 0.54);
      borderColor = Colors.white.withValues(alpha: 0.14);
      textColor = Colors.white.withValues(alpha: 0.78);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(GlassRadii.badge),
        border: Border.all(color: borderColor, width: is4k ? 0.8 : 0.6),
      ),
      child: Text(
        label,
        style: DriveGlassTheme.tabularStyle.copyWith(
          fontSize: 10,
          fontWeight: is4k ? FontWeight.w700 : FontWeight.w600,
          letterSpacing: 0.25,
          color: textColor,
        ),
      ),
    );
  }
}

class _TranslucentOverlayPill extends StatelessWidget {
  const _TranslucentOverlayPill({
    required this.text,
    this.icon,
    this.tabular = false,
  });

  final String text;
  final IconData? icon;
  final bool tabular;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.74),
        borderRadius: BorderRadius.circular(GlassRadii.badge),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.20),
          width: 0.6,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 10.5, color: Colors.white),
            const SizedBox(width: 3.5),
          ],
          Text(
            text,
            style: (tabular
                    ? DriveGlassTheme.tabularStyle
                    : const TextStyle())
                .copyWith(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.15,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _CardQuickActionButton extends StatefulWidget {
  const _CardQuickActionButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.accentColor,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color accentColor;
  final VoidCallback onTap;

  @override
  State<_CardQuickActionButton> createState() => _CardQuickActionButtonState();
}

class _CardQuickActionButtonState extends State<_CardQuickActionButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _pressed ? 0.90 : 1.0,
            duration: const Duration(milliseconds: 100),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: _hovered
                    ? widget.accentColor
                    : Colors.black.withValues(alpha: 0.68),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Colors.white.withValues(alpha: _hovered ? 0.55 : 0.26),
                  width: 0.75,
                ),
              ),
              child: Icon(widget.icon, size: 14, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}
