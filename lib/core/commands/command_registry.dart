import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../ui/state/gallery_controller.dart';
import '../../ui/utils/formatters.dart';
import '../models/drive_models.dart';

/// Top-level command category matching macOS menu bar structure and Phase 6
/// Command Palette grouping.
enum CommandCategory {
  app('Glass Drive'),
  file('File'),
  edit('Edit'),
  view('View'),
  go('Go'),
  library('Library'),
  window('Window');

  const CommandCategory(this.label);
  final String label;
}

/// Single declarative command definition shared by the macOS [PlatformMenuBar],
/// keyboard [CallbackShortcuts], and the upcoming Phase 6 Command Palette.
class AppCommand {
  const AppCommand({
    required this.id,
    required this.label,
    required this.category,
    this.subtitle,
    this.keywords = const <String>[],
    this.shortcut,
    this.shortcutLabel,
    this.enabled = true,
    this.checked = false,
    this.registerInShortcuts = true,
    this.includeShortcutInMenuBar = true,
    this.execute,
  });

  final String id;
  final String label;
  final CommandCategory category;
  final String? subtitle;
  final List<String> keywords;
  final SingleActivator? shortcut;
  final String? shortcutLabel;
  final bool enabled;
  final bool checked;

  /// Whether [CommandRegistry.getShortcutBindings] registers [shortcut] in
  /// `CallbackShortcuts`. Bare-key commands such as `Space` are handled in the
  /// workspace key handler so they never hijack text input.
  final bool registerInShortcuts;

  /// Whether [shortcut] is attached to the native [PlatformMenuItem].
  final bool includeShortcutInMenuBar;

  final VoidCallback? execute;

  /// Case-insensitive substring matcher for Phase 6 Command Palette search.
  bool matchesQuery(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (label.toLowerCase().contains(q)) return true;
    if (category.label.toLowerCase().contains(q)) return true;
    if (subtitle != null && subtitle!.toLowerCase().contains(q)) return true;
    for (final keyword in keywords) {
      if (keyword.toLowerCase().contains(q)) return true;
    }
    return false;
  }
}

/// Immutable snapshot of only the controller state that affects menu labels,
/// enabled states, checkmarks, or navigation affordances.
///
/// Download progress ticks, sync progress messages, and toast changes do NOT
/// alter [CommandMenuState], so [CommandRegistry] reuses the cached menu tree
/// without re-serializing `PlatformMenuBar` across the platform channel.
@immutable
class CommandMenuState {
  const CommandMenuState({
    required this.selectedVideoId,
    required this.selectedCount,
    required this.selectedInMyDrive,
    required this.selectedIsVideo,
    required this.hasVideos,
    required this.allSelected,
    required this.scope,
    required this.recursive,
    required this.sort,
    required this.themeMode,
    required this.canGoBack,
    required this.canGoForward,
    required this.canGoToEnclosingFolder,
    required this.isSyncRunning,
    required this.settingsOpen,
    required this.inspectorOpen,
  });

  factory CommandMenuState.fromController(GalleryController controller) {
    final selected = controller.selectedVideo;
    final videos = controller.videos;
    final selectedCount = controller.selectedIds.length;
    final allSelected =
        videos.isNotEmpty && controller.selectedFiles.length >= videos.length;
    final selectedInMyDrive =
        controller.selectedFiles.any((f) => f.inMyDrive) ||
        (selected?.inMyDrive ?? false);
    return CommandMenuState(
      selectedVideoId: selected?.id,
      selectedCount: selectedCount,
      selectedInMyDrive: selectedInMyDrive,
      selectedIsVideo: selected?.isVideo ?? false,
      hasVideos: videos.isNotEmpty,
      allSelected: allSelected,
      scope: controller.query.scope,
      recursive: controller.query.recursive,
      sort: controller.query.sort,
      themeMode: controller.themeMode,
      canGoBack: controller.canGoBack,
      canGoForward: controller.canGoForward,
      canGoToEnclosingFolder: controller.canGoToEnclosingFolder,
      isSyncRunning: controller.syncStatus.running,
      settingsOpen: controller.settingsOpen,
      inspectorOpen: controller.detailsOpen,
    );
  }

  final String? selectedVideoId;
  final int selectedCount;
  final bool selectedInMyDrive;
  final bool selectedIsVideo;
  final bool hasVideos;
  final bool allSelected;
  final LibraryScope scope;
  final bool recursive;
  final VideoSort sort;
  final ThemeMode themeMode;
  final bool canGoBack;
  final bool canGoForward;
  final bool canGoToEnclosingFolder;
  final bool isSyncRunning;
  final bool settingsOpen;
  final bool inspectorOpen;

  bool get hasSelection => selectedVideoId != null || selectedCount > 0;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CommandMenuState &&
        other.selectedVideoId == selectedVideoId &&
        other.selectedCount == selectedCount &&
        other.selectedInMyDrive == selectedInMyDrive &&
        other.selectedIsVideo == selectedIsVideo &&
        other.hasVideos == hasVideos &&
        other.allSelected == allSelected &&
        other.scope == scope &&
        other.recursive == recursive &&
        other.sort == sort &&
        other.themeMode == themeMode &&
        other.canGoBack == canGoBack &&
        other.canGoForward == canGoForward &&
        other.canGoToEnclosingFolder == canGoToEnclosingFolder &&
        other.isSyncRunning == isSyncRunning &&
        other.settingsOpen == settingsOpen &&
        other.inspectorOpen == inspectorOpen;
  }

  @override
  int get hashCode => Object.hash(
    selectedVideoId,
    selectedCount,
    selectedInMyDrive,
    selectedIsVideo,
    hasVideos,
    allSelected,
    scope,
    recursive,
    sort,
    themeMode,
    canGoBack,
    canGoForward,
    canGoToEnclosingFolder,
    isSyncRunning,
    settingsOpen,
    inspectorOpen,
  );
}

const List<LogicalKeyboardKey> _scopeDigitKeys = <LogicalKeyboardKey>[
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6,
  LogicalKeyboardKey.digit7,
];

/// Single source of truth for Glass Drive commands, native macOS menu bar
/// generation, keyboard shortcuts, and Phase 6 Command Palette lookup.
class CommandRegistry {
  CommandRegistry({
    required this.controller,
    required this.onFocusSearch,
    required this.isEditingText,
    this.onToggleTasks,
  });

  final GalleryController controller;
  final VoidCallback onFocusSearch;
  final bool Function() isEditingText;
  final VoidCallback? onToggleTasks;

  CommandMenuState? _cachedState;
  List<AppCommand> _cachedCommands = const <AppCommand>[];
  List<PlatformMenu> _cachedMenus = const <PlatformMenu>[];
  Map<ShortcutActivator, VoidCallback> _cachedShortcuts =
      const <ShortcutActivator, VoidCallback>{};
  int _menuBuildCount = 0;

  /// Number of times the menu tree has been rebuilt due to [CommandMenuState]
  /// changes. Exposed for performance regression tests.
  int get menuBuildCount => _menuBuildCount;

  /// Returns the current flat command registry (cached by [CommandMenuState]).
  List<AppCommand> getCommands() {
    _ensureFresh();
    return _cachedCommands;
  }

  /// Searches registered commands for Phase 6 Command Palette integration.
  List<AppCommand> searchCommands(String query) {
    return getCommands()
        .where((cmd) => cmd.matchesQuery(query))
        .toList(growable: false);
  }

  /// Returns the cached macOS [PlatformMenuBar] structure (`Glass Drive`,
  /// `File`, `Edit`, `View`, `Go`, `Library`, `Window`).
  List<PlatformMenu> getPlatformMenus() {
    _ensureFresh();
    return _cachedMenus;
  }

  /// Returns cached keyboard shortcut bindings for [CallbackShortcuts].
  Map<ShortcutActivator, VoidCallback> getShortcutBindings() {
    _ensureFresh();
    return _cachedShortcuts;
  }

  void _ensureFresh() {
    final nextState = CommandMenuState.fromController(controller);
    if (_cachedState == nextState && _cachedMenus.isNotEmpty) {
      return;
    }
    _cachedState = nextState;
    _menuBuildCount++;
    _cachedCommands = _buildCommands(nextState);
    _cachedMenus = _buildPlatformMenus(nextState);
    _cachedShortcuts = _buildShortcutBindings(_cachedCommands);
  }

  void _openSelected() {
    final selected = controller.selectedVideo;
    if (selected != null) {
      unawaited(controller.openFile(selected));
    }
  }

  void _quickLookSelected() {
    if (controller.selectedIndices.isNotEmpty ||
        controller.selectedVideo != null) {
      unawaited(controller.quickLookSelection());
    }
  }

  void _getInfoSelected() {
    final selected = controller.selectedVideo;
    if (selected != null) {
      controller.openInspector(selected);
    } else if (!controller.selection.isEmpty) {
      controller.showDetails();
    }
  }

  void _downloadSelected() {
    final selected = controller.selectedVideo;
    if (selected != null && selected.inMyDrive) {
      unawaited(controller.startDownload(selected));
    }
  }

  void _revealSelectedInFinder() {
    final selected = controller.selectedVideo;
    if (selected != null && selected.inMyDrive) {
      unawaited(controller.revealVideoInFinder(selected));
    }
  }

  void _openSelectedInDriveWeb() {
    final selected = controller.selectedVideo;
    if (selected != null) {
      unawaited(controller.openInDriveWeb(selected));
    }
  }

  void _copySelectedFiles() {
    if (isEditingText()) return;
    if (controller.selectedIndices.isNotEmpty ||
        controller.selectedVideo != null) {
      unawaited(controller.copySelectedFilesToPasteboard());
    }
  }

  void _copySelectedPath() {
    final selected = controller.selectedVideo;
    if (selected != null) {
      unawaited(controller.copyVideoPath(selected));
    }
  }

  void _pasteFiles() {
    if (isEditingText()) return;
    unawaited(controller.pasteFilesFromPasteboard());
  }

  void _toggleSelectAll() {
    if (isEditingText()) return;
    final videos = controller.videos;
    if (videos.isEmpty) return;
    if (controller.selectedIndices.length >= videos.length) {
      controller.clearSelection();
    } else {
      controller.selectAll();
    }
  }

  void _triggerSync() {
    unawaited(controller.triggerSync());
  }

  List<AppCommand> _buildCommands(CommandMenuState state) {
    final hasSel = state.hasSelection;
    final canDownloadOrReveal = hasSel && state.selectedInMyDrive;

    return <AppCommand>[
      // Glass Drive
      AppCommand(
        id: 'app.settings',
        label: 'Settings…',
        category: CommandCategory.app,
        keywords: const <String>['preferences', 'rclone', 'mount', 'theme'],
        shortcut: const SingleActivator(LogicalKeyboardKey.comma, meta: true),
        shortcutLabel: '⌘,',
        execute: controller.toggleSettings,
      ),

      // File
      AppCommand(
        id: 'file.open',
        label: 'Open',
        category: CommandCategory.file,
        subtitle: 'Play video or open selected file',
        keywords: const <String>['play', 'iina', 'launch'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyO, meta: true),
        shortcutLabel: '⌘O',
        enabled: hasSel,
        execute: hasSel ? _openSelected : null,
      ),
      AppCommand(
        id: 'file.quickLook',
        label: 'Quick Look',
        category: CommandCategory.file,
        subtitle: 'Preview selected file(s)',
        keywords: const <String>['preview', 'space', 'inspector'],
        shortcut: const SingleActivator(LogicalKeyboardKey.space),
        shortcutLabel: 'Space',
        enabled: hasSel,
        registerInShortcuts: false,
        includeShortcutInMenuBar: false,
        execute: hasSel ? _quickLookSelected : null,
      ),
      AppCommand(
        id: 'file.getInfo',
        label: 'Get Info',
        category: CommandCategory.file,
        subtitle: 'Show metadata inspector',
        keywords: const <String>['inspector', 'details', 'metadata'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyI, meta: true),
        shortcutLabel: '⌘I',
        enabled: hasSel,
        execute: hasSel ? _getInfoSelected : null,
      ),
      AppCommand(
        id: 'file.download',
        label: 'Fast Download to ~/Downloads',
        category: CommandCategory.file,
        keywords: const <String>['save', 'rclone', 'transfer'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyD, meta: true),
        shortcutLabel: '⌘D',
        enabled: canDownloadOrReveal,
        execute: canDownloadOrReveal ? _downloadSelected : null,
      ),
      AppCommand(
        id: 'file.revealInFinder',
        label: 'Reveal in Finder',
        category: CommandCategory.file,
        keywords: const <String>['show', 'finder', 'folder'],
        enabled: canDownloadOrReveal,
        execute: canDownloadOrReveal ? _revealSelectedInFinder : null,
      ),
      AppCommand(
        id: 'file.openInDriveWeb',
        label: 'Open in Google Drive Web',
        category: CommandCategory.file,
        keywords: const <String>['browser', 'web', 'link'],
        enabled: hasSel,
        execute: hasSel ? _openSelectedInDriveWeb : null,
      ),

      // Edit
      AppCommand(
        id: 'edit.copyFiles',
        label: 'Copy File',
        category: CommandCategory.edit,
        subtitle: 'Copy selected files to Finder pasteboard',
        keywords: const <String>['clipboard', 'finder', 'pasteboard'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyC, meta: true),
        shortcutLabel: '⌘C',
        enabled: canDownloadOrReveal,
        execute: canDownloadOrReveal ? _copySelectedFiles : null,
      ),
      AppCommand(
        id: 'edit.copyPath',
        label: 'Copy Path',
        category: CommandCategory.edit,
        keywords: const <String>['clipboard', 'url', 'path'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyC,
          meta: true,
          alt: true,
        ),
        shortcutLabel: '⌥⌘C',
        enabled: hasSel,
        execute: hasSel ? _copySelectedPath : null,
      ),
      AppCommand(
        id: 'edit.pasteFiles',
        label: 'Paste Files',
        category: CommandCategory.edit,
        subtitle: 'Paste files from Finder pasteboard',
        keywords: const <String>['clipboard', 'upload', 'finder'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyV, meta: true),
        shortcutLabel: '⌘V',
        execute: _pasteFiles,
      ),
      AppCommand(
        id: 'edit.selectAll',
        label: state.allSelected ? 'Deselect All' : 'Select All',
        category: CommandCategory.edit,
        keywords: const <String>['selection', 'clear'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyA, meta: true),
        shortcutLabel: '⌘A',
        enabled: state.hasVideos,
        execute: state.hasVideos ? _toggleSelectAll : null,
      ),
      AppCommand(
        id: 'edit.find',
        label: 'Find…',
        category: CommandCategory.edit,
        keywords: const <String>['search', 'filter'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyF, meta: true),
        shortcutLabel: '⌘F',
        execute: onFocusSearch,
      ),

      // View
      AppCommand(
        id: 'view.toggleRecursive',
        label: state.recursive
            ? 'Hide Nested Subfolders'
            : 'Include Subfolders',
        category: CommandCategory.view,
        keywords: const <String>['recursive', 'nested', 'folders'],
        enabled: state.scope == LibraryScope.myDrive,
        checked: state.recursive,
        execute: state.scope == LibraryScope.myDrive
            ? controller.toggleRecursive
            : null,
      ),
      if (onToggleTasks != null)
        AppCommand(
          id: 'view.tasks',
          label: 'Tasks',
          category: CommandCategory.view,
          keywords: const <String>['tasks', 'downloads', 'queue', 'activity'],
          shortcut: const SingleActivator(
            LogicalKeyboardKey.keyT,
            meta: true,
            alt: true,
          ),
          shortcutLabel: '⌥⌘T',
          execute: onToggleTasks,
        ),
      AppCommand(
        id: 'view.zoomIn',
        label: 'Larger Thumbnails',
        category: CommandCategory.view,
        keywords: const <String>['size', 'bigger', 'zoom'],
        shortcut: const SingleActivator(LogicalKeyboardKey.equal, meta: true),
        shortcutLabel: '⌘=',
        execute: () => controller.adjustCardMinWidth(24),
      ),
      AppCommand(
        id: 'view.zoomOut',
        label: 'Smaller Thumbnails',
        category: CommandCategory.view,
        keywords: const <String>['size', 'smaller', 'zoom'],
        shortcut: const SingleActivator(LogicalKeyboardKey.minus, meta: true),
        shortcutLabel: '⌘-',
        execute: () => controller.adjustCardMinWidth(-24),
      ),
      AppCommand(
        id: 'view.zoomReset',
        label: 'Default Thumbnail Size',
        category: CommandCategory.view,
        keywords: const <String>['size', 'reset', 'default'],
        shortcut: const SingleActivator(LogicalKeyboardKey.digit0, meta: true),
        shortcutLabel: '⌘0',
        execute: () =>
            controller.setCardMinWidth(GalleryController.defaultCardWidth),
      ),
      for (final sort in VideoSort.values)
        AppCommand(
          id: 'view.sort.${sort.apiKey}',
          label: 'Sort by ${sort.label}',
          category: CommandCategory.view,
          keywords: <String>['sort', 'order', sort.label],
          checked: state.sort == sort,
          execute: () => controller.setSort(sort),
        ),
      for (final mode in const <(ThemeMode, String)>[
        (ThemeMode.system, 'System'),
        (ThemeMode.light, 'Light'),
        (ThemeMode.dark, 'Dark'),
      ])
        AppCommand(
          id: 'view.theme.${mode.$1.name}',
          label: 'Appearance: ${mode.$2}',
          category: CommandCategory.view,
          keywords: <String>['theme', 'appearance', mode.$2],
          checked: state.themeMode == mode.$1,
          execute: () => unawaited(controller.setThemeMode(mode.$1)),
        ),

      // Go
      AppCommand(
        id: 'go.back',
        label: 'Back',
        category: CommandCategory.go,
        keywords: const <String>['history', 'previous'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.bracketLeft,
          meta: true,
        ),
        shortcutLabel: '⌘[',
        enabled: state.canGoBack,
        execute: state.canGoBack ? controller.goBack : null,
      ),
      AppCommand(
        id: 'go.forward',
        label: 'Forward',
        category: CommandCategory.go,
        keywords: const <String>['history', 'next'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.bracketRight,
          meta: true,
        ),
        shortcutLabel: '⌘]',
        enabled: state.canGoForward,
        execute: state.canGoForward ? controller.goForward : null,
      ),
      AppCommand(
        id: 'go.enclosingFolder',
        label: 'Enclosing Folder',
        category: CommandCategory.go,
        keywords: const <String>['parent', 'up'],
        shortcut: const SingleActivator(LogicalKeyboardKey.arrowUp, meta: true),
        shortcutLabel: '⌘↑',
        enabled: state.canGoToEnclosingFolder,
        execute: state.canGoToEnclosingFolder
            ? controller.goToEnclosingFolder
            : null,
      ),

      // Library
      for (final (i, scope) in sidebarScopes.indexed)
        AppCommand(
          id: 'library.scope.${scope.name}',
          label: scopeDisplayName(scope),
          category: CommandCategory.library,
          keywords: <String>['scope', 'sidebar', scopeDisplayName(scope)],
          shortcut: SingleActivator(
            _scopeDigitKeys[i],
            meta: true,
            control: true,
          ),
          shortcutLabel: '⌃⌘${i + 1}',
          checked: state.scope == scope,
          execute: () => controller.selectScope(scope),
        ),
      AppCommand(
        id: 'library.sync',
        label: 'Incremental Sync Now',
        category: CommandCategory.library,
        keywords: const <String>['refresh', 'sync', 'drive'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyR, meta: true),
        shortcutLabel: '⌘R',
        execute: _triggerSync,
      ),
    ];
  }

  Map<ShortcutActivator, VoidCallback> _buildShortcutBindings(
    List<AppCommand> commands,
  ) {
    final map = <ShortcutActivator, VoidCallback>{};
    for (final cmd in commands) {
      if (!cmd.registerInShortcuts || cmd.shortcut == null) continue;
      map[cmd.shortcut!] = () {
        cmd.execute?.call();
      };
    }
    return Map<ShortcutActivator, VoidCallback>.unmodifiable(map);
  }

  List<PlatformMenuItem> _providedItems(
    List<PlatformProvidedMenuItemType> types,
  ) {
    return <PlatformMenuItem>[
      for (final type in types)
        if (PlatformProvidedMenuItem.hasMenu(type))
          PlatformProvidedMenuItem(type: type),
    ];
  }

  String _checkedLabel(String label, bool checked) =>
      checked ? '✓ $label' : label;

  List<PlatformMenu> _buildPlatformMenus(CommandMenuState state) {
    final hasSel = state.hasSelection;
    final canDownloadOrReveal = hasSel && state.selectedInMyDrive;

    final aboutItems = _providedItems(const <PlatformProvidedMenuItemType>[
      PlatformProvidedMenuItemType.about,
    ]);
    final hideItems = _providedItems(const <PlatformProvidedMenuItemType>[
      PlatformProvidedMenuItemType.hide,
      PlatformProvidedMenuItemType.hideOtherApplications,
      PlatformProvidedMenuItemType.showAllApplications,
    ]);
    final quitItems = _providedItems(const <PlatformProvidedMenuItemType>[
      PlatformProvidedMenuItemType.quit,
    ]);
    final windowItems = _providedItems(const <PlatformProvidedMenuItemType>[
      PlatformProvidedMenuItemType.minimizeWindow,
      PlatformProvidedMenuItemType.zoomWindow,
      PlatformProvidedMenuItemType.toggleFullScreen,
    ]);

    return <PlatformMenu>[
      PlatformMenu(
        label: 'Glass Drive',
        menus: <PlatformMenuItem>[
          if (aboutItems.isNotEmpty) PlatformMenuItemGroup(members: aboutItems),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Settings…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.comma,
                  meta: true,
                ),
                onSelected: controller.toggleSettings,
              ),
            ],
          ),
          if (hideItems.isNotEmpty) PlatformMenuItemGroup(members: hideItems),
          if (quitItems.isNotEmpty) PlatformMenuItemGroup(members: quitItems),
        ],
      ),
      PlatformMenu(
        label: 'File',
        menus: <PlatformMenuItem>[
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Open',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyO,
                  meta: true,
                ),
                onSelected: hasSel ? _openSelected : null,
              ),
              PlatformMenuItem(
                label: 'Quick Look',
                onSelected: hasSel ? _quickLookSelected : null,
              ),
              PlatformMenuItem(
                label: 'Get Info',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyI,
                  meta: true,
                ),
                onSelected: hasSel ? _getInfoSelected : null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Fast Download to ~/Downloads',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyD,
                  meta: true,
                ),
                onSelected: canDownloadOrReveal ? _downloadSelected : null,
              ),
              PlatformMenuItem(
                label: 'Reveal in Finder',
                onSelected: canDownloadOrReveal
                    ? _revealSelectedInFinder
                    : null,
              ),
              PlatformMenuItem(
                label: 'Open in Google Drive Web',
                onSelected: hasSel ? _openSelectedInDriveWeb : null,
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'Edit',
        menus: <PlatformMenuItem>[
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Copy File',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyC,
                  meta: true,
                ),
                onSelected: canDownloadOrReveal ? _copySelectedFiles : null,
              ),
              PlatformMenuItem(
                label: 'Copy Path',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyC,
                  meta: true,
                  alt: true,
                ),
                onSelected: hasSel ? _copySelectedPath : null,
              ),
              PlatformMenuItem(
                label: 'Paste Files',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyV,
                  meta: true,
                ),
                onSelected: _pasteFiles,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: state.allSelected ? 'Deselect All' : 'Select All',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyA,
                  meta: true,
                ),
                onSelected: state.hasVideos ? _toggleSelectAll : null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Find…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyF,
                  meta: true,
                ),
                onSelected: onFocusSearch,
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'View',
        menus: <PlatformMenuItem>[
          PlatformMenuItem(
            label: state.recursive
                ? 'Hide Nested Subfolders'
                : 'Include Subfolders',
            onSelected: state.scope == LibraryScope.myDrive
                ? controller.toggleRecursive
                : null,
          ),
          if (onToggleTasks != null)
            PlatformMenuItem(
              label: 'Tasks',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyT,
                meta: true,
                alt: true,
              ),
              onSelected: onToggleTasks,
            ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Larger Thumbnails',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.equal,
                  meta: true,
                ),
                onSelected: () => controller.adjustCardMinWidth(24),
              ),
              PlatformMenuItem(
                label: 'Smaller Thumbnails',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.minus,
                  meta: true,
                ),
                onSelected: () => controller.adjustCardMinWidth(-24),
              ),
              PlatformMenuItem(
                label: 'Default Thumbnail Size',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.digit0,
                  meta: true,
                ),
                onSelected: () => controller.setCardMinWidth(
                  GalleryController.defaultCardWidth,
                ),
              ),
            ],
          ),
          PlatformMenu(
            label: 'Sort By',
            menus: VideoSort.values
                .map(
                  (sort) => PlatformMenuItem(
                    label: _checkedLabel(sort.label, state.sort == sort),
                    onSelected: () => controller.setSort(sort),
                  ),
                )
                .toList(growable: false),
          ),
          PlatformMenu(
            label: 'Appearance',
            menus: <PlatformMenuItem>[
              PlatformMenuItem(
                label: _checkedLabel(
                  'System',
                  state.themeMode == ThemeMode.system,
                ),
                onSelected: () =>
                    unawaited(controller.setThemeMode(ThemeMode.system)),
              ),
              PlatformMenuItem(
                label: _checkedLabel(
                  'Light',
                  state.themeMode == ThemeMode.light,
                ),
                onSelected: () =>
                    unawaited(controller.setThemeMode(ThemeMode.light)),
              ),
              PlatformMenuItem(
                label: _checkedLabel('Dark', state.themeMode == ThemeMode.dark),
                onSelected: () =>
                    unawaited(controller.setThemeMode(ThemeMode.dark)),
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'Go',
        menus: <PlatformMenuItem>[
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Back',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.bracketLeft,
                  meta: true,
                ),
                onSelected: state.canGoBack ? controller.goBack : null,
              ),
              PlatformMenuItem(
                label: 'Forward',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.bracketRight,
                  meta: true,
                ),
                onSelected: state.canGoForward ? controller.goForward : null,
              ),
              PlatformMenuItem(
                label: 'Enclosing Folder',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.arrowUp,
                  meta: true,
                ),
                onSelected: state.canGoToEnclosingFolder
                    ? controller.goToEnclosingFolder
                    : null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Home',
                onSelected: () => controller.selectScope(LibraryScope.myDrive),
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'Library',
        menus: <PlatformMenuItem>[
          for (final (i, scope) in sidebarScopes.indexed)
            PlatformMenuItem(
              label: _checkedLabel(
                scopeDisplayName(scope),
                state.scope == scope,
              ),
              shortcut: SingleActivator(
                _scopeDigitKeys[i],
                meta: true,
                control: true,
              ),
              onSelected: () => controller.selectScope(scope),
            ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Search Library…',
                onSelected: onFocusSearch,
              ),
              PlatformMenuItem(
                label: 'Incremental Sync Now',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyR,
                  meta: true,
                ),
                onSelected: _triggerSync,
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'Window',
        menus: windowItems.isNotEmpty
            ? windowItems
            : <PlatformMenuItem>[
                PlatformMenuItem(
                  label: 'Close Sheet',
                  onSelected: state.settingsOpen
                      ? controller.closeSettings
                      : (state.inspectorOpen ? controller.closeDetails : null),
                ),
              ],
      ),
    ];
  }
}
