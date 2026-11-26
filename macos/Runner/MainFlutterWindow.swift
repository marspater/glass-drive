import Cocoa
import FlutterMacOS
import Quartz

class MainFlutterWindow: NSWindow {
  private var hostBridgePlugin: HostBridgePlugin?
  private(set) var lastLeftMouseEvent: NSEvent?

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

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()

    self.isOpaque = false
    self.backgroundColor = .clear
    flutterViewController.backgroundColor = .clear

    self.styleMask.insert(.fullSizeContentView)
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.titlebarSeparatorStyle = .none
    self.isMovableByWindowBackground = false
    self.appearance = nil
    self.minSize = NSSize(width: 960, height: 640)

    let toolbar = NSToolbar(identifier: "DriveGlassMainToolbar")
    self.toolbar = toolbar
    self.toolbarStyle = .unifiedCompact

    let initialFrame = initialWindowFrame(current: self.frame)
    self.contentViewController = flutterViewController
    self.setFrame(initialFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let registrar = flutterViewController.registrar(forPlugin: "DriveGlassHostBridge")
    self.hostBridgePlugin = HostBridgePlugin(registrar: registrar, window: self)

    super.awakeFromNib()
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
