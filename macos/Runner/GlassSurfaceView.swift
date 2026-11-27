import AppKit
import FlutterMacOS

/// A container NSView that passes all hit testing through to Flutter so native
/// Liquid Glass backgrounds never intercept clicks, hovers, or scroll events
/// destined for Flutter widgets rendered above them.
final class PassthroughGlassContainerView: NSView {
  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }
}

enum DriveGlassVariant: String {
  case sidebar
  case toolbar
  case hud
  case popover
}

final class DriveGlassSurfaceFactory: NSObject, FlutterPlatformViewFactory {
  func createArgsCodec() -> (any FlutterMessageCodec & NSObjectProtocol)? {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    let params = args as? [String: Any]
    let variantRaw = params?["variant"] as? String ?? DriveGlassVariant.sidebar.rawValue
    let variant = DriveGlassVariant(rawValue: variantRaw) ?? .sidebar
    let cornerRadius = (params?["cornerRadius"] as? NSNumber)?.doubleValue ?? 0.0

    let root = PassthroughGlassContainerView(frame: .zero)
    root.wantsLayer = true
    root.autoresizesSubviews = true
    let clampedRadius = max(0, CGFloat(cornerRadius))
    if clampedRadius > 0 {
      root.layer?.cornerRadius = clampedRadius
      root.layer?.masksToBounds = true
      if #available(macOS 10.15, *) {
        root.layer?.cornerCurve = .continuous
      }
    }
    if let brightness = params?["brightness"] as? String {
      root.appearance = NSAppearance(named: brightness == "light" ? .aqua : .darkAqua)
    }

    if #available(macOS 26.0, *) {
      configureLiquidGlass(in: root, variant: variant, cornerRadius: clampedRadius)
    } else {
      configureVisualEffectFallback(in: root, variant: variant, cornerRadius: clampedRadius)
    }

    return root
  }

  @available(macOS 26.0, *)
  private func configureLiquidGlass(
    in root: PassthroughGlassContainerView,
    variant: DriveGlassVariant,
    cornerRadius: CGFloat
  ) {
    let container = NSGlassEffectContainerView(frame: root.bounds)
    container.autoresizingMask = [.width, .height]
    container.wantsLayer = true
    container.spacing = 0
    if cornerRadius > 0 {
      container.layer?.cornerRadius = cornerRadius
      container.layer?.masksToBounds = true
      container.layer?.cornerCurve = .continuous
    }

    let glassView = NSGlassEffectView(frame: container.bounds)
    glassView.autoresizingMask = [.width, .height]
    glassView.wantsLayer = true
    glassView.cornerRadius = max(0, cornerRadius)
    if cornerRadius > 0 {
      glassView.layer?.cornerRadius = cornerRadius
      glassView.layer?.masksToBounds = true
      glassView.layer?.cornerCurve = .continuous
    }

    let innerContent = NSView(frame: glassView.bounds)
    innerContent.autoresizingMask = [.width, .height]
    glassView.contentView = innerContent

    switch variant {
    case .sidebar:
      glassView.style = .regular
      glassView.tintColor = nil
    case .toolbar:
      glassView.style = .regular
      glassView.tintColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
          ? NSColor(white: 0.14, alpha: 0.14)
          : NSColor(white: 1.0, alpha: 0.16)
      }
    case .hud:
      glassView.style = .clear
      glassView.tintColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
          ? NSColor(white: 0.10, alpha: 0.24)
          : NSColor(white: 0.98, alpha: 0.24)
      }
    case .popover:
      glassView.style = .regular
      glassView.tintColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
          ? NSColor(white: 0.12, alpha: 0.20)
          : NSColor(white: 1.0, alpha: 0.22)
      }
    }

    if #available(macOS 27.0, *) {
      glassView.effectIsInteractive = false
    }

    container.contentView = glassView
    root.addSubview(container)
  }

  private func configureVisualEffectFallback(
    in root: PassthroughGlassContainerView,
    variant: DriveGlassVariant,
    cornerRadius: CGFloat
  ) {
    let effectView = NSVisualEffectView(frame: root.bounds)
    effectView.autoresizingMask = [.width, .height]
    effectView.wantsLayer = true

    switch variant {
    case .sidebar:
      effectView.material = .sidebar
      effectView.blendingMode = .behindWindow
      effectView.state = .followsWindowActiveState
    case .toolbar:
      effectView.material = .headerView
      effectView.blendingMode = .withinWindow
      effectView.state = .active
    case .hud:
      effectView.material = .hudWindow
      effectView.blendingMode = .withinWindow
      effectView.state = .active
    case .popover:
      effectView.material = .popover
      effectView.blendingMode = .withinWindow
      effectView.state = .active
    }

    let clampedRadius = max(0, cornerRadius)
    if clampedRadius > 0 {
      effectView.layer?.cornerRadius = clampedRadius
      effectView.layer?.masksToBounds = true
      if #available(macOS 10.15, *) {
        effectView.layer?.cornerCurve = .continuous
      }
    }

    root.addSubview(effectView)
  }
}
