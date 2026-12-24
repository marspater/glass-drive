import AppKit

/// Where the window sits inside a screen's visible frame.
///
/// The green button's own menu (Fill, Move & Resize, Enter Full Screen) belongs
/// to AppKit; these are the matching commands Glass Drive drives itself so the
/// Window menu offers the same set.
enum WindowArrangement: String, CaseIterable, Sendable {
  case fill
  case tileLeft
  case tileRight

  /// The name Dart sends and reads over the host bridge.
  var bridgeName: String { rawValue }
}

/// What a double-click on the title bar does, per the `AppleActionOnDoubleClick`
/// system setting.
enum TitlebarDoubleClickAction: String, Sendable {
  case maximize = "Maximize"
  case minimize = "Minimize"
  case none = "None"
}

/// What the Window menu shows about the window right now.
struct WindowStateSnapshot: Sendable {
  let arrangement: String?
  let isZoomed: Bool
  let isFullScreen: Bool

  var dictionary: [String: Any] {
    [
      "arrangement": arrangement ?? "",
      "isZoomed": isZoomed,
      "isFullScreen": isFullScreen,
    ]
  }
}

/// Pure window geometry, so the arrangement maths can be checked without a
/// window on screen.
enum WindowGeometry {
  /// The gap macOS 26 leaves between a tiled window, the screen edge and the
  /// neighbour it was tiled beside.
  static let tileGutter: CGFloat = 8

  /// The smallest space the workspace is designed for.
  static let designMinimum = NSSize(width: 960, height: 640)

  // MARK: - Tiling metrics

  static func halfTileWidth(_ visible: NSRect) -> CGFloat {
    max(0, ((visible.width - 3 * tileGutter) / 2).rounded(.down))
  }

  static func halfTileHeight(_ visible: NSRect) -> CGFloat {
    max(0, ((visible.height - 3 * tileGutter) / 2).rounded(.down))
  }

  /// A window may never be larger than a tile of the smallest attached display,
  /// or macOS cannot satisfy the tile it is asked to apply: it clamps the frame
  /// to the minimum while the tiling state stays live, and the window sits
  /// pinned at its minimum with rounded tile corners and no way out.
  static func minimumSize(
    visibleFrames: [NSRect],
    design: NSSize = designMinimum
  ) -> NSSize {
    guard let smallestWidth = visibleFrames.map(halfTileWidth).filter({ $0 > 0 }).min(),
          let smallestHeight = visibleFrames.map(halfTileHeight).filter({ $0 > 0 }).min()
    else {
      return design
    }
    return NSSize(
      width: max(320, min(design.width, smallestWidth)),
      height: max(240, min(design.height, smallestHeight))
    )
  }

  // MARK: - Default size

  /// A new window takes this share of the visible frame rather than a fixed
  /// size, so a 27-inch display and a 13-inch laptop both open sensibly wide.
  /// The floor keeps the default generous on small screens; the ceiling keeps
  /// the window off the screen edges and never lets it exceed the frame.
  static let defaultWidthFraction: CGFloat = 0.70
  static let defaultHeightFraction: CGFloat = 0.70
  static let defaultWidthFloor: CGFloat = 1400
  static let defaultHeightFloor: CGFloat = 840
  static let defaultFrameMargin: CGFloat = 40

  /// The frame a window without a stored one opens at, centred in [visible].
  static func defaultFrame(visible: NSRect, minimum: NSSize) -> NSRect {
    let maxWidth = max(minimum.width, visible.width - defaultFrameMargin)
    let maxHeight = max(minimum.height, visible.height - defaultFrameMargin)
    let width = min(max((visible.width * defaultWidthFraction).rounded(), defaultWidthFloor), maxWidth)
    let height = min(max((visible.height * defaultHeightFraction).rounded(), defaultHeightFloor), maxHeight)
    return NSRect(
      x: (visible.midX - width / 2).rounded(),
      y: (visible.midY - height / 2).rounded(),
      width: width,
      height: height
    )
  }

  // MARK: - Arrangements

  static func frame(
    for arrangement: WindowArrangement,
    in visible: NSRect,
    minimum: NSSize,
    fillGutter: CGFloat = 0
  ) -> NSRect {
    switch arrangement {
    case .fill:
      return visible.insetBy(dx: fillGutter, dy: fillGutter)
    case .tileLeft, .tileRight:
      let width = clampedTileWidth(in: visible, minimum: minimum)
      let height = max(minimum.height, visible.height - 2 * tileGutter)
      return NSRect(
        x: arrangement == .tileLeft ? visible.minX + tileGutter : visible.maxX - tileGutter - width,
        y: visible.minY + tileGutter,
        width: width,
        height: min(height, visible.height)
      )
    }
  }

  /// Half the screen, or the minimum width when a display is too narrow to give
  /// two windows a half each without shrinking below it.
  static func clampedTileWidth(in visible: NSRect, minimum: NSSize) -> CGFloat {
    max(minimum.width, min(halfTileWidth(visible), visible.width))
  }

  /// A window filling the visible frame, with or without the system's margins:
  /// zoomed to the screen, not full screen.
  static func isFilled(_ frame: NSRect, in visible: NSRect) -> Bool {
    for gutter in [0, tileGutter] {
      let size = visible.insetBy(dx: gutter, dy: gutter).size
      if abs(frame.width - size.width) < 1, abs(frame.height - size.height) < 1 { return true }
    }
    return false
  }

  /// Whether [frame] is a fill, half or quarter of the screen, with or without
  /// margins: the system's size for the window, not one the user gave it.
  static func isArranged(_ frame: NSRect, in visible: NSRect) -> Bool {
    let offset = frame.offsetBy(dx: -visible.minX, dy: -visible.minY)
    for gutter in [0, tileGutter] {
      if isSpan(offset.minX, offset.width, of: visible.width, gutter: gutter),
         isSpan(offset.minY, offset.height, of: visible.height, gutter: gutter) {
        return true
      }
    }
    return false
  }

  /// Whether [start] and [length] take the whole of [total] or either half.
  private static func isSpan(
    _ start: CGFloat, _ length: CGFloat, of total: CGFloat, gutter: CGFloat
  ) -> Bool {
    let half: CGFloat = (total - 3 * gutter) / 2
    let atStart = abs(start - gutter) <= 2
    if atStart && abs(length - (total - 2 * gutter)) <= 2 { return true }
    let atEnd = abs(start + length - (total - gutter)) <= 2
    return (atStart || atEnd) && abs(length - half) <= 2
  }

  // MARK: - Restoring a saved frame

  /// The frame inside a stored `x y w h` rect written with `NSStringFromRect`.
  static func frame(fromStored string: String) -> NSRect? {
    let rect = NSRectFromString(string)
    guard rect.width > 0, rect.height > 0 else { return nil }
    return rect
  }

  /// The frame to restore from AppKit's own autosave string, which since macOS 15
  /// also carries the tiling state:
  ///
  ///     8 8 960 648 0 0 1710 1074 {"tilingState":{"tilingPosition":3,…,
  ///       "untiledFrame":"{{344, 234}, {961, 649}}"}}
  ///
  /// A tiled frame is the system's, not the user's, and is never what to restore:
  /// the untiled frame is, and the bare frame when no tiling state was recorded.
  static func legacyFrame(fromAutosave string: String) -> NSRect? {
    if let untiled = untiledFrame(fromAutosave: string), untiled.width > 0, untiled.height > 0 {
      return untiled
    }
    guard let frame = leadingFrame(fromAutosave: string),
          frame.width > 0,
          frame.height > 0
    else { return nil }
    return frame
  }

  static func leadingFrame(fromAutosave string: String) -> NSRect? {
    let head = string.prefix { $0 != "{" && $0 != "(" }
    let fields = head.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
    guard fields.count >= 4 else { return nil }
    return NSRect(x: fields[0], y: fields[1], width: fields[2], height: fields[3])
  }

  static func untiledFrame(fromAutosave string: String) -> NSRect? {
    guard let marker = string.range(of: "untiledFrame") else { return nil }
    let values = numbers(in: string[marker.upperBound...], limit: 4)
    guard values.count == 4 else { return nil }
    return NSRect(x: values[0], y: values[1], width: values[2], height: values[3])
  }

  private static func numbers(in text: Substring, limit: Int) -> [Double] {
    var found: [Double] = []
    var current = ""
    for character in text {
      if character.isNumber || character == "-" || character == "." {
        current.append(character)
        continue
      }
      if !current.isEmpty {
        if let value = Double(current) { found.append(value) }
        current = ""
        if found.count == limit { return found }
      }
    }
    if found.count < limit, let value = Double(current) { found.append(value) }
    return found
  }

  // MARK: - Double-click

  /// The system's double-click behaviour. Anything unset or unrecognised is
  /// macOS's own default, zoom.
  static func titlebarDoubleClickAction(_ raw: String?) -> TitlebarDoubleClickAction {
    guard let raw else { return .maximize }
    return TitlebarDoubleClickAction(rawValue: raw) ?? .maximize
  }
}
