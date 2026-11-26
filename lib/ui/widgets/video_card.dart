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
/// Features portrait-aware thumbnail framing, translucent duration & resolution
/// pills, hover depth with play overlay and quick actions, keyboard selection
/// ring, and a full macOS right-click context menu.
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

  Future<void> _showContextMenu(Offset globalPosition) async {
    widget.onSelect();
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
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
        icon: video.inMyDrive
            ? Icons.play_arrow_rounded
            : Icons.public_rounded,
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
    final is4k = resLabel == '4K';

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: () {
          widget.onSelect();
          widget.onPlay();
        },
        onSecondaryTapDown: (details) =>
            _showContextMenu(details.globalPosition),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, _hovered ? -2.0 : 0.0, 0),
          decoration: BoxDecoration(
            color: _hovered ? palette.cardHoverSurface : palette.cardSurface,
            borderRadius: BorderRadius.circular(GlassRadii.card),
            border: Border.all(
              color: widget.selected
                  ? palette.accent
                  : (_hovered ? palette.accentBorder : palette.hairlineBorder),
              width: widget.selected ? 1.8 : (_hovered ? 1.1 : 0.8),
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: widget.selected
                    ? palette.accent.withValues(alpha: 0.24)
                    : palette.cardShadow.withValues(
                        alpha: _hovered ? 0.50 : 0.20,
                      ),
                blurRadius: widget.selected || _hovered ? 20 : 8,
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
                        scale: _hovered ? 1.03 : 1.0,
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        child: ThumbnailImage(
                          thumbsDirPath: widget.thumbsDirPath,
                          videoId: video.id,
                          hasThumb: video.hasThumb,
                          isPortrait: video.isPortrait,
                          targetLogicalWidth: widget.targetCardWidth,
                        ),
                      ),
                      // Subtle hover play veil & center play disc.
                      IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: showOverlays ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 140),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.22),
                            ),
                            child: Center(
                              child: Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: palette.accent.withValues(alpha: 0.90),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.35),
                                    width: 1,
                                  ),
                                  boxShadow: <BoxShadow>[
                                    BoxShadow(
                                      color:
                                          Colors.black.withValues(alpha: 0.45),
                                      blurRadius: 16,
                                    ),
                                  ],
                                ),
                                child: Icon(
                                  video.inMyDrive
                                      ? Icons.play_arrow_rounded
                                      : Icons.public_rounded,
                                  size: video.inMyDrive ? 24 : 18,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Top-left resolution & portrait pill.
                      if (resLabel.isNotEmpty)
                        Positioned(
                          top: 7,
                          left: 7,
                          child: _TranslucentOverlayPill(
                            text: video.isPortrait ? '$resLabel ▯' : resLabel,
                            highlightColor: is4k
                                ? const Color(0xFFFFD60A)
                                : null,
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
                          duration: const Duration(milliseconds: 140),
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
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: <Widget>[
                                Text(
                                  video.formattedSize,
                                  style: DriveGlassTheme.tabularStyle.copyWith(
                                    fontSize: 11,
                                    color: palette.textSecondary,
                                  ),
                                ),
                                if (formattedDate.isNotEmpty)
                                  Flexible(
                                    child: Text(
                                      formattedDate,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: palette.textTertiary,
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
    );
  }
}

class _TranslucentOverlayPill extends StatelessWidget {
  const _TranslucentOverlayPill({
    required this.text,
    this.icon,
    this.tabular = false,
    this.highlightColor,
  });

  final String text;
  final IconData? icon;
  final bool tabular;
  final Color? highlightColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(GlassRadii.badge),
        border: Border.all(
          color: (highlightColor ?? Colors.white).withValues(alpha: 0.24),
          width: 0.6,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 10, color: highlightColor ?? Colors.white),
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
              color: highlightColor ?? Colors.white,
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

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: _hovered
                  ? widget.accentColor
                  : Colors.black.withValues(alpha: 0.74),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: Colors.white.withValues(alpha: _hovered ? 0.45 : 0.22),
                width: 0.75,
              ),
            ),
            child: Icon(widget.icon, size: 13.5, color: Colors.white),
          ),
        ),
      ),
    );
  }
}
