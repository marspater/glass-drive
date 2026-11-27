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
  private let useDisplayP3: Bool
  private var eventSink: FlutterEventSink?
  private var observer: NSObjectProtocol?

  init(useDisplayP3: Bool) {
    self.useDisplayP3 = useDisplayP3
    super.init()
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    if let existing = observer {
      NotificationCenter.default.removeObserver(existing)
    }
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
    dispose()
    return nil
  }

  func dispose() {
    if let observer = observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    eventSink = nil
  }

  private func emitCurrentAccentColor() {
    if useDisplayP3 {
      eventSink?(HostBridgePlugin.currentAccentColorP3())
    } else {
      eventSink?(HostBridgePlugin.currentAccentColorArgb())
    }
  }

  deinit {
    dispose()
  }
}

final class HostBridgePlugin: NSObject {
  static let methodChannelName = "drive_glass/host_bridge"
  static let accentEventChannelName = "drive_glass/accent_color"
  static let accentP3EventChannelName = "drive_glass/accent_color_p3"
  static let glassViewType = "drive_glass/glass_surface"

  private weak var window: NSWindow?
  private let methodChannel: FlutterMethodChannel
  private let accentEventChannel: FlutterEventChannel
  private let accentP3EventChannel: FlutterEventChannel
  private let accentStreamHandler = AccentColorStreamHandler(useDisplayP3: false)
  private let accentP3StreamHandler = AccentColorStreamHandler(useDisplayP3: true)
  let quickLookController = QuickLookPreviewController()
  private var isDisposed = false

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
    self.accentP3EventChannel = FlutterEventChannel(
      name: Self.accentP3EventChannelName,
      binaryMessenger: registrar.messenger
    )
    super.init()

    registrar.register(DriveGlassSurfaceFactory(), withId: Self.glassViewType)
    accentEventChannel.setStreamHandler(accentStreamHandler)
    accentP3EventChannel.setStreamHandler(accentP3StreamHandler)
    methodChannel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  deinit {
    dispose()
  }

  func dispose() {
    guard !isDisposed else { return }
    isDisposed = true
    methodChannel.setMethodCallHandler(nil)
    accentEventChannel.setStreamHandler(nil)
    accentP3EventChannel.setStreamHandler(nil)
    accentStreamHandler.dispose()
    accentP3StreamHandler.dispose()
    quickLookController.previewURL = nil
    if QLPreviewPanel.sharedPreviewPanelExists(),
       let panel = QLPreviewPanel.shared() {
      panel.dataSource = nil
      panel.delegate = nil
    }
  }

  static func currentAccentColorArgb() -> Int {
    var resolved: NSColor?
    let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
    appearance.performAsCurrentDrawingAppearance {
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

  static func currentAccentColorP3() -> [String: Any] {
    var p3Color: NSColor?
    var fallbackColor: NSColor?
    let appearance = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
    appearance.performAsCurrentDrawingAppearance {
      p3Color = NSColor.controlAccentColor.usingColorSpace(.displayP3)
      if p3Color == nil {
        fallbackColor = NSColor.controlAccentColor.usingColorSpace(.sRGB)
          ?? NSColor.controlAccentColor.usingColorSpace(.deviceRGB)
      }
    }
    if let color = p3Color {
      return [
        "r": Double(color.redComponent),
        "g": Double(color.greenComponent),
        "b": Double(color.blueComponent),
        "a": Double(color.alphaComponent),
        "isDisplayP3": true,
      ]
    }
    if let color = fallbackColor {
      return [
        "r": Double(color.redComponent),
        "g": Double(color.greenComponent),
        "b": Double(color.blueComponent),
        "a": Double(color.alphaComponent),
        "isDisplayP3": false,
      ]
    }
    return [
      "r": 0.0,
      "g": 0.4784313725,
      "b": 1.0,
      "a": 1.0,
      "isDisplayP3": false,
    ]
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getAccentColorArgb":
      result(Self.currentAccentColorArgb())

    case "getAccentColorP3":
      result(Self.currentAccentColorP3())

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
      openInPlayer(filePath: filePath, playerAppPath: "/Applications/IINA.app", result: result)

    case "openInPlayer":
      guard
        let args = call.arguments as? [String: Any],
        let filePath = args["filePath"] as? String,
        !filePath.isEmpty
      else {
        result(false)
        return
      }
      let playerAppPath = args["playerAppPath"] as? String
      openInPlayer(filePath: filePath, playerAppPath: playerAppPath, result: result)

    case "openTerminalWithCommand":
      guard
        let args = call.arguments as? [String: Any],
        let command = args["command"] as? String,
        !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        result(false)
        return
      }
      openTerminalWithCommand(command, result: result)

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

    case "chooseUploadItems":
      DispatchQueue.main.async { [weak self] in
        guard let window = NSApp.keyWindow ?? self?.window else {
          result([String]())
          return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Upload"
        panel.beginSheetModal(for: window) { response in
          result(response == .OK ? panel.urls.map { $0.path } : [String]())
        }
      }

    case "setWindowTitle":
      let args = call.arguments as? [String: Any]
      let title = args?["title"] as? String ?? "Glass Drive"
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

    case "scoreThumbnail":
      guard
        let args = call.arguments as? [String: Any],
        let path = args["path"] as? String,
        !path.isEmpty
      else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing path", details: nil))
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let scored = ThumbnailQuality.scoreThumbnail(atPath: path).toDictionary()
        DispatchQueue.main.async {
          result(scored)
        }
      }

    case "sampleVideoFrames":
      guard
        let args = call.arguments as? [String: Any],
        let videoPath = args["videoPath"] as? String,
        let destPath = args["destPath"] as? String,
        !videoPath.isEmpty,
        !destPath.isEmpty
      else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing videoPath or destPath", details: nil))
        return
      }
      let positions = (args["positions"] as? [NSNumber])?.map { $0.doubleValue }
        ?? (args["positions"] as? [Double])
        ?? ThumbnailQuality.defaultSamplePositions
      let maxBytes = (args["maxBytes"] as? NSNumber)?.intValue
        ?? ThumbnailQuality.defaultMaxBytes
      DispatchQueue.global(qos: .userInitiated).async {
        let sampled = ThumbnailQuality.sampleVideoFrames(
          videoPath: videoPath,
          positions: positions,
          maxBytes: maxBytes,
          destPath: destPath
        ).toDictionary()
        DispatchQueue.main.async {
          result(sampled)
        }
      }

    case "extractFrameAt":
      guard
        let args = call.arguments as? [String: Any],
        let videoPath = args["videoPath"] as? String,
        let destPath = args["destPath"] as? String,
        !videoPath.isEmpty,
        !destPath.isEmpty
      else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing videoPath or destPath", details: nil))
        return
      }
      let timestampMs = (args["timestampMs"] as? NSNumber)?.intValue ?? 0
      let maxBytes = (args["maxBytes"] as? NSNumber)?.intValue
        ?? ThumbnailQuality.defaultMaxBytes
      DispatchQueue.global(qos: .userInitiated).async {
        let extracted = ThumbnailQuality.extractFrameAt(
          videoPath: videoPath,
          timestampMs: timestampMs,
          destPath: destPath,
          maxBytes: maxBytes
        ).toDictionary()
        DispatchQueue.main.async {
          result(extracted)
        }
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

  private func resolvePlayerAppURL(_ playerAppPath: String?) -> URL? {
    guard let raw = playerAppPath?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty else {
      return nil
    }
    let fm = FileManager.default
    if fm.fileExists(atPath: raw) {
      return URL(fileURLWithPath: raw)
    }
    let normalizedName = raw.lowercased()
    if normalizedName == "iina" || normalizedName.hasSuffix("/iina.app") {
      if fm.fileExists(atPath: "/Applications/IINA.app") {
        return URL(fileURLWithPath: "/Applications/IINA.app")
      }
      return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.colliderli.iina")
    }
    if normalizedName == "vlc" || normalizedName.hasSuffix("/vlc.app") {
      if fm.fileExists(atPath: "/Applications/VLC.app") {
        return URL(fileURLWithPath: "/Applications/VLC.app")
      }
      return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.videolan.vlc")
    }
    if normalizedName == "quicktime" || normalizedName == "quicktime player" ||
       normalizedName.hasSuffix("/quicktime player.app") {
      let candidates = [
        "/System/Applications/QuickTime Player.app",
        "/Applications/QuickTime Player.app",
      ]
      for path in candidates where fm.fileExists(atPath: path) {
        return URL(fileURLWithPath: path)
      }
      return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.QuickTimePlayerX")
    }
    let appName = raw.hasSuffix(".app") ? raw : "\(raw).app"
    let appsCandidate = "/Applications/\(appName)"
    if !raw.contains("/"), fm.fileExists(atPath: appsCandidate) {
      return URL(fileURLWithPath: appsCandidate)
    }
    return nil
  }

  private func openInPlayer(
    filePath: String,
    playerAppPath: String?,
    result: @escaping FlutterResult
  ) {
    guard FileManager.default.fileExists(atPath: filePath) else {
      result(false)
      return
    }
    let fileURL = URL(fileURLWithPath: filePath)
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true

    if let appURL = resolvePlayerAppURL(playerAppPath) {
      NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config) { app, error in
        DispatchQueue.main.async {
          if error == nil && app != nil {
            result(true)
          } else {
            // Fall back to system default player if preferred player launch fails.
            result(NSWorkspace.shared.open(fileURL))
          }
        }
      }
      return
    }

    // Preferred player missing or unspecified -> graceful fallback to system default handler.
    DispatchQueue.main.async {
      result(NSWorkspace.shared.open(fileURL))
    }
  }

  private func openTerminalWithCommand(
    _ command: String,
    result: @escaping FlutterResult
  ) {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(trimmed, forType: .string)

    let fm = FileManager.default
    let terminalCandidates = [
      "/System/Applications/Utilities/Terminal.app",
      "/Applications/Utilities/Terminal.app",
    ]
    let terminalURL = terminalCandidates
      .first(where: { fm.fileExists(atPath: $0) })
      .map(URL.init(fileURLWithPath:))
      ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")

    guard let appURL = terminalURL else {
      result(false)
      return
    }

    let scriptName = "glass_drive_cmd_\(UUID().uuidString.prefix(8)).command"
    let scriptURL = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent(scriptName)
    let scriptBody = """
    #!/bin/zsh
    rm -f "$0"
    \(trimmed)
    exec /bin/zsh -i
    """

    do {
      try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      NSWorkspace.shared.open([scriptURL], withApplicationAt: appURL, configuration: config) { app, error in
        DispatchQueue.main.async {
          if error == nil && app != nil {
            result(true)
          } else {
            try? fm.removeItem(at: scriptURL)
            result(false)
          }
        }
      }
    } catch {
      NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { app, err in
        DispatchQueue.main.async {
          result(err == nil && app != nil)
        }
      }
    }
  }
}
