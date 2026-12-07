import Cocoa
import Darwin
import FlutterMacOS
import Quartz

final class MainFlutterWindow: NSWindow, NSWindowDelegate, NSDraggingDestination {
  private var hostBridgePlugin: HostBridgePlugin?
  private(set) var lastLeftMouseEvent: NSEvent?
  private var titlebarFrameObserver: NSObjectProtocol?
  private var isInFullScreenTransition = false
  private var isRepositioningTrafficLights = false

  private static let windowAutosaveName = NSWindow.FrameAutosaveName("GlassDriveMainWindow")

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
    // Never larger than the screen, or the window cannot fit on a small display.
    let visible = (self.screen ?? NSScreen.main)?.visibleFrame.size
    self.minSize = NSSize(
      width: min(960, visible?.width ?? 960),
      height: min(640, visible?.height ?? 640)
    )

    let toolbar = NSToolbar(identifier: "GlassDriveMainToolbar")
    self.toolbar = toolbar
    self.toolbarStyle = .unifiedCompact

    self.contentViewController = flutterViewController
    let restoredSavedFrame = self.setFrameUsingName(Self.windowAutosaveName)
    let visibleFrames = NSScreen.screens.map(\.visibleFrame)
    if !restoredSavedFrame || !isFrameSane(self.frame) {
      let initialFrame = initialWindowFrame(current: self.frame)
      self.setFrame(initialFrame, display: true)
    } else {
      let clamped = Self.clampedWindowFrame(
        self.frame,
        visibleFrames: visibleFrames,
        minSize: self.minSize
      )
      if clamped != self.frame {
        self.setFrame(clamped, display: true)
      }
    }
    self.setFrameAutosaveName(Self.windowAutosaveName)
    self.delegate = self

    RegisterGeneratedPlugins(registry: flutterViewController)
    let registrar = flutterViewController.registrar(forPlugin: "GlassDriveHostBridge")
    self.hostBridgePlugin = HostBridgePlugin(registrar: registrar, window: self)
    self.registerForDraggedTypes([.fileURL])

    super.awakeFromNib()

    installTitlebarFrameObserver()
    repositionTrafficLights()
  }

  private func isFrameSane(_ frame: NSRect) -> Bool {
    guard frame.width >= minSize.width, frame.height >= minSize.height else {
      return false
    }
    return NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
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
    removeTitlebarFrameObserver()
    hostBridgePlugin?.dispose()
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
      guard !styleMask.contains(.fullScreen),
            let content = contentView,
            let themeFrame = content.superview,
            let hit = themeFrame.hitTest(event.locationInWindow),
            !hit.isDescendant(of: content),
            !(hit is NSControl)
      else { return false }
      if event.type == .leftMouseDown {
        if event.clickCount == 2 {
          // Keep the system's double-click on the title bar (zoom or minimize).
          return false
        }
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
    repositionTrafficLights()
  }

  private func initialWindowFrame(current: NSRect) -> NSRect {
    let targetWidth = max(1320.0, current.width)
    let targetHeight = max(840.0, current.height)
    guard let visible = (self.screen ?? NSScreen.main)?.visibleFrame else {
      return NSRect(
        x: current.origin.x,
        y: current.origin.y,
        width: max(targetWidth, minSize.width),
        height: max(targetHeight, minSize.height)
      )
    }
    let width = min(max(min(targetWidth, visible.width - 40), minSize.width), visible.width)
    let height = min(max(min(targetHeight, visible.height - 40), minSize.height), visible.height)
    let originX = visible.midX - width / 2.0
    let originY = visible.midY - height / 2.0
    return NSRect(x: originX, y: originY, width: width, height: height)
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
      self?.repositionTrafficLights()
    }
  }

  private func removeTitlebarFrameObserver() {
    if let observer = titlebarFrameObserver {
      NotificationCenter.default.removeObserver(observer)
      titlebarFrameObserver = nil
    }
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

    isRepositioningTrafficLights = true
    defer { isRepositioningTrafficLights = false }

    let containerHeight = titlebarView.bounds.height
    for (index, button) in buttons.enumerated() {
      var frame = button.frame
      let targetX = trafficLightLeftInset + CGFloat(index) * trafficLightButtonPitch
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

  func windowDidEndLiveResize(_ notification: Notification) {
    repositionTrafficLights()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    repositionTrafficLights()
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    repositionTrafficLights()
  }

  func windowWillEnterFullScreen(_ notification: Notification) {
    isInFullScreenTransition = true
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    isInFullScreenTransition = false
  }

  func windowWillExitFullScreen(_ notification: Notification) {
    isInFullScreenTransition = true
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    isInFullScreenTransition = false
    installTitlebarFrameObserver()
    DispatchQueue.main.async { [weak self] in
      self?.repositionTrafficLights()
    }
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

  func windowWillClose(_ notification: Notification) {
    lastLeftMouseEvent = nil
    removeTitlebarFrameObserver()
    hostBridgePlugin?.dispose()
  }

  // MARK: - NSDraggingDestination

  private func droppedFileURLs(from sender: NSDraggingInfo) -> [URL] {
    if let source = sender.draggingSource as? AnyObject,
       let bridge = hostBridgePlugin,
       source === bridge {
      return []
    }
    let objects = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] ?? []
    return objects.filter { !$0.path.isEmpty }
  }

  static func areAllURLsOnSameVolume(_ urls: [URL], as destinationURL: URL) -> Bool {
    guard !urls.isEmpty else { return false }
    let destVolume: URL?
    do {
      destVolume = try destinationURL.resourceValues(forKeys: [.volumeURLKey]).volume
    } catch {
      NSLog("Glass Drive: areAllURLsOnSameVolume destination resourceValues failed for %@: %@", destinationURL.path, error.localizedDescription)
      return false
    }
    guard let destVolume else {
      return false
    }
    return urls.allSatisfy { url in
      do {
        guard let srcVolume = try url.resourceValues(forKeys: [.volumeURLKey]).volume else {
          return false
        }
        return srcVolume == destVolume
      } catch {
        NSLog("Glass Drive: areAllURLsOnSameVolume source resourceValues failed for %@: %@", url.path, error.localizedDescription)
        return false
      }
    }
  }

  static func resolveDragOperation(
    sourceMask: NSDragOperation,
    modifierFlags: NSEvent.ModifierFlags,
    isSameVolume: Bool
  ) -> NSDragOperation {
    let hasOption = modifierFlags.contains(.option)
    let hasCommand = modifierFlags.contains(.command)

    let preferred: NSDragOperation
    if hasOption && !hasCommand {
      preferred = .copy
    } else if hasCommand && !hasOption {
      preferred = .move
    } else {
      preferred = isSameVolume ? .move : .copy
    }

    if sourceMask.contains(preferred) {
      return preferred
    }
    if sourceMask.contains(.copy) {
      return .copy
    }
    if sourceMask.contains(.move) {
      return .move
    }
    if sourceMask.contains(.generic) {
      return preferred
    }
    return []
  }

  /// Maps a resolved user-intended drag operation to the `NSDragOperation`
  /// reported back to AppKit (`draggingEntered` / `draggingUpdated`).
  ///
  /// Returning `.move` to AppKit authorizes an external drag source to delete
  /// its original files in `draggingSession(_:endedAt:operation:)` as soon as
  /// `performDragOperation(_:)` returns `true`, before Dart has opened, read,
  /// or uploaded them. Instead, negotiate a non-destructive operation
  /// (`.generic` when supported so no copy `+` badge is shown, otherwise
  /// `.copy`) while forwarding the resolved `"move"` intent to Dart so Glass
  /// Drive moves/trashes the source only after the transfer succeeds.
  ///
  /// If a move-only source offers neither `.generic` nor `.copy`, `.move` is
  /// returned as a last resort and `performDragOperation(_:)` stages the
  /// dropped files before returning `true`.
  static func appKitDragOperation(
    for intent: NSDragOperation,
    sourceMask: NSDragOperation
  ) -> NSDragOperation {
    guard intent != [] else { return [] }
    if intent == .move {
      if sourceMask.contains(.generic) {
        return .generic
      }
      if sourceMask.contains(.copy) {
        return .copy
      }
      if sourceMask.contains(.move) {
        return .move
      }
      return []
    }
    if sourceMask.contains(intent) {
      return intent
    }
    if sourceMask.contains(.generic) {
      return .generic
    }
    return []
  }

  static func negotiateDragOperations(
    sourceMask: NSDragOperation,
    modifierFlags: NSEvent.ModifierFlags,
    isSameVolume: Bool
  ) -> (intent: NSDragOperation, appKitOperation: NSDragOperation) {
    let intent = resolveDragOperation(
      sourceMask: sourceMask,
      modifierFlags: modifierFlags,
      isSameVolume: isSameVolume
    )
    let appKitOperation = appKitDragOperation(for: intent, sourceMask: sourceMask)
    return (intent, appKitOperation)
  }

  static func stageDroppedFiles(
    _ urls: [URL],
    in baseDirectory: URL = FileManager.default.temporaryDirectory,
    fileManager: FileManager = .default
  ) -> [String]? {
    guard !urls.isEmpty else { return nil }
    let stageDir = baseDirectory.appendingPathComponent(
      "glass_drive_drag_stage_\(UUID().uuidString)",
      isDirectory: true
    )
    do {
      try fileManager.createDirectory(at: stageDir, withIntermediateDirectories: true)
      var stagedPaths: [String] = []
      stagedPaths.reserveCapacity(urls.count)
      for url in urls {
        var destURL = stageDir.appendingPathComponent(url.lastPathComponent)
        if fileManager.fileExists(atPath: destURL.path) {
          let ext = url.pathExtension
          let stem = url.deletingPathExtension().lastPathComponent
          let uniqueName = ext.isEmpty
            ? "\(stem)_\(UUID().uuidString)"
            : "\(stem)_\(UUID().uuidString).\(ext)"
          destURL = stageDir.appendingPathComponent(uniqueName)
        }
        try fileManager.copyItem(at: url, to: destURL)
        stagedPaths.append(destURL.path)
      }
      return stagedPaths
    } catch {
      NSLog("Glass Drive: stageDroppedFiles failed: %@", error.localizedDescription)
      try? fileManager.removeItem(at: stageDir)
      return nil
    }
  }

  private func resolvedDragOperation(
    for sender: NSDraggingInfo
  ) -> (urls: [URL], intent: NSDragOperation, appKitOperation: NSDragOperation) {
    let urls = droppedFileURLs(from: sender)
    guard !urls.isEmpty else { return ([], [], []) }
    let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
    let sameVolume = Self.areAllURLsOnSameVolume(
      urls,
      as: FileManager.default.homeDirectoryForCurrentUser
    )
    let negotiated = Self.negotiateDragOperations(
      sourceMask: sender.draggingSourceOperationMask,
      modifierFlags: flags,
      isSameVolume: sameVolume
    )
    return (urls, negotiated.intent, negotiated.appKitOperation)
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    return resolvedDragOperation(for: sender).appKitOperation
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    return resolvedDragOperation(for: sender).appKitOperation
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let resolved = resolvedDragOperation(for: sender)
    let paths = resolved.urls.map(\.path).filter { !$0.isEmpty }
    guard !paths.isEmpty, resolved.intent != [], resolved.appKitOperation != [] else {
      return false
    }
    if resolved.appKitOperation == .move {
      guard let stagedPaths = Self.stageDroppedFiles(resolved.urls) else {
        return false
      }
      hostBridgePlugin?.notifyFilesDropped(stagedPaths, operation: "copy")
      return true
    }
    let operationName = (resolved.intent == .move) ? "move" : "copy"
    hostBridgePlugin?.notifyFilesDropped(paths, operation: operationName)
    return true
  }

  // MARK: - Quick Look Panel Responder

  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
    return hostBridgePlugin != nil
  }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    guard let controller = hostBridgePlugin?.quickLookController else { return }
    panel.dataSource = controller
    panel.delegate = controller
  }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    panel.dataSource = nil
    panel.delegate = nil
  }
}
