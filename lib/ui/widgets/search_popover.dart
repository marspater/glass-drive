import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import '../utils/formatters.dart';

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
    label: 'Watched',
    token: 'watched',
    icon: Icons.history_rounded,
  ),
];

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

  bool _hasToken(String text, String token) {
    final normalized = text.trim().toLowerCase().split(RegExp(r'\s+'));
    return normalized.contains(token.toLowerCase());
  }

  void _toggleToken(String token) {
    final parts = searchController.text
        .trim()
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toList();
    final idx = parts.indexWhere((p) => p.toLowerCase() == token.toLowerCase());
    if (idx >= 0) {
      parts.removeAt(idx);
    } else {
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
      constraints: const BoxConstraints(maxWidth: 480, minWidth: 320),
      child: GlassSurface(
        key: const Key('search_popover_surface'),
        hostBridge: hostBridge,
        variant: GlassVariant.popover,
        elevated: true,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Scope toggle + live result timing pill.
              Row(
                children: <Widget>[
                  Flexible(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        _SearchScopeSegmented(
                          allDrive: allDrive,
                          palette: palette,
                          onChanged: controller.setSearchAllDrive,
                        ),
                        if (hasQuery)
                          Container(
                            key: const Key('search_timing_pill'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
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
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              '${formatIntWithCommas(total)} ${total == 1 ? 'hit' : 'hits'} · ${elapsedMs}ms',
                              style: DriveGlassTheme.tabularStyle.copyWith(
                                fontSize: GlassType.caption,
                                fontWeight: FontWeight.w600,
                                color: palette.accent,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: 'Close (Esc)',
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: onClose,
                        child: Icon(
                          Icons.close_rounded,
                          size: 15,
                          color: palette.textTertiary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'QUICK FILTERS',
                style: TextStyle(
                  fontSize: GlassType.micro,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.7,
                  color: palette.textTertiary,
                ),
              ),
              const SizedBox(height: 7),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  for (final chip in _kQuickFilterChips)
                    GlassPill(
                      key: Key('search_chip_${chip.label}'),
                      chip: true,
                      icon: chip.icon,
                      label: chip.label,
                      active: _hasToken(currentText, chip.token),
                      onTap: () => _toggleToken(chip.token),
                    ),
                ],
              ),
              if (recents.isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Divider(
                  height: 1,
                  thickness: 0.7,
                  color: palette.hairlineBorder,
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Text(
                      'RECENT SEARCHES',
                      style: TextStyle(
                        fontSize: GlassType.micro,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.7,
                        color: palette.textTertiary,
                      ),
                    ),
                    const Spacer(),
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        key: const Key('search_clear_history_button'),
                        onTap: () =>
                            unawaited(controller.clearRecentSearches()),
                        child: Text(
                          'Clear',
                          style: TextStyle(
                            fontSize: GlassType.caption,
                            fontWeight: FontWeight.w500,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final term in recents.take(6))
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 200),
                        child: GlassPill(
                          chip: true,
                          radius: GlassRadii.small,
                          icon: Icons.history_rounded,
                          label: term,
                          onTap: () => onApplyQuery(term),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              Text(
                'Tip: "exact phrase" · -exclude · in:folder · ext:mov · year:2026',
                style: TextStyle(
                  fontSize: GlassType.caption,
                  color: palette.textTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchScopeSegmented extends StatelessWidget {
  const _SearchScopeSegmented({
    required this.allDrive,
    required this.palette,
    required this.onChanged,
  });

  final bool allDrive;
  final DriveGlassPalette palette;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: palette.controlSurface,
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(color: palette.hairlineBorder, width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          GlassPill(
            key: const Key('search_scope_this_folder'),
            chip: true,
            borderless: true,
            label: 'This Folder',
            prominent: !allDrive,
            onTap: () => onChanged(false),
          ),
          GlassPill(
            key: const Key('search_scope_all_drive'),
            chip: true,
            borderless: true,
            label: 'All Drive',
            prominent: allDrive,
            onTap: () => onChanged(true),
          ),
        ],
      ),
    );
  }
}
