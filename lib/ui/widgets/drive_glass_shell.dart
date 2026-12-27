import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/perf/span_probe.dart';
import '../commands/command_registry.dart';
import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../../data/drive_api_client.dart' show DrivePermission;
import '../../data/file_operations_service.dart'
    show ConflictAction, NameConflict;
import '../../core/models/smart_folder_rules.dart';
import '../../data/upload_service.dart' show UploadPlaceholder;
import '../state/gallery_controller.dart';
import '../theme/drive_glass_theme.dart';
import 'analytics_view.dart';
import 'cleanup_view.dart';
import 'conflict_dialog.dart';
import 'conflict_review.dart';
import 'custom_thumbnail_sheet.dart';
import 'duplicates_view.dart';
import 'file_details_panel.dart';
import 'file_list_view.dart';
import 'glass_controls.dart';
import '../utils/formatters.dart';
import 'bulk_rename_dialog.dart';
import 'command_palette.dart';
import 'file_artwork.dart';
import 'floating_hud.dart';
import 'glass_overlay_scrollbar.dart';
import 'glass_sidebar.dart';
import 'glass_toolbar.dart';
import 'main_pane_header.dart';
import 'motion_scope.dart';
import 'move_to_sheet.dart';
import 'preview_panel.dart';
import 'rubber_band.dart';
import 'search_popover.dart';
import 'settings_sheet.dart';
import 'share_sheet.dart';
import 'smart_folder_dialog.dart';
import 'subfolder_card.dart';
import 'tab_strip.dart';
import 'task_panel.dart';
import 'thumbnail_image.dart';
import 'video_card.dart';
import '../../core/platform/glass_environment.dart';

/// Width of the docked details panel plus its right window inset, matching
/// [PreviewPanel] so the grid's own horizontal padding gives both right-hand
/// panels the exact same distance from the tiles.
const double _detailsInset = FileDetailsPanel.width + GlassSpace.windowInset;

// Shell geometry that has no theme token yet (see the task report).
/// Left inset of the tab strip with the sidebar collapsed: clears the
/// traffic lights with a visible gap.
const double _trafficLightsInset = 92;

/// Widest a toast grows.
const double _toastMaxWidth = 400;

/// Combined height of the top tab strip, gap, and floating toolbar.
const double _topChromeHeight =
    TabStrip.height + GlassSpace.xsPlus + GlassToolbar.height;

/// Below this width beside the sidebar, toasts stack above the HUD instead of
/// sitting to its left.
const double _toastBesideHudMinWidth = 820;

/// The grid's bottom scroll padding that keeps the last row clear of the HUD.
const double _hudScrollClearance = 92;

/// Narrowest the workspace may get between the sidebar and preview panel.
const double _minWorkspaceWidth = 280;

/// How far past the viewport the gallery builds cards.
const double _galleryCacheExtent = 600;

/// Smallest folder card in the folder section grid.
const double _folderCardMinWidth = 216;

/// Height of a grid card's tag row, and of a folder card's one-line title row.
const double _cardLineRowHeight = 22;

/// Shift extends and Cmd toggles, as in Finder (Ctrl-click opens the menu).
void _clickWithModifiers(GalleryController c, String id) {
  final keys = HardwareKeyboard.instance;
  c.selectItem(id, extend: keys.isShiftPressed, toggle: keys.isMetaPressed);
}

/// A conflict prompt or review waiting for its answer.
typedef _ConflictRequest = ({
  Completer<Object?> answer,
  bool review,
  Widget Function() build,
});

/// Main workspace shell integrating cached native macOS `PlatformMenuBar` via
/// [CommandRegistry], keyboard ergonomics, Hybrid Liquid Glass chrome,
/// resizable sidebar, Finder drag-and-drop highlight overlay, smart search
/// popover, actionable OAuth/mount recovery banners, single
/// [GlassOverlayScrollbar], smooth top scroll scrim, 180ms cross-fade view
/// transitions, 120Hz virtualized grid, and VoiceOver / keyboard-only
/// traversal.
class DriveGlassShell extends StatefulWidget {
  const DriveGlassShell({
    super.key,
    required this.controller,
    required this.hostBridge,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  @override
  State<DriveGlassShell> createState() => _DriveGlassShellState();
}

class _DriveGlassShellState extends State<DriveGlassShell> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'search');
  final FocusNode _workspaceFocusNode = FocusNode(debugLabel: 'workspace');
  final LayerLink _searchBarLink = LayerLink();
  final GlobalKey _contentStackKey = GlobalKey(debugLabel: 'content_stack');
  final GlobalKey _searchPopoverKey = GlobalKey(debugLabel: 'search_popover');
  final GlobalKey<_AnimatedSidebarSlotState> _sidebarSlotKey = GlobalKey();

  /// Layout box for the anchored search popover (leftward nudge + clamped max
  /// width/height). Held in a [ValueNotifier] so clamping only updates the
  /// follower subtree without rebuilding the entire shell on animation frames.
  final ValueNotifier<({double shift, double maxWidth, double maxHeight})>
  _searchPopoverLayout = ValueNotifier((
    shift: 0.0,
    maxWidth: double.infinity,
    maxHeight: double.infinity,
  ));
  bool _searchClampScheduled = false;
  Timer? _searchClampFollowUp;
  bool _tasksOpen = false;

  /// The sidebar's collapsed state as the user last set it. The auto rule
  /// changes the visible state below [GlassWindow.sidebarAutoCollapseWidth]
  /// without touching this, so widening the window or closing the preview
  /// restores exactly what the user asked for.
  bool _baseSidebarCollapsed = false;

  /// Whether the shell is inside the narrow class (preview open and window
  /// below the auto-collapse width). A manual choice is scoped to its class:
  /// leaving it re-arms the rule.
  bool _narrowSidebarClass = false;

  /// The user's explicit choice while in the narrow class, until the class
  /// changes again.
  bool? _manualNarrowSidebarChoice;

  /// Guards the listener from mistaking the rule's own change for a user one.
  bool _applyingSidebarRule = false;

  /// The collapsed value as this shell last saw it, whether it set it itself
  /// or the user did. A change against this is a user action.
  bool _lastSeenSidebarCollapsed = false;

  /// One post-frame application of the rule at a time.
  bool _sidebarRuleScheduled = false;

  /// The item the share sheet is open for.
  String? _shareId;

  /// The items the Move to sheet is open for.
  List<String>? _moveIds;

  /// The folders among [_moveIds], taken when the sheet opened.
  Set<String> _moveFolderIds = const <String>{};

  /// Where the items among [_moveIds] sit, taken when the sheet opened.
  Set<String?> _moveParentIds = const <String?>{};

  /// The file the custom thumbnail picker sheet is open for.
  DriveFile? _customThumbFile;
  int _customThumbGeneration = 0;

  /// Conflict prompts waiting for an answer; the first one is shown.
  final List<_ConflictRequest> _conflicts = <_ConflictRequest>[];

  _ConflictRequest? get _conflict => _conflicts.firstOrNull;

  /// Hoisted Trash confirmation dialog (from Cleanup / Duplicates views) so it
  /// dims the entire window with a blurred scrim, traps focus, and sets
  /// [_modalOpen].
  ({String title, List<TrashConfirmationItem> items, Completer<bool> answer})?
  _trashConfirm;

  /// Incremented on arrow-key grid/list navigation so the focused card/row
  /// syncs keyboard focus and scrolls into view.
  final ValueNotifier<int> _keyboardFocusEpoch = ValueNotifier<int>(0);

  late CommandRegistry _commandRegistry;
  StreamSubscription<DroppedFilesEvent>? _droppedFilesSub;
  Timer? _dropOverlayTimer;
  int _droppedFileCount = 0;
  bool _dropHighlightVisible = false;
  bool _commandPaletteOpen = false;

  /// The files Bulk Rename was opened for; it keeps them across selection
  /// and tab changes.
  List<DriveFile> _bulkRenameFiles = const <DriveFile>[];
  bool _bulkRenameOpen = false;
  bool _smartFolderDialogOpen = false;
  SmartFolder? _editingSmartFolder;
  String? _lastActiveTabId;
  String? _lastSearchQuery;
  var _settingsKey = GlobalKey<SettingsSheetState>();
  var _settingsKeyFresh = false;
  Listenable? _boundBrowser;

  /// [AppState.isInitializing] swaps the whole grid; no narrower signal has it.
  late bool _initializing;

  bool get _modalOpen =>
      _conflict != null ||
      _trashConfirm != null ||
      _commandPaletteOpen ||
      _bulkRenameOpen ||
      _smartFolderDialogOpen ||
      _tasksOpen ||
      _shareId != null ||
      _moveIds != null ||
      _customThumbFile != null ||
      widget.controller.settingsOpen;

  @override
  void initState() {
    super.initState();
    _commandRegistry = _createCommandRegistry();
    _lastActiveTabId = widget.controller.activeTab.id;
    _lastSearchQuery = widget.controller.query.searchQuery;
    _baseSidebarCollapsed = widget.controller.sidebarCollapsed;
    _lastSeenSidebarCollapsed = _baseSidebarCollapsed;
    _subscribeDroppedFiles();
    widget.controller.conflictPrompt = _promptConflict;
    widget.controller.app.conflictReviewPrompt = _promptConflictReview;
    _initializing = widget.controller.isInitializing;
    _syncSettingsKey();
    _bindActiveBrowser();
    widget.controller.app.activeBrowser.addListener(_onActiveBrowserChanged);
    widget.controller.app.addListener(_onAppChanged);
    widget.hostBridge.windowChrome.addListener(_onWindowChromeChanged);
  }

  /// Enter Full Screen becomes Exit Full Screen, and the check state of the
  /// arrangements follows the window, so the menu is rebuilt when it moves.
  /// Why files dropped now would be refused, or null.
  String? get _dropRefusal {
    final app = widget.controller.app;
    // Without an UploadService a drop still copies into the mount.
    return app.uploads == null ? null : app.uploadRefusal;
  }

  final GlobalKey _hudKey = GlobalKey();
  final ValueNotifier<double> _hudHeight = ValueNotifier<double>(0);

  /// The size is final only once the frame that changed it is laid out.
  void _measureHud() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _hudHeight.value = _hudKey.currentContext?.size?.height ?? 0;
  });

  void _onWindowChromeChanged() {
    setState(() {});
  }

  CommandRegistry _createCommandRegistry() {
    return CommandRegistry(
      controller: widget.controller,
      onFocusSearch: _focusSearch,
      onToggleSettings: _toggleSettings,
      isEditingText: _isEditingText,
      onToggleTasks: _toggleTasks,
      onOpenCommandPalette: _toggleCommandPalette,
      onOpenBulkRename: _openBulkRenameDialog,
      onOpenNewSmartFolder: _openNewSmartFolderDialog,
      onExportDiagnostics: () =>
          unawaited(widget.controller.exportDiagnostics()),
      isShortcutBlocked: _shortcutBlocked,
      isModalOpen: () => _modalOpen,
      hostBridge: widget.hostBridge,
    );
  }

  /// Text fields keep their keys and modals block the window's commands;
  /// only the shortcut that closes the open modal still runs.
  bool _shortcutBlocked(String id) => switch (id) {
    'app.commandPalette' =>
      _conflict != null || (_modalOpen && !_commandPaletteOpen),
    'app.settings' =>
      _conflict != null || (_modalOpen && !widget.controller.settingsOpen),
    'view.tasks' => _conflict != null || (_modalOpen && !_tasksOpen),
    _ => _modalOpen || _isEditingText(),
  };

  void _toggleCommandPalette() {
    setState(() {
      _commandPaletteOpen = !_commandPaletteOpen;
      if (_commandPaletteOpen) {
        _bulkRenameOpen = false;
        _smartFolderDialogOpen = false;
        widget.controller.closeSettings();
        widget.controller.closeDetails();
        widget.controller.closeSearchPopover();
      }
    });
    if (!_commandPaletteOpen) {
      _workspaceFocusNode.requestFocus();
    }
  }

  void _closeCommandPalette() {
    if (!_commandPaletteOpen) return;
    setState(() => _commandPaletteOpen = false);
    _workspaceFocusNode.requestFocus();
  }

  void _openBulkRenameDialog() {
    final files = widget.controller.selectedFiles;
    if (files.isEmpty) return;
    setState(() {
      _commandPaletteOpen = false;
      _smartFolderDialogOpen = false;
      _bulkRenameFiles = files;
      _bulkRenameOpen = true;
    });
  }

  /// [_bulkRenameFiles] with names refreshed from the results, so a done
  /// rename previews the new names.
  List<DriveFile> _bulkRenameTargets(GalleryController c) {
    final byId = <String, DriveFile>{for (final f in c.videos) f.id: f};
    return <DriveFile>[for (final f in _bulkRenameFiles) byId[f.id] ?? f];
  }

  void _closeBulkRenameDialog() {
    if (!_bulkRenameOpen) return;
    setState(() => _bulkRenameOpen = false);
    _workspaceFocusNode.requestFocus();
  }

  void _openNewSmartFolderDialog() {
    setState(() {
      _commandPaletteOpen = false;
      _bulkRenameOpen = false;
      _editingSmartFolder = null;
      _smartFolderDialogOpen = true;
    });
  }

  void _openEditSmartFolderDialog(SmartFolder folder) {
    setState(() {
      _commandPaletteOpen = false;
      _bulkRenameOpen = false;
      _editingSmartFolder = folder;
      _smartFolderDialogOpen = true;
    });
  }

  void _closeSmartFolderDialog() {
    if (!_smartFolderDialogOpen) return;
    setState(() {
      _smartFolderDialogOpen = false;
      _editingSmartFolder = null;
    });
    _workspaceFocusNode.requestFocus();
  }

  void _subscribeDroppedFiles() {
    _droppedFilesSub = widget.hostBridge.droppedFilesEvents.listen((drop) {
      final paths = drop.filePaths;
      if (!mounted || paths.isEmpty) return;
      _dropOverlayTimer?.cancel();
      setState(() {
        _droppedFileCount = paths.length;
        _dropHighlightVisible = true;
      });
      _dropOverlayTimer = Timer(GlassAmbientMotion.scrollbarFade, () {
        if (!mounted) return;
        setState(() => _dropHighlightVisible = false);
      });
    });
  }

  void _bindActiveBrowser() {
    final next = widget.controller.browser;
    if (identical(_boundBrowser, next)) return;
    _boundBrowser?.removeListener(_syncSearchController);
    _boundBrowser = next;
    next.addListener(_syncSearchController);
  }

  void _onActiveBrowserChanged() {
    _bindActiveBrowser();
    _syncSearchController();
  }

  void _syncSearchController() {
    if (!mounted) return;
    final activeTab = widget.controller.activeTab;
    final tabQuery = activeTab.query.searchQuery;
    if (_lastActiveTabId == activeTab.id && _lastSearchQuery == tabQuery) {
      return;
    }
    final tabChanged = _lastActiveTabId != activeTab.id;
    _lastActiveTabId = activeTab.id;
    _lastSearchQuery = tabQuery;
    final typed = _searchController.text.trim();
    // A debounce catching up to a prefix of what's being typed must not
    // eat keystrokes.
    if (typed != tabQuery &&
        (tabChanged ||
            !_searchFocusNode.hasFocus ||
            // An emptied query is navigation clearing it, not a catch-up.
            tabQuery.isEmpty ||
            !typed.startsWith(tabQuery))) {
      _searchController.value = TextEditingValue(
        text: tabQuery,
        selection: TextSelection.collapsed(offset: tabQuery.length),
      );
    }
  }

  void _syncSettingsKey() {
    // A fresh key per open: the fading-out sheet must not share it on a quick reopen.
    if (!widget.controller.settingsOpen) {
      _settingsKeyFresh = false;
    } else if (!_settingsKeyFresh) {
      _settingsKeyFresh = true;
      _settingsKey = GlobalKey<SettingsSheetState>();
    }
  }

  void _onAppChanged() {
    _syncSettingsKey();
    _bindActiveBrowser();
    _syncSearchController();
    final collapsed = widget.controller.sidebarCollapsed;
    if (!_applyingSidebarRule && collapsed != _lastSeenSidebarCollapsed) {
      _baseSidebarCollapsed = collapsed;
      if (_narrowSidebarClass) _manualNarrowSidebarChoice = collapsed;
    }
    _lastSeenSidebarCollapsed = collapsed;
    if (_initializing == widget.controller.isInitializing) return;
    setState(() => _initializing = !_initializing);
  }

  /// Keeps the sidebar honest at narrow widths: with the preview open there is
  /// no room for both, so the sidebar yields. A manual choice wins until the
  /// width class changes again.
  void _syncSidebarForWidth(BuildContext context) {
    // A plain width comparison, nothing deferred: two attempts at being
    // cleverer than this left the sidebar hollow and then the shell blank.
    final double width = MediaQuery.sizeOf(context).width;
    final narrow =
        widget.controller.previewPanelOpen &&
        widget.controller.activeSection == WorkspaceSection.browser &&
        width < GlassWindow.sidebarAutoCollapseWidth;
    final manualChoice = narrow == _narrowSidebarClass
        ? _manualNarrowSidebarChoice
        : null;
    final want = narrow ? (manualChoice ?? true) : _baseSidebarCollapsed;
    if ((narrow == _narrowSidebarClass &&
            want == widget.controller.sidebarCollapsed) ||
        _sidebarRuleScheduled) {
      return;
    }
    // The change notifies listeners that rebuild this shell, so it cannot run
    // inside build.
    _sidebarRuleScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sidebarRuleScheduled = false;
      if (!mounted) return;
      final current = MediaQuery.sizeOf(context).width;
      final stillNarrow =
          widget.controller.previewPanelOpen &&
          widget.controller.activeSection == WorkspaceSection.browser &&
          current < GlassWindow.sidebarAutoCollapseWidth;
      if (stillNarrow != _narrowSidebarClass) {
        _narrowSidebarClass = stillNarrow;
        _manualNarrowSidebarChoice = null;
      }
      final target = stillNarrow
          ? (_manualNarrowSidebarChoice ?? true)
          : _baseSidebarCollapsed;
      if (target == widget.controller.sidebarCollapsed) return;
      _applyingSidebarRule = true;
      widget.controller.setSidebarCollapsedTransient(target);
      _applyingSidebarRule = false;
      _lastSeenSidebarCollapsed = target;
    });
  }

  @override
  void didUpdateWidget(DriveGlassShell old) {
    super.didUpdateWidget(old);
    if (old.hostBridge != widget.hostBridge) {
      old.hostBridge.windowChrome.removeListener(_onWindowChromeChanged);
      widget.hostBridge.windowChrome.addListener(_onWindowChromeChanged);
    }
    if (old.controller != widget.controller) {
      _commandRegistry = _createCommandRegistry();
      _lastActiveTabId = widget.controller.activeTab.id;
      _lastSearchQuery = widget.controller.query.searchQuery;
      if (old.controller.conflictPrompt == _promptConflict) {
        old.controller.conflictPrompt = null;
      }
      if (old.controller.app.conflictReviewPrompt == _promptConflictReview) {
        old.controller.app.conflictReviewPrompt = null;
      }
      widget.controller.app.conflictReviewPrompt = _promptConflictReview;
      widget.controller.conflictPrompt = _promptConflict;
      old.controller.app.activeBrowser.removeListener(_onActiveBrowserChanged);
      old.controller.app.removeListener(_onAppChanged);
      _boundBrowser?.removeListener(_syncSearchController);
      _boundBrowser = null;
      widget.controller.app.activeBrowser.addListener(_onActiveBrowserChanged);
      widget.controller.app.addListener(_onAppChanged);
      _initializing = widget.controller.isInitializing;
      _syncSettingsKey();
      _bindActiveBrowser();
      _syncSearchController();
    }
    if (old.hostBridge != widget.hostBridge) {
      unawaited(_droppedFilesSub?.cancel());
      _subscribeDroppedFiles();
    }
  }

  @override
  void dispose() {
    _dropOverlayTimer?.cancel();
    unawaited(_droppedFilesSub?.cancel());
    if (widget.controller.conflictPrompt == _promptConflict) {
      widget.controller.conflictPrompt = null;
    }
    if (widget.controller.app.conflictReviewPrompt == _promptConflictReview) {
      widget.controller.app.conflictReviewPrompt = null;
    }
    widget.controller.app.activeBrowser.removeListener(_onActiveBrowserChanged);
    widget.controller.app.removeListener(_onAppChanged);
    _boundBrowser?.removeListener(_syncSearchController);
    _boundBrowser = null;
    widget.hostBridge.windowChrome.removeListener(_onWindowChromeChanged);
    for (final c in _conflicts) {
      c.answer.complete(null);
    }
    _conflicts.clear();
    if (_trashConfirm != null && !_trashConfirm!.answer.isCompleted) {
      _trashConfirm!.answer.complete(false);
    }
    _trashConfirm = null;
    _searchClampFollowUp?.cancel();
    _searchPopoverLayout.dispose();
    _keyboardFocusEpoch.dispose();
    _hudHeight.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _workspaceFocusNode.dispose();
    super.dispose();
  }

  /// Hoists a destructive Trash confirmation dialog into the shell modal layer.
  Future<bool> _requestTrashConfirmation({
    required String title,
    required List<TrashConfirmationItem> items,
  }) {
    if (!mounted) return Future<bool>.value(false);
    final prev = _trashConfirm;
    if (prev != null && !prev.answer.isCompleted) {
      prev.answer.complete(false);
    }
    final answer = Completer<bool>();
    setState(() {
      _trashConfirm = (title: title, items: items, answer: answer);
    });
    return answer.future;
  }

  /// Answers the open confirmation. A dialog passes its own [request], so a
  /// click on one still fading out cannot answer the one that replaced it.
  void _answerTrashConfirm(bool confirmed, {Completer<bool>? request}) {
    final pending = _trashConfirm;
    if (pending == null) return;
    if (request != null && !identical(request, pending.answer)) return;
    setState(() => _trashConfirm = null);
    if (!pending.answer.isCompleted) {
      pending.answer.complete(confirmed);
    }
  }

  /// Shows [ConflictDialog] over any open modal, one prompt at a time;
  /// Cancel, Esc and the scrim answer null.
  Future<ConflictPromptAnswer?> _promptConflict(NameConflict conflict) {
    if (!mounted) return Future<ConflictPromptAnswer?>.value();
    final answer = Completer<ConflictPromptAnswer?>();
    setState(
      () => _conflicts.add((
        answer: answer,
        review: false,
        build: () => _buildConflictDialog(conflict, answer),
      )),
    );
    return answer.future;
  }

  /// Shows [ConflictReview] in the same queue.
  Future<Map<String, ConflictAction>?> _promptConflictReview(
    List<NameConflict> conflicts,
  ) {
    if (!mounted) return Future<Map<String, ConflictAction>?>.value();
    final answer = Completer<Map<String, ConflictAction>?>();
    setState(
      () => _conflicts.add((
        answer: answer,
        review: true,
        build: () => ConflictReview(
          hostBridge: widget.hostBridge,
          conflicts: conflicts,
          onCancel: () => _answerConflict(null, request: answer),
          onResolve: (a) => _answerConflict(a, request: answer),
          onOpen: (c, {required existing}) => unawaited(
            widget.controller.app.openConflictFile(c, existing: existing),
          ),
        ),
      )),
    );
    return answer.future;
  }

  /// Answers the head prompt. A dialog passes its own [request], so a second
  /// click on the one still fading out cannot answer the next prompt.
  void _answerConflict(Object? a, {Completer<Object?>? request}) {
    if (_conflicts.isEmpty) return;
    final pending = _conflicts.first;
    if (request != null && !identical(request, pending.answer)) return;
    setState(() => _conflicts.removeAt(0));
    pending.answer.complete(a);
    // The modal underneath, if any, takes focus back through its scope.
    if (_conflicts.isEmpty && !_modalOpen) _workspaceFocusNode.requestFocus();
  }

  ConflictDialog _buildConflictDialog(
    NameConflict c,
    Completer<ConflictPromptAnswer?> request,
  ) {
    final hasRichMetadata =
        c.incomingSize != null ||
        c.existingSize != null ||
        c.incomingModifiedTime != null ||
        c.existingModifiedTime != null ||
        c.incomingPath != null ||
        c.existingPath != null;

    return ConflictDialog(
      hostBridge: widget.hostBridge,
      thumbsDirPath: widget.controller.libraryService.thumbsDirPath,
      name: c.name,
      existingIsFolder: c.existingIsFolder,
      incomingIsFolder: c.incomingIsFolder,
      existingIsNonEmptyFolder: c.existingIsNonEmptyFolder,
      remaining: c.remaining,
      remainingFiles: (c.remainingFiles > 0 || c.remainingFolders > 0)
          ? c.remainingFiles
          : null,
      remainingFolders: (c.remainingFiles > 0 || c.remainingFolders > 0)
          ? c.remainingFolders
          : null,
      destPathBreadcrumb: c.destPathBreadcrumb,
      isIdentical: c.isIdentical,
      canResumePartial: c.canResumePartial,
      isReadOnlyDestination: c.isReadOnlyDestination,
      isCaseOnlyCollision: c.isCaseOnlyCollision,
      remainingQuotaBytes: c.remainingQuotaBytes,
      isNameTaken: (name) => widget.controller.nameTaken(c.destFolderId, name),
      incoming: hasRichMetadata
          ? ConflictSideMetadata(
              displayName: c.name,
              localPath: c.incomingPath,
              sizeBytes: c.incomingSize,
              modifiedAt: c.incomingModifiedTime,
              widthPx: c.incomingWidth,
              heightPx: c.incomingHeight,
              durationMs: c.incomingDurationMs,
              isCloudOnly: !c.incomingIsLocal,
              isFolder: c.incomingIsFolder,
              mimeType: c.incomingMimeType,
            )
          : null,
      existing: hasRichMetadata
          ? ConflictSideMetadata(
              displayName: c.existingName,
              localPath: c.existingPath,
              fileId: c.existingId,
              sizeBytes: c.existingSize,
              modifiedAt: c.existingModifiedTime,
              widthPx: c.existingWidth,
              heightPx: c.existingHeight,
              durationMs: c.existingDurationMs,
              isCloudOnly: !c.existingIsLocal,
              isFolder: c.existingIsFolder,
              mimeType: c.existingMimeType,
            )
          : null,
      onChoose: (action, all) => _answerConflict((
        action: action,
        applyToAll: all,
        customName: null,
      ), request: request),
      // A typed name fits one item, so "Apply to all" never carries it over.
      onRename: (name, _) => _answerConflict((
        action: ConflictDialogAction.rename,
        applyToAll: false,
        customName: name,
      ), request: request),
      onCancel: () => _answerConflict(null, request: request),
    );
  }

  void _closeSheets() {
    _customThumbGeneration++;
    setState(() {
      _shareId = null;
      _moveIds = null;
      _customThumbFile = null;
    });
    _workspaceFocusNode.requestFocus();
  }

  /// Opens the Move to sheet for everything selected.
  void _moveSelection() {
    final c = widget.controller;
    final ids = c.selectedIds;
    if (ids.isEmpty) return;
    c.closeSettings();
    setState(() {
      _shareId = null;
      _customThumbFile = null;
      _tasksOpen = false;
      _moveIds = ids;
      _moveFolderIds = <String>{for (final f in c.selectedFolders) f.id};
      _moveParentIds = c.parentFolderIdsOf(c.selectedFiles, c.selectedFolders);
    });
  }

  void _openCustomThumbnail(DriveFile file) {
    _customThumbGeneration++;
    widget.controller.closeSettings();
    setState(() {
      _shareId = null;
      _moveIds = null;
      _tasksOpen = false;
      _customThumbFile = file;
    });
  }

  void _focusSearch() {
    widget.controller.closeSettings();
    // ⌘F from Duplicates, Analytics or Cleanup: the results show in the browser.
    widget.controller.app.selectWorkspaceSection(WorkspaceSection.browser);
    widget.controller.openSearchPopover();
    _searchFocusNode.requestFocus();
    _searchController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _searchController.text.length,
    );
  }

  void _openTasks() {
    widget.controller.closeSettings();
    setState(() => _tasksOpen = true);
  }

  void _closeTasks() {
    setState(() => _tasksOpen = false);
    _workspaceFocusNode.requestFocus();
  }

  void _toggleTasks() => _tasksOpen ? _closeTasks() : _openTasks();

  void _applySearchQuery(String query, {bool saveHistory = false}) {
    _searchController.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    widget.controller.setSearchQueryImmediate(query, saveHistory: saveHistory);
  }

  void _submitSearch(String value) {
    widget.controller.setSearchQueryImmediate(value, saveHistory: true);
    widget.controller.closeSearchPopover();
    _workspaceFocusNode.requestFocus();
  }

  void _clearSearch() {
    _searchController.clear();
    widget.controller.clearSearchImmediately();
    widget.controller.closeSearchPopover();
    if (_searchFocusNode.hasFocus) {
      _workspaceFocusNode.requestFocus();
    }
  }

  /// Re-measures the anchored search popover on the next frame and once more
  /// after the search capsule's width expansion settles (no continuous polling).
  void _scheduleSearchPopoverClamp({bool withFollowUp = false}) {
    if (!_searchClampScheduled) {
      _searchClampScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback(_clampSearchPopover);
    }
    if (withFollowUp) {
      _searchClampFollowUp?.cancel();
      _searchClampFollowUp = Timer(
        GlassEnvironment.motionOf(context).base +
            const Duration(milliseconds: 30),
        () {
          if (mounted && widget.controller.searchPopoverOpen) {
            _scheduleSearchPopoverClamp();
            WidgetsBinding.instance.scheduleFrame();
          }
        },
      );
    }
  }

  /// Measures the laid-out popover against the content area and updates only
  /// [_searchPopoverLayout] so the shell never rebuilds mid-animation.
  void _clampSearchPopover(Duration _) {
    _searchClampScheduled = false;
    if (!mounted || !widget.controller.searchPopoverOpen) return;
    final area = _contentStackKey.currentContext?.findRenderObject();
    final box = _searchPopoverKey.currentContext?.findRenderObject();
    if (area is! RenderBox || box is! RenderBox) return;
    if (!area.hasSize || !box.hasSize || !box.attached) return;
    final cur = _searchPopoverLayout.value;
    final origin = box.localToGlobal(Offset.zero, ancestor: area);
    final left = origin.dx - cur.shift;
    final overflow =
        left + box.size.width - (area.size.width - GlassSpace.windowInset);
    final shift = -math.min(
      math.max(0.0, overflow),
      math.max(0.0, left - GlassSpace.windowInset),
    );
    final maxWidth = math.max(
      0.0,
      area.size.width - GlassSpace.windowInset * 2,
    );
    final maxHeight = math.max(
      0.0,
      area.size.height - origin.dy - GlassSpace.windowInset,
    );
    if ((shift - cur.shift).abs() < 0.5 &&
        (maxWidth - cur.maxWidth).abs() < 0.5 &&
        (maxHeight - cur.maxHeight).abs() < 0.5) {
      return;
    }
    _searchPopoverLayout.value = (
      shift: shift,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
  }

  void _closeSearchPopover() {
    widget.controller.closeSearchPopover();
    if (_searchFocusNode.hasFocus) {
      _workspaceFocusNode.requestFocus();
    }
  }

  void _requestCloseSettings() {
    final state = _settingsKey.currentState;
    if (state != null) {
      state.requestClose();
    } else {
      widget.controller.closeSettings();
    }
  }

  void _toggleSettings() {
    if (widget.controller.settingsOpen) {
      _requestCloseSettings();
    } else {
      widget.controller.openSettings();
    }
  }

  void _handleEscape() {
    final controller = widget.controller;
    if (_conflict != null) {
      _answerConflict(null);
      return;
    }
    if (_trashConfirm != null) {
      _answerTrashConfirm(false);
      return;
    }
    if (_commandPaletteOpen) {
      _closeCommandPalette();
      return;
    }
    if (_bulkRenameOpen) {
      _closeBulkRenameDialog();
      return;
    }
    if (_smartFolderDialogOpen) {
      _closeSmartFolderDialog();
      return;
    }
    if (controller.settingsOpen) {
      _requestCloseSettings();
      return;
    }
    if (_shareId != null || _moveIds != null || _customThumbFile != null) {
      _closeSheets();
      return;
    }
    if (_tasksOpen) {
      _closeTasks();
      return;
    }
    if (controller.searchPopoverOpen &&
        _searchController.text.isEmpty &&
        controller.query.searchQuery.isEmpty) {
      _closeSearchPopover();
      return;
    }
    if (_searchController.text.isNotEmpty ||
        controller.query.searchQuery.isNotEmpty ||
        _searchFocusNode.hasFocus) {
      _clearSearch();
      return;
    }
    controller.clearSelection();
  }

  bool _isEditingText() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return false;
    if (primary == _searchFocusNode) return true;
    final ctx = primary.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// The workspace itself or something in the grid (a card) has focus.
  bool _workspaceOwnsFocus(FocusNode node) {
    if (node.hasPrimaryFocus) return true;
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null &&
        ctx.findAncestorWidgetOfExactType<_GalleryContentGrid>() != null;
  }

  KeyEventResult _handleWorkspaceKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      // Esc in another text field (e.g. the preview tag field) is that field's.
      if (!_modalOpen &&
          _isEditingText() &&
          !_searchFocusNode.hasPrimaryFocus) {
        return KeyEventResult.ignored;
      }
      _handleEscape();
      return KeyEventResult.handled;
    }

    if (_isEditingText() || _modalOpen) {
      return KeyEventResult.ignored;
    }

    final keys = HardwareKeyboard.instance;
    if (keys.isMetaPressed || keys.isControlPressed || keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    // A focused button or field elsewhere keeps its own Return and Space.
    if (!_workspaceOwnsFocus(node)) return KeyEventResult.ignored;

    final controller = widget.controller;
    if (controller.activeSection != WorkspaceSection.browser) {
      return KeyEventResult.ignored;
    }
    final extend = keys.isShiftPressed;
    final (int, int)? arrow = switch (key) {
      LogicalKeyboardKey.arrowRight => (0, 1),
      LogicalKeyboardKey.arrowLeft => (0, -1),
      LogicalKeyboardKey.arrowDown => (1, 0),
      LogicalKeyboardKey.arrowUp => (-1, 0),
      _ => null,
    };
    if (arrow != null) {
      controller.moveSelection(
        deltaRow: arrow.$1,
        deltaCol: arrow.$2,
        extend: extend,
      );
      _keyboardFocusEpoch.value++;
      return KeyEventResult.handled;
    }
    // Holding Return or Space must not open or preview again and again.
    if (event is KeyRepeatEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final focus = controller.selection.focus;
      // A ⌘-click that deselected an item leaves the focus on it.
      if (focus != null && controller.selection.contains(focus)) {
        final focusedVideo = controller.videos
            .where((v) => v.id == focus)
            .firstOrNull;
        if (focusedVideo != null) {
          unawaited(controller.openFile(focusedVideo));
          return KeyEventResult.handled;
        }
        if (controller.subfolders.any((f) => f.id == focus) &&
            controller.query.scope != LibraryScope.trash) {
          controller.navigateToFolder(focus);
          return KeyEventResult.handled;
        }
      }
      final selected = controller.selectedVideo;
      if (selected != null) {
        unawaited(controller.openFile(selected));
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.space) {
      if (controller.selectedIds.isNotEmpty ||
          controller.selectedVideo != null) {
        unawaited(controller.quickLookSelection());
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// The Home folder tree for Move to, rooted at My Drive.
  FolderNode _folderRoot(GalleryController c) {
    FolderNode node(DriveFolder f) => FolderNode(
      id: f.id,
      name: f.name,
      children: <FolderNode>[for (final ch in f.children) node(ch)],
    );
    final tree = c.folderTree;
    return FolderNode(
      id: tree?.rootId ?? 'root',
      name: 'My Drive',
      children: <FolderNode>[
        for (final f in tree?.folders ?? const <DriveFolder>[]) node(f),
      ],
    );
  }

  bool _detailsPinned(GalleryController c) =>
      c.activeSection == WorkspaceSection.browser &&
      !c.previewPanelOpen &&
      c.detailsPinned;

  /// Below this window width a docked panel would leave the grid one column.
  static const double _dockDetailsMinWidth = GlassWindow.panelDockMinWidth;

  /// Jointly clamps sidebar width against available window width so sidebar +
  /// preview panel never starve the main workspace on narrow windows.
  double _sidebarMaxWidth(BuildContext context, GalleryController c) {
    final winW = MediaQuery.sizeOf(context).width;
    final previewOpen =
        c.previewPanelOpen && c.activeSection == WorkspaceSection.browser;
    final previewReserve = previewOpen
        ? GalleryController.minPreviewPanelWidth + GlassSpace.windowInset
        : 0.0;
    final minWorkspace = math.max(
      _minWorkspaceWidth,
      c.cardMinWidth + GlassSpace.lgPlus * 2,
    );
    return math.max(
      GalleryController.minSidebarWidth,
      math.min(
        GalleryController.maxSidebarWidth,
        winW - previewReserve - minWorkspace - GlassSpace.windowInset * 2,
      ),
    );
  }

  /// Widest the preview panel may be: the window less the clamped sidebar, its
  /// insets and one grid column.
  double _previewMaxWidth(BuildContext context, GalleryController c) {
    final effectiveSidebar = c.sidebarCollapsed
        ? 0.0
        : math.min(c.sidebarWidth, _sidebarMaxWidth(context, c)) +
              GlassSpace.windowInset * 2;
    final oneColumn = math.max(
      _minWorkspaceWidth,
      c.cardMinWidth + GlassSpace.lgPlus * 2,
    );
    return math.max(
      GalleryController.minPreviewPanelWidth,
      MediaQuery.sizeOf(context).width -
          effectiveSidebar -
          GlassSpace.windowInset -
          oneColumn,
    );
  }

  /// Whether the details panel keeps its own gutter beside the grid. The
  /// answer never depends on the selection, so a click cannot reflow the
  /// grid under the pointer: wide windows always reserve it, narrow ones
  /// never do and float the panel over the grid instead.
  bool _detailsReserveSpace(BuildContext context, GalleryController c) =>
      _detailsPinned(c) &&
      MediaQuery.sizeOf(context).width >= _dockDetailsMinWidth;

  /// Room the floating preview takes from the grid, so no column hides under it.
  double _floatingPreviewInset(BuildContext context, GalleryController c) =>
      c.previewPanelOpen &&
          c.activeSection == WorkspaceSection.browser &&
          MediaQuery.sizeOf(context).width < GlassWindow.panelDockMinWidth
      ? math.min(c.previewPanelWidth, _previewMaxWidth(context, c)) +
            GlassSpace.windowInset
      : 0;

  static const ValueKey<String> _detailsOpenKey = ValueKey<String>(
    'details_open',
  );

  final GlobalKey _previewPanelKey = GlobalKey();

  /// The preview panel, docked or floating: the same State either way, so a
  /// half-typed tag survives the window crossing the dock width.
  Widget _previewPanel(BuildContext context, GalleryController controller) =>
      PreviewPanel(
        key: _previewPanelKey,
        controller: controller,
        hostBridge: widget.hostBridge,
        onOpenBulkRename: _openBulkRenameDialog,
        maxWidth: _previewMaxWidth(context, controller),
      );

  /// The File / Folder details panel, or null.
  Widget? _detailsPanel(GalleryController c, DriveGlassPalette palette) {
    if (!_detailsPinned(c)) return null;
    final overrideFolder = c.inspectedFolderOverride;
    final folders = overrideFolder != null
        ? <SubfolderCard>[overrideFolder]
        : c.selectedFolders;
    final files = overrideFolder != null
        ? const <DriveFile>[]
        : c.selectedFiles;
    // Floating over a narrow window, it shows only for a selection or inspected folder.
    if (folders.isEmpty && files.isEmpty && !_detailsReserveSpace(context, c)) {
      return null;
    }
    final count = folders.length + files.length;
    final inTrash =
        overrideFolder == null && c.query.scope == LibraryScope.trash;
    final ids = overrideFolder != null
        ? <String>[overrideFolder.id]
        : c.selectedIds;
    final file = count == 1 ? files.firstOrNull : null;
    final folder = count == 1 ? folders.firstOrNull : null;
    FileSyncState sync(String id, {bool webOnly = false}) => inTrash
        ? FileSyncState.inTrash
        : c.pendingIds.contains(id)
        ? FileSyncState.saving
        : webOnly
        ? FileSyncState.webOnly
        : FileSyncState.synced;
    final item = file != null
        ? FileDetailsData(
            id: file.id,
            name: file.name,
            location: file.inMyDrive
                ? parentFolderLabel(file.relPath)
                : 'Shared with me',
            modified: formatIsoDateTime(file.modifiedTime),
            sizeBytes: file.size,
            sync: sync(file.id, webOnly: !file.inMyDrive),
            thumbnailScore: file.thumbScore,
          )
        : folder != null
        ? FileDetailsData(
            id: folder.id,
            name: folder.name,
            location: parentFolderLabel(folder.relPath),
            modified: folder.modifiedTime.isNotEmpty
                ? formatIsoDateTime(folder.modifiedTime)
                : '—',
            sizeBytes: folder.totalBytes > 0 ? folder.totalBytes : null,
            itemCount: folder.videoCount,
            isFolder: true,
            sync: sync(folder.id),
          )
        : null;
    final bool folderGenericArt =
        folder != null && c.folderUsesGenericArt(folder.id);
    final Widget preview;
    if (file != null) {
      if (file.isVideo || file.isImage) {
        preview = ThumbnailImage(
          thumbsDirPath: c.libraryService.thumbsDirPath,
          videoId: file.id,
          hasThumb: file.hasThumb,
          isPortrait: file.isPortrait,
          targetLogicalWidth: FileDetailsPanel.width,
        );
      } else if (file.hasThumb || ThumbnailImage.hasLanded(file.id)) {
        preview = ThumbnailImage(
          thumbsDirPath: c.libraryService.thumbsDirPath,
          videoId: file.id,
          hasThumb: file.hasThumb,
          targetLogicalWidth: FileDetailsPanel.width,
          fallback: GlassFileArtwork(file: file, palette: palette),
        );
      } else {
        preview = GlassFileArtwork(file: file, palette: palette);
      }
    } else if (folder != null) {
      if (folderGenericArt || folder.previewVideoIds.isEmpty) {
        preview = LiquidGlassFolderArt(
          seed: folder.name.hashCode ^ folder.id.hashCode,
          folderName: folder.name,
          palette: palette,
        );
      } else {
        preview = FolderPreviewMosaic(
          previews: folder.previewVideoIds,
          thumbsDirPath: c.libraryService.thumbsDirPath,
          tileWidth: folder.previewVideoIds.length <= 1
              ? FileDetailsPanel.width
              : FileDetailsPanel.width / 2,
          palette: palette,
        );
      }
    } else {
      preview = ColoredBox(
        color: palette.cardInsetSurface,
        child: Center(
          child: Icon(
            Icons.folder_rounded,
            size: GlassControl.iconPreview,
            color: palette.textTertiary,
          ),
        ),
      );
    }
    final id = item?.id;
    return FileDetailsPanel(
      hostBridge: widget.hostBridge,
      preview: preview,
      item: item,
      count: count,
      totalBytes:
          files.fold<int>(0, (sum, f) => sum + f.size) +
          folders.fold<int>(0, (sum, f) => sum + f.totalBytes),
      inTrash: inTrash,
      onRename: id == null || inTrash
          ? null
          : (name) => unawaited(c.renameItem(id, name)),
      onShare: id == null || !c.canShare
          ? null
          : () => setState(() => _shareId = id),
      // A folder from sidebar Get Info may not be in the current results,
      // where downloadItem looks.
      onDownload: id == null
          ? null
          : () => unawaited(
              folder != null ? c.downloadFolder(folder) : c.downloadItem(id),
            ),
      onMoveTo: inTrash || c.fileOps == null
          ? null
          : () => setState(() {
              _moveIds = ids;
              _moveFolderIds = <String>{for (final f in folders) f.id};
              _moveParentIds = c.parentFolderIdsOf(files, folders);
            }),
      // Drive cannot copy folders.
      onCopy: inTrash || folders.isNotEmpty || c.fileOps == null
          ? null
          : () => unawaited(c.copyItems(<String>[for (final f in files) f.id])),
      onTrash: c.fileOps == null ? null : () => unawaited(c.trashItems(ids)),
      onRestore: c.fileOps == null
          ? null
          : () => unawaited(c.restoreItems(ids)),
      onChooseThumbnail:
          file != null && !inTrash && (file.isVideo || file.isImage)
          ? () => _openCustomThumbnail(file)
          : null,
      onOpenInNewTab: folder != null && !inTrash
          ? () => c.openFolderInNewTab(folder.id)
          : null,
      useGenericFolderArt: folderGenericArt,
      onToggleGenericFolderArt: folder == null
          ? null
          : () => c.toggleFolderGenericArt(folder.id, folderName: folder.name),
      onClose: c.closeDetails,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    // A tab switch rebuilds everything; otherwise each part listens narrowly.
    // Any scroll, in a sheet or panel as much as the grid, holds background
    // maintenance so it cannot compete with the frames being drawn.
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        final span = SpanProbe.begin('scroll.notify');
        try {
          if (n is ScrollStartNotification) {
            controller.taskCentre.setScrolling(true);
          } else if (n is ScrollEndNotification) {
            controller.taskCentre.setScrolling(false);
          }
          return false;
        } finally {
          span?.end();
        }
      },
      child: _buildShell(controller),
    );
  }

  Widget _buildShell(GalleryController controller) {
    return ListenableBuilder(
      listenable: controller.app.activeBrowser,
      builder: (context, _) {
        final browser = controller.browser;
        final grid = ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[
            browser.contentVersion,
            controller.app.density,
            controller.app.activeSectionNotifier,
            controller.app.phase7DataVersion,
          ]),
          builder: (context, _) => _buildGridLayer(controller),
        );
        return ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[browser, controller.app]),
          // An identical child: neither app chrome nor a selection change
          // rebuilds the grid. Cards hear the selection themselves.
          child: grid,
          builder: (context, gridChild) => _buildChrome(
            context,
            Padding(
              padding: EdgeInsets.only(
                right: _detailsReserveSpace(context, controller)
                    ? _detailsInset
                    : _floatingPreviewInset(context, controller),
              ),
              child: gridChild,
            ),
          ),
        );
      },
    );
  }

  Widget _buildGridLayer(GalleryController controller) {
    final section = controller.activeSection;
    final Widget content;
    if (section == WorkspaceSection.duplicates) {
      content = _buildDuplicatesLayer(controller);
    } else if (section == WorkspaceSection.analytics) {
      content = _buildAnalyticsLayer(controller);
    } else if (section == WorkspaceSection.cleanup) {
      content = _buildCleanupLayer(controller);
    } else {
      final activeTab = controller.activeTab;
      final viewKey = controller.browser.viewKey;
      final switchKey =
          'tab_${activeTab.id}:$viewKey:${controller.query.smartFolderId ?? ''}';
      content = _GalleryContentGrid(
        key: ValueKey<String>(switchKey),
        viewKey: viewKey,
        tabId: activeTab.id,
        topChromeHeight: _topChromeHeight,
        controller: controller,
        hostBridge: widget.hostBridge,
        keyboardFocusEpoch: _keyboardFocusEpoch,
        onClearSearch: _clearSearch,
        onChooseThumbnail: _openCustomThumbnail,
        onOpenBulkRename: _openBulkRenameDialog,
        onMoveSelection: _moveSelection,
      );
    }
    return AnimatedSwitcher(
      duration: GlassEnvironment.motionOf(context).base,
      switchInCurve: GlassMotion.standard,
      switchOutCurve: GlassMotion.exit,
      // A view fading out takes no clicks or keys, so a confirmation in it
      // cannot fire after the section changed. Every child gets the same
      // wrapper, keyed like the child, so the outgoing one keeps its State.
      layoutBuilder: _inputGatedSwitcherLayout,
      child: content,
    );
  }

  static Widget _inputGatedSwitcherLayout(
    Widget? current,
    List<Widget> previous,
  ) => Stack(
    alignment: Alignment.center,
    children: <Widget>[
      for (final child in previous) _inputGate(child, active: false),
      if (current != null) _inputGate(current, active: true),
    ],
  );

  static Widget _inputGate(Widget child, {required bool active}) {
    return IgnorePointer(
      key: child.key,
      ignoring: !active,
      child: ExcludeFocus(excluding: !active, child: child),
    );
  }

  Widget _buildDuplicatesLayer(GalleryController controller) {
    final scan = controller.duplicateScan;
    final queued = controller.hashCheckQueuedGroupIds;
    final groupMap = <String, DuplicateGroup>{
      for (final g in scan?.groups ?? const <DuplicateGroup>[]) g.id: g,
    };
    final groups = <DuplicateGroupItem>[
      for (final g in scan?.groups ?? const <DuplicateGroup>[])
        DuplicateGroupItem(
          id: g.id,
          tier: switch (g.confidence) {
            DuplicateConfidence.confirmedIdentical =>
              DuplicateTier.confirmedIdentical,
            DuplicateConfidence.probable => DuplicateTier.probable,
            DuplicateConfidence.visuallySimilar =>
              DuplicateTier.visuallySimilar,
          },
          reclaimableBytes: g.reclaimableBytes,
          keeperReason: g.keeperReason,
          canVerifyHash: !g.checksumVerified,
          hashVerificationQueued: queued.contains(g.id),
          files: <DuplicateFileItem>[
            for (final f in g.files)
              DuplicateFileItem(
                id: f.id,
                name: f.name,
                relPath: f.relPath,
                sizeBytes: f.size,
                modifiedTime: f.modifiedTime,
                isRecommendedKeeper: f.id == g.recommendedKeeperId,
                keeperReason: f.id == g.recommendedKeeperId
                    ? g.keeperReason
                    : null,
                shared: f.shared,
                starred: f.starred,
                resolutionLabel: f.isVideo ? f.resolutionLabel : '',
              ),
          ],
        ),
    ];
    return ValueListenableBuilder<({int done, int total, String label})?>(
      valueListenable: controller.app.duplicateTrashProgress,
      builder: (context, trashProgress, _) => DuplicatesView(
        key: const Key('workspace_duplicates_view'),
        topInset:
            TabStrip.height +
            GlassSpace.xsPlus +
            GlassToolbar.height +
            GlassSpace.xl,
        hostBridge: widget.hostBridge,
        groups: groups,
        isLoading: controller.isLoadingDuplicates && scan == null,
        loadFailed: controller.duplicatesLoadFailed,
        isRescanning: controller.isLoadingDuplicates,
        trashProgress: trashProgress,
        lastSynced: scan?.lastSync ?? controller.stats?.lastSync,
        scanElapsedMs: scan?.elapsedMs,
        onRescan: () =>
            unawaited(controller.loadDuplicates(notifyOnComplete: true)),
        onSyncNow: () => unawaited(controller.triggerSync()),
        onVerifyHash: (item) {
          final raw = groupMap[item.id];
          if (raw != null) unawaited(controller.queueDuplicateHashCheck(raw));
        },
        onRequestTrashConfirmation: _requestTrashConfirmation,
        onMoveToTrash: (ids) async {
          // The toast already says why; the throw keeps the checkboxes.
          if (!await controller.trashConfirmedDuplicates(ids)) {
            throw const DuplicateTrashFailed();
          }
        },
        onOpenFile: (id) {
          final file = <DriveFile?>[
            for (final g in scan?.groups ?? const <DuplicateGroup>[])
              for (final f in g.files)
                if (f.id == id) f,
          ].firstOrNull;
          if (file != null) unawaited(controller.openFile(file));
        },
      ),
    );
  }

  Widget _buildAnalyticsLayer(GalleryController controller) {
    final report = controller.storageAnalytics;
    final snaps = controller.storageSnapshots;
    final quota = report?.quota ?? controller.driveQuota;
    final data = report == null
        ? null
        : StorageAnalyticsData(
            totalIndexedBytes: report.totalBytes,
            totalFiles: report.totalFiles,
            totalFolders: report.totalFolders,
            lastSynced: report.lastSync ?? controller.stats?.lastSync,
            loadElapsedMs: report.elapsedMs,
            quota: quota == null
                ? null
                : StorageQuotaInfo(
                    usedBytes: quota.usageBytes,
                    limitBytes: quota.limitBytes ?? 0,
                    driveBytes: quota.usageInDriveBytes,
                    trashBytes: quota.usageInDriveTrashBytes,
                    fetchedAt: quota.fetchedAt.toIso8601String(),
                  ),
            categories: <StorageCategorySlice>[
              for (final c in report.categories)
                StorageCategorySlice(
                  name: c.label,
                  bytes: c.totalBytes,
                  fileCount: c.fileCount,
                ),
            ],
            resolutionTiers: <ResolutionTierSlice>[
              for (final r in report.resolutionTiers)
                ResolutionTierSlice(
                  label: r.tier,
                  bytes: r.totalBytes,
                  fileCount: r.fileCount,
                ),
            ],
            topFolders: <TopFolderSlice>[
              for (final f in report.topFolders)
                TopFolderSlice(
                  folderId: f.folderId,
                  name: f.name,
                  relPath: f.relPath,
                  bytes: f.totalBytes,
                  fileCount: f.totalFiles,
                ),
            ],
            monthlyGrowth: <AnalyticsMonthlyPoint>[
              for (final m in report.monthlyGrowth)
                AnalyticsMonthlyPoint(
                  month: m.month,
                  bytes: m.addedBytes,
                  fileCount: m.fileCount,
                ),
            ],
            dailySnapshots: <DailySnapshotPoint>[
              for (final s in snaps)
                DailySnapshotPoint(
                  date: s.label.isNotEmpty
                      ? s.label
                      : s.createdAt.toIso8601String().substring(0, 10),
                  totalBytes: s.totalBytes,
                  fileCount: s.totalFiles,
                ),
            ],
          );
    return AnalyticsView(
      key: const Key('workspace_analytics_view'),
      topInset:
          TabStrip.height +
          GlassSpace.xsPlus +
          GlassToolbar.height +
          GlassSpace.xl,
      data: data,
      isLoading: controller.isLoadingAnalytics && data == null,
      loadFailed: controller.analyticsLoadFailed,
      isRefreshing: controller.isLoadingAnalytics,
      onSyncNow: () => unawaited(controller.triggerSync()),
      onRefresh: () =>
          unawaited(controller.loadStorageAnalytics(notifyOnComplete: true)),
      onOpenFolder: controller.navigateToFolder,
    );
  }

  Widget _buildCleanupLayer(GalleryController controller) {
    final report = controller.cleanupReport;
    // Count, copies and bytes all describe the same confirmed groups.
    final confirmed = <DuplicateGroup>[
      for (final g in report?.duplicates.groups ?? const <DuplicateGroup>[])
        if (g.checksumVerified &&
            g.confidence == DuplicateConfidence.confirmedIdentical)
          g,
    ];
    final data = report == null
        ? null
        : CleanupAssistantData(
            duplicateGroupCount: confirmed.length,
            duplicateRedundantCount: confirmed.fold<int>(
              0,
              (s, g) => s + g.removableFiles.length,
            ),
            duplicateReclaimableBytes: confirmed.fold<int>(
              0,
              (s, g) => s + g.reclaimableBytes,
            ),
            emptyFolders: <EmptyFolderEntry>[
              for (final f in report.emptyFolders)
                EmptyFolderEntry(id: f.id, name: f.name, relPath: f.relPath),
            ],
            transientArtifacts: <TransientArtifactEntry>[
              for (final a in report.transientArtifacts)
                TransientArtifactEntry(
                  id: a.id,
                  name: a.name,
                  relPath: a.relPath,
                  sizeBytes: a.size,
                ),
            ],
            vfsCacheBytes: report.vfsCacheBytes,
            vfsCachePolicy: controller.mountStatus?.vfsCachePolicy ?? '',
            thumbCacheBytes: report.thumbnailCacheBytes,
            thumbFileCount: report.thumbnailCacheFiles,
            driveTrashBytes: report.driveTrashBytes,
            driveTrashCount: report.driveTrashCount,
            lastSynced: report.lastSync ?? controller.stats?.lastSync,
            largestFiles: <CleanupInfoFileEntry>[
              for (final f in report.largestFiles)
                CleanupInfoFileEntry(
                  id: f.id,
                  name: f.name,
                  relPath: f.relPath,
                  sizeBytes: f.size,
                  modifiedTime: f.modifiedTime,
                ),
            ],
            oldestFiles: <CleanupInfoFileEntry>[
              for (final f in report.oldestFiles)
                CleanupInfoFileEntry(
                  id: f.id,
                  name: f.name,
                  relPath: f.relPath,
                  sizeBytes: f.size,
                  modifiedTime: f.modifiedTime,
                ),
            ],
          );
    return CleanupView(
      key: const Key('workspace_cleanup_view'),
      topInset:
          TabStrip.height +
          GlassSpace.xsPlus +
          GlassToolbar.height +
          GlassSpace.xl,
      hostBridge: widget.hostBridge,
      data: data,
      isLoading: controller.isLoadingCleanup && data == null,
      loadFailed: controller.cleanupLoadFailed,
      isRefreshing: controller.isLoadingCleanup,
      isClearingVfs: controller.isClearingCache,
      isClearingThumbs: controller.isClearingThumbCache,
      onReviewDuplicates: () =>
          controller.selectWorkspaceSection(WorkspaceSection.duplicates),
      onClearVfsCache: () => unawaited(controller.clearVfsStreamingCache()),
      onClearThumbnailCache: () => unawaited(controller.clearThumbnailCache()),
      onViewTrashScope: () => controller.selectScope(LibraryScope.trash),
      onOpenDriveTrash: () => unawaited(
        widget.hostBridge.openUrl('https://drive.google.com/drive/trash'),
      ),
      onSyncNow: () => unawaited(controller.triggerSync()),
      onRefresh: () =>
          unawaited(controller.loadCleanupAssistant(notifyOnComplete: true)),
      onInspectFile: (id) {
        final file = <DriveFile?>[
          ...?report?.largestFiles,
          ...?report?.oldestFiles,
        ].where((f) => f?.id == id).firstOrNull;
        if (file != null) unawaited(controller.openFile(file));
      },
      onRequestTrashConfirmation: _requestTrashConfirmation,
      onMoveToTrash: (ids) async {
        await controller.trashEmptyFolders(ids);
      },
      // Stale temporaries are ordinary Drive files, not folders: the generic
      // Trash path moves them and Reload Cleanup shows the result.
      onTrashTransientArtifacts: (ids) async {
        await controller.trashTransientArtifacts(ids);
      },
    );
  }

  /// Everything but the grid, which arrives as [grid].
  Widget _buildChrome(BuildContext context, Widget grid) {
    final controller = widget.controller;
    final palette = DriveGlassPalette.of(context);
    final details = _detailsPanel(controller, palette);
    final currentLocationName = controller.breadcrumbs.isNotEmpty
        ? controller.breadcrumbs.last.name
        : scopeDisplayName(controller.query.scope);
    const double topChromeHeight = _topChromeHeight;

    Widget? activeModal;
    VoidCallback? modalDismiss;
    var modalKey = 'none';
    var modalSemanticLabel = 'Dialog';
    // Sheets that hold a draft opt out: a stray barrier click must not throw
    // typed text or a half-built rule set away.
    var modalDismissOnBarrierTap = true;
    final pendingConflict = _conflict;
    final shareId = _shareId;
    final moveIds = _moveIds;
    final customThumbFile = _customThumbFile;
    if (_commandPaletteOpen) {
      modalKey = 'command_palette';
      modalDismiss = _closeCommandPalette;
      modalSemanticLabel = 'Command Palette dialog';
      activeModal = CommandPalette(
        registry: _commandRegistry,
        hostBridge: widget.hostBridge,
        onClose: _closeCommandPalette,
      );
    } else if (_smartFolderDialogOpen) {
      modalDismissOnBarrierTap = false;
      modalKey = 'smart_folder_${_editingSmartFolder?.id ?? 'new'}';
      modalDismiss = _closeSmartFolderDialog;
      modalSemanticLabel = _editingSmartFolder != null
          ? 'Edit Smart Folder dialog'
          : 'New Smart Folder dialog';
      activeModal = SmartFolderDialog(
        hostBridge: widget.hostBridge,
        existingFolder: _editingSmartFolder,
        availableTags: controller.allTags
            .map((t) => t.name)
            .toList(growable: false),
        // A throw keeps the dialog, and its draft, open.
        onSave: (folder) async {
          if (await controller.saveSmartFolder(folder) == null) {
            throw const _SmartFolderSaveFailed();
          }
        },
        onDelete: (id) async {
          if (!await controller.deleteSmartFolder(id)) {
            throw const _SmartFolderSaveFailed();
          }
        },
        onClose: _closeSmartFolderDialog,
      );
    } else if (_bulkRenameOpen) {
      modalDismissOnBarrierTap = false;
      modalKey = 'bulk_rename';
      modalDismiss = _closeBulkRenameDialog;
      modalSemanticLabel = 'Bulk Rename dialog';
      activeModal = BulkRenameDialog(
        files: _bulkRenameTargets(controller),
        hostBridge: widget.hostBridge,
        onLoadSiblingNames: controller.loadSiblingNames,
        onPreview: controller.previewBulkRename,
        onExecute: controller.executeBulkRename,
        onUndo: controller.undoLastBulkRename,
        canUndo: controller.canUndoBulkRename,
        onClose: _closeBulkRenameDialog,
        libraryRevision: controller.browser.queryResult,
      );
    } else if (controller.settingsOpen) {
      modalKey = 'settings';
      modalDismiss = _requestCloseSettings;
      modalSemanticLabel = 'Glass Drive Settings dialog';
      activeModal = SettingsSheet(
        key: _settingsKey,
        controller: controller,
        hostBridge: widget.hostBridge,
      );
    } else if (shareId != null) {
      modalDismissOnBarrierTap = false;
      modalKey = 'share_$shareId';
      modalDismiss = _closeSheets;
      modalSemanticLabel = 'Share dialog';
      activeModal = _ShareSheetHost(
        controller: controller,
        hostBridge: widget.hostBridge,
        itemId: shareId,
        onClose: _closeSheets,
      );
    } else if (moveIds != null) {
      modalDismissOnBarrierTap = false;
      modalKey = 'move';
      modalDismiss = _closeSheets;
      modalSemanticLabel = 'Move to folder dialog';
      activeModal = MoveToSheet(
        hostBridge: widget.hostBridge,
        root: _folderRoot(controller),
        parentFolderIds: _moveParentIds,
        movingFolderIds: _moveFolderIds,
        onMove: (dest) {
          _closeSheets();
          unawaited(controller.moveItems(moveIds, dest));
        },
        onCancel: _closeSheets,
      );
    } else if (customThumbFile != null) {
      final generation = _customThumbGeneration;
      modalDismissOnBarrierTap = false;
      modalKey = 'custom_thumb_${customThumbFile.id}_$generation';
      modalDismiss = _closeSheets;
      modalSemanticLabel = 'Choose Thumbnail dialog';
      activeModal = _CustomThumbnailSheetHost(
        controller: controller,
        hostBridge: widget.hostBridge,
        file: customThumbFile,
        isCancelled: () =>
            _customThumbGeneration != generation ||
            !identical(_customThumbFile, customThumbFile),
        onClose: _closeSheets,
      );
    } else if (_trashConfirm != null) {
      final confirm = _trashConfirm!;
      modalKey = 'trash_confirm_${confirm.hashCode}';
      modalDismiss = () => _answerTrashConfirm(false, request: confirm.answer);
      modalSemanticLabel = '${confirm.title} confirmation dialog';
      // GlassModalScrim takes focus on open and the host restores it.
      activeModal = TrashConfirmationDialog(
        hostBridge: widget.hostBridge,
        title: confirm.title,
        items: confirm.items,
        onCancel: () => _answerTrashConfirm(false, request: confirm.answer),
        onConfirm: () => _answerTrashConfirm(true, request: confirm.answer),
      );
    } else if (_tasksOpen) {
      modalKey = 'tasks';
      modalDismiss = _closeTasks;
      modalSemanticLabel = 'Tasks dialog';
      activeModal = TaskPanel(
        controller: controller,
        hostBridge: widget.hostBridge,
        onClose: _closeTasks,
      );
    }

    _syncSidebarForWidth(context);
    final sidebarMaxW = _sidebarMaxWidth(context, controller);
    final effectiveSidebarWidth = controller.sidebarCollapsed
        ? 0.0
        : math.min(controller.sidebarWidth, sidebarMaxW);
    final windowWidth = MediaQuery.sizeOf(context).width;
    // A docked preview at the minimum window leaves the grid under one card,
    // so below the dock threshold it floats over the grid instead.
    final previewOpen =
        controller.previewPanelOpen &&
        controller.activeSection == WorkspaceSection.browser;
    final previewDocked =
        previewOpen && windowWidth >= GlassWindow.panelDockMinWidth;
    final previewWidth =
        math.min(
          controller.previewPanelWidth,
          _previewMaxWidth(context, controller),
        ) +
        GlassSpace.windowInset;
    if (controller.searchPopoverOpen) {
      _scheduleSearchPopoverClamp(withFollowUp: true);
    }

    return PlatformMenuBar(
      menus: _commandRegistry.getPlatformMenus(),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => _commandRegistry.handleShortcut(event),
        child: Focus(
          focusNode: _workspaceFocusNode,
          autofocus: true,
          onKeyEvent: _handleWorkspaceKeyEvent,
          child: Scaffold(
            backgroundColor: palette.canvasBackground,
            // Orders the workspace before the toasts that float over it.
            body: FocusTraversalGroup(
              policy: OrderedTraversalPolicy(),
              child: Stack(
                children: <Widget>[
                  FocusTraversalOrder(
                    order: const NumericFocusOrder(1),
                    child: TickerMode(
                      enabled: activeModal == null && pendingConflict == null,
                      child: ExcludeFocus(
                        excluding: _modalOpen,
                        child: FocusTraversalGroup(
                          policy: OrderedTraversalPolicy(),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              FocusTraversalOrder(
                                order: const NumericFocusOrder(1),
                                child: _AnimatedSidebarSlot(
                                  key: _sidebarSlotKey,
                                  collapsed: controller.sidebarCollapsed,
                                  child: GlassSidebar(
                                    controller: controller,
                                    hostBridge: widget.hostBridge,
                                    maxWidth: sidebarMaxW,
                                    onCreateSmartFolder:
                                        _openNewSmartFolderDialog,
                                    onEditSmartFolder:
                                        _openEditSmartFolderDialog,
                                  ),
                                ),
                              ),
                              _SettledContentPane(
                                sidebarSlot: _sidebarSlotKey,
                                child: Stack(
                                  key: _contentStackKey,
                                  children: <Widget>[
                                    FocusTraversalOrder(
                                      order: const NumericFocusOrder(3),
                                      child: Semantics(
                                        container: true,
                                        label: 'Library content',
                                        child: grid,
                                      ),
                                    ),
                                    Positioned(
                                      top: topChromeHeight + GlassSpace.xl,
                                      right: GlassSpace.windowInset,
                                      bottom: GlassSpace.windowInset,
                                      child: FocusTraversalOrder(
                                        order: const NumericFocusOrder(4),
                                        child: AnimatedSwitcher(
                                          duration: GlassEnvironment.motionOf(
                                            context,
                                          ).surface,
                                          reverseDuration:
                                              GlassEnvironment.motionOf(context)
                                                  .base,
                                          // The panel's content fades; its glass
                                          // stays opaque, so the inspector never
                                          // paints tint-only while it slides in.
                                          // The preview panel takes this
                                          // panel's place at once, so a details
                                          // panel still on its way out would
                                          // slide across it: it leaves at once.
                                          transitionBuilder:
                                              (child, animation) =>
                                                  controller.previewPanelOpen &&
                                                      child.key ==
                                                          _detailsOpenKey
                                                  ? const SizedBox.shrink()
                                                  : GlassSurfaceTransition(
                                                      animation: animation,
                                                      slideFrom: const Offset(
                                                        0.16,
                                                        0,
                                                      ),
                                                      enterScale: 1.0,
                                                      exitScale: 1.0,
                                                      child: child,
                                                    ),
                                          layoutBuilder:
                                              _inputGatedSwitcherLayout,
                                          child: details == null
                                              ? const SizedBox.shrink(
                                                  key: ValueKey<String>(
                                                    'details_closed',
                                                  ),
                                                )
                                              : SizedBox(
                                                  key: _detailsOpenKey,
                                                  height: double.infinity,
                                                  child: details,
                                                ),
                                        ),
                                      ),
                                    ),
                                    // Progressive top fade scrim so scrolled thumbnails melt
                                    // softly behind the floating Liquid Glass tab strip & toolbar.
                                    Positioned(
                                      top: 0,
                                      left: 0,
                                      right: 0,
                                      height: topChromeHeight + GlassSpace.xxl,
                                      child: IgnorePointer(
                                        child: ValueListenableBuilder<bool>(
                                          valueListenable:
                                              widget.hostBridge.windowActive,
                                          builder: (context, windowActive, _) => DecoratedBox(
                                            key: Key(
                                              windowActive
                                                  ? 'content_top_scroll_scrim'
                                                  : 'inactive_window_chrome',
                                            ),
                                            decoration: BoxDecoration(
                                              gradient: LinearGradient(
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                                colors: <Color>[
                                                  palette.canvasBackground
                                                      .withValues(
                                                        alpha: windowActive
                                                            ? GlassAlpha
                                                                  .chromeScrim
                                                                  .top
                                                            : (GlassAlpha
                                                                          .chromeScrim
                                                                          .top +
                                                                      0.18)
                                                                  .clamp(
                                                                    0.0,
                                                                    1.0,
                                                                  ),
                                                      ),
                                                  palette.canvasBackground.withValues(
                                                    alpha: windowActive
                                                        ? GlassAlpha
                                                              .chromeScrim
                                                              .upper
                                                        : (GlassAlpha
                                                                      .chromeScrim
                                                                      .upper +
                                                                  0.12)
                                                              .clamp(0.0, 1.0),
                                                  ),
                                                  palette.canvasBackground
                                                      .withValues(
                                                        alpha: GlassAlpha
                                                            .chromeScrim
                                                            .lower,
                                                      ),
                                                  palette.canvasBackground
                                                      .withValues(alpha: 0.0),
                                                ],
                                                stops: const <double>[
                                                  0.0,
                                                  0.48,
                                                  0.78,
                                                  1.0,
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    // Tap-outside detector to close smart search popover cleanly.
                                    if (controller.searchPopoverOpen)
                                      Positioned.fill(
                                        child: GestureDetector(
                                          key: const Key(
                                            'search_popover_backdrop',
                                          ),
                                          behavior: HitTestBehavior.translucent,
                                          onTap: _closeSearchPopover,
                                        ),
                                      ),
                                    // Floating Liquid Glass Tab Strip + Toolbar header stack.
                                    // The strip clears the traffic lights when
                                    // the sidebar is hidden. Its inset rides the
                                    // sidebar's own animation, so the tabs and
                                    // the sidebar edge move as one.
                                    Positioned(
                                      top: GlassSpace.windowInset,
                                      left: GlassSpace.mdPlus,
                                      right: GlassSpace.windowInset,
                                      // The gap beside the traffic lights
                                      // drags and zooms the window like the
                                      // rest of the title bar.
                                      child: GestureDetector(
                                        key: const Key(
                                          'titlebar_gap_drag_region',
                                        ),
                                        onPanStart: (_) => unawaited(
                                          widget.hostBridge.performWindowDrag(),
                                        ),
                                        child: TitlebarDoubleClickRegion(
                                          hostBridge: widget.hostBridge,
                                          child: _SidebarLinkedInset(
                                            sidebarSlot: _sidebarSlotKey,
                                            collapsed:
                                                controller.sidebarCollapsed,
                                            // Full screen has no traffic lights.
                                            inset:
                                                widget
                                                    .hostBridge
                                                    .windowChrome
                                                    .value
                                                    .isFullScreen
                                                ? 0
                                                : _trafficLightsInset -
                                                      GlassSpace.mdPlus,
                                            child: FocusTraversalOrder(
                                              order: const NumericFocusOrder(
                                                1.5,
                                              ),
                                              child: TabStrip(
                                                tabs: controller.tabs,
                                                activeTabIndex:
                                                    controller.activeTabIndex,
                                                canReopenClosedTab: controller
                                                    .canReopenClosedTab,
                                                hostBridge: widget.hostBridge,
                                                onSelectTab:
                                                    controller.selectTab,
                                                onNewTab: controller.newTab,
                                                onCloseTab: controller.closeTab,
                                                onDuplicateTab:
                                                    controller.duplicateTab,
                                                onReorderTab:
                                                    controller.reorderTab,
                                                onReopenClosedTab:
                                                    controller.reopenClosedTab,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top:
                                          GlassSpace.windowInset +
                                          TabStrip.height +
                                          GlassSpace.xsPlus,
                                      left: GlassSpace.mdPlus,
                                      right: GlassSpace.windowInset,
                                      child: FocusTraversalOrder(
                                        order: const NumericFocusOrder(2),
                                        child: GlassToolbar(
                                          controller: controller,
                                          hostBridge: widget.hostBridge,
                                          searchController: _searchController,
                                          searchFocusNode: _searchFocusNode,
                                          onClearSearch: _clearSearch,
                                          onSubmitSearch: _submitSearch,
                                          onOpenCommandPalette:
                                              _toggleCommandPalette,
                                          searchBarLink: _searchBarLink,
                                        ),
                                      ),
                                    ),
                                    // Smart search popover under the search capsule's left
                                    // edge; clamped via ValueListenableBuilder so layout
                                    // adjustments never rebuild the shell mid-animation.
                                    Positioned(
                                      top: 0,
                                      left: 0,
                                      child: FocusTraversalOrder(
                                        order: const NumericFocusOrder(2.5),
                                        child:
                                            ValueListenableBuilder<
                                              ({
                                                double shift,
                                                double maxWidth,
                                                double maxHeight,
                                              })
                                            >(
                                              valueListenable:
                                                  _searchPopoverLayout,
                                              builder: (context, box, child) =>
                                                  CompositedTransformFollower(
                                                    link: _searchBarLink,
                                                    showWhenUnlinked: false,
                                                    targetAnchor:
                                                        Alignment.bottomLeft,
                                                    offset: Offset(
                                                      box.shift,
                                                      GlassSpace.sm,
                                                    ),
                                                    child: ConstrainedBox(
                                                      constraints:
                                                          BoxConstraints(
                                                            maxWidth:
                                                                box.maxWidth,
                                                            maxHeight:
                                                                box.maxHeight,
                                                          ),
                                                      child: child,
                                                    ),
                                                  ),
                                              child: KeyedSubtree(
                                                key: _searchPopoverKey,
                                                child: AnimatedSwitcher(
                                                  duration:
                                                      GlassEnvironment.motionOf(
                                                        context,
                                                      ).base,
                                                  reverseDuration:
                                                      GlassEnvironment.motionOf(
                                                        context,
                                                      ).fast,
                                                  transitionBuilder:
                                                      (child, animation) =>
                                                          GlassSurfaceTransition(
                                                            animation:
                                                                animation,
                                                            slideFrom:
                                                                const Offset(
                                                                  0,
                                                                  -0.035,
                                                                ),
                                                            alignment: Alignment
                                                                .topLeft,
                                                            enterScale: 0.97,
                                                            child: child,
                                                          ),
                                                  child:
                                                      controller
                                                          .searchPopoverOpen
                                                      ? RepaintBoundary(
                                                          key:
                                                              const ValueKey<
                                                                String
                                                              >(
                                                                'search_popover_open',
                                                              ),
                                                          child: SearchPopover(
                                                            controller:
                                                                controller,
                                                            hostBridge: widget
                                                                .hostBridge,
                                                            searchController:
                                                                _searchController,
                                                            onApplyQuery: (q) =>
                                                                _applySearchQuery(
                                                                  q,
                                                                  saveHistory: q
                                                                      .isNotEmpty,
                                                                ),
                                                            onClose:
                                                                _closeSearchPopover,
                                                          ),
                                                        )
                                                      : const SizedBox.shrink(
                                                          key: ValueKey<String>(
                                                            'search_popover_closed',
                                                          ),
                                                        ),
                                                ),
                                              ),
                                            ),
                                      ),
                                    ),
                                    Positioned(
                                      // The panel insets itself.
                                      top:
                                          topChromeHeight +
                                          GlassSpace.xl -
                                          GlassSpace.windowInset,
                                      right: 0,
                                      bottom: 0,
                                      child: _PreviewSlot(
                                        open: previewOpen && !previewDocked,
                                        elsewhere: previewDocked,
                                        child: FocusTraversalOrder(
                                          key: const Key(
                                            'preview_panel_overlay',
                                          ),
                                          order: const NumericFocusOrder(4.5),
                                          child: _previewPanel(
                                            context,
                                            controller,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: GlassSpace.lg,
                                      right: details == null
                                          ? GlassSpace.lg
                                          : _detailsInset + GlassSpace.lg,
                                      bottom: GlassSpace.lg,
                                      child: FocusTraversalOrder(
                                        order: const NumericFocusOrder(5),
                                        child: Align(
                                          alignment: Alignment.bottomRight,
                                          child:
                                              NotificationListener<
                                                SizeChangedLayoutNotification
                                              >(
                                                onNotification: (_) {
                                                  _measureHud();
                                                  return true;
                                                },
                                                child:
                                                    SizeChangedLayoutNotifier(
                                                      child: FloatingHud(
                                                        key: _hudKey,
                                                        controller: controller,
                                                        hostBridge:
                                                            widget.hostBridge,
                                                        onOpenTaskPanel:
                                                            _openTasks,
                                                      ),
                                                    ),
                                              ),
                                        ),
                                      ),
                                    ),
                                    // Drop-target highlight while files hover, and
                                    // for a moment once they are dropped.
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: ValueListenableBuilder<int>(
                                          valueListenable: widget
                                              .hostBridge
                                              .hoveringFileCount,
                                          builder: (context, hovering, _) =>
                                              AnimatedSwitcher(
                                                duration:
                                                    GlassEnvironment.motionOf(
                                                      context,
                                                    ).base,
                                                child:
                                                    hovering > 0 ||
                                                        // A refused drop is answered by its toast.
                                                        (_dropHighlightVisible &&
                                                            _dropRefusal ==
                                                                null)
                                                    ? _DropTargetHighlightOverlay(
                                                        key: const Key(
                                                          'drop_target_overlay',
                                                        ),
                                                        fileCount: hovering > 0
                                                            ? hovering
                                                            : _droppedFileCount,
                                                        hovering: hovering > 0,
                                                        refusal: _dropRefusal,
                                                        destinationLabel:
                                                            currentLocationName,
                                                        topChromeHeight:
                                                            topChromeHeight,
                                                        palette: palette,
                                                        hostBridge:
                                                            widget.hostBridge,
                                                      )
                                                    : const SizedBox.shrink(),
                                              ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              // Gives its column back at once; the panel then
                              // leaves over the grid, as the details panel does.
                              SizedBox(
                                width: previewDocked ? previewWidth : 0,
                                child: OverflowBox(
                                  alignment: Alignment.centerRight,
                                  minWidth: 0,
                                  maxWidth: previewWidth,
                                  child: _PreviewSlot(
                                    open: previewDocked,
                                    elsewhere: previewOpen && !previewDocked,
                                    // Never shown with the details panel (order 4).
                                    child: FocusTraversalOrder(
                                      order: const NumericFocusOrder(4.5),
                                      child: _previewPanel(context, controller),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Spring-animated modal overlay with blurred scrim, BlockSemantics,
                  // closed-loop focus trapping, and focus restoration.
                  Positioned.fill(
                    child: GlassModalHost(
                      blocked: pendingConflict != null,
                      modal: activeModal != null
                          ? GlassModalScrim(
                              key: ValueKey<String>(modalKey),
                              semanticLabel: modalSemanticLabel,
                              dismissOnBarrierTap: modalDismissOnBarrierTap,
                              onDismiss: modalDismiss!,
                              child: activeModal,
                            )
                          : null,
                    ),
                  ),
                  // Above the modal so the modal's State and draft survive.
                  Positioned.fill(
                    child: GlassModalHost(
                      modal: pendingConflict != null
                          ? GlassModalScrim(
                              key: ObjectKey(pendingConflict.answer),
                              semanticLabel: 'Name conflict dialog',
                              // A stray click must not drop a page of answers.
                              dismissOnBarrierTap: !pendingConflict.review,
                              onDismiss: () => _answerConflict(
                                null,
                                request: pendingConflict.answer,
                              ),
                              child: pendingConflict.build(),
                            )
                          : null,
                    ),
                  ),
                  // Toasts paint over every modal so errors stay readable, avoiding
                  // collision with FloatingHud on narrow/medium windows.
                  ListenableBuilder(
                    listenable: Listenable.merge(<Listenable>[
                      controller.app.hudVisible,
                      _hudHeight,
                    ]),
                    builder: (context, child) {
                      final hudVisible = controller.app.hudVisible.value;
                      final toastLeft = controller.sidebarCollapsed
                          ? GlassSpace.lg
                          : effectiveSidebarWidth + GlassSpace.lg;
                      final narrowForBoth =
                          hudVisible &&
                          (windowWidth - toastLeft) < _toastBesideHudMinWidth;
                      return AnimatedPositioned(
                        duration: GlassEnvironment.motionOf(context).slow,
                        curve: GlassMotion.standard,
                        left: toastLeft,
                        right: hudVisible && !narrowForBoth
                            ? GlassControl.hudMaxWidth + GlassSpace.xl
                            : GlassSpace.lg,
                        bottom: narrowForBoth
                            ? GlassSpace.lg + _hudHeight.value + GlassSpace.sm
                            : GlassSpace.lg,
                        child: child!,
                      );
                    },
                    child: FocusTraversalOrder(
                      order: const NumericFocusOrder(6),
                      child: ExcludeFocus(
                        excluding: pendingConflict != null,
                        child: ExcludeSemantics(
                          excluding: pendingConflict != null,
                          child: IgnorePointer(
                            ignoring: pendingConflict != null,
                            child: ValueListenableBuilder<List<GalleryToast>>(
                              valueListenable: controller.app.toasts,
                              builder: (context, toasts, _) => _ToastStack(
                                toasts: toasts,
                                palette: palette,
                                onDismiss: controller.dismissToast,
                                onAction: controller.runToastAction,
                              ),
                            ),
                          ),
                        ),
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

class _SmartFolderSaveFailed implements Exception {
  const _SmartFolderSaveFailed();

  @override
  String toString() => 'The smart folder was not saved. Try again.';
}

class _DropTargetHighlightOverlay extends StatelessWidget {
  const _DropTargetHighlightOverlay({
    super.key,
    required this.fileCount,
    required this.hovering,
    required this.refusal,
    required this.destinationLabel,
    required this.topChromeHeight,
    required this.palette,
    required this.hostBridge,
  });

  final int fileCount;
  final bool hovering;

  /// Why files cannot be dropped here, or null.
  final String? refusal;
  final String destinationLabel;
  final double topChromeHeight;
  final DriveGlassPalette palette;
  final HostPlatformBridge hostBridge;

  @override
  Widget build(BuildContext context) {
    final files = '$fileCount ${fileCount == 1 ? 'file' : 'files'}';
    final label =
        refusal ??
        (hovering
            ? 'Drop to add $files to $destinationLabel'
            : 'Importing $files into $destinationLabel');
    final color = refusal == null ? palette.accent : palette.statusRed;

    return Semantics(
      liveRegion: true,
      label: label,
      child: IgnorePointer(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            GlassSpace.mdPlus,
            topChromeHeight + GlassSpace.xl,
            GlassSpace.mdPlus,
            GlassSpace.mdPlus,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color.withValues(alpha: GlassAlpha.dropTargetFill),
              borderRadius: BorderRadius.circular(GlassRadii.panel),
              border: Border.all(color: color, width: GlassControl.focusRing),
              boxShadow: GlassElevation.glow(color),
            ),
            child: Center(
              child: GlassSurface(
                hostBridge: hostBridge,
                variant: GlassVariant.hud,
                elevated: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.xl,
                    vertical: GlassSpace.mdPlus,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        refusal == null
                            ? Icons.file_upload_rounded
                            : Icons.block_rounded,
                        size: GlassControl.iconRow,
                        color: color,
                      ),
                      const SizedBox(width: GlassSpace.smPlus),
                      Text(
                        label,
                        style: GlassText.title(color: palette.textPrimary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GalleryContentGrid extends StatefulWidget {
  const _GalleryContentGrid({
    super.key,
    required this.viewKey,
    required this.tabId,
    required this.topChromeHeight,
    required this.controller,
    required this.hostBridge,
    required this.keyboardFocusEpoch,
    required this.onClearSearch,
    required this.onChooseThumbnail,
    required this.onOpenBulkRename,
    required this.onMoveSelection,
  });

  /// `scope:folderId` this grid shows; keys its saved scroll offset.
  final String viewKey;
  final String tabId;
  final double topChromeHeight;
  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final ValueListenable<int> keyboardFocusEpoch;
  final VoidCallback onClearSearch;
  final ValueChanged<DriveFile> onChooseThumbnail;
  final VoidCallback onOpenBulkRename;

  /// Opens the Move to sheet for the current selection.
  final VoidCallback onMoveSelection;

  @override
  State<_GalleryContentGrid> createState() => _GalleryContentGridState();
}

class _GalleryContentGridState extends State<_GalleryContentGrid> {
  final ScrollController _scrollController = ScrollController();

  /// Set once this view's own results arrived and its saved offset (if any)
  /// was applied; nothing is saved before that.
  bool _restored = false;

  /// Last offset over this view's own results, saved on dispose.
  double? _offset;

  /// Keyboard reveal shared by this gallery's rows and cards.
  final KeyboardReveal _reveal = KeyboardReveal();

  /// The folder section's grid, and the grid or list of the files after it.
  final GlobalKey _foldersSliverKey = GlobalKey();
  final GlobalKey _itemsSliverKey = GlobalKey();

  late Listenable _folderArtListenable;
  late Listenable _loadErrorListenable;

  void _syncListenables() {
    final c = widget.controller;
    _folderArtListenable = Listenable.merge(<Listenable>[
      c.app.genericFolderArt,
      c.app.genericArtFolderIds,
    ]);
    _loadErrorListenable = Listenable.merge(<Listenable>[c.app, c.browser]);
  }

  @override
  void initState() {
    super.initState();
    _syncListenables();
    widget.keyboardFocusEpoch.addListener(_onKeyboardNavigate);
    _cardWidth = widget.controller.browser.cardMinWidth
      ..addListener(_onCardWidth);
    _search = widget.controller.query.searchQuery;
  }

  late final ValueNotifier<double> _cardWidth;
  double _availableWidth = 0;
  double _spacing = 0;
  late String _search;

  int _columnsFor(double width) =>
      math.max(1, ((width + _spacing) / (_cardWidth.value + _spacing)).floor());

  /// The slider changes nothing until it changes the column count.
  void _onCardWidth() {
    if (mounted && _columnsFor(_availableWidth) != _gridColumns) {
      setState(() {});
    }
  }

  int? _gridColumns;

  @override
  void didUpdateWidget(_GalleryContentGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.keyboardFocusEpoch != widget.keyboardFocusEpoch) {
      _syncListenables();
    }
    if (oldWidget.keyboardFocusEpoch != widget.keyboardFocusEpoch) {
      oldWidget.keyboardFocusEpoch.removeListener(_onKeyboardNavigate);
      widget.keyboardFocusEpoch.addListener(_onKeyboardNavigate);
    }
  }

  /// Arrow navigation landed on an item: once the cards have rebuilt, an
  /// item outside the cache extent is scrolled in by index so it mounts, and
  /// only that mount takes focus.
  void _onKeyboardNavigate() {
    final epoch = widget.keyboardFocusEpoch.value;
    _reveal.arm(epoch);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollToNavigated(epoch);
      // The jump lays out next frame; whatever did not mount by then never
      // takes focus.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _reveal.disarm(epoch),
      );
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  void _scrollToNavigated(int epoch) {
    if (epoch != widget.keyboardFocusEpoch.value ||
        !_scrollController.hasClients) {
      return;
    }
    final c = widget.controller;
    final id = c.selection.focus;
    if (id == null) return;
    final mixed = !c.query.foldersFirst;
    final items = mixed ? c.browser.mixedItems : c.videos;
    var index = items.indexWhere((f) => f.id == id);
    var sliver = _itemsSliverKey.currentContext;
    if (index < 0 && !mixed) {
      index = c.subfolders.indexWhere((f) => f.id == id);
      sliver = _foldersSliverKey.currentContext;
    }
    if (index < 0 || sliver == null) return;
    final extent = KeyboardReveal.extentOf(sliver, index);
    if (extent == null) return;
    final (start, end) = extent;
    final position = _scrollController.position;
    final built =
        end >= position.pixels - _galleryCacheExtent &&
        start <=
            position.pixels + position.viewportDimension + _galleryCacheExtent;
    // A built item reveals itself (animated); only an unbuilt one needs the
    // jump that mounts it.
    if (built) return;
    final to = KeyboardReveal.offsetToReveal(
      position,
      _reveal.insets,
      start,
      end,
    );
    if (to != null) _scrollController.jumpTo(to);
  }

  /// The empty-gallery menu, on the same native menu as the cards: New
  /// Folder, Paste, Sort By and Get Info.
  Future<void> _showBackgroundMenu(Offset position) async {
    final controller = widget.controller;
    final sort = controller.query.sort;
    final action = await widget.hostBridge.showNativeContextMenu(
      position: position,
      items: <NativeMenuEntry>[
        NativeMenuEntry(
          id: 'new_folder',
          title: 'New Folder',
          enabled: controller.newFolderRefusal == null,
          shortcut: '⇧⌘N',
        ),
        NativeMenuEntry(
          id: 'paste',
          title: 'Paste Files',
          enabled:
              controller.activeSection == WorkspaceSection.browser &&
              CommandMenuState.pasteAllowed(controller),
          shortcut: '⌘V',
        ),
        const NativeMenuEntry.separator(),
        NativeMenuEntry(
          id: 'sort_by',
          title: 'Sort By',
          children: <NativeMenuEntry>[
            for (final option in VideoSort.values)
              NativeMenuEntry(
                id: 'sort:${option.apiKey}',
                title: option.label,
                checked: option == sort,
              ),
            const NativeMenuEntry.separator(),
            NativeMenuEntry(
              id: 'folders_first',
              title: 'Keep Folders First',
              checked: controller.foldersFirst,
            ),
          ],
        ),
        NativeMenuEntry(
          id: 'get_info',
          title: 'Get Info',
          enabled: !controller.selection.isEmpty,
          shortcut: '⌘I',
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'new_folder':
        unawaited(controller.newFolder());
      case 'paste':
        unawaited(controller.pasteFilesFromPasteboard());
      case 'folders_first':
        controller.toggleFoldersFirst();
      case 'get_info':
        final video = controller.selectedVideo;
        if (video != null) {
          controller.openInspector(video);
        } else if (!controller.selection.isEmpty) {
          controller.showDetails();
        }
      case final String id when id.startsWith('sort:'):
        final picked = VideoSort.values
            .where((s) => s.apiKey == id.substring('sort:'.length))
            .firstOrNull;
        if (picked != null) controller.setSort(picked);
    }
  }

  bool get _ownResults =>
      widget.controller.browser.resultViewKey == widget.viewKey;

  bool get _canSave =>
      _restored && _ownResults && widget.controller.query.searchQuery.isEmpty;

  /// Jumps to the saved offset after the frame that lays out this view's
  /// own results (stale ones from the previous view would clamp it).
  void _restoreOnce() {
    if (_restored || !_ownResults) return;
    _restored = true;
    final saved = widget.controller.browser.scrollOffsets[widget.viewKey];
    if (saved == null || widget.controller.query.searchQuery.isNotEmpty) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final max = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(saved.clamp(0.0, max));
    });
  }

  int? _columns;
  double _rowStride = 0;

  /// Keeps the same videos in view when the column count changes (a panel
  /// opened or closed, the window or the cards were resized). The pixel
  /// offset alone would then show rows far from where the user was.
  // shortcut: counts every scrolled pixel as video rows, so a folder section
  // above the videos puts it off by part of a row; anchor on an item if seen.
  void _reanchor(int columns, double rowStride) {
    final oldColumns = _columns, oldStride = _rowStride;
    _columns = columns;
    _rowStride = rowStride;
    if (oldColumns == null ||
        oldStride <= 0 ||
        !_scrollController.hasClients ||
        (oldColumns == columns && (oldStride - rowStride).abs() < 0.01)) {
      return;
    }
    // Only what lies past the header and folders scales with the rows.
    final sliver = _itemsSliverKey.currentContext?.findRenderObject();
    final lead = sliver is RenderSliver
        ? sliver.constraints.precedingScrollExtent
        : 0.0;
    final position = _scrollController.position;
    if (position.pixels <= lead) return;
    _correctTo(
      lead +
          (position.pixels - lead) /
              oldStride *
              oldColumns /
              columns *
              rowStride,
    );
  }

  /// Moves the list during a build. That sends no scroll notification, so
  /// [_offset] is read again once the layout has settled it.
  void _correctTo(double pixels) {
    _scrollController.position.correctPixels(pixels);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _canSave && _scrollController.hasClients) {
        _offset = _scrollController.offset;
      }
    });
  }

  bool _onScroll(ScrollNotification n) {
    final c = widget.controller;
    if (n is ScrollStartNotification) {
      c.taskCentre.setScrolling(true);
    } else if (n is ScrollEndNotification) {
      c.taskCentre.setScrolling(false);
    }
    if (n.depth == 0 && _canSave) {
      _offset = n.metrics.pixels;
      if (n is ScrollEndNotification && c.activeTab.id == widget.tabId) {
        c.saveActiveScrollOffset(n.metrics.pixels, forViewKey: widget.viewKey);
      }
    }
    return false;
  }

  @override
  void dispose() {
    // The scroll position is already detached here, so use the last offset.
    final offset = _offset;
    if (offset != null && widget.controller.activeTab.id == widget.tabId) {
      widget.controller.saveActiveScrollOffset(
        offset,
        forViewKey: widget.viewKey,
      );
    }
    widget.keyboardFocusEpoch.removeListener(_onKeyboardNavigate);
    _cardWidth.removeListener(_onCardWidth);
    _scrollController.dispose();
    super.dispose();
  }

  String _mountedFolderPath(SubfolderCard folder) {
    final mountRoot = widget.controller.libraryService.mountDirPath;
    if (folder.relPath.isEmpty) return p.normalize(mountRoot);
    return p.join(mountRoot, folder.relPath);
  }

  @override
  Widget build(BuildContext context) {
    final span = SpanProbe.begin('grid.build');
    try {
      return _build(context);
    } finally {
      span?.end();
    }
  }

  Widget _build(BuildContext context) {
    final controller = widget.controller;
    final hostBridge = widget.hostBridge;
    _restoreOnce();
    final palette = DriveGlassPalette.of(context);
    final density = controller.density.value;
    // A newly opened view shows skeletons until its own results land.
    final showSkeleton =
        controller.isInitializing ||
        (controller.isLoadingVideos && !_ownResults);
    final subfolders = controller.subfolders;
    final mixed = !controller.query.foldersFirst;
    final videos = mixed ? controller.browser.mixedItems : controller.videos;
    final foldersById = {for (final folder in subfolders) folder.id: folder};
    final total =
        (controller.queryResult?.total ?? controller.videos.length) +
        (mixed ? subfolders.length : 0);
    final matchedTerms = controller.matchedTerms;
    final showFolderPath =
        controller.query.scope != LibraryScope.myDrive ||
        controller.query.recursive ||
        controller.query.searchQuery.isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        const horizontalPadding = GlassSpace.lgPlus;
        final gridSpacing = density.gridSpacing;
        final availableWidth = math.max(
          1.0,
          constraints.maxWidth - (horizontalPadding * 2),
        );

        _availableWidth = availableWidth;
        _spacing = gridSpacing;
        final videoCrossAxisCount = _columnsFor(availableWidth);
        _gridColumns = videoCrossAxisCount;
        controller.updateGridCrossAxisCount(videoCrossAxisCount);

        final dpr = MediaQuery.devicePixelRatioOf(context);
        double snap(double v) => (v * dpr).roundToDouble() / dpr;
        final actualVideoCardWidth =
            (availableWidth - gridSpacing * (videoCrossAxisCount - 1)) /
            videoCrossAxisCount;
        final videoThumbHeight = snap(actualVideoCardWidth * 9 / 16);
        final hasAnyTags = controller.browser.anyFileHasTags;
        final textScaleFactor = math.max(
          1.0,
          MediaQuery.textScalerOf(context).scale(GlassType.body) /
              GlassType.body,
        );
        final rawVideoMetaHeight =
            (showFolderPath ? density.metaHeightWithPath : density.metaHeight) +
            (hasAnyTags ? _cardLineRowHeight : 0.0);
        final videoMetaHeight =
            density.metaInset * 2 +
            (rawVideoMetaHeight - density.metaInset * 2) * textScaleFactor;
        final folderMetaHeight =
            density.metaInset * 2 + _cardLineRowHeight * textScaleFactor;
        final videoCardExtent =
            videoThumbHeight +
            (mixed && subfolders.isNotEmpty
                ? math.max(videoMetaHeight, folderMetaHeight)
                : videoMetaHeight);

        final asList = controller.viewMode == GalleryViewMode.list;
        _reanchor(
          asList ? 1 : videoCrossAxisCount,
          asList
              ? scaledRowExtent(context, density.listRowHeight)
              : videoCardExtent + gridSpacing,
        );
        // New search results start at the top.
        final search = controller.query.searchQuery;
        if (search != _search && !controller.isLoadingVideos) {
          _search = search;
          if (_scrollController.hasClients) {
            _correctTo(0);
          }
        }

        final folderCrossAxisCount = math.max(
          1,
          ((availableWidth + gridSpacing) / (_folderCardMinWidth + gridSpacing))
              .floor(),
        );
        controller.updateFolderCrossAxisCount(folderCrossAxisCount);
        final actualFolderCardWidth =
            (availableWidth - gridSpacing * (folderCrossAxisCount - 1)) /
            folderCrossAxisCount;
        final folderCardExtent =
            snap(actualFolderCardWidth * 9 / 16) + folderMetaHeight;

        final selection = controller.selection;
        final listMode = controller.viewMode == GalleryViewMode.list;
        final inTrash = controller.query.scope == LibraryScope.trash;

        // The list rows share the grid card's context menu.
        FileMenuSpec menuSpec(DriveFile file) => FileMenuSpec(
          video: file,
          selected: selection.contains(file.id),
          selectedCount: controller.browser.selectedFileCount,
          selectedItemCount: selection.length,
          // Live: a right-click selects the row just before the spec is built.
          selectedVideoCount: controller.browser.selectedVideoCount,
          hostBridge: hostBridge,
          onSelect: () => selection.click(file.id),
          onLoadOpenWithApps: () =>
              controller.getOpenWithApps(file, wait: false),
          onOpenWithApp: (appPath) =>
              unawaited(controller.openWithApp(file, appPath)),
          onGetInfo: () => controller.openInspector(file),
          onCopyFile: () =>
              unawaited(controller.copySelectedFilesToPasteboard()),
          onBulkRename: widget.onOpenBulkRename,
          onPlay: () => unawaited(controller.openFile(file)),
          onDownload: () => _download(controller, file),
          onQuickLook: () => unawaited(controller.quickLookVideo(file)),
          onRevealInFinder: () =>
              unawaited(controller.revealVideoInFinder(file)),
          onCopyPath: () => unawaited(controller.copyVideoPath(file)),
          onOpenInDriveWeb: () => unawaited(controller.openInDriveWeb(file)),
          onChooseThumbnail: (file.isVideo || file.isImage)
              ? () => widget.onChooseThumbnail(file)
              : null,
          onFixThumbnail: inTrash
              ? null
              : () => unawaited(
                  controller.fixThumbnailsFor(<String>[
                    for (final f in controller.selectedFiles)
                      if (f.isVideo) f.id,
                  ]),
                ),
          onMoveTo: inTrash || controller.fileOps == null
              ? null
              : widget.onMoveSelection,
          onTrash: inTrash || controller.fileOps == null
              ? null
              : () => unawaited(controller.trashItems(controller.selectedIds)),
        );

        // The grid hears its browser and card width (from the shell); app
        // state reaches only the slivers below that listen to it.
        return ValueListenableBuilder<bool>(
          valueListenable: controller.app.hudVisible,
          builder: (context, hud, scroll) {
            // The floating chrome both the scrollbar and a keyboard reveal
            // stay clear of.
            final chrome = EdgeInsets.only(
              top: widget.topChromeHeight + GlassSpace.lg,
              bottom: hud ? _hudScrollClearance : GlassSpace.lgPlus,
            );
            _reveal.insets = chrome;
            return GlassOverlayScrollbar(
              key: const Key('main_overlay_scrollbar'),
              controller: _scrollController,
              padding: chrome.copyWith(right: GlassSpace.xs),
              child: ScrollMotionScope(child: scroll!),
            );
          },
          child: RubberBandArea(
            onSecondaryDown: (position) =>
                unawaited(_showBackgroundMenu(position)),
            onHits: selection.rubberBand,
            onEnd: selection.endRubberBand,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              // Taps no card or control claims land here: clear, as in Finder.
              child: GestureDetector(
                key: const Key('gallery_background'),
                onTap: controller.clearSelection,
                child: KeyboardRevealScope(
                  reveal: _reveal,
                  child: CustomScrollView(
                    key: const Key('gallery_scroll_view'),
                    controller: _scrollController,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(
                      _galleryCacheExtent,
                    ),
                    slivers: <Widget>[
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: widget.topChromeHeight + GlassSpace.xl,
                        ),
                      ),
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            horizontalPadding,
                            0,
                            horizontalPadding,
                            GlassSpace.lg,
                          ),
                          child: ListenableBuilder(
                            listenable: controller.app,
                            builder: (context, _) => _PaneHeader(
                              controller: controller,
                              hostBridge: widget.hostBridge,
                            ),
                          ),
                        ),
                      ),
                      ListenableBuilder(
                        listenable: controller.app,
                        builder: (context, _) {
                          return SliverToBoxAdapter(
                            child: AnimatedSize(
                              duration: GlassEnvironment.motionOf(context).base,
                              curve: GlassMotion.standard,
                              alignment: Alignment.topCenter,
                              child: !controller.hasActionableRecoveryBanner
                                  ? const SizedBox.shrink()
                                  : Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        horizontalPadding,
                                        0,
                                        horizontalPadding,
                                        GlassSpace.mdPlus,
                                      ),
                                      child: _RecoveryBanner(
                                        controller: controller,
                                        palette: palette,
                                      ),
                                    ),
                            ),
                          );
                        },
                      ),
                      ListenableBuilder(
                        listenable: _loadErrorListenable,
                        builder: (context, _) {
                          final err = controller.loadError;
                          return SliverToBoxAdapter(
                            child: AnimatedSize(
                              duration: GlassEnvironment.motionOf(context).base,
                              curve: GlassMotion.standard,
                              alignment: Alignment.topCenter,
                              child: err == null
                                  ? const SizedBox.shrink()
                                  : Semantics(
                                      liveRegion: true,
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          horizontalPadding,
                                          0,
                                          horizontalPadding,
                                          GlassSpace.mdPlus,
                                        ),
                                        child: Container(
                                          padding: const EdgeInsets.all(
                                            GlassSpace.md,
                                          ),
                                          decoration: ShapeDecoration(
                                            color: palette.statusRed.withValues(
                                              alpha:
                                                  (MediaQuery.maybeHighContrastOf(
                                                        context,
                                                      ) ??
                                                      false)
                                                  ? GlassAlpha
                                                        .statusFillHighContrast
                                                  : GlassAlpha.statusFill,
                                            ),
                                            shape: RoundedSuperellipseBorder(
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    GlassRadii.menu,
                                                  ),
                                              side: BorderSide(
                                                color: palette.statusRed.withValues(
                                                  alpha:
                                                      (MediaQuery.maybeHighContrastOf(
                                                            context,
                                                          ) ??
                                                          false)
                                                      ? GlassAlpha
                                                            .statusRimHighContrast
                                                      : GlassAlpha.statusRim,
                                                ),
                                                width:
                                                    GlassEnvironment.hairlineOf(
                                                      context,
                                                    ),
                                              ),
                                            ),
                                          ),
                                          child: Row(
                                            children: <Widget>[
                                              ExcludeSemantics(
                                                child: Icon(
                                                  Icons.error_outline_rounded,
                                                  size: GlassControl.iconLarge,
                                                  color: palette.statusRed,
                                                ),
                                              ),
                                              const SizedBox(
                                                width: GlassSpace.sm,
                                              ),
                                              Expanded(
                                                child: Text(
                                                  controller
                                                              .browser
                                                              .loadError ==
                                                          null
                                                      ? err
                                                      : 'Could not load this view.',
                                                  style: GlassText.body(
                                                    color: palette.statusRed,
                                                  ),
                                                ),
                                              ),
                                              if (controller
                                                      .browser
                                                      .loadError !=
                                                  null)
                                                GlassPill(
                                                  key: const Key(
                                                    'load_error_retry',
                                                  ),
                                                  icon: Icons.refresh_rounded,
                                                  label: 'Retry',
                                                  tooltip: err,
                                                  action: true,
                                                  onTap: () => unawaited(
                                                    controller.browser
                                                        .requery(),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                            ),
                          );
                        },
                      ),
                      if (showSkeleton)
                        SliverPadding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: horizontalPadding,
                          ),
                          sliver: SliverSemantics(
                            label: 'Loading',
                            sliver: listMode
                                ? SliverFixedExtentList(
                                    key: const Key('gallery_skeleton'),
                                    itemExtent: scaledRowExtent(
                                      context,
                                      density.listRowHeight,
                                    ),
                                    delegate: SliverChildBuilderDelegate(
                                      (context, _) => const Center(
                                        child: GlassShimmerBox(
                                          height: GlassType.body,
                                        ),
                                      ),
                                      childCount: 12,
                                    ),
                                  )
                                : SliverGrid(
                                    key: const Key('gallery_skeleton'),
                                    gridDelegate:
                                        SliverGridDelegateWithFixedCrossAxisCount(
                                          crossAxisCount: videoCrossAxisCount,
                                          mainAxisSpacing: gridSpacing,
                                          crossAxisSpacing: gridSpacing,
                                          mainAxisExtent: videoCardExtent,
                                        ),
                                    delegate: SliverChildBuilderDelegate(
                                      (context, _) => _SkeletonCard(
                                        palette: palette,
                                        density: density,
                                      ),
                                      childCount: 12,
                                    ),
                                  ),
                          ),
                        )
                      else ...<Widget>[
                        if (!mixed && subfolders.isNotEmpty) ...<Widget>[
                          SliverToBoxAdapter(
                            child: _GridSectionHeader(
                              title: 'Folders',
                              count: subfolders.length,
                              palette: palette,
                            ),
                          ),
                          SliverPadding(
                            key: _foldersSliverKey,
                            padding: const EdgeInsets.fromLTRB(
                              horizontalPadding,
                              0,
                              horizontalPadding,
                              GlassSpace.xl,
                            ),
                            sliver: SliverGrid(
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: folderCrossAxisCount,
                                    mainAxisSpacing: gridSpacing,
                                    crossAxisSpacing: gridSpacing,
                                    mainAxisExtent: folderCardExtent,
                                  ),
                              delegate: SliverChildBuilderDelegate((
                                context,
                                index,
                              ) {
                                final folder = subfolders[index];
                                final folderPath = _mountedFolderPath(folder);
                                return RubberBandItem(
                                  id: folder.id,
                                  child: _SelectionBuilder(
                                    browser: controller.browser,
                                    id: folder.id,
                                    epoch: widget.keyboardFocusEpoch,
                                    also: _folderArtListenable,
                                    builder: (context, look) => SubfolderMosaicCard(
                                      key: Key('subfolder_card_${folder.id}'),
                                      folder: folder,
                                      density: density,
                                      useGenericArt: controller
                                          .folderUsesGenericArt(folder.id),
                                      onToggleGenericArt: () =>
                                          controller.toggleFolderGenericArt(
                                            folder.id,
                                            folderName: folder.name,
                                          ),
                                      thumbsDirPath: controller
                                          .libraryService
                                          .thumbsDirPath,
                                      targetCardWidth: actualFolderCardWidth,
                                      hostBridge: hostBridge,
                                      selected: look.selected,
                                      selectedCount: look.items,
                                      isFocusedItem: look.focused,
                                      keyboardFocusEpoch: look.epoch,
                                      onSelect: () => _clickWithModifiers(
                                        controller,
                                        folder.id,
                                      ),
                                      onFocusSelect: () =>
                                          selection.focusItem(folder.id),
                                      // A trashed folder is selected, never opened.
                                      onTap: inTrash
                                          ? () {}
                                          : () => controller.navigateToFolder(
                                              folder.id,
                                            ),
                                      onOpenInNewTab: inTrash
                                          ? null
                                          : () => controller.openFolderInNewTab(
                                              folder.id,
                                            ),
                                      onGetInfo: () => controller
                                          .openFolderInspector(folder),
                                      onRevealInFinder: () => unawaited(
                                        hostBridge.revealInFinder(folderPath),
                                      ),
                                      onCopyPath: () {
                                        unawaited(
                                          hostBridge.copyToClipboard(
                                            folderPath,
                                          ),
                                        );
                                        controller.showToast(
                                          'Copied folder path to clipboard',
                                        );
                                      },
                                      onOpenInDriveWeb: () => unawaited(
                                        hostBridge.openUrl(
                                          'https://drive.google.com/drive/folders/${folder.id}',
                                        ),
                                      ),
                                      onMoveTo:
                                          inTrash || controller.fileOps == null
                                          ? null
                                          : () {
                                              if (!selection.contains(
                                                folder.id,
                                              )) {
                                                selection.focusItem(folder.id);
                                              }
                                              widget.onMoveSelection();
                                            },
                                      onTrash:
                                          inTrash || controller.fileOps == null
                                          ? null
                                          : () => unawaited(
                                              controller.trashItems(
                                                selection.contains(folder.id) &&
                                                        selection.length > 1
                                                    ? controller.selectedIds
                                                    : <String>[folder.id],
                                              ),
                                            ),
                                    ),
                                  ),
                                );
                              }, childCount: subfolders.length),
                            ),
                          ),
                        ],
                        if (videos.isNotEmpty || subfolders.isEmpty)
                          SliverToBoxAdapter(
                            child: _GridSectionHeader(
                              title:
                                  !mixed && isVideoScope(controller.query.scope)
                                  ? 'Videos'
                                  : 'Files',
                              count: total,
                              palette: palette,
                              isLoading: controller.isLoadingVideos,
                              trailing: controller.query.searchQuery.isNotEmpty
                                  ? Wrap(
                                      spacing: GlassSpace.sm,
                                      runSpacing: GlassSpace.xs,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: <Widget>[
                                        Container(
                                          key: const Key(
                                            'header_search_timing_pill',
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: GlassSpace.sm,
                                            vertical: GlassSpace.xs,
                                          ),
                                          decoration: BoxDecoration(
                                            color: palette.controlSurface,
                                            borderRadius: BorderRadius.circular(
                                              GlassRadii.pill,
                                            ),
                                            border: Border.all(
                                              color: palette.hairlineBorder,
                                              width:
                                                  GlassEnvironment.hairlineOf(
                                                    context,
                                                  ),
                                            ),
                                          ),
                                          child: Text(
                                            '${controller.queryElapsedMs}ms',
                                            style: GlassText.captionStrong(
                                              color: palette.textSecondary,
                                              tabular: true,
                                            ),
                                          ),
                                        ),
                                        _FilterChipPill(
                                          label:
                                              'Search: "${controller.query.searchQuery}"',
                                          palette: palette,
                                          onClear: widget.onClearSearch,
                                        ),
                                      ],
                                    )
                                  : null,
                            ),
                          ),
                        ValueListenableBuilder<List<UploadPlaceholder>>(
                          valueListenable: controller.browser.placeholders,
                          builder: (context, placeholders, _) =>
                              placeholders.isEmpty
                              ? const SliverToBoxAdapter()
                              : SliverPadding(
                                  padding: const EdgeInsets.fromLTRB(
                                    horizontalPadding,
                                    0,
                                    horizontalPadding,
                                    GlassSpace.md,
                                  ),
                                  sliver: SliverList.list(
                                    children: <Widget>[
                                      for (final u in placeholders)
                                        _UploadPlaceholderRow(
                                          key: Key(
                                            'upload_placeholder_${u.taskId}',
                                          ),
                                          name: u.name,
                                          isFolder: u.isFolder,
                                          progress: u.progress,
                                        ),
                                    ],
                                  ),
                                ),
                        ),
                        if (videos.isNotEmpty && listMode)
                          SliverPadding(
                            key: _itemsSliverKey,
                            padding: const EdgeInsets.symmetric(
                              horizontal: horizontalPadding,
                            ),
                            // Rows rebuild on selection alone, so the epoch
                            // reaches them here, with the arrow press.
                            sliver: ValueListenableBuilder<int>(
                              valueListenable: widget.keyboardFocusEpoch,
                              builder: (context, epoch, _) => FileListView(
                                key: const Key('gallery_file_list'),
                                pinnedHeaderInset: widget.topChromeHeight,
                                asSliver: true,
                                files: videos,
                                selection: selection,
                                sort: controller.query.sort,
                                rowExtent: density.listRowHeight,
                                keyboardFocusEpoch: epoch,
                                onSortChanged: controller.setSort,
                                onContextMenu: (f, position) {
                                  // Select first so the spec's count and labels
                                  // describe what the menu will act on.
                                  if (!selection.contains(f.id)) {
                                    selection.click(f.id);
                                  }
                                  if (f.isFolder) {
                                    final folder =
                                        foldersById[f.id] ??
                                        SubfolderCard(
                                          id: f.id,
                                          name: f.name,
                                          relPath: f.relPath,
                                          videoCount: 0,
                                          modifiedTime: f.modifiedTime,
                                        );
                                    final folderPath = _mountedFolderPath(
                                      folder,
                                    );
                                    unawaited(
                                      showFolderContextMenu(
                                        FolderMenuSpec(
                                          folder: folder,
                                          hostBridge: hostBridge,
                                          onOpen: inTrash
                                              ? () {}
                                              : () =>
                                                    controller.navigateToFolder(
                                                      folder.id,
                                                    ),
                                          onOpenInNewTab: inTrash
                                              ? null
                                              : () => controller
                                                    .openFolderInNewTab(
                                                      folder.id,
                                                    ),
                                          onGetInfo: () => controller
                                              .openFolderInspector(folder),
                                          onRevealInFinder: () => unawaited(
                                            hostBridge.revealInFinder(
                                              folderPath,
                                            ),
                                          ),
                                          onCopyPath: () {
                                            unawaited(
                                              hostBridge.copyToClipboard(
                                                folderPath,
                                              ),
                                            );
                                            controller.showToast(
                                              'Copied folder path to clipboard',
                                            );
                                          },
                                          onOpenInDriveWeb: () => unawaited(
                                            hostBridge.openUrl(
                                              'https://drive.google.com/drive/folders/${folder.id}',
                                            ),
                                          ),
                                          onMoveTo:
                                              inTrash ||
                                                  controller.fileOps == null
                                              ? null
                                              : widget.onMoveSelection,
                                          onTrash:
                                              inTrash ||
                                                  controller.fileOps == null
                                              ? null
                                              : () => unawaited(
                                                  controller.trashItems(
                                                    controller.selectedIds,
                                                  ),
                                                ),
                                          selectedCount: selection.length,
                                        ),
                                        position,
                                        isMounted: () => mounted,
                                      ),
                                    );
                                    return;
                                  }
                                  unawaited(
                                    showFileContextMenu(
                                      menuSpec(f),
                                      position,
                                      isMounted: () => mounted,
                                    ),
                                  );
                                },
                                onStartDrag: (f) {
                                  final files =
                                      selection.contains(f.id) &&
                                          controller.selectedFiles.length > 1
                                      ? controller.selectedFiles
                                      : <DriveFile>[f];
                                  unawaited(controller.startFileDrag(files));
                                },
                                onOpen: (f) {
                                  if (foldersById.containsKey(f.id)) {
                                    if (!inTrash) {
                                      controller.navigateToFolder(f.id);
                                    }
                                  } else {
                                    unawaited(controller.openFile(f));
                                  }
                                },
                              ),
                            ),
                          )
                        else if (videos.isNotEmpty)
                          SliverPadding(
                            key: _itemsSliverKey,
                            padding: const EdgeInsets.symmetric(
                              horizontal: horizontalPadding,
                            ),
                            sliver: SliverGrid(
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: videoCrossAxisCount,
                                    mainAxisSpacing: gridSpacing,
                                    crossAxisSpacing: gridSpacing,
                                    mainAxisExtent: videoCardExtent,
                                  ),
                              delegate: SliverChildBuilderDelegate((
                                context,
                                index,
                              ) {
                                final video = videos[index];
                                final folder = foldersById[video.id];
                                if (mixed && folder != null) {
                                  final folderPath = _mountedFolderPath(folder);
                                  return RubberBandItem(
                                    id: folder.id,
                                    child: _SelectionBuilder(
                                      browser: controller.browser,
                                      id: folder.id,
                                      epoch: widget.keyboardFocusEpoch,
                                      also: _folderArtListenable,
                                      builder: (context, look) =>
                                          SubfolderMosaicCard(
                                            key: Key(
                                              'subfolder_card_${folder.id}',
                                            ),
                                            folder: folder,
                                            density: density,
                                            useGenericArt: controller
                                                .folderUsesGenericArt(
                                                  folder.id,
                                                ),
                                            onToggleGenericArt: () => controller
                                                .toggleFolderGenericArt(
                                                  folder.id,
                                                  folderName: folder.name,
                                                ),
                                            thumbsDirPath: controller
                                                .libraryService
                                                .thumbsDirPath,
                                            targetCardWidth:
                                                actualVideoCardWidth,
                                            hostBridge: hostBridge,
                                            selected: look.selected,
                                            selectedCount: look.items,
                                            isFocusedItem: look.focused,
                                            keyboardFocusEpoch: look.epoch,
                                            onSelect: () => _clickWithModifiers(
                                              controller,
                                              folder.id,
                                            ),
                                            onFocusSelect: () =>
                                                selection.focusItem(folder.id),
                                            // A trashed folder is selected, never opened.
                                            onTap: inTrash
                                                ? () {}
                                                : () => controller
                                                      .navigateToFolder(
                                                        folder.id,
                                                      ),
                                            onOpenInNewTab: inTrash
                                                ? null
                                                : () => controller
                                                      .openFolderInNewTab(
                                                        folder.id,
                                                      ),
                                            onGetInfo: () => controller
                                                .openFolderInspector(folder),
                                            onRevealInFinder: () => unawaited(
                                              hostBridge.revealInFinder(
                                                folderPath,
                                              ),
                                            ),
                                            onCopyPath: () {
                                              unawaited(
                                                hostBridge.copyToClipboard(
                                                  folderPath,
                                                ),
                                              );
                                              controller.showToast(
                                                'Copied folder path to clipboard',
                                              );
                                            },
                                            onOpenInDriveWeb: () => unawaited(
                                              hostBridge.openUrl(
                                                'https://drive.google.com/drive/folders/${folder.id}',
                                              ),
                                            ),
                                            onMoveTo:
                                                inTrash ||
                                                    controller.fileOps == null
                                                ? null
                                                : () {
                                                    if (!selection.contains(
                                                      folder.id,
                                                    )) {
                                                      selection.focusItem(
                                                        folder.id,
                                                      );
                                                    }
                                                    widget.onMoveSelection();
                                                  },
                                            onTrash:
                                                inTrash ||
                                                    controller.fileOps == null
                                                ? null
                                                : () => unawaited(
                                                    controller.trashItems(
                                                      selection.contains(
                                                                folder.id,
                                                              ) &&
                                                              selection.length >
                                                                  1
                                                          ? controller
                                                                .selectedIds
                                                          : <String>[folder.id],
                                                    ),
                                                  ),
                                          ),
                                    ),
                                  );
                                }
                                return RubberBandItem(
                                  id: video.id,
                                  child: _SelectionBuilder(
                                    browser: controller.browser,
                                    id: video.id,
                                    epoch: widget.keyboardFocusEpoch,
                                    builder: (context, look) => VideoGridCard(
                                      key: Key('video_card_${video.id}'),
                                      video: video,
                                      thumbsDirPath: controller
                                          .libraryService
                                          .thumbsDirPath,
                                      targetCardWidth: actualVideoCardWidth,
                                      selected: look.selected,
                                      isFocusedItem: look.focused,
                                      keyboardFocusEpoch: look.epoch,
                                      showFolderPath: showFolderPath,
                                      density: density,
                                      matchedTerms: matchedTerms,
                                      hostBridge: hostBridge,
                                      onLoadOpenWithApps: () => controller
                                          .getOpenWithApps(video, wait: false),
                                      onOpenWithApp: (appPath) => unawaited(
                                        controller.openWithApp(video, appPath),
                                      ),
                                      onGetInfo: () =>
                                          controller.openInspector(video),
                                      onCopyFile: () => unawaited(
                                        controller
                                            .copySelectedFilesToPasteboard(),
                                      ),
                                      onStartDrag: () {
                                        final files =
                                            selection.contains(video.id) &&
                                                controller
                                                        .selectedFiles
                                                        .length >
                                                    1
                                            ? controller.selectedFiles
                                            : <DriveFile>[video];
                                        unawaited(
                                          controller.startFileDrag(files),
                                        );
                                      },
                                      onSelect: () => _clickWithModifiers(
                                        controller,
                                        video.id,
                                      ),
                                      onFocusSelect: () =>
                                          selection.focusItem(video.id),
                                      onToggleStar: () => unawaited(
                                        controller.toggleStar(video),
                                      ),
                                      onBulkRename: widget.onOpenBulkRename,
                                      selectedCount: look.files,
                                      selectedItemCount: look.items,
                                      selectedVideoCount: look.videos,
                                      onPlay: () =>
                                          unawaited(controller.openFile(video)),
                                      onDownload: () =>
                                          _download(controller, video),
                                      onQuickLook: () => unawaited(
                                        controller.quickLookVideo(video),
                                      ),
                                      onRevealInFinder: () => unawaited(
                                        controller.revealVideoInFinder(video),
                                      ),
                                      onCopyPath: () => unawaited(
                                        controller.copyVideoPath(video),
                                      ),
                                      onOpenInDriveWeb: () => unawaited(
                                        controller.openInDriveWeb(video),
                                      ),
                                      onChooseThumbnail:
                                          (video.isVideo || video.isImage)
                                          ? () =>
                                                widget.onChooseThumbnail(video)
                                          : null,
                                      onFixThumbnail: inTrash
                                          ? null
                                          : () => unawaited(
                                              controller.fixThumbnailsFor(<
                                                String
                                              >[
                                                for (final f
                                                    in controller.selectedFiles)
                                                  if (f.isVideo) f.id,
                                              ]),
                                            ),
                                      onMoveTo:
                                          inTrash || controller.fileOps == null
                                          ? null
                                          : widget.onMoveSelection,
                                      onTrash:
                                          inTrash || controller.fileOps == null
                                          ? null
                                          : () => unawaited(
                                              controller.trashItems(
                                                controller.selectedIds,
                                              ),
                                            ),
                                    ),
                                  ),
                                );
                              }, childCount: videos.length),
                            ),
                          )
                        // A failed query shows its error banner instead.
                        else if (subfolders.isEmpty &&
                            controller.loadError == null)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            // Fades and rises in as the last items leave;
                            // instant under Reduce Motion.
                            child: TweenAnimationBuilder<double>(
                              tween: Tween<double>(begin: 0.0, end: 1.0),
                              duration:
                                  GlassEnvironment.motionOf(context).reduced
                                  ? Duration.zero
                                  : GlassEnvironment.motionOf(context).base,
                              curve: GlassMotion.standard,
                              builder: (context, t, child) => FadeTransition(
                                opacity: AlwaysStoppedAnimation<double>(t),
                                child: Transform.translate(
                                  offset: Offset(0, (1.0 - t) * GlassSpace.sm),
                                  child: child,
                                ),
                              ),
                              child: _EmptyGalleryState(
                                controller: controller,
                                palette: palette,
                                onClearSearch: widget.onClearSearch,
                              ),
                            ),
                          ),
                        const SliverToBoxAdapter(
                          child: SizedBox(
                            height: GlassControl.emptyStateHudClearance,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Downloads the whole selection when [file] is part of it, as its menu's
/// other actions do.
void _download(GalleryController controller, DriveFile file) {
  final files = controller.selectedFiles;
  unawaited(
    controller.downloadFiles(
      files.any((f) => f.id == file.id) ? files : <DriveFile>[file],
    ),
  );
}

/// What a card shows of the selection. The counts are 1 while it is not
/// selected: its menu then acts on it alone.
typedef _CardSelection = ({
  bool selected,
  bool focused,
  int items,
  int files,
  int videos,
  int epoch,
});

/// Rebuilds one card when its own share of the selection changes.
class _SelectionBuilder extends StatefulWidget {
  const _SelectionBuilder({
    required this.browser,
    required this.id,
    required this.epoch,
    required this.builder,
    this.also,
  });

  final BrowserState browser;
  final String id;

  /// Bumped by each arrow press, after it moved the selection.
  final ValueListenable<int> epoch;
  final Listenable? also;
  final Widget Function(BuildContext context, _CardSelection look) builder;

  @override
  State<_SelectionBuilder> createState() => _SelectionBuilderState();
}

class _SelectionBuilderState extends State<_SelectionBuilder> {
  /// Moves only when an arrow press lands here, so a later click on a card
  /// that slept through some presses is not taken for one.
  late int _epoch = widget.epoch.value;
  late _CardSelection _look = _read();

  _CardSelection _read() {
    final b = widget.browser;
    final selected = b.selection.contains(widget.id);
    return (
      selected: selected,
      focused: b.selection.focus == widget.id,
      items: selected ? b.selection.length : 1,
      files: selected ? b.selectedFileCount : 1,
      videos: selected ? b.selectedVideoCount : 1,
      epoch: _epoch,
    );
  }

  void _listen(_SelectionBuilder w) {
    w.browser.selection.addListener(_onChange);
    w.epoch.addListener(_onEpoch);
    w.also?.addListener(_onAlso);
  }

  void _unlisten(_SelectionBuilder w) {
    w.browser.selection.removeListener(_onChange);
    w.epoch.removeListener(_onEpoch);
    w.also?.removeListener(_onAlso);
  }

  void _onAlso() => setState(() {});

  void _onEpoch() {
    if (widget.browser.selection.focus != widget.id) return;
    _epoch = widget.epoch.value;
    _onChange();
  }

  void _onChange() {
    final next = _read();
    if (next != _look) setState(() => _look = next);
  }

  @override
  void initState() {
    super.initState();
    _listen(widget);
  }

  @override
  void didUpdateWidget(_SelectionBuilder old) {
    super.didUpdateWidget(old);
    _unlisten(old);
    _listen(widget);
    _look = _read();
  }

  @override
  void dispose() {
    _unlisten(widget);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _look);
}

/// A card-shaped shimmering placeholder (thumbnail, title and meta bars)
/// while results load; [GlassShimmerBox] holds still under Reduce Motion.
class _SkeletonCard extends StatelessWidget {
  const _SkeletonCard({required this.palette, required this.density});

  final DriveGlassPalette palette;
  final GlassDensity density;

  /// Title and meta bar lengths as a share of the card width.
  static const double _titleBarFraction = 0.72;
  static const double _metaBarFraction = 0.44;

  @override
  Widget build(BuildContext context) {
    final bar = BorderRadius.circular(GlassRadii.badge);
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: palette.cardSurface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(GlassRadii.card),
            side: BorderSide(
              color: palette.hairlineBorder,
              width: GlassEnvironment.hairlineOf(context),
            ),
          ),
        ),
        child: ClipPath(
          clipper: ShapeBorderClipper(
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(GlassRadii.card),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const AspectRatio(aspectRatio: 16 / 9, child: GlassShimmerBox()),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.all(density.metaInset),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      FractionallySizedBox(
                        widthFactor: _titleBarFraction,
                        child: GlassShimmerBox(
                          height: GlassType.body,
                          borderRadius: bar,
                        ),
                      ),
                      const SizedBox(height: GlassSpace.xsPlus),
                      FractionallySizedBox(
                        widthFactor: _metaBarFraction,
                        child: GlassShimmerBox(
                          height: GlassType.caption,
                          borderRadius: bar,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Breadcrumb, title, status line and Type / Modified chips.
class _PaneHeader extends StatelessWidget {
  const _PaneHeader({required this.controller, required this.hostBridge});

  final GalleryController controller;
  final HostPlatformBridge hostBridge;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    // Until this view's own results land (or when they fail to), the loaded
    // ones name another folder.
    final own = c.browser.resultViewKey == c.browser.viewKey;
    final crumbs = own ? c.breadcrumbs : const <BreadcrumbItem>[];
    final sync = c.syncStatus;
    final smartId = c.query.smartFolderId;
    final pendingName = smartId != null
        ? c.smartFolders.where((f) => f.id == smartId).firstOrNull?.name
        : c.app.findFolderById(c.query.folderId)?.name;
    return MainPaneHeader(
      hostBridge: hostBridge,
      breadcrumb: <BreadcrumbSegment>[
        for (final (i, crumb) in crumbs.indexed)
          BreadcrumbSegment(
            crumb.name,
            onTap: i == crumbs.length - 1 || crumb.id.isEmpty
                ? null
                : () => c.navigateToFolder(crumb.id),
          ),
      ],
      title: crumbs.isNotEmpty
          ? crumbs.last.name
          : pendingName ?? scopeDisplayName(c.query.scope),
      itemCount: own ? c.subfolders.length + c.videos.length : null,
      totalCount: c.subfolders.length + (c.queryResult?.total ?? 0),
      status: sync.running && !sync.quiet
          ? HeaderSyncStatus.syncing
          : sync.errorKind == SyncErrorKind.networkOffline
          ? HeaderSyncStatus.offline
          : HeaderSyncStatus.synced,
      lastSynced: DateTime.tryParse(c.stats?.lastSync ?? '')?.toLocal(),
      pendingChanges: c.pendingIds.length,
      type: HeaderTypeFilter.values.byName(c.kindFilter.name),
      modified: c.modifiedFilter,
      added: c.addedFilter,
      duration: c.durationFilter,
      quality: c.qualityFilter,
      onTypeChanged: (t) =>
          c.setKindFilter(FileKindFilter.values.byName(t.name)),
      onModifiedChanged: c.setModifiedFilter,
      onAddedChanged: c.setAddedFilter,
      onDurationChanged: c.setDurationFilter,
      onQualityChanged: c.setQualityFilter,
    );
  }
}

/// An upload in flight in the folder shown, until its synced row lands: a
/// card with a sheen bar and a tabular percent ([GlassProgressStrip]).
class _UploadPlaceholderRow extends StatelessWidget {
  const _UploadPlaceholderRow({
    super.key,
    required this.name,
    required this.isFolder,
    required this.progress,
  });

  final String name;
  final bool isFolder;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: GlassSpace.xsPlus),
      child: GlassProgressStrip(
        visible: true,
        label: name,
        detail: 'Uploading',
        progress: progress,
        icon: isFolder
            ? Icons.drive_folder_upload_rounded
            : Icons.upload_rounded,
      ),
    );
  }
}

/// Loads current thumbnail score and wires [CustomThumbnailSheet] to
/// [GalleryController].
class _CustomThumbnailSheetHost extends StatefulWidget {
  const _CustomThumbnailSheetHost({
    required this.controller,
    required this.hostBridge,
    required this.file,
    required this.isCancelled,
    required this.onClose,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final DriveFile file;
  final bool Function() isCancelled;
  final VoidCallback onClose;

  @override
  State<_CustomThumbnailSheetHost> createState() =>
      _CustomThumbnailSheetHostState();
}

class _CustomThumbnailSheetHostState extends State<_CustomThumbnailSheetHost> {
  ThumbnailScoreInfo? _scoreInfo;
  // Frames sampled for this sheet; deleted if it closes without Apply.
  final List<String> _sampledPaths = <String>[];

  void _discardSampled() {
    final dir = p.join(
      widget.controller.libraryService.thumbsDirPath,
      '.candidates',
    );
    for (final path in _sampledPaths) {
      if (!p.isWithin(dir, path)) continue;
      unawaited(
        File(path).delete().then(
          (_) {},
          onError: (Object error, StackTrace st) {
            AppLogger.instance.warn(
              'CustomThumbnailSheet',
              'Could not delete sampled frame "$path": $error',
            );
          },
        ),
      );
    }
    _sampledPaths.clear();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadScore());
  }

  Future<void> _loadScore() async {
    final info = await widget.controller.getThumbnailScore(widget.file.id);
    if (!mounted || info == null) return;
    setState(() => _scoreInfo = info);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final file = widget.file;
    final info = _scoreInfo;
    final isSheetCancelled = widget.isCancelled;
    bool isCancelled() => !mounted || isSheetCancelled();

    return CustomThumbnailSheet(
      hostBridge: widget.hostBridge,
      file: file,
      thumbsDirPath: c.libraryService.thumbsDirPath,
      currentScore: info?.score ?? file.thumbScore,
      currentReason: info?.reason,
      isBadQuality: info?.isBad ?? ((file.thumbScore ?? 1.0) < 0.45),
      onSampleCandidates: () async {
        final raw = await c.extractThumbnailCandidates(
          file.id,
          isCancelled: isCancelled,
        );
        _sampledPaths.addAll(raw.map((f) => f.filePath));
        if (isCancelled()) {
          _discardSampled();
          return const <ThumbnailCandidateFrame>[];
        }
        if (raw.isEmpty) return const <ThumbnailCandidateFrame>[];
        double bestScore = -1.0;
        var bestIdx = 0;
        for (var i = 0; i < raw.length; i++) {
          final s = raw[i].score ?? 0.0;
          if (s > bestScore) {
            bestScore = s;
            bestIdx = i;
          }
        }
        return <ThumbnailCandidateFrame>[
          for (var i = 0; i < raw.length; i++)
            ThumbnailCandidateFrame(
              position: raw[i].position,
              timestampMs: raw[i].timestampMs,
              imagePath: raw[i].filePath,
              score: raw[i].score,
              isBest: i == bestIdx,
            ),
        ];
      },
      onExtractFrameAt: (ms) async {
        final candidate = await c.extractThumbnailAt(file.id, ms);
        if (candidate != null) _sampledPaths.add(candidate.filePath);
        if (isCancelled()) {
          _discardSampled();
          return null;
        }
        return candidate?.filePath;
      },
      onPickCustomImage: c.pickCustomThumbnailImage,
      onScoreCurrent: () async {
        final res = await c.getThumbnailScore(file.id);
        if (res == null || res.score == null) return null;
        return (score: res.score!, isBad: res.isBad, reason: res.reason);
      },
      onApplyThumbnail: (path) =>
          c.setCustomThumbnail(file.id, sourceImagePath: path),
      onDiscardCandidates: _discardSampled,
      onClose: widget.onClose,
    );
  }
}

/// Loads a file's people and link for [ShareSheet], and adds or removes
/// people through the controller.
class _ShareSheetHost extends StatefulWidget {
  const _ShareSheetHost({
    required this.controller,
    required this.hostBridge,
    required this.itemId,
    required this.onClose,
  });

  final GalleryController controller;
  final HostPlatformBridge hostBridge;
  final String itemId;
  final VoidCallback onClose;

  @override
  State<_ShareSheetHost> createState() => _ShareSheetHostState();
}

class _ShareSheetHostState extends State<_ShareSheetHost> {
  List<DrivePermission> _people = const <DrivePermission>[];
  String? _link;
  bool _busy = true;

  static const _roles = <ShareRole, String>{
    ShareRole.viewer: 'reader',
    ShareRole.commenter: 'commenter',
    ShareRole.editor: 'writer',
  };

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final c = widget.controller;
    final people = await c.sharePermissions(widget.itemId);
    final link = await c.shareLink(widget.itemId);
    if (!mounted) return;
    setState(() {
      _people = people;
      _link = link;
      _busy = false;
    });
  }

  Future<void> _run(Future<bool> Function() change) async {
    setState(() => _busy = true);
    final ok = await change();
    if (!mounted) return;
    if (ok) {
      await _load();
    } else {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final name =
        c.subfolders.where((f) => f.id == widget.itemId).firstOrNull?.name ??
        c.videos.where((f) => f.id == widget.itemId).firstOrNull?.name ??
        '';
    final link = _link;
    return ShareSheet(
      hostBridge: widget.hostBridge,
      itemName: name,
      busy: _busy,
      linkUrl: link,
      onCopyLink: link == null ? null : () => unawaited(c.copyShareLink(link)),
      people: <SharePerson>[
        for (final p in _people)
          if (!p.deleted)
            SharePerson(
              id: p.id,
              name: p.displayName ?? p.emailAddress ?? p.domain ?? p.type,
              email: p.emailAddress,
              role:
                  _roles.entries
                      .where((e) => e.value == p.role)
                      .firstOrNull
                      ?.key ??
                  ShareRole.editor,
              roleLabel: _roles.containsValue(p.role) ? null : p.role,
              isOwner: p.role == 'owner',
            ),
      ],
      onAddPerson: (email, role, notify) => unawaited(
        _run(
          () => c.addSharePermission(
            widget.itemId,
            email: email,
            role: _roles[role]!,
            notify: notify,
          ),
        ),
      ),
      onRemove: (pid) =>
          unawaited(_run(() => c.removeSharePermission(widget.itemId, pid))),
      onClose: widget.onClose,
    );
  }
}

/// Actionable recovery banner for expired OAuth tokens, missing rclone config,
/// or offline/rate-limit sync failures.
class _RecoveryBanner extends StatefulWidget {
  const _RecoveryBanner({required this.controller, required this.palette});

  final GalleryController controller;
  final DriveGlassPalette palette;

  @override
  State<_RecoveryBanner> createState() => _RecoveryBannerState();
}

class _RecoveryBannerState extends State<_RecoveryBanner> {
  bool _showDetails = false;

  GalleryController get controller => widget.controller;
  DriveGlassPalette get palette => widget.palette;

  @override
  Widget build(BuildContext context) {
    final sync = controller.syncStatus;
    final mount = controller.mountStatus;
    final isOauth = controller.hasOauthExpiredError;
    final missingConfig =
        sync.errorKind == SyncErrorKind.configMissing ||
        (mount != null &&
            (!mount.rcloneBinaryExists || !mount.rcloneConfigExists));
    final color = isOauth || missingConfig
        ? palette.statusAmber
        : palette.statusRed;

    final String title;
    final String detail;
    if (isOauth) {
      title = 'Google Drive OAuth Token Expired';
      detail =
          'Your Google OAuth refresh token expired. Re-authenticate with `${controller.oauthReconnectCommand}` and retry sync.';
    } else if (missingConfig) {
      title = 'rclone Configuration Needs Attention';
      detail = 'Check that rclone and rclone.conf paths are configured correctly in Settings (⌘,).';
    } else if (sync.errorKind == SyncErrorKind.networkOffline) {
      title = 'Offline — Cannot Reach Google Drive';
      detail = 'Your cached local thumbnails remain browsable. Retry sync once online.';
    } else {
      title = 'Library Sync Interrupted';
      detail = 'Your library may be out of date until the next sync.';
    }

    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: Container(
        key: Key(isOauth ? 'oauth_recovery_banner' : 'sync_recovery_banner'),
        padding: const EdgeInsets.all(GlassSpace.mdPlus),
        decoration: ShapeDecoration(
          color: color.withValues(
            alpha: (MediaQuery.maybeHighContrastOf(context) ?? false)
                ? GlassAlpha.statusFillHighContrast
                : GlassAlpha.statusFill,
          ),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(GlassRadii.card),
            side: BorderSide(
              color: color.withValues(
                alpha: (MediaQuery.maybeHighContrastOf(context) ?? false)
                    ? GlassAlpha.statusRimHighContrast
                    : GlassAlpha.statusBannerRim,
              ),
              width: GlassEnvironment.hairlineOf(context),
            ),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ExcludeSemantics(
              child: Icon(
                isOauth ? Icons.key_off_rounded : Icons.warning_amber_rounded,
                size: GlassControl.iconRow,
                color: color,
              ),
            ),
            const SizedBox(width: GlassSpace.smPlus),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ExcludeSemantics(
                    child: Text(
                      title,
                      style: GlassText.bodyStrong(color: palette.textPrimary),
                    ),
                  ),
                  const SizedBox(height: GlassSpace.xs),
                  Text(
                    detail,
                    style: GlassText.caption(
                      color: palette.textSecondary,
                      height: GlassType.lineBody,
                    ),
                  ),
                  if (_showDetails && sync.error != null) ...<Widget>[
                    const SizedBox(height: GlassSpace.xs),
                    SelectableText(
                      sync.error!,
                      key: const Key('recovery_error_text'),
                      style: GlassText.caption(color: palette.textSecondary),
                    ),
                  ],
                  const SizedBox(height: GlassSpace.smPlus),
                  Wrap(
                    spacing: GlassSpace.sm,
                    runSpacing: GlassSpace.xsPlus,
                    children: <Widget>[
                      if (isOauth) ...<Widget>[
                        GlassPill(
                          key: const Key('oauth_open_terminal_button'),
                          prominent: true,
                          icon: Icons.terminal_rounded,
                          label: 'Open Terminal',
                          action: true,
                          onTap: () =>
                              unawaited(controller.openOauthRecoveryTerminal()),
                        ),
                        GlassPill(
                          key: const Key('oauth_copy_command_button'),
                          icon: Icons.content_copy_rounded,
                          label: 'Copy Command',
                          tooltip: controller.oauthReconnectCommand,
                          action: true,
                          onTap: () => unawaited(controller.copyOauthCommand()),
                        ),
                      ] else if (missingConfig) ...<Widget>[
                        GlassPill(
                          prominent: true,
                          icon: Icons.tune_rounded,
                          label: 'Open Settings',
                          action: true,
                          onTap: controller.openSettings,
                        ),
                      ],
                      GlassSpinRefreshPill(
                        icon: Icons.sync_rounded,
                        busy: controller.syncStatus.running,
                        label: 'Retry Sync',
                        onTap: () => unawaited(
                          controller.triggerSync(retryFailed: true),
                        ),
                      ),
                      if (sync.error != null)
                        GlassPill(
                          key: const Key('recovery_details_button'),
                          label: _showDetails ? 'Hide Details' : 'Details',
                          action: true,
                          onTap: () =>
                              setState(() => _showDetails = !_showDetails),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            GlassPill(
              icon: Icons.close_rounded,
              chip: true,
              borderless: true,
              action: true,
              tooltip: 'Dismiss',
              onTap: controller.dismissSyncRecoveryBanner,
            ),
          ],
        ),
      ),
    );
  }
}

class _GridSectionHeader extends StatelessWidget {
  const _GridSectionHeader({
    required this.title,
    required this.count,
    required this.palette,
    this.isLoading = false,
    this.trailing,
  });

  final String title;
  final int count;
  final DriveGlassPalette palette;
  final bool isLoading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.lgPlus,
        GlassSpace.xxs,
        GlassSpace.lgPlus,
        GlassSpace.md,
      ),
      // The trailing chips sit at the right edge, or wrap under the title
      // on a narrow window instead of overflowing it.
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: GlassSpace.sm,
        runSpacing: GlassSpace.xs,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Flexible(
                child: Text(
                  title.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.overline(color: palette.textTertiary),
                ),
              ),
              const SizedBox(width: GlassSpace.sm),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: GlassSpace.sm,
                  vertical: GlassSpace.xxs,
                ),
                decoration: BoxDecoration(
                  color: palette.controlSurface,
                  borderRadius: BorderRadius.circular(GlassRadii.pill),
                ),
                child: Text(
                  formatIntWithCommas(count),
                  style: GlassText.caption(
                    color: palette.textSecondary,
                    weight: FontWeight.w500,
                    tabular: true,
                  ),
                ),
              ),
              if (isLoading) ...<Widget>[
                const SizedBox(width: GlassSpace.sm),
                const SizedBox(
                  width: GlassControl.spinnerSize,
                  height: GlassControl.spinnerSize,
                  child: CircularProgressIndicator(
                    strokeWidth: GlassControl.spinnerStroke,
                  ),
                ),
              ],
            ],
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _FilterChipPill extends StatelessWidget {
  const _FilterChipPill({
    required this.label,
    required this.palette,
    required this.onClear,
  });

  final String label;
  final DriveGlassPalette palette;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.smPlus,
        GlassSpace.xs,
        GlassSpace.xsPlus,
        GlassSpace.xs,
      ),
      decoration: BoxDecoration(
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(GlassRadii.pill),
        border: Border.all(
          color: palette.accentBorder,
          width: GlassEnvironment.hairlineOf(context),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GlassText.caption(
                color: palette.textPrimary,
                weight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: GlassSpace.xsPlus),
          GlassPill(
            icon: Icons.cancel_rounded,
            chip: true,
            borderless: true,
            tooltip: 'Clear $label filter',
            onTap: onClear,
          ),
        ],
      ),
    );
  }
}

class _EmptyGalleryState extends StatelessWidget {
  const _EmptyGalleryState({
    required this.controller,
    required this.palette,
    required this.onClearSearch,
  });

  final GalleryController controller;
  final DriveGlassPalette palette;
  final VoidCallback onClearSearch;

  @override
  Widget build(BuildContext context) {
    final hasSearch = controller.query.searchQuery.isNotEmpty;
    final hasFilters = controller.browser.hasFilters;
    final scope = controller.query.scope;
    final isAtMyDriveRoot =
        scope == LibraryScope.myDrive && controller.query.folderId.isEmpty;
    final canEnableRecursive =
        scope == LibraryScope.myDrive && !controller.query.recursive;

    final IconData icon;
    final String title;
    final String subtitle;

    final noun = isVideoScope(scope) ? 'videos' : 'files';

    if (hasSearch) {
      icon = Icons.search_off_rounded;
      title = 'No matching $noun';
      subtitle = 'No $noun match "${controller.query.searchQuery}".';
    } else if (hasFilters) {
      icon = Icons.filter_alt_off_rounded;
      title = 'No files match these filters';
      subtitle = 'Clear the filters to see everything here.';
    } else if (scope == LibraryScope.recentlyWatched) {
      icon = Icons.history_rounded;
      title = 'Nothing watched yet';
      subtitle = 'Videos you play in IINA will appear here automatically.';
    } else if (scope == LibraryScope.sharedWebOnly) {
      icon = Icons.people_outline_rounded;
      title = 'No shared web-only $noun';
      subtitle = 'Shared $noun outside My Drive will appear here.';
    } else {
      icon = isVideoScope(scope)
          ? Icons.movie_creation_outlined
          : Icons.folder_open_rounded;
      title = 'No $noun in this folder';
      subtitle = 'Try enabling Include Subfolders or running Incremental Sync.';
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: GlassControl.emptyStateMaxWidth,
        ),
        child: Padding(
          padding: const EdgeInsets.all(GlassSpace.xxl),
          child: Column(
            key: const Key('empty_gallery_state'),
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              GlassIconTile(
                icon: icon,
                size: GlassIconTileSize.large,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[
                    palette.controlHoverSurface,
                    palette.controlSurface,
                  ],
                ),
                glyphColor: palette.textSecondary,
                borderColor: palette.strongHairline,
              ),
              const SizedBox(height: GlassSpace.lg),
              Text(
                title,
                textAlign: TextAlign.center,
                style: GlassText.headline(color: palette.textPrimary),
              ),
              const SizedBox(height: GlassSpace.xsPlus),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: GlassText.body(
                  color: palette.textSecondary,
                  height: GlassType.lineAiry,
                ),
              ),
              const SizedBox(height: GlassSpace.lgPlus),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: GlassSpace.smPlus,
                runSpacing: GlassSpace.sm,
                children: <Widget>[
                  if (hasSearch)
                    GlassPill(
                      key: const Key('empty_clear_search_button'),
                      prominent: true,
                      icon: Icons.close_rounded,
                      label: 'Clear Search',
                      onTap: onClearSearch,
                    ),
                  if (hasFilters)
                    GlassPill(
                      key: const Key('empty_clear_filters_button'),
                      prominent: !hasSearch,
                      icon: Icons.filter_alt_off_rounded,
                      label: 'Clear Filters',
                      onTap: controller.browser.clearFilters,
                    ),
                  if (canEnableRecursive && !hasSearch && !hasFilters)
                    GlassPill(
                      prominent: true,
                      icon: Icons.layers_rounded,
                      label: 'Include Subfolders',
                      onTap: () => controller.setRecursive(true),
                    ),
                  if (!isAtMyDriveRoot)
                    GlassPill(
                      key: const Key('empty_browse_mydrive_button'),
                      icon: Icons.folder_rounded,
                      label: 'Browse My Drive',
                      onTap: () {
                        if (hasSearch) onClearSearch();
                        controller.selectScope(LibraryScope.myDrive);
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ToastStack extends StatefulWidget {
  const _ToastStack({
    required this.toasts,
    required this.palette,
    required this.onDismiss,
    required this.onAction,
  });

  final List<GalleryToast> toasts;
  final DriveGlassPalette palette;
  final ValueChanged<int> onDismiss;
  final ValueChanged<int> onAction;

  @override
  State<_ToastStack> createState() => _ToastStackState();
}

class _ToastStackState extends State<_ToastStack> {
  /// What the stack draws: the live toasts, plus dismissed ones still
  /// fading out where they stood.
  late List<GalleryToast> _shown = widget.toasts;
  final Set<int> _leaving = <int>{};

  @override
  void didUpdateWidget(_ToastStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.toasts, oldWidget.toasts)) return;
    final live = {for (final t in widget.toasts) t.id: t};
    final reduced = GlassEnvironment.motionOf(context).reduced;
    final next = <GalleryToast>[];
    for (final t in _shown) {
      final now = live.remove(t.id);
      if (now != null) {
        next.add(now);
      } else if (!reduced) {
        next.add(t);
        _leaving.add(t.id);
      }
    }
    next.addAll(live.values);
    _shown = next;
    if (reduced) _leaving.clear();
  }

  void _gone(int id) => setState(() {
    _leaving.remove(id);
    _shown = <GalleryToast>[
      for (final t in _shown)
        if (t.id != id) t,
    ];
  });

  @override
  Widget build(BuildContext context) {
    if (_shown.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final toast in _shown)
          if (_leaving.contains(toast.id))
            // Leaving: fades out, takes no clicks, focus or announcements.
            TweenAnimationBuilder<double>(
              key: ValueKey<String>('leaving_${toast.id}'),
              tween: Tween<double>(begin: 1.0, end: 0.0),
              duration: GlassEnvironment.motionOf(context).base,
              curve: GlassMotion.exit,
              onEnd: () => _gone(toast.id),
              builder: (context, t, child) => FadeTransition(
                opacity: AlwaysStoppedAnimation<double>(t),
                child: child,
              ),
              child: IgnorePointer(
                child: ExcludeFocus(
                  child: ExcludeSemantics(
                    child: _AnimatedToastItem(
                      toast: toast,
                      palette: widget.palette,
                      entered: true,
                      onDismiss: (_) {},
                      onAction: (_) {},
                    ),
                  ),
                ),
              ),
            )
          else
            _AnimatedToastItem(
              key: ValueKey<int>(toast.id),
              toast: toast,
              palette: widget.palette,
              onDismiss: widget.onDismiss,
              onAction: widget.onAction,
            ),
      ],
    );
  }
}

class _AnimatedToastItem extends StatelessWidget {
  const _AnimatedToastItem({
    super.key,
    required this.toast,
    required this.palette,
    required this.onDismiss,
    required this.onAction,
    this.entered = false,
  });

  /// Already on screen (leaving): skips the entrance.
  final bool entered;
  final GalleryToast toast;
  final DriveGlassPalette palette;
  final ValueChanged<int> onDismiss;
  final ValueChanged<int> onAction;

  @override
  Widget build(BuildContext context) {
    final (
      IconData icon,
      Color iconColor,
      Color borderColor,
    ) = switch (toast.resolvedSeverity) {
      ToastSeverity.error => (
        Icons.error_rounded,
        palette.statusRed,
        palette.statusRed.withValues(alpha: GlassAlpha.toastRimStrong),
      ),
      ToastSeverity.warning => (
        Icons.warning_amber_rounded,
        palette.statusAmber,
        palette.statusAmber.withValues(alpha: GlassAlpha.toastRimStrong),
      ),
      ToastSeverity.info => (
        Icons.info_rounded,
        palette.accent,
        palette.accent.withValues(alpha: GlassAlpha.toastRimInfo),
      ),
      ToastSeverity.success => (
        Icons.check_circle_rounded,
        palette.statusGreen,
        palette.statusGreen.withValues(alpha: GlassAlpha.toastRimSuccess),
      ),
    };

    final reduced = GlassEnvironment.motionOf(context).reduced;
    final severityLabel = switch (toast.resolvedSeverity) {
      ToastSeverity.error => 'Error',
      ToastSeverity.warning => 'Warning',
      ToastSeverity.info => 'Notice',
      ToastSeverity.success => 'Done',
    };
    final card = Container(
      constraints: const BoxConstraints(maxWidth: _toastMaxWidth),
      // The dismiss chip sets the row height, so the vertical inset shrinks
      // to keep the toast as tall as a one-line message with padding.
      padding: const EdgeInsets.fromLTRB(
        GlassSpace.md,
        GlassSpace.xs,
        GlassSpace.xs,
        GlassSpace.xs,
      ),
      decoration: ShapeDecoration(
        color: palette.overlaySurface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(GlassRadii.control),
          side: BorderSide(
            color: borderColor,
            width: GlassEnvironment.hairlineOf(context),
          ),
        ),
        shadows: GlassElevation.floating,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ExcludeSemantics(
            child: Icon(icon, size: GlassControl.iconLarge, color: iconColor),
          ),
          const SizedBox(width: GlassSpace.sm),
          Flexible(
            child: Semantics(
              liveRegion: true,
              label: '$severityLabel: ${toast.message}',
              excludeSemantics: true,
              // A tap on the message still dismisses, as before.
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onDismiss(toast.id),
                child: Text(
                  toast.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GlassText.callout(
                    color: GlassMedia.onMedia,
                    height: GlassType.lineTight,
                  ),
                ),
              ),
            ),
          ),
          if (toast.actionLabel != null) ...<Widget>[
            const SizedBox(width: GlassSpace.md),
            GlassPressable(
              key: Key('toast_action_${toast.id}'),
              semanticLabel: toast.actionLabel,
              excludeChildSemantics: true,
              onTap: () => onAction(toast.id),
              builder: (context, _, _) => Text(
                toast.actionLabel!,
                style: GlassText.calloutStrong(color: palette.toastActionText),
              ),
            ),
          ],
          const SizedBox(width: GlassSpace.xs),
          GlassPill(
            key: Key('toast_dismiss_${toast.id}'),
            icon: Icons.close_rounded,
            chip: true,
            borderless: true,
            action: true,
            tooltip: 'Dismiss notification',
            semanticLabel: 'Dismiss notification',
            onTap: () => onDismiss(toast.id),
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(top: GlassSpace.xsPlus),
      child: reduced || entered
          ? card
          : TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.0, end: 1.0),
              duration: GlassEnvironment.motionOf(context).surface,
              curve: GlassMotion.spring,
              builder: (context, t, child) => FadeTransition(
                opacity: AlwaysStoppedAnimation<double>(t.clamp(0.0, 1.0)),
                child: Transform.translate(
                  offset: Offset(0, (1.0 - t) * GlassSpace.section),
                  child: Transform.scale(
                    scale:
                        GlassMotion.enterScale +
                        (1.0 - GlassMotion.enterScale) * t,
                    alignment: Alignment.bottomLeft,
                    child: child,
                  ),
                ),
              ),
              child: card,
            ),
    );
  }
}

/// The content pane beside the sidebar, laid out once at the width it will
/// have when the sidebar settles. While the sidebar slot animates, the pane
/// only moves: a per-frame resize would reflow the grid at every column
/// breakpoint on the way. Hiding slides the pane left with the sidebar's
/// edge; showing puts it in its final place and the sidebar slides in.
class _SettledContentPane extends StatelessWidget {
  const _SettledContentPane({required this.sidebarSlot, required this.child});

  final GlobalKey<_AnimatedSidebarSlotState> sidebarSlot;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Zero once the slot has settled, so the pane then fills its box.
          final pending = sidebarSlot.currentState?.pendingWidth ?? 0.0;
          // Rounded: float noise in the sum would relayout the pane per frame.
          final width = pending == 0
              ? constraints.maxWidth
              : math.max(
                  0.0,
                  ((constraints.maxWidth + pending) * 16).roundToDouble() / 16,
                );
          return OverflowBox(
            alignment: pending < 0
                ? AlignmentDirectional.centerEnd
                : AlignmentDirectional.centerStart,
            minWidth: width,
            maxWidth: width,
            child: child,
          );
        },
      ),
    );
  }
}

/// Pads its child from the leading edge by [inset] while the sidebar is
/// hidden. The padding follows the sidebar slot's own animation, frame for
/// frame, so the child never moves on a second clock beside the sidebar.
class _SidebarLinkedInset extends StatelessWidget {
  const _SidebarLinkedInset({
    required this.sidebarSlot,
    required this.collapsed,
    required this.inset,
    required this.child,
  });

  final GlobalKey<_AnimatedSidebarSlotState> sidebarSlot;
  final bool collapsed;
  final double inset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final slot = sidebarSlot.currentState;
    if (slot == null) {
      return Padding(
        padding: EdgeInsetsDirectional.only(start: collapsed ? inset : 0),
        child: child,
      );
    }
    return AnimatedBuilder(
      animation: slot.animation,
      child: child,
      builder: (context, child) => Padding(
        padding: EdgeInsetsDirectional.only(
          start: inset * (1.0 - slot.reveal).clamp(0.0, 1.0),
        ),
        child: child,
      ),
    );
  }
}

/// Shows [child] while [open] and lets it leave animated, as the details panel
/// does. [elsewhere] means another slot shows it now: this one drops it at
/// once, and takes it back at once, so it is never in the tree twice.
class _PreviewSlot extends StatefulWidget {
  const _PreviewSlot({
    required this.open,
    required this.elsewhere,
    required this.child,
  });

  final bool open;
  final bool elsewhere;
  final Widget child;

  @override
  State<_PreviewSlot> createState() => _PreviewSlotState();
}

class _PreviewSlotState extends State<_PreviewSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.open ? 1 : 0,
  )..addStatusListener((_) => setState(() {}));

  @override
  void didUpdateWidget(_PreviewSlot old) {
    super.didUpdateWidget(old);
    final motion = GlassEnvironment.motionOf(context);
    _controller
      ..duration = motion.surface
      ..reverseDuration = motion.base;
    if (widget.elsewhere) {
      _controller.value = 0;
    } else if (widget.open && old.elsewhere) {
      _controller.value = 1;
    } else if (widget.open != old.open) {
      unawaited(widget.open ? _controller.forward() : _controller.reverse());
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.elsewhere || (!widget.open && _controller.isDismissed)) {
      return const SizedBox.shrink();
    }
    return GlassSurfaceTransition(
      animation: _controller,
      slideFrom: const Offset(0.16, 0),
      enterScale: 1.0,
      exitScale: 1.0,
      child: IgnorePointer(
        ignoring: !widget.open,
        child: ExcludeFocus(excluding: !widget.open, child: widget.child),
      ),
    );
  }
}

/// Smoothly animates the left sidebar collapsing and reappearing with width,
/// slide-clip, and gentle opacity choreography (`320ms` open / `260ms` close),
/// keeping the sidebar child at its full width during transition so rows never
/// wrap or overflow, and unmounting it once fully collapsed.
class _AnimatedSidebarSlot extends StatefulWidget {
  const _AnimatedSidebarSlot({
    super.key,
    required this.collapsed,
    required this.child,
  });

  final bool collapsed;
  final Widget child;

  @override
  State<_AnimatedSidebarSlot> createState() => _AnimatedSidebarSlotState();
}

class _AnimatedSidebarSlotState extends State<_AnimatedSidebarSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.collapsed ? 0.0 : 1.0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final motion = GlassEnvironment.motionOf(context);
    _controller
      ..duration = motion.slow
      ..reverseDuration = motion.base;
    final target = widget.collapsed ? 0.0 : 1.0;
    if (motion.reduced && _controller.value != target) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !GlassEnvironment.motionOf(context).reduced) return;
        final currentTarget = widget.collapsed ? 0.0 : 1.0;
        if (_controller.value != currentTarget) {
          _controller.value = currentTarget;
        }
      });
    }
  }

  late final CurvedAnimation _travel = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInOutCubic,
  );

  final GlobalKey _childKey = GlobalKey();
  double? _fullWidth;

  /// Reads the sidebar's own width after layout: only it knows its insets.
  /// Probed when the slot starts moving, not from `build`, which runs on every
  /// animation frame.
  void _probeFullWidth() {
    // shortcut: the width is unknown until the sidebar has been laid out once,
    // so the first show after launching with it hidden still resizes per
    // frame; pass the width in if that ever shows.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _childKey.currentContext?.findRenderObject();
      if (box is RenderBox && box.hasSize) _fullWidth = box.size.width;
    });
  }

  @override
  void initState() {
    super.initState();
    if (!widget.collapsed) _probeFullWidth();
  }

  /// Ticks on every frame of the slot's travel.
  Listenable get animation => _controller;

  /// How much of the sidebar shows, 0 hidden to 1 docked, on the slot's curve.
  double get reveal => _reveal;

  double get _reveal => _travel.value;

  /// How much wider the slot is now than it will be once settled; negative
  /// while it is still opening.
  double get pendingWidth {
    final full = _fullWidth;
    if (full == null) return 0;
    return full * (_reveal - (widget.collapsed ? 0.0 : 1.0));
  }

  @override
  void didUpdateWidget(covariant _AnimatedSidebarSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collapsed == widget.collapsed) return;
    // Before the child unmounts or shrinks: the pane beside the slot travels
    // by the width the slot is about to lose.
    _probeFullWidth();
    final reduced = GlassEnvironment.motionOf(context).reduced;
    if (reduced) {
      _controller.value = widget.collapsed ? 0.0 : 1.0;
    } else if (widget.collapsed) {
      unawaited(_controller.reverse());
    } else {
      unawaited(_controller.forward());
    }
  }

  @override
  void dispose() {
    _travel.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: KeyedSubtree(key: _childKey, child: widget.child),
      builder: (context, child) {
        final raw = _controller.value;
        if (raw <= 0.001 && widget.collapsed) {
          return const SizedBox.shrink();
        }
        final curved = _reveal;
        // The rows fade; the sidebar's own glass does not, because an opacity
        // over the AppKit material behind it costs a composite of the platform
        // view every frame (P1-2).
        final content = (0.45 + 0.55 * curved).clamp(0.0, 1.0);
        return ClipRect(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            widthFactor: curved.clamp(0.0, 1.0),
            child: GlassFadeScope(
              content: content,
              surface: 1.0,
              child: child!,
            ),
          ),
        );
      },
    );
  }
}
