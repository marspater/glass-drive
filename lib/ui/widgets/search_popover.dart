import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import '../utils/formatters.dart';
import '../../core/platform/glass_environment.dart';

class _QuickFilterChipSpec {
  const _QuickFilterChipSpec({
    required this.label,
    required this.token,
    required this.icon,
  });

  final String label;
  final String token;
  final IconData icon;
}

const List<_QuickFilterChipSpec> _kQuickFilterChips = <_QuickFilterChipSpec>[
  // Quality & orientation
  _QuickFilterChipSpec(label: '4K', token: '4k', icon: Icons.hd_rounded),
  _QuickFilterChipSpec(
    label: '1080p',
    token: '1080p',
    icon: Icons.high_quality_rounded,
  ),
  _QuickFilterChipSpec(
    label: 'Portrait',
    token: 'portrait',
    icon: Icons.stay_current_portrait_rounded,
  ),
  _QuickFilterChipSpec(
    label: 'Landscape',
    token: 'landscape',
    icon: Icons.stay_current_landscape_rounded,
  ),
  // Duration & size
  _QuickFilterChipSpec(
    label: 'Short (<5m)',
    token: 'short',
    icon: Icons.timelapse_rounded,
  ),
  _QuickFilterChipSpec(
    label: '>10m',
    token: '>10m',
    icon: Icons.schedule_rounded,
  ),
  _QuickFilterChipSpec(
    label: '>500MB',
    token: 'size:>500mb',
    icon: Icons.storage_rounded,
  ),
  _QuickFilterChipSpec(
    label: '>1GB',
    token: 'size:>1gb',
    icon: Icons.sd_storage_rounded,
  ),
  // Organization & status
  _QuickFilterChipSpec(
    label: 'Favorites',
    token: 'fav',
    icon: Icons.favorite_rounded,
  ),
  _QuickFilterChipSpec(
    label: '5 Stars',
    token: '5star',
    icon: Icons.star_rounded,
  ),
  _QuickFilterChipSpec(
    label: 'Watched',
    token: 'watched',
    icon: Icons.history_rounded,
  ),
  _QuickFilterChipSpec(
    label: 'Unwatched',
    token: 'unwatched',
    icon: Icons.visibility_off_outlined,
  ),
  _QuickFilterChipSpec(
    label: 'Recent (7d)',
    token: '7d',
    icon: Icons.event_available_rounded,
  ),
  // File types & sharing
  _QuickFilterChipSpec(
    label: 'Videos',
    token: 'type:video',
    icon: Icons.movie_outlined,
  ),
  _QuickFilterChipSpec(
    label: 'Photos',
    token: 'type:image',
    icon: Icons.image_outlined,
  ),
  _QuickFilterChipSpec(
    label: 'Docs',
    token: 'type:doc',
    icon: Icons.description_outlined,
  ),
  _QuickFilterChipSpec(
    label: 'PDFs',
    token: 'type:pdf',
    icon: Icons.picture_as_pdf_outlined,
  ),
  _QuickFilterChipSpec(
    label: 'Shared',
    token: 'shared',
    icon: Icons.people_outline_rounded,
  ),
];

const Map<String, String> _kOppositeTokens = <String, String>{
  'watched': 'unwatched',
  'unwatched': 'watched',
};

/// Sleek Liquid Glass smart search popover (`GlassVariant.popover`) anchored
/// below the toolbar search pill when search is focused (`⌘F`).
///
/// Offers instant quick-filter operator chips, `This Folder` vs `All Drive`
/// toggle, recent search history with Clear, and live result count + `<20ms`
/// query timing pill.
class SearchPopover extends StatelessWidget {
  const SearchPopover({
    super.key,
    required this.controller,
    required this.hostBridge,
    required this.searchController,
    required this.onApplyQuery,
    required this.onClose,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final TextEditingController searchController;
  final ValueChanged<String> onApplyQuery;
  final VoidCallback onClose;

  /// Whitespace-separated tokens; a "quoted phrase" (or `tag:"a b"`) is one.
  static List<String> _tokens(String text) => <String>[
    for (final m in RegExp(r'(?:[^\s"]|"[^"]*"?)+').allMatches(text))
      m.group(0)!,
  ];

  bool _hasToken(String text, String token) =>
      _tokens(text.toLowerCase()).contains(token.toLowerCase());

  void _toggleToken(String token) {
    final parts = _tokens(searchController.text);
    final idx = parts.indexWhere((p) => p.toLowerCase() == token.toLowerCase());
    if (idx >= 0) {
      parts.removeAt(idx);
    } else {
      // The parser keeps only the last watched state: never show both on.
      final opposite = _kOppositeTokens[token.toLowerCase()];
      if (opposite != null) {
        parts.removeWhere((p) => p.toLowerCase() == opposite);
      }
      parts.add(token);
    }
    final next = parts.join(' ');
    onApplyQuery(next);
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final currentText = searchController.text;
    final hasQuery = controller.query.searchQuery.isNotEmpty;
    final total = controller.queryResult?.total ?? controller.videos.length;
    final elapsedMs = controller.queryElapsedMs;
    final recents = controller.recentSearches;
    final allDrive = controller.query.searchAllDrive;

    return ConstrainedBox(
      constraints: const BoxConstraints(
        maxWidth: GlassControl.searchPopoverMaxWidth,
        minWidth: GlassControl.searchPopoverMinWidth,
      ),
      child: GlassSurface(
        key: const Key('search_popover_surface'),
        hostBridge: hostBridge,
        variant: GlassVariant.popover,
        elevated: true,
        // Scrolls only when a short window caps its height.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(GlassSpace.mdPlus),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Scope toggle + live result timing pill.
              Row(
                children: <Widget>[
                  Flexible(
                    child: Wrap(
                      spacing: GlassSpace.sm,
                      runSpacing: GlassSpace.xsPlus,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        GlassSegmentedControl<bool>(
                          compact: true,
                          expand: false,
                          selected: allDrive,
                          onChanged: controller.setSearchAllDrive,
                          options: const <GlassSegmentOption<bool>>[
                            GlassSegmentOption<bool>(
                              key: Key('search_scope_this_folder'),
                              value: false,
                              label: 'This Folder',
                            ),
                            GlassSegmentOption<bool>(
                              key: Key('search_scope_all_drive'),
                              value: true,
                              label: 'All Drive',
                            ),
                          ],
                        ),
                        if (hasQuery)
                          Semantics(
                            liveRegion: true,
                            child: Container(
                              key: const Key('search_timing_pill'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: GlassSpace.sm,
                                vertical: GlassSpace.xs,
                              ),
                              decoration: BoxDecoration(
                                color: palette.accentSoft,
                                borderRadius: BorderRadius.circular(
                                  GlassRadii.pill,
                                ),
                                border: Border.all(
                                  color: palette.accentBorder.withValues(
                                    alpha: 0.45,
                                  ),
                                  width: GlassEnvironment.hairlineOf(context),
                                ),
                              ),
                              child: Text(
                                '${formatIntWithCommas(total)} ${total == 1 ? 'hit' : 'hits'} · ${elapsedMs}ms',
                                style: GlassText.captionStrong(
                                  color: palette.accentText,
                                  tabular: true,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: GlassSpace.xsPlus),
                  GlassPill(
                    icon: Icons.close_rounded,
                    chip: true,
                    borderless: true,
                    action: true,
                    tooltip: 'Close (Esc)',
                    semanticLabel: 'Close search options',
                    onTap: onClose,
                  ),
                ],
              ),
              const SizedBox(height: GlassSpace.md),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'QUICK FILTERS',
                        style: GlassText.overline(color: palette.textTertiary),
                      ),
                    ),
                  ),
                  if (currentText.trim().isNotEmpty)
                    GlassPill(
                      key: const Key('search_clear_filters_button'),
                      chip: true,
                      borderless: true,
                      action: true,
                      tint: palette.accentText,
                      label: 'Reset',
                      semanticLabel: 'Reset search filters',
                      onTap: () => onApplyQuery(''),
                    ),
                ],
              ),
              const SizedBox(height: GlassSpace.sm),
              Wrap(
                spacing: GlassSpace.xsPlus,
                runSpacing: GlassSpace.xsPlus,
                children: <Widget>[
                  for (final chip in _kQuickFilterChips)
                    GlassPill(
                      key: Key('search_chip_${chip.label}'),
                      chip: true,
                      action: true,
                      icon: chip.icon,
                      label: chip.label,
                      active: _hasToken(currentText, chip.token),
                      toggled: _hasToken(currentText, chip.token),
                      onTap: () => _toggleToken(chip.token),
                    ),
                ],
              ),
              if (recents.isNotEmpty) ...<Widget>[
                const SizedBox(height: GlassSpace.md),
                const GlassDivider(),
                const SizedBox(height: GlassSpace.smPlus),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          'RECENT SEARCHES',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GlassText.overline(
                            color: palette.textTertiary,
                          ),
                        ),
                      ),
                    ),
                    GlassPill(
                      key: const Key('search_clear_history_button'),
                      chip: true,
                      borderless: true,
                      action: true,
                      tint: palette.accentText,
                      label: 'Clear',
                      semanticLabel: 'Clear recent searches',
                      onTap: () => unawaited(controller.clearRecentSearches()),
                    ),
                  ],
                ),
                const SizedBox(height: GlassSpace.xsPlus),
                Wrap(
                  spacing: GlassSpace.xsPlus,
                  runSpacing: GlassSpace.xsPlus,
                  children: <Widget>[
                    for (final term in recents.take(6))
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: GlassControl.searchRecentChipMaxWidth,
                        ),
                        child: GlassPill(
                          chip: true,
                          action: true,
                          radius: GlassRadii.small,
                          icon: Icons.history_rounded,
                          label: term,
                          onTap: () => onApplyQuery(term),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: GlassSpace.smPlus),
              Text(
                'Tip: "exact phrase" · -exclude · in:folder · ext:mov · type:pdf · fav · year:2026',
                style: GlassText.caption(color: palette.textTertiary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
