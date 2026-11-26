import AppKit
import FlutterMacOS
import Quartz

final class QuickLookPreviewController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  var previewURL: URL?

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
    return previewURL == nil ? 0 : 1
  }

  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
    return previewURL as NSURL?
  }

  func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    return false
  }
}

final class AccentColorStreamHandler: NSObject, FlutterStreamHandler {
  private var eventSink: FlutterEventSink?
  private var observer: NSObjectProtocol?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    observer = NotificationCenter.default.addObserver(
      forName: NSColor.systemColorsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.emitCurrentAccentColor()
    }
    emitCurrentAccentColor()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    if let observer = observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    eventSink = nil
    return nil
  }

  private func emitCurrentAccentColor() {
    eventSink?(HostBridgePlugin.currentAccentColorArgb())
  }

  deinit {
    if let observer = observer {
      NotificationCenter.default.removeObserver(observer)
    }
  }
}

final class HostBridgePlugin: NSObject {
  static let methodChannelName = "drive_glass/host_bridge"
  static let accentEventChannelName = "drive_glass/accent_color"
  static let glassViewType = "drive_glass/glass_surface"

  private weak var window: NSWindow?
  private let methodChannel: FlutterMethodChannel
  private let accentEventChannel: FlutterEventChannel
  private let accentStreamHandler = AccentColorStreamHandler()
  let quickLookController = QuickLookPreviewController()

  init(registrar: any FlutterPluginRegistrar, window: NSWindow) {
    self.window = window
    self.methodChannel = FlutterMethodChannel(
      name: Self.methodChannelName,
      binaryMessenger: registrar.messenger
    )
    self.accentEventChannel = FlutterEventChannel(
      name: Self.accentEventChannelName,
      binaryMessenger: registrar.messenger
    )
    super.init()

    registrar.register(DriveGlassSurfaceFactory(), withId: Self.glassViewType)
    accentEventChannel.setStreamHandler(accentStreamHandler)
    methodChannel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  static func currentAccentColorArgb() -> Int {
    var resolved: NSColor?
    NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
      resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB)
        ?? NSColor.controlAccentColor.usingColorSpace(.deviceRGB)
    }
    guard let color = resolved else {
      return 0xFF007AFF
    }
    let a = Int((color.alphaComponent * 255.0).rounded()) & 0xFF
    let r = Int((color.redComponent * 255.0).rounded()) & 0xFF
    let g = Int((color.greenComponent * 255.0).rounded()) & 0xFF
    let b = Int((color.blueComponent * 255.0).rounded()) & 0xFF
    return (a << 24) | (r << 16) | (g << 8) | b
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getAccentColorArgb":
      result(Self.currentAccentColorArgb())

    case "supportsLiquidGlass":
      if #available(macOS 26.0, *) {
        result(true)
      } else {
        result(false)
      }

    case "showQuickLook":
      guard
        let args = call.arguments as? [String: Any],
        let filePath = args["filePath"] as? String,
        !filePath.isEmpty
      else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing filePath", details: nil))
        return
      }
      presentQuickLook(filePath: filePath, result: result)

    case "openInIina":
      guard
        let args = call.arguments as? [String: Any],
        let filePath = args["filePath"] as? String,
        !filePath.isEmpty
      else {
        result(false)
        return
      }
      openInIina(filePath: filePath, result: result)

    case "revealInFinder":
      guard
        let args = call.arguments as? [String: Any],
        let filePath = args["filePath"] as? String,
        !filePath.isEmpty,
        FileManager.default.fileExists(atPath: filePath)
      else {
        result(false)
        return
      }
      NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: filePath)])
      result(true)

    case "openUrl":
      guard
        let args = call.arguments as? [String: Any],
        let rawUrl = args["url"] as? String,
        let url = URL(string: rawUrl),
        let scheme = url.scheme?.lowercased(),
        scheme == "https" || scheme == "http"
      else {
        result(false)
        return
      }
      result(NSWorkspace.shared.open(url))

    case "setWindowTitle":
      let args = call.arguments as? [String: Any]
      let title = args?["title"] as? String ?? "Drive Glass"
      DispatchQueue.main.async { [weak self] in
        self?.window?.title = title
        result(nil)
      }

    case "performWindowDrag":
      DispatchQueue.main.async { [weak self] in
        guard let window = self?.window else {
          result(nil)
          return
        }
        let current = NSApp.currentEvent
        let dragEvent: NSEvent?
        if let e = current, e.type == .leftMouseDown || e.type == .leftMouseDragged {
          dragEvent = e
        } else if let tracked = (window as? MainFlutterWindow)?.lastLeftMouseEvent,
                  tracked.type == .leftMouseDown || tracked.type == .leftMouseDragged {
          dragEvent = tracked
        } else {
          dragEvent = nil
        }
        if let event = dragEvent {
          window.performDrag(with: event)
        }
        result(nil)
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func presentQuickLook(filePath: String, result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        result(nil)
        return
      }
      guard FileManager.default.fileExists(atPath: filePath) else {
        result(nil)
        return
      }
      let targetURL = URL(fileURLWithPath: filePath)
      self.quickLookController.previewURL = targetURL

      if let window = self.window, !window.isKeyWindow {
        window.makeKeyAndOrderFront(nil)
      }

      guard let panel = QLPreviewPanel.shared() else {
        result(nil)
        return
      }
      panel.updateController()
      panel.dataSource = self.quickLookController
      panel.delegate = self.quickLookController
      panel.reloadData()
      if !panel.isVisible {
        panel.makeKeyAndOrderFront(nil)
      } else {
        panel.orderFront(nil)
      }
      result(nil)
    }
  }

  private func openInIina(filePath: String, result: @escaping FlutterResult) {
    guard FileManager.default.fileExists(atPath: filePath) else {
      result(false)
      return
    }
    let fileURL = URL(fileURLWithPath: filePath)
    let defaultIinaPath = "/Applications/IINA.app"
    let iinaURL: URL?
    if FileManager.default.fileExists(atPath: defaultIinaPath) {
      iinaURL = URL(fileURLWithPath: defaultIinaPath)
    } else {
      iinaURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.colliderli.iina")
    }

    guard let appURL = iinaURL else {
      result(false)
      return
    }

    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config) { app, error in
      DispatchQueue.main.async {
        result(error == nil && app != nil)
      }
    }
  }
}
