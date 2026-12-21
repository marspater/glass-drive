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
    let clampedRadius = max(0, CGFloat(cornerRadius))
    let brightness = params?["brightness"] as? String
    let highContrast = (params?["highContrast"] as? Bool) ?? false
    let elevated = (params?["elevated"] as? Bool) ?? false
    let parsedTint = Self.parseTokenizedTintColor(from: params)

    return MainActor.assumeIsolated {
      let root = PassthroughGlassContainerView(frame: .zero)
      root.wantsLayer = true
      root.autoresizesSubviews = true
      if clampedRadius > 0 {
        if #unavailable(macOS 26.0) {
          root.layer?.cornerRadius = clampedRadius
          root.layer?.masksToBounds = true
          if #available(macOS 10.15, *) {
            root.layer?.cornerCurve = .continuous
          }
        }
      }
      switch brightness {
      case "light":
        root.appearance = NSAppearance(named: .aqua)
      case "dark":
        root.appearance = NSAppearance(named: .darkAqua)
      default:
        break
      }

      if #available(macOS 26.0, *) {
        Self.configureLiquidGlass(
          in: root,
          variant: variant,
          cornerRadius: clampedRadius,
          highContrast: highContrast,
          elevated: elevated,
          parsedTint: parsedTint
        )
      } else {
        Self.configureVisualEffectFallback(
          in: root,
          variant: variant,
          cornerRadius: clampedRadius
        )
      }

      return root
    }
  }

  private static func parseTokenizedTintColor(from params: [String: Any]?) -> (color: NSColor?, hasAlphaZero: Bool) {
    guard
      let r = (params?["tintR"] as? NSNumber)?.doubleValue,
      let g = (params?["tintG"] as? NSNumber)?.doubleValue,
      let b = (params?["tintB"] as? NSNumber)?.doubleValue,
      let a = (params?["tintA"] as? NSNumber)?.doubleValue
    else {
      return (nil, false)
    }
    if a <= 0.0 {
      return (nil, true)
    }
    let clampedA = min(1.0, max(0.0, a))
    let color = NSColor(
      displayP3Red: CGFloat(min(1.0, max(0.0, r))),
      green: CGFloat(min(1.0, max(0.0, g))),
      blue: CGFloat(min(1.0, max(0.0, b))),
      alpha: CGFloat(clampedA)
    )
    return (color, false)
  }

  @MainActor
  @available(macOS 26.0, *)
  private static func configureLiquidGlass(
    in root: PassthroughGlassContainerView,
    variant: DriveGlassVariant,
    cornerRadius: CGFloat,
    highContrast: Bool,
    elevated: Bool,
    parsedTint: (color: NSColor?, hasAlphaZero: Bool)
  ) {
    let container = NSGlassEffectContainerView(frame: root.bounds)
    container.autoresizingMask = [.width, .height]
    container.wantsLayer = true
    container.spacing = 0

    let glassView = NSGlassEffectView(frame: container.bounds)
    glassView.autoresizingMask = [.width, .height]
    glassView.wantsLayer = true
    glassView.cornerRadius = max(0, cornerRadius)

    let innerContent = NSView(frame: glassView.bounds)
    innerContent.autoresizingMask = [.width, .height]
    glassView.contentView = innerContent

    switch variant {
    case .sidebar:
      glassView.style = .regular
      glassView.tintColor = parsedTint.hasAlphaZero ? nil : parsedTint.color
    case .toolbar:
      glassView.style = .regular
      if let tokenized = parsedTint.color {
        glassView.tintColor = tokenized
      } else {
        glassView.tintColor = NSColor(name: nil) { appearance in
          let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          let alpha: CGFloat = highContrast ? 0.90 : (isDark ? 0.19 : 0.15) + (elevated ? 0.03 : 0.0)
          return isDark
            ? NSColor(displayP3Red: 0.085, green: 0.095, blue: 0.122, alpha: alpha)
            : NSColor(displayP3Red: 0.985, green: 0.990, blue: 1.0, alpha: alpha)
        }
      }
    case .hud:
      glassView.style = highContrast ? .regular : .clear
      if let tokenized = parsedTint.color {
        glassView.tintColor = tokenized
      } else {
        glassView.tintColor = NSColor(name: nil) { appearance in
          let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          let alpha: CGFloat = highContrast ? 0.90 : (isDark ? 0.24 : 0.19) + (elevated ? 0.03 : 0.0)
          return isDark
            ? NSColor(displayP3Red: 0.078, green: 0.088, blue: 0.115, alpha: alpha)
            : NSColor(displayP3Red: 0.985, green: 0.990, blue: 1.0, alpha: alpha)
        }
      }
    case .popover:
      glassView.style = .regular
      if let tokenized = parsedTint.color {
        glassView.tintColor = tokenized
      } else {
        glassView.tintColor = NSColor(name: nil) { appearance in
          let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          let alpha: CGFloat = highContrast ? 0.90 : (isDark ? 0.28 : 0.24) + (elevated ? 0.03 : 0.0)
          return isDark
            ? NSColor(displayP3Red: 0.092, green: 0.104, blue: 0.134, alpha: alpha)
            : NSColor(displayP3Red: 0.990, green: 0.994, blue: 1.0, alpha: alpha)
        }
      }
    }

    // shortcut: Swift 6.4 stands in for "macOS 27 SDK" so older Xcodes (CI
    // runners) still compile; drop the #if once runners ship Xcode 27.
    #if compiler(>=6.4)
    if #available(macOS 27.0, *) {
      glassView.effectIsInteractive = false
    }
    #endif

    container.contentView = glassView
    root.addSubview(container)
  }

  @MainActor
  private static func configureVisualEffectFallback(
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
