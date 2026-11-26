import Cocoa
import FlutterMacOS
import Quartz

final class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var hostBridgePlugin: HostBridgePlugin?
  private(set) var lastLeftMouseEvent: NSEvent?
  private var titlebarFrameObserver: NSObjectProtocol?
  private var isInFullScreenTransition = false
  private var isRepositioningTrafficLights = false

  // Concentric inset geometry matching the floating GlassSidebar (10pt outer margin).
  private let trafficLightLeftInset: CGFloat = 22.0
  private let trafficLightTopInset: CGFloat = 22.0
  private let trafficLightButtonPitch: CGFloat = 20.0

  override func awakeFromNib() {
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
    self.minSize = NSSize(width: 960, height: 640)

    let toolbar = NSToolbar(identifier: "GlassDriveMainToolbar")
    self.toolbar = toolbar
    self.toolbarStyle = .unifiedCompact

    let initialFrame = initialWindowFrame(current: self.frame)
    self.contentViewController = flutterViewController
    self.setFrame(initialFrame, display: true)
    self.delegate = self

    RegisterGeneratedPlugins(registry: flutterViewController)
    let registrar = flutterViewController.registrar(forPlugin: "GlassDriveHostBridge")
    self.hostBridgePlugin = HostBridgePlugin(registrar: registrar, window: self)

    super.awakeFromNib()

    installTitlebarFrameObserver()
    repositionTrafficLights()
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
    super.sendEvent(event)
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
        width: max(targetWidth, 960),
        height: max(targetHeight, 640)
      )
    }
    let width = min(targetWidth, visible.width - 40)
    let height = min(targetHeight, visible.height - 40)
    let originX = visible.midX - width / 2.0
    let originY = visible.midY - height / 2.0
    return NSRect(x: originX, y: originY, width: max(width, 960), height: max(height, 640))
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

  func windowWillClose(_ notification: Notification) {
    lastLeftMouseEvent = nil
    removeTitlebarFrameObserver()
    hostBridgePlugin?.dispose()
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
