import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/smart_folder_rules.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../state/gallery_controller.dart';
import '../utils/formatters.dart';
import '../../core/models/drive_models.dart';

/// Top-level command category matching macOS menu bar structure and Phase 6
/// Command Palette grouping.
enum CommandCategory {
  app('Glass Drive'),
  file('File'),
  edit('Edit'),
  view('View'),
  go('Go'),
  library('Library'),
  window('Window'),
  help('Help');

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
    required this.hasVideo,
    required this.hasSelection,
    required this.hasFileSelected,
    required this.singleFolderSelected,
    required this.selectedInMyDrive,
    required this.selectedVideoInMyDrive,
    required this.selectedIsVideo,
    required this.selectedStarred,
    required this.hasItems,
    required this.allSelected,
    required this.canUndo,
    required this.canRedo,
    required this.undoLabel,
    required this.redoLabel,
    required this.canTrash,
    required this.canNewFolder,
    required this.canPasteFiles,
    required this.inBrowser,
    required this.canUpload,
    required this.downloadCount,
    required this.viewMode,
    required this.scope,
    required this.recursive,
    required this.foldersFirst,
    required this.sort,
    required this.themeMode,
    required this.canGoBack,
    required this.canGoForward,
    required this.canGoToEnclosingFolder,
    required this.isSyncRunning,
    required this.settingsOpen,
    required this.inspectorOpen,
    required this.sidebarCollapsed,
    required this.previewPanelOpen,
    required this.tabCount,
    required this.activeTabIndex,
    required this.canReopenClosedTab,
    required this.canUndoBulkRename,
    required this.selectedSmartFolderId,
    required this.smartFolderSignature,
    required this.windowChrome,
  });

  // Without an UploadService a paste still relinks or copies into the mount.
  static bool pasteAllowed(GalleryController controller) =>
      controller.uploads == null || controller.uploadRefusal == null;

  factory CommandMenuState.fromController(
    GalleryController controller, {
    WindowChromeState windowChrome = WindowChromeState.unknown,
  }) {
    final inBrowser = controller.activeSection == WorkspaceSection.browser;
    final selected = inBrowser ? controller.selectedVideo : null;
    final selection = controller.selection;
    final order = selection.order;
    final files = inBrowser ? controller.selectedFiles : <DriveFile>[];
    final hasSelection = inBrowser && !selection.isEmpty;
    final allSelected =
        inBrowser && order.isNotEmpty && selection.length >= order.length;
    final selectedInMyDrive =
        files.any((f) => f.inMyDrive) || (selected?.inMyDrive ?? false);
    final sfSig = controller.smartFolders
        .map((sf) => '${sf.id}:${sf.name}')
        .join('|');
    return CommandMenuState(
      hasVideo: selected != null,
      hasSelection: hasSelection,
      hasFileSelected: files.isNotEmpty,
      singleFolderSelected:
          inBrowser &&
          selection.length == 1 &&
          controller.selectedFolders.length == 1,
      selectedInMyDrive: selectedInMyDrive,
      selectedVideoInMyDrive: selected?.inMyDrive ?? false,
      selectedIsVideo: selected?.isVideo ?? false,
      selectedStarred: selected?.starred ?? false,
      hasItems: inBrowser && order.isNotEmpty,
      allSelected: allSelected,
      canUndo: controller.canUndo,
      canRedo: controller.canRedo,
      undoLabel: controller.undoLabel,
      redoLabel: controller.redoLabel,
      canTrash:
          hasSelection &&
          controller.fileOps != null &&
          controller.query.scope != LibraryScope.trash,
      canNewFolder: inBrowser && controller.newFolderRefusal == null,
      canPasteFiles: inBrowser && pasteAllowed(controller),
      inBrowser: inBrowser,
      canUpload: inBrowser && controller.uploadRefusal == null,
      downloadCount: files.where((f) => f.inMyDrive).length,
      viewMode: controller.viewMode,
      scope: controller.query.scope,
      recursive: controller.query.recursive,
      foldersFirst: controller.foldersFirst,
      sort: controller.query.sort,
      themeMode: controller.themeMode,
      canGoBack: controller.canGoBack,
      canGoForward: controller.canGoForward,
      canGoToEnclosingFolder: controller.canGoToEnclosingFolder,
      isSyncRunning: controller.syncStatus.running,
      settingsOpen: controller.settingsOpen,
      inspectorOpen: controller.detailsOpen,
      sidebarCollapsed: controller.sidebarCollapsed,
      previewPanelOpen: controller.previewPanelOpen,
      tabCount: controller.tabs.length,
      activeTabIndex: controller.activeTabIndex,
      canReopenClosedTab: controller.canReopenClosedTab,
      canUndoBulkRename: controller.canUndoBulkRename,
      selectedSmartFolderId: controller.selectedSmartFolderId,
      smartFolderSignature: sfSig,
      windowChrome: windowChrome,
    );
  }

  final bool hasVideo;
  final bool hasSelection;
  final bool hasFileSelected;
  final bool singleFolderSelected;

  /// Any selected file is in My Drive (Copy File).
  final bool selectedInMyDrive;

  /// The focused file is in My Drive (Reveal).
  final bool selectedVideoInMyDrive;
  final bool selectedIsVideo;
  final bool selectedStarred;
  final bool hasItems;
  final bool allSelected;
  final bool canUndo;
  final bool canRedo;
  final String? undoLabel;
  final String? redoLabel;
  final bool canTrash;
  final bool canNewFolder;
  final bool canPasteFiles;

  /// The files are on screen, not Duplicates, Analytics or Cleanup.
  final bool inBrowser;
  final bool canUpload;

  /// Selected files Download can fetch.
  final int downloadCount;
  final GalleryViewMode viewMode;
  final LibraryScope scope;
  final bool recursive;
  final bool foldersFirst;
  final VideoSort sort;
  final ThemeMode themeMode;
  final bool canGoBack;
  final bool canGoForward;
  final bool canGoToEnclosingFolder;
  final bool isSyncRunning;
  final bool settingsOpen;
  final bool inspectorOpen;
  final bool sidebarCollapsed;
  final bool previewPanelOpen;
  final int tabCount;
  final int activeTabIndex;
  final bool canReopenClosedTab;
  final bool canUndoBulkRename;
  final int? selectedSmartFolderId;
  final String smartFolderSignature;

  /// What the native window is doing; the Window menu's titles follow it.
  final WindowChromeState windowChrome;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CommandMenuState &&
        other.hasVideo == hasVideo &&
        other.hasSelection == hasSelection &&
        other.hasFileSelected == hasFileSelected &&
        other.singleFolderSelected == singleFolderSelected &&
        other.selectedInMyDrive == selectedInMyDrive &&
        other.selectedVideoInMyDrive == selectedVideoInMyDrive &&
        other.selectedIsVideo == selectedIsVideo &&
        other.selectedStarred == selectedStarred &&
        other.hasItems == hasItems &&
        other.allSelected == allSelected &&
        other.canUndo == canUndo &&
        other.canRedo == canRedo &&
        other.undoLabel == undoLabel &&
        other.redoLabel == redoLabel &&
        other.canTrash == canTrash &&
        other.canNewFolder == canNewFolder &&
        other.canPasteFiles == canPasteFiles &&
        other.inBrowser == inBrowser &&
        other.canUpload == canUpload &&
        other.downloadCount == downloadCount &&
        other.viewMode == viewMode &&
        other.scope == scope &&
        other.recursive == recursive &&
        other.foldersFirst == foldersFirst &&
        other.sort == sort &&
        other.themeMode == themeMode &&
        other.canGoBack == canGoBack &&
        other.canGoForward == canGoForward &&
        other.canGoToEnclosingFolder == canGoToEnclosingFolder &&
        other.isSyncRunning == isSyncRunning &&
        other.settingsOpen == settingsOpen &&
        other.inspectorOpen == inspectorOpen &&
        other.sidebarCollapsed == sidebarCollapsed &&
        other.previewPanelOpen == previewPanelOpen &&
        other.tabCount == tabCount &&
        other.activeTabIndex == activeTabIndex &&
        other.canReopenClosedTab == canReopenClosedTab &&
        other.canUndoBulkRename == canUndoBulkRename &&
        other.selectedSmartFolderId == selectedSmartFolderId &&
        other.smartFolderSignature == smartFolderSignature &&
        other.windowChrome == windowChrome;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    hasVideo,
    hasSelection,
    hasFileSelected,
    singleFolderSelected,
    selectedInMyDrive,
    selectedVideoInMyDrive,
    selectedIsVideo,
    selectedStarred,
    hasItems,
    allSelected,
    canUndo,
    canRedo,
    undoLabel,
    redoLabel,
    canTrash,
    canNewFolder,
    canPasteFiles,
    inBrowser,
    canUpload,
    downloadCount,
    viewMode,
    scope,
    recursive,
    foldersFirst,
    sort,
    themeMode,
    canGoBack,
    canGoForward,
    canGoToEnclosingFolder,
    isSyncRunning,
    settingsOpen,
    inspectorOpen,
    sidebarCollapsed,
    previewPanelOpen,
    tabCount,
    activeTabIndex,
    canReopenClosedTab,
    canUndoBulkRename,
    selectedSmartFolderId,
    smartFolderSignature,
    windowChrome,
  ]);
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

const List<LogicalKeyboardKey> _tabDigitKeys = <LogicalKeyboardKey>[
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6,
  LogicalKeyboardKey.digit7,
  LogicalKeyboardKey.digit8,
];

const List<(GalleryViewMode, String)> _viewModes = <(GalleryViewMode, String)>[
  (GalleryViewMode.grid, 'Icons'),
  (GalleryViewMode.list, 'List'),
];

const List<(int, String, SingleActivator, String)> _tabSteps =
    <(int, String, SingleActivator, String)>[
      (1, 'Next', SingleActivator(LogicalKeyboardKey.tab, control: true), '⌃⇥'),
      (
        -1,
        'Previous',
        SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true),
        '⌃⇧⇥',
      ),
    ];

/// Single source of truth for Glass Drive commands, native macOS menu bar
/// generation, keyboard shortcuts, and Phase 6 Command Palette lookup.
class CommandRegistry {
  CommandRegistry({
    required this.controller,
    required this.onFocusSearch,
    required this.isEditingText,
    this.onToggleSettings,
    this.onToggleTasks,
    this.onOpenCommandPalette,
    this.onOpenBulkRename,
    this.onOpenNewSmartFolder,
    this.onExportDiagnostics,
    this.isShortcutBlocked,
    this.isModalOpen,
    required this.hostBridge,
  });

  final GalleryController controller;
  final VoidCallback onFocusSearch;
  final bool Function() isEditingText;

  /// Where the window commands go, and the window state their titles follow.
  final HostPlatformBridge hostBridge;

  /// Whether the shortcut of the command with this id must fall through
  /// (a text field or modal has the keyboard); checked per key event.
  final bool Function(String id)? isShortcutBlocked;

  /// Whether a modal is open; menu items other than the palette and
  /// Settings do nothing then.
  final bool Function()? isModalOpen;
  final VoidCallback? onToggleSettings;
  final VoidCallback? onToggleTasks;
  final VoidCallback? onOpenCommandPalette;
  final VoidCallback? onOpenBulkRename;
  final VoidCallback? onOpenNewSmartFolder;
  final VoidCallback? onExportDiagnostics;

  CommandMenuState? _cachedState;
  List<AppCommand> _cachedCommands = const <AppCommand>[];
  List<PlatformMenu> _cachedMenus = const <PlatformMenu>[];
  List<AppCommand> _cachedShortcuts = const <AppCommand>[];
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

  /// Runs the enabled command whose shortcut matches [event]. Returns
  /// ignored, so the key reaches text fields and the native menu, when none
  /// matches or [isShortcutBlocked] says so.
  KeyEventResult handleShortcut(KeyEvent event) {
    _ensureFresh();
    for (final cmd in _cachedShortcuts) {
      if (!cmd.shortcut!.accepts(event, HardwareKeyboard.instance)) continue;
      if (isShortcutBlocked?.call(cmd.id) ?? false) {
        return KeyEventResult.ignored;
      }
      cmd.execute!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _ensureFresh() {
    final nextState = CommandMenuState.fromController(
      controller,
      windowChrome: hostBridge.windowChrome.value,
    );
    if (_cachedState == nextState && _cachedMenus.isNotEmpty) {
      return;
    }
    _cachedState = nextState;
    _menuBuildCount++;
    _cachedCommands = _buildCommands(nextState);
    _cachedMenus = _buildPlatformMenus(nextState);
    _cachedShortcuts = <AppCommand>[
      for (final cmd in _cachedCommands)
        if (cmd.registerInShortcuts &&
            cmd.shortcut != null &&
            cmd.enabled &&
            cmd.execute != null)
          cmd,
    ];
  }

  void _openSelected() {
    final selected = controller.selectedVideo;
    if (selected != null) {
      unawaited(controller.openFile(selected));
      return;
    }
    final folders = controller.selectedFolders;
    if (folders.length == 1 &&
        controller.selection.length == 1 &&
        controller.query.scope != LibraryScope.trash) {
      controller.navigateToFolder(folders.single.id);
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
    unawaited(controller.downloadFiles(controller.selectedFiles));
  }

  static String _downloadLabel(int count) => count > 1
      ? 'Fast Download $count Files to ~/Downloads'
      : 'Fast Download to ~/Downloads';

  void _upload() => unawaited(controller.uploadItems());

  /// The tab [delta] places along, wrapping at either end.
  void _stepTab(int delta) => controller.selectTab(
    (controller.activeTabIndex + delta) % controller.tabs.length,
  );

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
    if (isEditingText() ||
        controller.activeSection != WorkspaceSection.browser ||
        !CommandMenuState.pasteAllowed(controller)) {
      return;
    }
    unawaited(controller.pasteFilesFromPasteboard());
  }

  /// Finder's Select All: the second press changes nothing.
  void _selectAll() {
    if (isEditingText()) return;
    if (controller.selection.order.isEmpty) return;
    controller.selectAll();
  }

  void _deselectAll() {
    if (isEditingText()) return;
    controller.clearSelection();
  }

  void _moveActiveTab(int delta) {
    if (isEditingText()) return;
    controller.moveActiveTab(delta);
  }

  // Like Copy and Paste: a ⌘Z or ⌘⌫ a text field let through reaches the
  // native menu, which must not then act on files.
  // The cached closure may hold an edited-since copy; open the current one.
  void _selectSmartFolder(SmartFolder sf) => controller.selectSmartFolder(
    controller.smartFolders.where((x) => x.id == sf.id).firstOrNull ?? sf,
  );

  void _undo() {
    if (!isEditingText()) unawaited(controller.undo());
  }

  void _redo() {
    if (!isEditingText()) unawaited(controller.redo());
  }

  void _trashSelected() {
    if (controller.activeSection != WorkspaceSection.browser) return;
    final ids = controller.selectedIds;
    if (ids.isNotEmpty && !isEditingText()) {
      unawaited(controller.trashItems(ids));
    }
  }

  void _newFolder() {
    if (!isEditingText()) unawaited(controller.newFolder());
  }

  /// Menu items for the palette, Settings and Tasks follow the same rule as
  /// their shortcuts.
  VoidCallback? _gate(String id, VoidCallback? cb) => cb == null
      ? null
      : () {
          if (isShortcutBlocked?.call(id) ?? false) return;
          cb();
        };

  /// Menu items do nothing while a modal is open: a key equivalent the
  /// shortcut layer let through must not act behind it.
  VoidCallback? _m(VoidCallback? cb) => cb == null
      ? null
      : () {
          if (isModalOpen?.call() ?? false) return;
          cb();
        };

  void _triggerSync() {
    unawaited(controller.triggerSync());
  }

  void _toggleStarSelected() {
    final selected = controller.selectedVideo;
    if (selected != null) {
      unawaited(controller.toggleStar(selected));
    }
  }

  void _closeActiveTab() {
    if (controller.tabs.length > 1) {
      controller.closeTab(controller.activeTabIndex);
    } else {
      unawaited(controller.closeWindow());
    }
  }

  void _duplicateActiveTab() {
    controller.duplicateTab(controller.activeTabIndex);
  }

  void _undoBulkRename() {
    if (controller.canUndoBulkRename) {
      unawaited(controller.undoLastBulkRename());
    }
  }

  List<AppCommand> _buildCommands(CommandMenuState state) {
    final hasSel = state.hasSelection;
    final hasFile = state.hasVideo;
    final canOpen =
        hasFile ||
        (state.singleFolderSelected && state.scope != LibraryScope.trash);
    final canDownloadOrReveal = hasFile && state.selectedVideoInMyDrive;
    final canCopyFiles = state.hasFileSelected && state.selectedInMyDrive;
    final canCloseTab = state.tabCount > 1;
    final canBulkRename = state.hasFileSelected && onOpenBulkRename != null;

    return <AppCommand>[
      // Glass Drive
      if (onOpenCommandPalette != null)
        AppCommand(
          id: 'app.commandPalette',
          label: 'Command Palette…',
          category: CommandCategory.app,
          subtitle: 'Search all commands, scopes, and smart folders',
          keywords: const <String>['palette', 'commands', 'actions', 'quick'],
          shortcut: const SingleActivator(LogicalKeyboardKey.keyK, meta: true),
          shortcutLabel: '⌘K',
          execute: onOpenCommandPalette,
        ),
      AppCommand(
        id: 'app.settings',
        label: 'Settings…',
        category: CommandCategory.app,
        keywords: const <String>['preferences', 'rclone', 'mount', 'theme'],
        shortcut: const SingleActivator(LogicalKeyboardKey.comma, meta: true),
        shortcutLabel: '⌘,',
        execute: onToggleSettings ?? controller.toggleSettings,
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
        enabled: canOpen,
        execute: canOpen ? _openSelected : null,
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
        id: 'file.toggleStar',
        label: state.selectedStarred
            ? 'Remove from Favorites'
            : 'Add to Favorites',
        category: CommandCategory.file,
        subtitle: 'Toggle Google Drive star on selected file',
        keywords: const <String>['star', 'favorite', 'heart', 'like'],
        enabled: hasFile,
        checked: state.selectedStarred,
        execute: hasFile ? _toggleStarSelected : null,
      ),
      AppCommand(
        id: 'file.download',
        label: _downloadLabel(state.downloadCount),
        category: CommandCategory.file,
        keywords: const <String>['save', 'rclone', 'transfer'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyD, meta: true),
        shortcutLabel: '⌘D',
        enabled: state.downloadCount > 0,
        execute: state.downloadCount > 0 ? _downloadSelected : null,
      ),
      AppCommand(
        id: 'file.upload',
        label: 'Upload…',
        category: CommandCategory.file,
        subtitle: 'Upload files or folders to this folder',
        keywords: const <String>['add', 'import', 'send', 'transfer'],
        enabled: state.canUpload,
        execute: state.canUpload ? _upload : null,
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
        enabled: hasFile,
        execute: hasFile ? _openSelectedInDriveWeb : null,
      ),
      AppCommand(
        id: 'file.newFolder',
        label: 'New Folder',
        category: CommandCategory.file,
        keywords: const <String>['create', 'folder', 'directory'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyN,
          meta: true,
          shift: true,
          includeRepeats: false,
        ),
        shortcutLabel: '⇧⌘N',
        enabled: state.canNewFolder,
        execute: state.canNewFolder ? _newFolder : null,
      ),
      AppCommand(
        id: 'file.moveToTrash',
        label: 'Move to Trash',
        category: CommandCategory.file,
        keywords: const <String>['delete', 'remove', 'trash'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.backspace,
          meta: true,
          includeRepeats: false,
        ),
        shortcutLabel: '⌘⌫',
        enabled: state.canTrash,
        execute: state.canTrash ? _trashSelected : null,
      ),

      // Edit
      AppCommand(
        id: 'edit.undo',
        label: state.undoLabel == null ? 'Undo' : 'Undo ${state.undoLabel}',
        category: CommandCategory.edit,
        keywords: const <String>['undo', 'revert'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyZ, meta: true),
        shortcutLabel: '⌘Z',
        enabled: state.canUndo,
        execute: state.canUndo ? _undo : null,
      ),
      AppCommand(
        id: 'edit.redo',
        label: state.redoLabel == null ? 'Redo' : 'Redo ${state.redoLabel}',
        category: CommandCategory.edit,
        keywords: const <String>['redo'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyZ,
          meta: true,
          shift: true,
        ),
        shortcutLabel: '⇧⌘Z',
        enabled: state.canRedo,
        execute: state.canRedo ? _redo : null,
      ),
      AppCommand(
        id: 'edit.copyFiles',
        label: 'Copy File',
        category: CommandCategory.edit,
        subtitle: 'Copy selected files to Finder pasteboard',
        keywords: const <String>['clipboard', 'finder', 'pasteboard'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyC, meta: true),
        shortcutLabel: '⌘C',
        enabled: canCopyFiles,
        execute: canCopyFiles ? _copySelectedFiles : null,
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
        enabled: hasFile,
        execute: hasFile ? _copySelectedPath : null,
      ),
      AppCommand(
        id: 'edit.pasteFiles',
        label: 'Paste Files',
        category: CommandCategory.edit,
        subtitle: 'Paste files from Finder pasteboard',
        keywords: const <String>['clipboard', 'upload', 'finder'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyV, meta: true),
        shortcutLabel: '⌘V',
        enabled: state.canPasteFiles,
        execute: state.canPasteFiles ? _pasteFiles : null,
      ),
      AppCommand(
        id: 'edit.bulkRename',
        label: 'Bulk Rename…',
        category: CommandCategory.edit,
        subtitle: 'Batch rename selected files with live preview',
        keywords: const <String>['rename', 'batch', 'regex', 'number'],
        enabled: canBulkRename,
        execute: canBulkRename ? onOpenBulkRename : null,
      ),
      AppCommand(
        id: 'edit.undoBulkRename',
        label: 'Undo Last Bulk Rename',
        category: CommandCategory.edit,
        subtitle: 'Revert the previous bulk rename operation',
        keywords: const <String>['undo', 'rename', 'revert'],
        enabled: state.canUndoBulkRename,
        execute: state.canUndoBulkRename ? _undoBulkRename : null,
      ),
      AppCommand(
        id: 'edit.selectAll',
        label: 'Select All',
        category: CommandCategory.edit,
        keywords: const <String>['selection', 'all'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyA, meta: true),
        shortcutLabel: '⌘A',
        enabled: state.hasItems,
        checked: state.allSelected,
        execute: state.hasItems ? _selectAll : null,
      ),
      AppCommand(
        id: 'edit.deselectAll',
        label: 'Deselect All',
        category: CommandCategory.edit,
        keywords: const <String>['selection', 'clear', 'none'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyA,
          meta: true,
          shift: true,
        ),
        shortcutLabel: '⇧⌘A',
        enabled: state.hasSelection,
        execute: state.hasSelection ? _deselectAll : null,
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
      for (final (mode, name) in _viewModes)
        AppCommand(
          id: 'view.mode.${mode.name}',
          label: 'View as $name',
          category: CommandCategory.view,
          keywords: <String>['layout', 'grid', 'icons', 'list', 'rows'],
          enabled: state.inBrowser,
          checked: state.viewMode == mode,
          execute: state.inBrowser ? () => controller.setViewMode(mode) : null,
        ),
      AppCommand(
        id: 'view.toggleSidebar',
        label: state.sidebarCollapsed ? 'Show Sidebar' : 'Hide Sidebar',
        category: CommandCategory.view,
        keywords: const <String>['sidebar', 'collapse', 'panel', 'navigation'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyS,
          meta: true,
          alt: true,
        ),
        shortcutLabel: '⌥⌘S',
        checked: !state.sidebarCollapsed,
        execute: controller.toggleSidebarCollapsed,
      ),
      AppCommand(
        id: 'view.togglePreviewPanel',
        label: state.previewPanelOpen
            ? 'Hide Preview Panel'
            : 'Show Preview Panel',
        category: CommandCategory.view,
        keywords: const <String>[
          'preview',
          'inspector',
          'tags',
          'rating',
          'panel',
        ],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyI,
          meta: true,
          alt: true,
        ),
        shortcutLabel: '⌥⌘I',
        checked: state.previewPanelOpen,
        execute: controller.togglePreviewPanel,
      ),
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
        id: 'view.toggleFoldersFirst',
        label: 'Keep Folders First',
        category: CommandCategory.view,
        keywords: const <String>['folders', 'sort', 'order'],
        checked: state.foldersFirst,
        execute: controller.toggleFoldersFirst,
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
          checked: state.selectedSmartFolderId == null && state.scope == scope,
          execute: () => controller.selectScope(scope),
        ),
      if (onOpenNewSmartFolder != null)
        AppCommand(
          id: 'library.newSmartFolder',
          label: 'New Smart Folder…',
          category: CommandCategory.library,
          subtitle: 'Create a rule-based smart folder',
          keywords: const <String>[
            'smart',
            'folder',
            'rules',
            'filter',
            'saved',
          ],
          execute: onOpenNewSmartFolder,
        ),
      for (final SmartFolder sf in controller.smartFolders)
        AppCommand(
          id: 'library.smartFolder.${sf.id ?? sf.name}',
          label: 'Smart Folder: ${sf.name}',
          category: CommandCategory.library,
          keywords: <String>['smart', 'folder', sf.name],
          checked: state.selectedSmartFolderId == sf.id,
          execute: () => _selectSmartFolder(sf),
        ),
      AppCommand(
        id: 'library.duplicates',
        label: 'Duplicates',
        category: CommandCategory.library,
        keywords: const <String>['duplicate', 'storage', 'reclaim'],
        execute: () =>
            controller.selectWorkspaceSection(WorkspaceSection.duplicates),
      ),
      AppCommand(
        id: 'library.analytics',
        label: 'Storage Analytics',
        category: CommandCategory.library,
        keywords: const <String>['storage', 'analytics', 'quota', 'usage'],
        execute: () =>
            controller.selectWorkspaceSection(WorkspaceSection.analytics),
      ),
      AppCommand(
        id: 'library.cleanup',
        label: 'Smart Cleanup',
        category: CommandCategory.library,
        keywords: const <String>['cleanup', 'storage', 'cache', 'reclaim'],
        execute: () =>
            controller.selectWorkspaceSection(WorkspaceSection.cleanup),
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

      // Window arrangement: the same set the green button's menu offers.
      AppCommand(
        id: 'window.zoom',
        label: 'Zoom',
        category: CommandCategory.window,
        keywords: const <String>['zoom', 'maximise', 'maximize', 'grow', 'fit'],
        execute: () => unawaited(hostBridge.zoomWindow()),
      ),
      AppCommand(
        id: 'window.fill',
        label: 'Fill',
        category: CommandCategory.window,
        keywords: const <String>['fill', 'screen', 'expand', 'zoom'],
        execute: () =>
            unawaited(hostBridge.arrangeWindow(WindowArrangement.fill)),
      ),
      AppCommand(
        id: 'window.restoreSize',
        label: 'Return to Previous Size',
        category: CommandCategory.window,
        keywords: const <String>['restore', 'smaller', 'shrink', 'unfill'],
        execute: () => unawaited(hostBridge.restoreWindowSize()),
      ),
      AppCommand(
        id: 'window.tileLeft',
        label: 'Tile Window to Left of Screen',
        category: CommandCategory.window,
        keywords: const <String>['tile', 'left', 'half', 'split', 'arrange'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.arrowLeft,
          meta: true,
          control: true,
        ),
        shortcutLabel: '⌃⌘←',
        execute: () =>
            unawaited(hostBridge.arrangeWindow(WindowArrangement.tileLeft)),
      ),
      AppCommand(
        id: 'window.tileRight',
        label: 'Tile Window to Right of Screen',
        category: CommandCategory.window,
        keywords: const <String>['tile', 'right', 'half', 'split', 'arrange'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.arrowRight,
          meta: true,
          control: true,
        ),
        shortcutLabel: '⌃⌘→',
        execute: () =>
            unawaited(hostBridge.arrangeWindow(WindowArrangement.tileRight)),
      ),
      AppCommand(
        id: 'window.toggleFullScreen',
        label: state.windowChrome.isFullScreen
            ? 'Exit Full Screen'
            : 'Enter Full Screen',
        category: CommandCategory.window,
        keywords: const <String>['full screen', 'fullscreen', 'immersive'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyF,
          meta: true,
          control: true,
        ),
        shortcutLabel: '⌃⌘F',
        execute: () => unawaited(hostBridge.toggleWindowFullScreen()),
      ),

      // Window / Tabs
      AppCommand(
        id: 'window.newTab',
        label: 'New Tab',
        category: CommandCategory.window,
        keywords: const <String>['tab', 'open', 'browser'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyT, meta: true),
        shortcutLabel: '⌘T',
        execute: controller.newTab,
      ),
      AppCommand(
        id: 'window.duplicateTab',
        label: 'Duplicate Tab',
        category: CommandCategory.window,
        keywords: const <String>['tab', 'clone', 'copy'],
        execute: _duplicateActiveTab,
      ),
      AppCommand(
        id: 'window.closeTab',
        label: canCloseTab ? 'Close Tab' : 'Close Window',
        category: CommandCategory.window,
        keywords: const <String>['tab', 'window', 'close'],
        shortcut: const SingleActivator(LogicalKeyboardKey.keyW, meta: true),
        shortcutLabel: '⌘W',
        execute: _closeActiveTab,
      ),
      AppCommand(
        id: 'window.reopenClosedTab',
        label: 'Reopen Closed Tab',
        category: CommandCategory.window,
        keywords: const <String>['tab', 'undo', 'restore'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.keyT,
          meta: true,
          shift: true,
        ),
        shortcutLabel: '⇧⌘T',
        enabled: state.canReopenClosedTab,
        execute: state.canReopenClosedTab ? controller.reopenClosedTab : null,
      ),
      for (final (delta, name, shortcut, label) in _tabSteps)
        AppCommand(
          id: 'window.${name.toLowerCase()}Tab',
          label: '$name Tab',
          category: CommandCategory.window,
          keywords: const <String>['tab', 'switch', 'cycle'],
          shortcut: shortcut,
          shortcutLabel: label,
          enabled: state.tabCount > 1,
          execute: state.tabCount > 1 ? () => _stepTab(delta) : null,
        ),
      for (var i = 0; i < _tabDigitKeys.length; i++)
        AppCommand(
          id: 'window.tab.${i + 1}',
          label: 'Switch to Tab ${i + 1}',
          category: CommandCategory.window,
          keywords: <String>['tab', 'switch', '${i + 1}'],
          shortcut: SingleActivator(_tabDigitKeys[i], meta: true),
          shortcutLabel: '⌘${i + 1}',
          enabled: i < state.tabCount,
          includeShortcutInMenuBar: false,
          execute: i < state.tabCount ? () => controller.selectTab(i) : null,
        ),
      AppCommand(
        id: 'window.moveTabLeft',
        label: 'Move Tab Left',
        category: CommandCategory.window,
        keywords: const <String>['tab', 'move', 'left', 'reorder'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.arrowLeft,
          control: true,
          shift: true,
        ),
        shortcutLabel: '⌃⇧←',
        enabled: state.activeTabIndex > 0,
        execute: state.activeTabIndex > 0 ? () => _moveActiveTab(-1) : null,
      ),
      AppCommand(
        id: 'window.moveTabRight',
        label: 'Move Tab Right',
        category: CommandCategory.window,
        keywords: const <String>['tab', 'move', 'right', 'reorder'],
        shortcut: const SingleActivator(
          LogicalKeyboardKey.arrowRight,
          control: true,
          shift: true,
        ),
        shortcutLabel: '⌃⇧→',
        enabled:
            state.tabCount > 0 && state.activeTabIndex < state.tabCount - 1,
        execute: state.tabCount > 0 && state.activeTabIndex < state.tabCount - 1
            ? () => _moveActiveTab(1)
            : null,
      ),
      AppCommand(
        id: 'window.tab.last',
        label: 'Switch to Last Tab',
        category: CommandCategory.window,
        keywords: const <String>['tab', 'last', 'switch'],
        shortcut: const SingleActivator(LogicalKeyboardKey.digit9, meta: true),
        shortcutLabel: '⌘9',
        enabled: state.tabCount > 0,
        includeShortcutInMenuBar: false,
        execute: state.tabCount > 0 ? controller.selectLastTab : null,
      ),
      // Help
      if (onOpenCommandPalette != null)
        AppCommand(
          id: 'help.keyboardShortcuts',
          label: 'Keyboard Shortcuts',
          category: CommandCategory.help,
          subtitle: 'Search every command, scope and smart folder',
          keywords: const <String>['shortcuts', 'keys', 'help', 'palette'],
          registerInShortcuts: false,
          includeShortcutInMenuBar: false,
          execute: onOpenCommandPalette,
        ),
      if (onExportDiagnostics != null)
        AppCommand(
          id: 'help.exportDiagnostics',
          label: 'Export Diagnostics…',
          category: CommandCategory.help,
          subtitle: 'Write a redacted report with the logs to Downloads',
          keywords: const <String>['diagnostics', 'log', 'support', 'report'],
          registerInShortcuts: false,
          includeShortcutInMenuBar: false,
          execute: onExportDiagnostics,
        ),
    ];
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

  /// `PlatformMenuItem` has no checked state in Flutter 3.50, so the tick is
  /// still a label prefix. Unchecked rows keep the glyph's place with a
  /// figure space, so the titles never move. Real checkmarks come from the
  /// native context menus, which carry [NativeMenuEntry.checked].
  static const String _checkColumn = '\u2007';

  String _checkedLabel(String label, bool checked) =>
      checked ? '✓ $label' : '$_checkColumn $label';

  List<PlatformMenu> _buildPlatformMenus(CommandMenuState state) {
    final hasSel = state.hasSelection;
    final hasFile = state.hasVideo;
    final canOpen =
        hasFile ||
        (state.singleFolderSelected && state.scope != LibraryScope.trash);
    final canDownloadOrReveal = hasFile && state.selectedVideoInMyDrive;
    final canCopyFiles = state.hasFileSelected && state.selectedInMyDrive;
    final canCloseTab = state.tabCount > 1;
    final canBulkRename = state.hasFileSelected && onOpenBulkRename != null;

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
    ]);
    final windowChrome = state.windowChrome;

    return <PlatformMenu>[
      PlatformMenu(
        label: 'Glass Drive',
        menus: <PlatformMenuItem>[
          if (aboutItems.isNotEmpty) PlatformMenuItemGroup(members: aboutItems),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              if (onOpenCommandPalette != null)
                PlatformMenuItem(
                  label: 'Command Palette…',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyK,
                    meta: true,
                  ),
                  onSelected: _gate('app.commandPalette', onOpenCommandPalette),
                ),
              PlatformMenuItem(
                label: 'Settings…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.comma,
                  meta: true,
                ),
                onSelected: _gate(
                  'app.settings',
                  onToggleSettings ?? controller.toggleSettings,
                ),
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
                label: 'New Tab',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyT,
                  meta: true,
                ),
                onSelected: _m(controller.newTab),
              ),
              PlatformMenuItem(
                label: 'Duplicate Tab',
                onSelected: _m(_duplicateActiveTab),
              ),
              PlatformMenuItem(
                label: canCloseTab ? 'Close Tab' : 'Close Window',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyW,
                  meta: true,
                ),
                onSelected: _m(_closeActiveTab),
              ),
              PlatformMenuItem(
                label: 'Reopen Closed Tab',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyT,
                  meta: true,
                  shift: true,
                ),
                onSelected: _m(
                  state.canReopenClosedTab ? controller.reopenClosedTab : null,
                ),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Open',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyO,
                  meta: true,
                ),
                onSelected: _m(canOpen ? _openSelected : null),
              ),
              PlatformMenuItem(
                label: 'Quick Look',
                onSelected: _m(hasSel ? _quickLookSelected : null),
              ),
              PlatformMenuItem(
                label: 'Get Info',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyI,
                  meta: true,
                ),
                onSelected: _m(hasSel ? _getInfoSelected : null),
              ),
              PlatformMenuItem(
                label: state.selectedStarred
                    ? 'Remove from Favorites'
                    : 'Add to Favorites',
                onSelected: _m(hasFile ? _toggleStarSelected : null),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: _downloadLabel(state.downloadCount),
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyD,
                  meta: true,
                ),
                onSelected: _m(
                  state.downloadCount > 0 ? _downloadSelected : null,
                ),
              ),
              PlatformMenuItem(
                label: 'Upload…',
                onSelected: _m(state.canUpload ? _upload : null),
              ),
              PlatformMenuItem(
                label: 'Reveal in Finder',
                onSelected: _m(
                  canDownloadOrReveal ? _revealSelectedInFinder : null,
                ),
              ),
              PlatformMenuItem(
                label: 'Open in Google Drive Web',
                onSelected: _m(hasFile ? _openSelectedInDriveWeb : null),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'New Folder',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyN,
                  meta: true,
                  shift: true,
                ),
                onSelected: _m(state.canNewFolder ? _newFolder : null),
              ),
              PlatformMenuItem(
                label: 'Move to Trash',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.backspace,
                  meta: true,
                ),
                onSelected: _m(state.canTrash ? _trashSelected : null),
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
                label: state.undoLabel == null
                    ? 'Undo'
                    : 'Undo ${state.undoLabel}',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyZ,
                  meta: true,
                ),
                onSelected: _m(state.canUndo ? _undo : null),
              ),
              PlatformMenuItem(
                label: state.redoLabel == null
                    ? 'Redo'
                    : 'Redo ${state.redoLabel}',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyZ,
                  meta: true,
                  shift: true,
                ),
                onSelected: _m(state.canRedo ? _redo : null),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Copy File',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyC,
                  meta: true,
                ),
                onSelected: _m(canCopyFiles ? _copySelectedFiles : null),
              ),
              PlatformMenuItem(
                label: 'Copy Path',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyC,
                  meta: true,
                  alt: true,
                ),
                onSelected: _m(hasFile ? _copySelectedPath : null),
              ),
              PlatformMenuItem(
                label: 'Paste Files',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyV,
                  meta: true,
                ),
                onSelected: _m(state.canPasteFiles ? _pasteFiles : null),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Bulk Rename…',
                onSelected: _m(canBulkRename ? onOpenBulkRename : null),
              ),
              PlatformMenuItem(
                label: 'Undo Last Bulk Rename',
                onSelected: _m(
                  state.canUndoBulkRename ? _undoBulkRename : null,
                ),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: _checkedLabel('Select All', state.allSelected),
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyA,
                  meta: true,
                ),
                onSelected: _m(state.hasItems ? _selectAll : null),
              ),
              PlatformMenuItem(
                label: 'Deselect All',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyA,
                  meta: true,
                  shift: true,
                ),
                onSelected: _m(state.hasSelection ? _deselectAll : null),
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
                onSelected: _m(onFocusSearch),
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'View',
        menus: <PlatformMenuItem>[
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              for (final (mode, name) in _viewModes)
                PlatformMenuItem(
                  label: _checkedLabel('View as $name', state.viewMode == mode),
                  onSelected: _m(
                    state.inBrowser ? () => controller.setViewMode(mode) : null,
                  ),
                ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: state.sidebarCollapsed ? 'Show Sidebar' : 'Hide Sidebar',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyS,
                  meta: true,
                  alt: true,
                ),
                onSelected: _m(controller.toggleSidebarCollapsed),
              ),
              PlatformMenuItem(
                label: state.previewPanelOpen
                    ? 'Hide Preview Panel'
                    : 'Show Preview Panel',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyI,
                  meta: true,
                  alt: true,
                ),
                onSelected: _m(controller.togglePreviewPanel),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: state.recursive
                    ? 'Hide Nested Subfolders'
                    : 'Include Subfolders',
                onSelected: _m(
                  state.scope == LibraryScope.myDrive
                      ? controller.toggleRecursive
                      : null,
                ),
              ),
              PlatformMenuItem(
                label: _checkedLabel('Keep Folders First', state.foldersFirst),
                onSelected: _m(controller.toggleFoldersFirst),
              ),
            ],
          ),
          if (onToggleTasks != null)
            PlatformMenuItem(
              label: 'Tasks',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyT,
                meta: true,
                alt: true,
              ),
              onSelected: _gate('view.tasks', onToggleTasks),
            ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Larger Thumbnails',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.equal,
                  meta: true,
                ),
                onSelected: _m(() => controller.adjustCardMinWidth(24)),
              ),
              PlatformMenuItem(
                label: 'Smaller Thumbnails',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.minus,
                  meta: true,
                ),
                onSelected: _m(() => controller.adjustCardMinWidth(-24)),
              ),
              PlatformMenuItem(
                label: 'Default Thumbnail Size',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.digit0,
                  meta: true,
                ),
                onSelected: _m(
                  () => controller.setCardMinWidth(
                    GalleryController.defaultCardWidth,
                  ),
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
                    onSelected: _m(() => controller.setSort(sort)),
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
                onSelected: _m(
                  () => unawaited(controller.setThemeMode(ThemeMode.system)),
                ),
              ),
              PlatformMenuItem(
                label: _checkedLabel(
                  'Light',
                  state.themeMode == ThemeMode.light,
                ),
                onSelected: _m(
                  () => unawaited(controller.setThemeMode(ThemeMode.light)),
                ),
              ),
              PlatformMenuItem(
                label: _checkedLabel('Dark', state.themeMode == ThemeMode.dark),
                onSelected: _m(
                  () => unawaited(controller.setThemeMode(ThemeMode.dark)),
                ),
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
                onSelected: _m(state.canGoBack ? controller.goBack : null),
              ),
              PlatformMenuItem(
                label: 'Forward',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.bracketRight,
                  meta: true,
                ),
                onSelected: _m(
                  state.canGoForward ? controller.goForward : null,
                ),
              ),
              PlatformMenuItem(
                label: 'Enclosing Folder',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.arrowUp,
                  meta: true,
                ),
                onSelected: _m(
                  state.canGoToEnclosingFolder
                      ? controller.goToEnclosingFolder
                      : null,
                ),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Home',
                onSelected: _m(
                  () => controller.selectScope(LibraryScope.myDrive),
                ),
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
                state.selectedSmartFolderId == null && state.scope == scope,
              ),
              shortcut: SingleActivator(
                _scopeDigitKeys[i],
                meta: true,
                control: true,
              ),
              onSelected: _m(() => controller.selectScope(scope)),
            ),
          PlatformMenu(
            label: 'Smart Folders',
            menus: <PlatformMenuItem>[
              if (onOpenNewSmartFolder != null)
                PlatformMenuItem(
                  label: 'New Smart Folder…',
                  onSelected: _m(onOpenNewSmartFolder),
                ),
              for (final SmartFolder sf in controller.smartFolders)
                PlatformMenuItem(
                  label: _checkedLabel(
                    sf.name,
                    state.selectedSmartFolderId == sf.id,
                  ),
                  onSelected: _m(() => _selectSmartFolder(sf)),
                ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Duplicates',
                onSelected: _m(
                  () => controller.selectWorkspaceSection(
                    WorkspaceSection.duplicates,
                  ),
                ),
              ),
              PlatformMenuItem(
                label: 'Storage Analytics',
                onSelected: _m(
                  () => controller.selectWorkspaceSection(
                    WorkspaceSection.analytics,
                  ),
                ),
              ),
              PlatformMenuItem(
                label: 'Smart Cleanup',
                onSelected: _m(
                  () => controller.selectWorkspaceSection(
                    WorkspaceSection.cleanup,
                  ),
                ),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Search Library…',
                onSelected: _m(onFocusSearch),
              ),
              PlatformMenuItem(
                label: 'Incremental Sync Now',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyR,
                  meta: true,
                ),
                onSelected: _m(_triggerSync),
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'Window',
        menus: <PlatformMenuItem>[
          if (windowItems.isNotEmpty)
            PlatformMenuItemGroup(members: windowItems),
          // Zoom and Fill: the bordered window filling the screen, not the
          // borderless full screen takeover below.
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: 'Zoom',
                onSelected: _m(() => unawaited(hostBridge.zoomWindow())),
              ),
              PlatformMenuItem(
                label: 'Fill',
                onSelected: _m(
                  () => unawaited(
                    hostBridge.arrangeWindow(WindowArrangement.fill),
                  ),
                ),
              ),
              PlatformMenuItem(
                label: 'Return to Previous Size',
                onSelected: _m(() => unawaited(hostBridge.restoreWindowSize())),
              ),
              PlatformMenuItem(
                label: 'Tile Window to Left of Screen',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.arrowLeft,
                  meta: true,
                  control: true,
                ),
                onSelected: _m(
                  () => unawaited(
                    hostBridge.arrangeWindow(WindowArrangement.tileLeft),
                  ),
                ),
              ),
              PlatformMenuItem(
                label: 'Tile Window to Right of Screen',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.arrowRight,
                  meta: true,
                  control: true,
                ),
                onSelected: _m(
                  () => unawaited(
                    hostBridge.arrangeWindow(WindowArrangement.tileRight),
                  ),
                ),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              PlatformMenuItem(
                label: windowChrome.isFullScreen
                    ? 'Exit Full Screen'
                    : 'Enter Full Screen',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyF,
                  meta: true,
                  control: true,
                ),
                onSelected: _m(
                  () => unawaited(hostBridge.toggleWindowFullScreen()),
                ),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              for (final (delta, name, shortcut, _) in _tabSteps)
                PlatformMenuItem(
                  label: '$name Tab',
                  shortcut: shortcut,
                  onSelected: _m(
                    state.tabCount > 1 ? () => _stepTab(delta) : null,
                  ),
                ),
              PlatformMenuItem(
                label: 'Move Tab Left',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.arrowLeft,
                  control: true,
                  shift: true,
                ),
                onSelected: _m(
                  state.activeTabIndex > 0 ? () => _moveActiveTab(-1) : null,
                ),
              ),
              PlatformMenuItem(
                label: 'Move Tab Right',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.arrowRight,
                  control: true,
                  shift: true,
                ),
                onSelected: _m(
                  state.activeTabIndex < state.tabCount - 1
                      ? () => _moveActiveTab(1)
                      : null,
                ),
              ),
              PlatformMenuItem(
                label: 'Switch to Last Tab',
                onSelected: _m(
                  state.tabCount > 0 ? controller.selectLastTab : null,
                ),
              ),
              if (windowItems.isEmpty)
                PlatformMenuItem(
                  label: 'Close Sheet',
                  onSelected: state.settingsOpen
                      ? (onToggleSettings ?? controller.closeSettings)
                      : (state.inspectorOpen ? controller.closeDetails : null),
                ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'Help',
        menus: <PlatformMenuItem>[
          PlatformMenuItemGroup(
            members: <PlatformMenuItem>[
              if (onOpenCommandPalette != null)
                PlatformMenuItem(
                  label: 'Keyboard Shortcuts',
                  onSelected: _gate(
                    'help.keyboardShortcuts',
                    onOpenCommandPalette,
                  ),
                ),
              if (onExportDiagnostics != null)
                PlatformMenuItem(
                  label: 'Export Diagnostics…',
                  onSelected: _gate(
                    'help.exportDiagnostics',
                    onExportDiagnostics,
                  ),
                ),
            ],
          ),
        ],
      ),
    ];
  }
}
