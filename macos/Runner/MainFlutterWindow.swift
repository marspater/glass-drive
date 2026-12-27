import Cocoa
import Darwin
import FlutterMacOS
import Quartz

final class MainFlutterWindow: NSWindow, NSWindowDelegate, NSDraggingDestination {
  private var hostBridgePlugin: HostBridgePlugin?
  private(set) var lastLeftMouseEvent: NSEvent?
  nonisolated(unsafe) private var titlebarFrameObserver: NSObjectProtocol?
  private var isInFullScreenTransition = false
  private var isRepositioningTrafficLights = false
  private var trafficLightRepositionScheduled = false

  /// Our own frame store. AppKit's `setFrameAutosaveName` also persists the
  /// window's tiling state, and a restored tiling state outlives every attempt
  /// to move the window out of it.
  private static let frameDefaultsKey = "GlassDriveWindowFrame"
  private static let freeFrameDefaultsKey = "GlassDriveWindowFreeFrame"
  /// What AppKit's autosave wrote before the frame store was ours.
  private static let legacyAutosaveKey = "NSWindow Frame GlassDriveMainWindow"
  nonisolated static let windowStateDidChange = Notification.Name("GlassDriveWindowStateDidChange")
  /// The size this window falls back to when there is no screen to derive one
  /// from. The derived default lives in `WindowGeometry` (a 70% frame with a
  /// 1400x840 floor); this is that floor, so the two can never disagree.
  static let defaultWindowSize = NSSize(
    width: WindowGeometry.defaultWidthFloor,
    height: WindowGeometry.defaultHeightFloor
  )

  /// Sizes an earlier build opened at when the user had never resized. A frame
  /// stored at one of these is not a choice, so the current default replaces
  /// it once. History only: never add the current default here.
  static let legacyDefaultWindowSizes = [NSSize(width: 1320, height: 840)]

  /// Within two points, so a frame nudged by the window manager still counts.
  static func isLegacyDefaultSize(_ size: NSSize) -> Bool {
    legacyDefaultWindowSizes.contains {
      abs($0.width - size.width) <= 2 && abs($0.height - size.height) <= 2
    }
  }
  /// How close to its edge a press starts resizing the window instead.
  static let resizeMargin: CGFloat = 5

  // Concentric inset geometry matching the floating GlassSidebar (10pt outer margin).
  private let trafficLightLeftInset: CGFloat = 22.0
  private let trafficLightTopInset: CGFloat = 22.0
  private let trafficLightButtonPitch: CGFloat = 20.0

  override func awakeFromNib() {
    #if DEBUG
    // Native tests use the host executable without starting Flutter or
    // acquiring the shared backend. Dart startup would open the live database.
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
      super.awakeFromNib()
      return
    }
    #endif
    MainActor.assumeIsolated {
      guard AppDelegate.acquireBackendOwnership() else {
        let alert = NSAlert()
        alert.messageText = "Glass Drive backend is unavailable"
        alert.informativeText = "Quit the other Glass Drive build before opening this one. If no other build is running, check access to the DriveGallery application support directory."
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        // Do not invoke applicationWillTerminate: this process owns no backend.
        Darwin.exit(EXIT_FAILURE)
      }
      let flutterViewController = FlutterViewController()

      self.isOpaque = false
      self.backgroundColor = .clear
      flutterViewController.backgroundColor = .clear

      // Preserve Display P3 wide color gamut without sRGB clamping.
      self.colorSpace = .displayP3

      self.styleMask.insert(.fullSizeContentView)
      self.titlebarAppearsTransparent = true
      self.titleVisibility = .hidden
      self.titlebarSeparatorStyle = .none
      self.isMovableByWindowBackground = false
      self.appearance = nil
      self.title = "Glass Drive"
      // The window takes part in filling, tiling and full screen like any other
      // macOS window: the green button's Fill and Move & Resize menu needs a
      // resizable, full-screen-capable member of the window cycle.
      self.collectionBehavior = [
        .managed,
        .participatesInCycle,
        .fullScreenPrimary,
        .fullScreenAllowsTiling,
      ]
      // AppKit's own state restoration restores the window frame, tiling state
      // included, and it runs whatever `applicationSupportsSecureRestorableState`
      // says. The frame store below is the single source of truth for the frame.
      self.isRestorable = false
      refreshMinimumSize()

      let toolbar = NSToolbar(identifier: "GlassDriveMainToolbar")
      self.toolbar = toolbar
      self.toolbarStyle = .unifiedCompact

      self.contentViewController = flutterViewController
      let visibleFrames = NSScreen.screens.map(\.visibleFrame)
      // A frame that is exactly the old default was never a user choice; treat
      // it as absent so an existing install picks up the wider default once.
      let restoredFrame = Self.storedWindowFrame().flatMap {
        Self.isLegacyDefaultSize($0.size) ? nil : $0
      }
      if let restored = restoredFrame, isFrameSane(restored) {
        self.setFrame(
          Self.clampedWindowFrame(
            restored,
            visibleFrames: visibleFrames,
            minSize: self.minSize
          ),
          display: true
        )
      } else {
        self.setFrame(initialWindowFrame(current: self.frame), display: true)
      }
      self.delegate = self

      RegisterGeneratedPlugins(registry: flutterViewController)
      let registrar = flutterViewController.registrar(forPlugin: "GlassDriveHostBridge")
      self.hostBridgePlugin = HostBridgePlugin(registrar: registrar, window: self)
      self.registerForDraggedTypes([.fileURL])

      super.awakeFromNib()

      installTitlebarFrameObserver()
      repositionTrafficLights()
      Self.labelWindowButtons(of: self)
    }
  }

  /// The names the window buttons carry for assistive technology. Under the
  /// transparent, repositioned title bar they otherwise read as three
  /// untitled buttons.
  static let windowButtonLabels: [(NSWindow.ButtonType, String)] = [
    (.closeButton, "Close"),
    (.miniaturizeButton, "Minimize"),
    (.zoomButton, "Zoom"),
  ]

  static func labelWindowButtons(of window: NSWindow) {
    for (type, label) in windowButtonLabels {
      guard let button = window.standardWindowButton(type) else { continue }
      button.setAccessibilityLabel(label)
      button.setAccessibilityTitle(label)
    }
  }

  private func isFrameSane(_ frame: NSRect) -> Bool {
    guard frame.width > 0, frame.height > 0 else { return false }
    return NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
  }

  // MARK: - Minimum size

  /// The workspace is designed for 960 by 640, but a minimum that is larger than
  /// the tile macOS wants to apply leaves the window pinned: every tile geometry
  /// the system asks for is clamped to the minimum, so the window keeps its tile
  /// with none of its freedom.
  private func refreshMinimumSize() {
    let minimum = WindowGeometry.minimumSize(
      visibleFrames: NSScreen.screens.map(\.visibleFrame)
    )
    if minSize != minimum {
      minSize = minimum
    }
    // A full-screen tile may not be offered a window whose minimum cannot fit.
    if minFullScreenContentSize != minimum {
      minFullScreenContentSize = minimum
    }
  }

  // MARK: - Frame store

  private static func storedWindowFrame() -> NSRect? {
    let defaults = UserDefaults.standard
    if let stored = defaults.string(forKey: frameDefaultsKey),
       let frame = WindowGeometry.frame(fromStored: stored) {
      return frame
    }
    // AppKit's autosave also carries the tiling state; take the untiled frame
    // out of it and drop the key so no tiling state is ever restored again.
    guard let legacy = defaults.string(forKey: legacyAutosaveKey) else { return nil }
    defaults.removeObject(forKey: legacyAutosaveKey)
    return WindowGeometry.legacyFrame(fromAutosave: legacy)
  }

  private var pendingFrameSave: DispatchWorkItem?

  /// A drag fires `windowDidMove` once per step; the frame is written once the
  /// window comes to rest.
  private func scheduleFrameSave() {
    guard !isFullScreenOrTransitioning else { return }
    pendingFrameSave?.cancel()
    let frame = self.frame
    let item = DispatchWorkItem { [weak self] in self?.save(frame) }
    pendingFrameSave = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
  }

  /// The last size and place the user chose, kept while the window is filled
  /// or tiled and across launches. The saved frame cannot serve: it is the
  /// fill or tile itself, and would leave no smaller size to return to.
  private var freeFrame: NSRect? {
    UserDefaults.standard.string(forKey: Self.freeFrameDefaultsKey)
      .flatMap(WindowGeometry.frame(fromStored:))
  }

  private func rememberFreeFrame(_ frame: NSRect) {
    // An arranged frame is the app's own, even after `visibleFrame` has moved on.
    guard arrangement == nil,
          !NSScreen.screens.contains(where: { WindowGeometry.isArranged(frame, in: $0.visibleFrame) })
    else { return }
    UserDefaults.standard.set(NSStringFromRect(frame), forKey: Self.freeFrameDefaultsKey)
  }

  private func save(_ frame: NSRect) {
    UserDefaults.standard.set(NSStringFromRect(frame), forKey: Self.frameDefaultsKey)
    rememberFreeFrame(frame)
  }

  private func saveFrameNow() {
    pendingFrameSave?.cancel()
    pendingFrameSave = nil
    // The full-screen frame is not the user's window size.
    guard !isFullScreenOrTransitioning else { return }
    save(frame)
  }

  private var isFullScreenOrTransitioning: Bool {
    isInFullScreenTransition || styleMask.contains(.fullScreen)
  }

  // MARK: - Arrangements

  private(set) var arrangement: WindowArrangement?
  /// The frame the last arrangement asked for, so the move notifications its
  /// own animation produces are not mistaken for a drag.
  static func framesMatch(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
    abs(lhs.origin.x - rhs.origin.x) < 1
      && abs(lhs.origin.y - rhs.origin.y) < 1
      && abs(lhs.width - rhs.width) < 1
      && abs(lhs.height - rhs.height) < 1
  }

  private func isSettling(_ candidate: NSRect) -> Bool {
    guard let expectedFrame else { return false }
    return Self.framesMatch(candidate, expectedFrame)
  }

  private var expectedFrame: NSRect?

  /// Fills the screen, or takes half of it. Applies a frame the window's own
  /// minimum allows, which is the whole point: a frame below it is ignored.
  func arrange(_ target: WindowArrangement, animate: Bool = true) {
    guard !styleMask.contains(.fullScreen) else { return }
    guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
    rememberFreeFrame(frame)
    arrangement = target
    apply(
      WindowGeometry.frame(
        for: target, in: visible, minimum: minSize, fillGutter: Self.systemFillGutter
      ),
      animate: animate
    )
    publishWindowState()
  }

  static func clampedRestoreFrame(
    _ restoreFrame: NSRect?,
    fallbackVisible: NSRect,
    visibleFrames: [NSRect],
    minSize: NSSize
  ) -> NSRect {
    guard let previous = restoreFrame,
          previous.width > 0,
          previous.height > 0,
          visibleFrames.contains(where: { $0.intersects(previous) })
    else {
      return WindowGeometry.defaultFrame(visible: fallbackVisible, minimum: minSize)
    }
    return clampedWindowFrame(previous, visibleFrames: visibleFrames, minSize: minSize)
  }

  /// The border macOS leaves around a filled window, per "Tiled windows have
  /// margins" in System Settings; on unless the user turned it off.
  private static var systemFillGutter: CGFloat {
    let margins = UserDefaults(suiteName: "com.apple.WindowManager")?
      .object(forKey: "EnableTiledWindowMargins") as? Bool
    return margins ?? true ? WindowGeometry.tileGutter : 0
  }

  private var restoresAfterFullScreen = false

  /// Back to the size before the window was filled, tiled or in full screen.
  func restoreWindowSize() {
    // A toggle AppKit drops mid-transition would leave the restore pending.
    guard !isInFullScreenTransition else { return }
    if styleMask.contains(.fullScreen) {
      restoresAfterFullScreen = true
      toggleFullScreen(nil)
      return
    }
    guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
    arrangement = nil
    apply(
      Self.clampedRestoreFrame(
        freeFrame,
        fallbackVisible: visible,
        visibleFrames: NSScreen.screens.map(\.visibleFrame),
        minSize: minSize
      ),
      animate: true
    )
    publishWindowState()
  }

  /// Zoom, as the green button and a double-click on the title bar do it: out to
  /// fill the screen and back to the size the window had before.
  func zoomWindow() {
    guard !styleMask.contains(.fullScreen) else { return }
    guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
    if WindowGeometry.isFilled(frame, in: visible) {
      restoreWindowSize()
    } else {
      arrange(.fill)
    }
  }

  private func apply(_ target: NSRect, animate: Bool) {
    expectedFrame = target
    setFrame(target, display: true, animate: animate)
  }

  func toggleWindowFullScreen() {
    toggleFullScreen(nil)
  }

  /// The Flutter drag regions cover most of the title bar band, so AppKit never
  /// sees the double-click there. Answer it the way the system would.
  func performTitlebarDoubleClick() {
    switch WindowGeometry.titlebarDoubleClickAction(
      UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
    ) {
    case .maximize:
      zoomWindow()
    case .minimize:
      performMiniaturize(nil)
    case .none:
      break
    }
  }

  var windowState: WindowStateSnapshot {
    WindowStateSnapshot(
      arrangement: arrangement?.bridgeName,
      isZoomed: (screen ?? NSScreen.main).map {
        WindowGeometry.isFilled(frame, in: $0.visibleFrame)
      } ?? false,
      isFullScreen: styleMask.contains(.fullScreen)
    )
  }

  private func publishWindowState() {
    NotificationCenter.default.post(name: Self.windowStateDidChange, object: self)
  }

  static func clampedWindowFrame(
    _ frame: NSRect,
    visibleFrames: [NSRect],
    minSize: NSSize
  ) -> NSRect {
    guard !visibleFrames.isEmpty else {
      return NSRect(
        x: frame.origin.x,
        y: frame.origin.y,
        width: max(frame.width, minSize.width),
        height: max(frame.height, minSize.height)
      )
    }
    let targetVisible = visibleFrames.max { lhs, rhs in
      let lhsArea = lhs.intersection(frame).width * lhs.intersection(frame).height
      let rhsArea = rhs.intersection(frame).width * rhs.intersection(frame).height
      return lhsArea < rhsArea
    } ?? visibleFrames[0]

    let minWidth = min(minSize.width, targetVisible.width)
    let minHeight = min(minSize.height, targetVisible.height)
    let width = min(max(frame.width, minWidth), targetVisible.width)
    let height = min(max(frame.height, minHeight), targetVisible.height)
    let x = min(max(frame.origin.x, targetVisible.minX), targetVisible.maxX - width)
    let y = min(max(frame.origin.y, targetVisible.minY), targetVisible.maxY - height)
    return NSRect(x: x, y: y, width: width, height: height)
  }

  deinit {
    if let observer = titlebarFrameObserver {
      NotificationCenter.default.removeObserver(observer)
      titlebarFrameObserver = nil
    }
  }

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown, .leftMouseDragged:
      lastLeftMouseEvent = event
    case .leftMouseUp:
      lastLeftMouseEvent = nil
    default:
      break
    }
    if routeTitlebarEventToFlutter(event) { return }
    super.sendEvent(event)
  }

  // Presses that AppKit's title bar took for itself and we gave to Flutter instead.
  private var titlebarLeftPress = false
  private var titlebarRightPress = false

  /// The transparent title bar lies above the Flutter view and takes every
  /// press in its band, so the tab strip drawn under it never saw a click.
  /// Presses there (not on the traffic lights) go to Flutter, which starts
  /// the window drag itself from empty areas.
  private func routeTitlebarEventToFlutter(_ event: NSEvent) -> Bool {
    guard let flutter = contentViewController as? FlutterViewController else { return false }
    switch event.type {
    case .leftMouseDown, .rightMouseDown:
      // The top edge and the sides beside it resize the window; they lie inside
      // the title bar band on purpose, so they must not become a drag.
      guard event.locationInWindow.y <= frame.height - Self.resizeMargin,
            event.locationInWindow.x >= Self.resizeMargin,
            event.locationInWindow.x <= frame.width - Self.resizeMargin,
            !styleMask.contains(.fullScreen),
            let content = contentView,
            let themeFrame = content.superview,
            let hit = themeFrame.hitTest(event.locationInWindow),
            !hit.isDescendant(of: content),
            !(hit is NSControl)
      else { return false }
      if event.type == .leftMouseDown {
        // Second clicks too: quick clicks on the tab strip must reach it, and
        // Flutter's empty areas answer the title bar double-click themselves.
        titlebarLeftPress = true
        // super.sendEvent would have made the window key on this press.
        if !isKeyWindow { makeKeyAndOrderFront(nil) }
        flutter.mouseDown(with: event)
      } else {
        titlebarRightPress = true
        flutter.rightMouseDown(with: event)
      }
      return true
    case .leftMouseDragged where titlebarLeftPress:
      flutter.mouseDragged(with: event)
      return true
    case .leftMouseUp where titlebarLeftPress:
      titlebarLeftPress = false
      flutter.mouseUp(with: event)
      return true
    case .rightMouseDragged where titlebarRightPress:
      flutter.rightMouseDragged(with: event)
      return true
    case .rightMouseUp where titlebarRightPress:
      titlebarRightPress = false
      flutter.rightMouseUp(with: event)
      return true
    default:
      return false
    }
  }

  /// A window drag, a file drag and a context menu each run their own event
  /// loop and swallow the mouse-up. Flutter then believes the button is still
  /// held and ignores the next clicks. Tell it about every button that is up.
  func resyncFlutterMouseButtons() {
    guard let flutter = contentViewController as? FlutterViewController else { return }
    let pressed = NSEvent.pressedMouseButtons
    func up(_ type: NSEvent.EventType) -> NSEvent? {
      NSEvent.mouseEvent(
        with: type,
        location: mouseLocationOutsideOfEventStream,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: windowNumber,
        context: nil,
        eventNumber: 0,
        clickCount: 1,
        pressure: 0
      )
    }
    if pressed & 1 == 0 {
      titlebarLeftPress = false
      lastLeftMouseEvent = nil
      if let e = up(.leftMouseUp) { flutter.mouseUp(with: e) }
    }
    if pressed & 2 == 0 {
      titlebarRightPress = false
      if let e = up(.rightMouseUp) { flutter.rightMouseUp(with: e) }
    }
  }

  override func layoutIfNeeded() {
    super.layoutIfNeeded()
    scheduleRepositionTrafficLights()
  }

  private func scheduleRepositionTrafficLights() {
    guard !trafficLightRepositionScheduled else { return }
    trafficLightRepositionScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.trafficLightRepositionScheduled = false
      self.repositionTrafficLights()
    }
  }

  /// Only reached when no stored frame exists, so a user's own frame always
  /// wins over the default.
  private func initialWindowFrame(current: NSRect) -> NSRect {
    guard let visible = (self.screen ?? NSScreen.main)?.visibleFrame else {
      let width = max(Self.defaultWindowSize.width, minSize.width)
      let height = max(Self.defaultWindowSize.height, minSize.height)
      return NSRect(x: current.origin.x, y: current.origin.y, width: width, height: height)
    }
    return WindowGeometry.defaultFrame(visible: visible, minimum: minSize)
  }

  private func installTitlebarFrameObserver() {
    removeTitlebarFrameObserver()
    guard let titlebarView = standardWindowButton(.closeButton)?.superview else { return }
    titlebarView.postsFrameChangedNotifications = true
    titlebarFrameObserver = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification,
      object: titlebarView,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.repositionTrafficLights()
      }
    }
  }

  private func removeTitlebarFrameObserver() {
    if let observer = titlebarFrameObserver {
      NotificationCenter.default.removeObserver(observer)
      titlebarFrameObserver = nil
    }
  }

  static func trafficLightOriginX(
    index: Int,
    buttonWidth: CGFloat,
    containerWidth: CGFloat,
    leftInset: CGFloat,
    buttonPitch: CGFloat,
    isRightToLeft: Bool
  ) -> CGFloat {
    let offset = leftInset + CGFloat(index) * buttonPitch
    return isRightToLeft ? containerWidth - offset - buttonWidth : offset
  }

  private func repositionTrafficLights() {
    guard !isRepositioningTrafficLights,
          !isInFullScreenTransition,
          !styleMask.contains(.fullScreen)
    else { return }

    let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    let buttons = types.compactMap { standardWindowButton($0) }
    guard buttons.count == 3,
          let titlebarView = buttons[0].superview,
          buttons[0].window === self
    else { return }

    let containerWidth = titlebarView.bounds.width
    let containerHeight = titlebarView.bounds.height
    let isRTL = windowTitlebarLayoutDirection == .rightToLeft
    guard !isRTL || containerWidth > 0 else { return }

    isRepositioningTrafficLights = true
    defer { isRepositioningTrafficLights = false }

    for (index, button) in buttons.enumerated() {
      var frame = button.frame
      let targetX = Self.trafficLightOriginX(
        index: index,
        buttonWidth: frame.width,
        containerWidth: containerWidth,
        leftInset: trafficLightLeftInset,
        buttonPitch: trafficLightButtonPitch,
        isRightToLeft: isRTL
      )
      let targetY: CGFloat
      if titlebarView.isFlipped {
        targetY = trafficLightTopInset
      } else {
        targetY = max(4.0, containerHeight - trafficLightTopInset - frame.height)
      }
      if abs(frame.origin.x - targetX) > 0.25 || abs(frame.origin.y - targetY) > 0.25 {
        frame.origin.x = targetX
        frame.origin.y = targetY
        button.setFrameOrigin(frame.origin)
      }
    }
  }

  // MARK: - NSWindowDelegate

  func windowDidResize(_ notification: Notification) {
    repositionTrafficLights()
  }

  func windowDidMove(_ notification: Notification) {
    if isSettling(frame) { return }
    // A drag takes the window out of whatever arrangement it was in.
    clearArrangement()
    scheduleFrameSave()
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    repositionTrafficLights()
    if !isSettling(frame) {
      clearArrangement()
    }
    saveFrameNow()
  }

  private func clearArrangement() {
    expectedFrame = nil
    guard arrangement != nil else { return }
    arrangement = nil
    publishWindowState()
  }

  func windowDidChangeScreen(_ notification: Notification) {
    refreshMinimumSize()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    repositionTrafficLights()
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    repositionTrafficLights()
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    saveFrameNow()
    isInFullScreenTransition = true
    toolbar?.isVisible = false
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    isInFullScreenTransition = false
    arrangement = nil
    publishWindowState()
  }

  func windowWillExitFullScreen(_ notification: Notification) {
    isInFullScreenTransition = true
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    toolbar?.isVisible = true
    isInFullScreenTransition = false
    installTitlebarFrameObserver()
    publishWindowState()
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.repositionTrafficLights()
      if self.restoresAfterFullScreen {
        self.restoresAfterFullScreen = false
        self.restoreWindowSize()
      }
    }
  }

  // A failed transition sends no "did", which would stop frame saves for good.
  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    toolbar?.isVisible = true
    isInFullScreenTransition = false
  }

  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    isInFullScreenTransition = false
    restoresAfterFullScreen = false
  }

  // Close hides instead: the Flutter view can't be rebuilt once the window closes.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if styleMask.contains(.fullScreen) {
      NSApp.hide(nil)
    } else {
      orderOut(nil)
    }
    return false
  }

  func prepareForTermination() {
    lastLeftMouseEvent = nil
    saveFrameNow()
    removeTitlebarFrameObserver()
    hostBridgePlugin?.dispose()
  }

  func windowWillClose(_ notification: Notification) {
    prepareForTermination()
  }

  // MARK: - NSDraggingDestination

  private func isOwnDrag(_ sender: NSDraggingInfo) -> Bool {
    guard let source = sender.draggingSource as? AnyObject, let bridge = hostBridgePlugin else {
      return false
    }
    return source === bridge
  }

  /// What a drop does (`intent`, sent to Dart) and what AppKit is told.
  ///
  /// The destination is the cloud, so a drop copies. Only a Command-drag
  /// moves: Dart then trashes each original once Drive holds the same bytes.
  ///
  /// AppKit is never told `.move`: that lets the drag source delete its
  /// originals as soon as the drop is accepted, before anything is uploaded.
  /// A source that allows nothing else is refused (`[]`).
  static func negotiateDragOperations(
    sourceMask: NSDragOperation,
    modifierFlags: NSEvent.ModifierFlags
  ) -> (intent: NSDragOperation, appKitOperation: NSDragOperation) {
    // AppKit can narrow the mask to `.generic` while Command is held.
    let wantsMove = modifierFlags.contains(.command)
      && !modifierFlags.contains(.option)
      && !sourceMask.isDisjoint(with: [.move, .generic])
    // Prefer `.generic` for moves so AppKit does not display a `+` copy badge.
    let safe: [NSDragOperation] = wantsMove ? [.generic, .copy] : [.copy, .generic]
    guard let appKitOperation = safe.first(where: { sourceMask.contains($0) }) else {
      return ([], [])
    }
    return (wantsMove ? .move : .copy, appKitOperation)
  }

  // Runs on every pointer move: it reads neither the pasteboard nor the disk.
  private func negotiatedDragOperation(
    for sender: NSDraggingInfo
  ) -> (intent: NSDragOperation, appKitOperation: NSDragOperation) {
    guard !isOwnDrag(sender) else { return ([], []) }
    return Self.negotiateDragOperations(
      sourceMask: sender.draggingSourceOperationMask,
      // The keys held now. `NSApp.currentEvent` can be an old event while the
      // drag comes from another app, and a stale Command would mean a move.
      modifierFlags: NSEvent.modifierFlags
    )
  }

  /// Whether Dart shows the drop overlay for the drag over the window.
  private var showsDropOverlay = false

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    return draggingUpdated(sender)
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    hideDropOverlay()
  }

  func draggingEnded(_ sender: NSDraggingInfo) {
    hideDropOverlay()
  }

  private func hideDropOverlay() {
    showsDropOverlay = false
    hostBridgePlugin?.notifyFilesHovering(0)
  }

  // A modifier key pressed mid-drag can change whether the drop is accepted.
  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    let operation = negotiatedDragOperation(for: sender).appKitOperation
    if operation == [] {
      if showsDropOverlay { hideDropOverlay() }
    } else if !showsDropOverlay {
      showsDropOverlay = true
      hostBridgePlugin?.notifyFilesHovering(
        max(1, sender.draggingPasteboard.pasteboardItems?.count ?? 1)
      )
    }
    return operation
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let negotiated = negotiatedDragOperation(for: sender)
    guard negotiated.appKitOperation != [] else { return false }
    let urls = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] ?? []
    let paths = urls.map(\.path).filter { !$0.isEmpty }
    guard !paths.isEmpty else { return false }
    hostBridgePlugin?.notifyFilesDropped(
      paths,
      operation: negotiated.intent == .move ? "move" : "copy"
    )
    return true
  }

  // MARK: - Quick Look Panel Responder

  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
    return MainActor.assumeIsolated {
      hostBridgePlugin != nil
    }
  }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      guard let controller = hostBridgePlugin?.quickLookController else { return }
      panel.dataSource = controller
      panel.delegate = controller
    }
  }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    MainActor.assumeIsolated {
      panel.dataSource = nil
      panel.delegate = nil
    }
  }
}
