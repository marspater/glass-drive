import AVFoundation
import Cocoa
import CoreGraphics
import CoreVideo
import AppKit
import FlutterMacOS
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Glass_Drive

private let playerTestAppURL = FileManager.default.temporaryDirectory
  .appendingPathComponent("IINA.app", isDirectory: true)

private func playerTestFile(_ name: String) -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent(name)
}

// Some tests block their thread; in parallel they starve each other on small CI runners.
@Suite(.serialized) struct RunnerTests {

  @Test func thumbnailLocalWorkRunsWhileMountWorkersAreBlocked() {
    for name in ["sample", "extract"] {
      let lanes = ThumbnailVideoLanes(name: "test.\(name)", riskyMounts: { ["/mount"] })
      let started = DispatchSemaphore(value: 0)
      let release = DispatchSemaphore(value: 0)
      let localFinished = DispatchSemaphore(value: 0)
      let blockWorker = {
        started.signal()
        release.wait()
      }
      lanes.addOperation(videoPath: "/mount/video.mp4", blockWorker)
      lanes.addOperation(videoPath: "/alias/video.mp4", mountBacked: true, blockWorker)
      defer { release.signal(); release.signal(); lanes.cancelAllOperations() }
      #expect(started.wait(timeout: .now() + 30) == .success)
      #expect(started.wait(timeout: .now() + 30) == .success)
      // A sibling name must not be mistaken for a path inside the mount.
      lanes.addOperation(videoPath: "/mount-local/video.mp4") { localFinished.signal() }
      #expect(localFinished.wait(timeout: .now() + 30) == .success)
    }
  }

  @MainActor
  @Test func nativeTestHostDoesNotStartFlutter() throws {
    let window = try #require(NSApplication.shared.windows.compactMap {
      $0 as? MainFlutterWindow
    }.first)
    #expect(!(window.contentViewController is FlutterViewController))
  }

  @MainActor
  @Test func terminationInFullScreenKeepsTheWindowedFrame() {
    let defaults = UserDefaults.standard
    let key = "GlassDriveWindowFrame"
    let freeKey = "GlassDriveWindowFreeFrame"
    let previous = defaults.string(forKey: key)
    let previousFree = defaults.string(forKey: freeKey)
    defer {
      defaults.set(previous, forKey: key)
      defaults.set(previousFree, forKey: freeKey)
    }
    let window = MainFlutterWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled, .resizable],
      backing: .buffered,
      defer: true
    )
    window.isReleasedWhenClosed = false

    window.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
    let windowed = defaults.string(forKey: key)
    #expect(windowed == NSStringFromRect(window.frame))

    window.setFrame(NSRect(x: 0, y: 0, width: 1200, height: 800), display: false)
    window.prepareForTermination()
    #expect(defaults.string(forKey: key) == windowed)
  }

  @MainActor
  @Test func windowButtonsCarryAccessibilityLabels() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: true
    )
    MainFlutterWindow.labelWindowButtons(of: window)
    let expected: [(NSWindow.ButtonType, String)] = [
      (.closeButton, "Close"),
      (.miniaturizeButton, "Minimize"),
      (.zoomButton, "Zoom"),
    ]
    for (type, label) in expected {
      let button = try #require(window.standardWindowButton(type))
      #expect(button.accessibilityLabel() == label)
      #expect(button.accessibilityTitle() == label)
    }
  }

  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("glass_drive_runner_tests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeSolidImage(width: Int, height: Int, gray: UInt8) -> CGImage? {
    var pixels = [UInt8](repeating: gray, count: width * height)
    guard let ctx = CGContext(
      data: &pixels,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width,
      space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else {
      return nil
    }
    return ctx.makeImage()
  }

  private func makeTexturedImage(width: Int, height: Int, inverted: Bool = false) -> CGImage? {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let offset = (y * width + x) * 4
        let tile = ((x / 16) + (y / 16)) % 2 == 0
        let stripe = (x / 4) % 3 == 0
        let base: UInt8 = tile ? 220 : 40
        let accent: UInt8 = stripe ? 180 : 70
        let r = inverted ? UInt8(255 - Int(base)) : base
        let g = inverted ? UInt8(255 - Int(accent)) : accent
        let b = UInt8((x * 255) / max(1, width - 1))
        pixels[offset] = r
        pixels[offset + 1] = g
        pixels[offset + 2] = inverted ? UInt8(255 - Int(b)) : b
        pixels[offset + 3] = 255
      }
    }
    guard let ctx = CGContext(
      data: &pixels,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return nil
    }
    return ctx.makeImage()
  }

  private func makeGradientImage(width: Int, height: Int, leftToRight: Bool) -> CGImage? {
    var pixels = [UInt8](repeating: 0, count: width * height)
    for y in 0..<height {
      for x in 0..<width {
        let t = leftToRight
          ? Double(x) / Double(max(1, width - 1))
          : Double(width - 1 - x) / Double(max(1, width - 1))
        let verticalWave = 0.15 * Double(y) / Double(max(1, height - 1))
        let val = min(255, max(0, Int(((t * 0.85 + verticalWave) * 255.0).rounded())))
        pixels[y * width + x] = UInt8(val)
      }
    }
    guard let ctx = CGContext(
      data: &pixels,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width,
      space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else {
      return nil
    }
    return ctx.makeImage()
  }

  /// A textured frame with [text] drawn across its centre on a dark band.
  private func makeTitleCard(_ text: String, width: Int = 480, height: Int = 270) -> CGImage? {
    guard let base = makeTexturedImage(width: width, height: height),
          let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else { return nil }
    context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(gray: 0.05, alpha: 1))
    context.fill(CGRect(x: 0, y: height / 2 - 30, width: width, height: 60))
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 28, nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(
      string: text,
      attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
      ]
    ))
    let bounds = CTLineGetBoundsWithOptions(line, [])
    context.textPosition = CGPoint(
      x: (CGFloat(width) - bounds.width) / 2,
      y: CGFloat(height) / 2 - bounds.height / 3
    )
    CTLineDraw(line, context)
    return context.makeImage()
  }

  private func writePNG(_ image: CGImage, to url: URL) -> Bool {
    guard let dest = CGImageDestinationCreateWithURL(
      url as CFURL,
      UTType.png.identifier as CFString,
      1,
      nil
    ) else {
      return false
    }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest)
  }

  private func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.7) -> Bool {
    guard let dest = CGImageDestinationCreateWithURL(
      url as CFURL,
      UTType.jpeg.identifier as CFString,
      1,
      nil
    ) else {
      return false
    }
    let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    CGImageDestinationAddImage(dest, image, opts as CFDictionary)
    return CGImageDestinationFinalize(dest)
  }

  private func createTestMP4(at url: URL) throws {
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
    let width = 320
    let height = 180
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: width,
      AVVideoHeightKey: height,
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false

    let attrs: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: width,
      kCVPixelBufferHeightKey as String: height,
    ]
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: attrs
    )
    #expect(writer.canAdd(input))
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    // 2.0s video at 10 fps = 20 frames.
    // Frames 0..4 (0.0s..0.4s): pure black.
    // Frames 5..19 (0.5s..1.9s): crisp textured checkerboard/stripes.
    for frameIndex in 0..<20 {
      while !input.isReadyForMoreMediaData {
        Thread.sleep(forTimeInterval: 0.005)
      }
      var pixelBuffer: CVPixelBuffer?
      let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        width,
        height,
        kCVPixelFormatType_32BGRA,
        attrs as CFDictionary,
        &pixelBuffer
      )
      #expect(status == kCVReturnSuccess)
      guard let buffer = pixelBuffer else { continue }

      CVPixelBufferLockBaseAddress(buffer, [])
      if let baseAddr = CVPixelBufferGetBaseAddress(buffer) {
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = baseAddr.assumingMemoryBound(to: UInt8.self)
        let isBlackIntro = frameIndex < 5
        for y in 0..<height {
          for x in 0..<width {
            let offset = y * bytesPerRow + x * 4
            if isBlackIntro {
              ptr[offset] = 0
              ptr[offset + 1] = 0
              ptr[offset + 2] = 0
              ptr[offset + 3] = 255
            } else {
              let tile = ((x / 16) + (y / 16)) % 2 == 0
              let stripe = ((x + frameIndex * 4) / 8) % 2 == 0
              ptr[offset] = tile ? 210 : 35      // B
              ptr[offset + 1] = stripe ? 235 : 65 // G
              ptr[offset + 2] = tile ? 50 : 200   // R
              ptr[offset + 3] = 255               // A
            }
          }
        }
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])

      let presentationTime = CMTime(value: CMTimeValue(frameIndex), timescale: 10)
      #expect(adaptor.append(buffer, withPresentationTime: presentationTime))
    }

    input.markAsFinished()
    let semaphore = DispatchSemaphore(value: 0)
    writer.finishWriting {
      semaphore.signal()
    }
    semaphore.wait()
    #expect(writer.status == .completed)
  }

  @Test func scoreThumbnailFlagsBlackFlatAndBlurryAsBadAndTexturedAsGood() async throws {
    await withCheckedContinuation { done in
      ThumbnailQuality.loadTextModel { done.resume() }
    }
    #expect(ThumbnailQuality.isTextModelReady)
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let blackImage = try #require(makeSolidImage(width: 160, height: 90, gray: 0))
    let blackURL = dir.appendingPathComponent("black.png")
    #expect(writePNG(blackImage, to: blackURL))
    let blackScore = ThumbnailQuality.scoreThumbnail(atPath: blackURL.path)
    #expect(blackScore.isBad)
    #expect(blackScore.score < 0.45)
    #expect(blackScore.reason == "dark")

    let flatImage = try #require(makeSolidImage(width: 160, height: 90, gray: 140))
    let flatURL = dir.appendingPathComponent("flat.png")
    #expect(writePNG(flatImage, to: flatURL))
    let flatScore = ThumbnailQuality.scoreThumbnail(atPath: flatURL.path)
    #expect(flatScore.isBad)
    #expect(flatScore.score < 0.45)
    #expect(flatScore.reason == "flat")

    let smoothGradient = try #require(makeGradientImage(width: 160, height: 90, leftToRight: true))
    let blurryURL = dir.appendingPathComponent("smooth.png")
    #expect(writePNG(smoothGradient, to: blurryURL))
    let blurryScore = ThumbnailQuality.scoreThumbnail(atPath: blurryURL.path)
    #expect(blurryScore.isBad)
    #expect(blurryScore.score < 0.45)

    let texturedImage = try #require(makeTexturedImage(width: 320, height: 180))
    let goodURL = dir.appendingPathComponent("good.png")
    #expect(writePNG(texturedImage, to: goodURL))
    let goodScore = ThumbnailQuality.scoreThumbnail(atPath: goodURL.path)
    #expect(!goodScore.isBad)
    #expect(goodScore.score >= 0.45)
    #expect(goodScore.score <= 1.0)
    #expect(goodScore.reason == "ok")

    let missingScore = ThumbnailQuality.scoreThumbnail(atPath: dir.appendingPathComponent("missing.png").path)
    // A sharp, well-lit studio title card is still a poor thumbnail.
    let cardImage = try #require(makeTitleCard("https://example-studio.com"))
    let cardURL = dir.appendingPathComponent("card.png")
    #expect(writePNG(cardImage, to: cardURL))
    let cardScore = ThumbnailQuality.scoreThumbnail(atPath: cardURL.path)
    #expect(cardScore.isBad)
    #expect(cardScore.reason == "intro")

    let whiteImage = try #require(makeSolidImage(width: 160, height: 90, gray: 255))
    let whiteURL = dir.appendingPathComponent("white.png")
    #expect(writePNG(whiteImage, to: whiteURL))
    let whiteScore = ThumbnailQuality.scoreThumbnail(atPath: whiteURL.path)
    #expect(whiteScore.isBad)
    #expect(whiteScore.reason == "bright")

    #expect(missingScore.isBad)
    #expect(missingScore.score == 0.0)
    #expect(missingScore.reason == "unreadable")
  }

  private func resizeImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
    guard let ctx = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return nil
    }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()
  }

  @Test func dHashIsStableAcrossResizingAndCompressionAndSeparatesDistinctImages() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let large = try #require(makeTexturedImage(width: 320, height: 180, inverted: false))
    let small = try #require(resizeImage(large, width: 160, height: 90))
    let largeURL = dir.appendingPathComponent("large.png")
    let smallURL = dir.appendingPathComponent("small.jpg")
    #expect(writePNG(large, to: largeURL))
    #expect(writeJPEG(small, to: smallURL, quality: 0.55))

    let largeScore = ThumbnailQuality.scoreThumbnail(atPath: largeURL.path)
    let smallScore = ThumbnailQuality.scoreThumbnail(atPath: smallURL.path)
    let similarDistance = ThumbnailQuality.hammingDistance(largeScore.phash, smallScore.phash)
    #expect(similarDistance <= 6)

    let leftBright = try #require(makeGradientImage(width: 160, height: 90, leftToRight: false))
    let rightBright = try #require(makeGradientImage(width: 160, height: 90, leftToRight: true))
    let leftURL = dir.appendingPathComponent("left_bright.png")
    let rightURL = dir.appendingPathComponent("right_bright.png")
    #expect(writePNG(leftBright, to: leftURL))
    #expect(writePNG(rightBright, to: rightURL))

    let leftHash = ThumbnailQuality.scoreThumbnail(atPath: leftURL.path).phash
    let rightHash = ThumbnailQuality.scoreThumbnail(atPath: rightURL.path).phash
    let distinctDistance = ThumbnailQuality.hammingDistance(leftHash, rightHash)
    #expect(distinctDistance >= 20)
  }

  @Test func sampleVideoFramesSelectsNonBlackFrameAndRespectsCapsAndUnsupportedContainers() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let videoURL = dir.appendingPathComponent("sample.mp4")
    try createTestMP4(at: videoURL)

    let destURL = dir.appendingPathComponent("best_frame.jpg")
    let result = ThumbnailQuality.sampleVideoFrames(
      videoPath: videoURL.path,
      positions: [0.1, 0.25, 0.5, 0.75, 0.9],
      destPath: destURL.path
    )

    #expect(result.success)
    #expect(!result.unsupported)
    #expect(result.bestScore >= 0.45)
    #expect(result.timestampMs >= 400)
    #expect(FileManager.default.fileExists(atPath: destURL.path))

    let writtenScore = ThumbnailQuality.scoreThumbnail(atPath: destURL.path)
    #expect(!writtenScore.isBad)
    #expect(ThumbnailQuality.hammingDistance(writtenScore.phash, result.phash) <= 4)

    // Unsupported containers return {success: false, unsupported: true}.
    for ext in ["mkv", "webm", "wmv"] {
      let unsupportedURL = dir.appendingPathComponent("clip.\(ext)")
      try Data("fake".utf8).write(to: unsupportedURL)
      let res = ThumbnailQuality.sampleVideoFrames(
        videoPath: unsupportedURL.path,
        positions: [0.5],
        destPath: dir.appendingPathComponent("out_\(ext).jpg").path
      )
      #expect(!res.success)
      #expect(res.unsupported)
    }

    // Single frame extraction for custom thumbnail selection.
    let blackExtractURL = dir.appendingPathComponent("extract_black.jpg")
    let blackExtract = ThumbnailQuality.extractFrameAt(
      videoPath: videoURL.path,
      timestampMs: 100,
      destPath: blackExtractURL.path
    )
    #expect(blackExtract.success)
    #expect(blackExtract.isBad)
    #expect(FileManager.default.fileExists(atPath: blackExtractURL.path))

    let goodExtractURL = dir.appendingPathComponent("extract_good.jpg")
    let goodExtract = ThumbnailQuality.extractFrameAt(
      videoPath: videoURL.path,
      timestampMs: 1200,
      destPath: goodExtractURL.path
    )
    #expect(goodExtract.success)
    #expect(!goodExtract.isBad)
    #expect(goodExtract.score >= 0.45)
    #expect(FileManager.default.fileExists(atPath: goodExtractURL.path))
  }

  private func makeTempFile(name: String, contents: String = "test") throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("glass_drive_tests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let fileURL = dir.appendingPathComponent(name)
    try contents.write(to: fileURL, atomically: true, encoding: .utf8)
    return fileURL
  }

  @Test func openWithLookupReturnsDefaultAndSortedAlternatives() throws {
    let fileURL = try makeTempFile(name: "sample.txt")
    defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

    let apps = HostBridgePlugin.openWithApps(forFileAtPath: fileURL.path)
    #expect(!apps.isEmpty)

    let defaultEntries = apps.filter { ($0["isDefault"] as? Bool) == true }
    #expect(defaultEntries.count <= 1)
    if defaultEntries.count == 1 {
      #expect((apps.first?["isDefault"] as? Bool) == true)
    }

    var seenPaths = Set<String>()
    for entry in apps {
      let name = entry["name"] as? String ?? ""
      let path = entry["path"] as? String ?? ""
      #expect(!name.isEmpty)
      #expect(!path.isEmpty)
      #expect(FileManager.default.fileExists(atPath: path))
      #expect(seenPaths.insert(path).inserted)
    }

    let alternativeNames = apps
      .filter { ($0["isDefault"] as? Bool) == false }
      .compactMap { $0["name"] as? String }
    let sortedNames = alternativeNames.sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }
    #expect(alternativeNames == sortedNames)
  }

  @Test func openWithHandlesMissingFileAndMissingAppCleanly() {
    let apps = HostBridgePlugin.openWithApps(forFileAtPath: "/nonexistent/glass_drive_missing.txt")
    #expect(apps.isEmpty)
    #expect(HostBridgePlugin.resolveExistingApplicationURL(atPath: "/nonexistent/Missing.app") == nil)
  }

  @Test func pasteboardFileURLRoundTrip() throws {
    let firstURL = try makeTempFile(name: "clip_one.txt", contents: "one")
    let secondURL = try makeTempFile(name: "clip_two.txt", contents: "two")
    defer {
      try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
    }

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    let wrote = HostBridgePlugin.writeFiles([firstURL.path, secondURL.path], to: pasteboard)
    #expect(wrote)

    let readPaths = HostBridgePlugin.readFiles(from: pasteboard)
    let expected = [
      firstURL.resolvingSymlinksInPath().path,
      secondURL.resolvingSymlinksInPath().path,
    ]
    let normalizedRead = readPaths.map {
      URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
    }
    #expect(normalizedRead == expected)

    let emptyWrite = HostBridgePlugin.writeFiles(["/nonexistent/nope.mov"], to: pasteboard)
    #expect(!emptyWrite)
  }

  @Test func quickLookControllerSupportsMultiURLAndArrowNavigation() throws {
    let controller = QuickLookPreviewController()
    #expect(controller.numberOfPreviewItems(in: nil) == 0)
    #expect(controller.previewPanel(nil, previewItemAt: 0) == nil)

    let u1 = URL(fileURLWithPath: "/tmp/a.mp4")
    let u2 = URL(fileURLWithPath: "/tmp/b.mp4")
    let u3 = URL(fileURLWithPath: "/tmp/c.mp4")

    controller.updatePreviewURLs([u1, u2, u3], initialIndex: 1)
    #expect(controller.numberOfPreviewItems(in: nil) == 3)
    #expect(controller.currentPreviewItemIndex == 1)
    #expect((controller.previewPanel(nil, previewItemAt: 0) as? URL) == u1)
    #expect((controller.previewPanel(nil, previewItemAt: 1) as? URL) == u2)
    #expect((controller.previewPanel(nil, previewItemAt: 2) as? URL) == u3)
    #expect(controller.previewPanel(nil, previewItemAt: 3) == nil)

    // Right arrow moves forward, clamped at last item.
    if let rightEvent = NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: 124
    ) {
      #expect(controller.previewPanel(nil, handle: rightEvent))
      #expect(controller.currentPreviewItemIndex == 2)
      #expect(controller.previewPanel(nil, handle: rightEvent))
      #expect(controller.currentPreviewItemIndex == 2)
    }

    // Left arrow moves backward, clamped at index 0.
    if let leftEvent = NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: 123
    ) {
      #expect(controller.previewPanel(nil, handle: leftEvent))
      #expect(controller.currentPreviewItemIndex == 1)
      #expect(controller.previewPanel(nil, handle: leftEvent))
      #expect(controller.currentPreviewItemIndex == 0)
      #expect(controller.previewPanel(nil, handle: leftEvent))
      #expect(controller.currentPreviewItemIndex == 0)
    }

    // Clamping out-of-range initialIndex and backwards-compatible single previewURL property.
    controller.updatePreviewURLs([u1, u2], initialIndex: 99)
    #expect(controller.currentPreviewItemIndex == 1)

    controller.previewURL = u3
    #expect(controller.numberOfPreviewItems(in: nil) == 1)
    #expect(controller.currentPreviewItemIndex == 0)
    #expect(controller.previewURL == u3)
  }

  @Test func contextMenuBuildsItemsAndOpenWithSubmenuWithIcons() throws {
    let fileURL = try makeTempFile(name: "menu.txt")
    defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

    let apps = HostBridgePlugin.openWithApps(forFileAtPath: fileURL.path)
    let target = MenuSelectionTarget()
    let menu = HostBridgePlugin.buildContextMenu(
      items: [
        ["id": "open", "title": "Open", "enabled": true, "shortcut": "⌘O"],
        ["id": "openWith", "title": "Open With", "enabled": true],
        ["id": "sep1", "title": "", "isSeparator": true],
        ["id": "info", "title": "Get Info", "enabled": false, "shortcut": "⌘I"],
      ],
      openWithApps: apps,
      target: target
    )

    #expect(menu.items.count == 4)
    #expect(menu.items[0].keyEquivalent == "o")
    #expect(menu.items[0].keyEquivalentModifierMask.contains(.command))
    #expect(menu.items[1].hasSubmenu)
    #expect(menu.items[2].isSeparatorItem)
    #expect(!menu.items[3].isEnabled)

    if let firstAppItem = menu.items[1].submenu?.items.first {
      #expect((firstAppItem.representedObject as? String)?.hasPrefix("openWith:") == true)
      #expect(firstAppItem.image?.size == NSSize(width: 16, height: 16))
    }
  }

  @Test func keyframeScanKeepsParameterSetsSeenInEarlierSamples() {
    // 4-byte length prefixes. Sample 1 carries SPS (type 7) and PPS (type 8),
    // sample 2 only an IDR slice (type 5), as spliced recordings do.
    let spsNAL: [UInt8] = [0x67, 0x42, 0x00, 0x1E]
    let ppsNAL: [UInt8] = [0x68, 0xCE, 0x3C, 0x80]
    let idrNAL: [UInt8] = [0x65, 0x88, 0x84]
    func prefixed(_ nal: [UInt8]) -> [UInt8] { [0, 0, 0, UInt8(nal.count)] + nal }

    var sps: [UInt8]?
    var pps: [UInt8]?
    let first = ThumbnailQuality.scanNALUnits(
      prefixed(spsNAL) + prefixed(ppsNAL), lengthSize: 4, sps: &sps, pps: &pps)
    #expect(!first)
    #expect(sps == spsNAL)
    #expect(pps == ppsNAL)

    let second = ThumbnailQuality.scanNALUnits(
      prefixed(idrNAL), lengthSize: 4, sps: &sps, pps: &pps)
    #expect(second)
    #expect(sps == spsNAL)
    #expect(pps == ppsNAL)

    // A truncated length stops the walk without reading past the sample.
    var noSps: [UInt8]?
    var noPps: [UInt8]?
    #expect(!ThumbnailQuality.scanNALUnits([0, 0, 0, 9, 0x65], lengthSize: 4, sps: &noSps, pps: &noPps))
    #expect(noSps == nil && noPps == nil)
  }

  @Test func dropsCopyUnlessCommandIsHeld() {
    func expectDrop(
      _ mask: NSDragOperation,
      _ flags: NSEvent.ModifierFlags,
      intent: NSDragOperation,
      appKit: NSDragOperation,
      sourceLocation: SourceLocation = #_sourceLocation
    ) {
      let got = MainFlutterWindow.negotiateDragOperations(sourceMask: mask, modifierFlags: flags)
      #expect(got.intent == intent, sourceLocation: sourceLocation)
      #expect(got.appKitOperation == appKit, sourceLocation: sourceLocation)
    }
    let finder: NSDragOperation = [.copy, .move, .generic]

    // An ordinary drag and an Option-drag copy: the originals stay.
    expectDrop(finder, [], intent: .copy, appKit: .copy)
    expectDrop(finder, [.option], intent: .copy, appKit: .copy)
    expectDrop(finder, [.option, .command], intent: .copy, appKit: .copy)
    expectDrop([.generic], [], intent: .copy, appKit: .generic)

    // Only a Command-drag moves, and AppKit still hears a harmless operation
    // (preferring `.generic` over `.copy` so no `+` copy badge appears).
    expectDrop(finder, [.command], intent: .move, appKit: .generic)
    expectDrop([.generic], [.command], intent: .move, appKit: .generic)
    expectDrop([.copy, .move], [.command], intent: .move, appKit: .copy)

    // A source that allows no move keeps its originals even with Command.
    expectDrop([.copy], [.command], intent: .copy, appKit: .copy)

    expectDrop([], [], intent: [], appKit: [])
  }

  @Test func moveOnlyDragSourcesAreRefused() {
    // Accepting `.move` would let the source delete its originals before the
    // upload has happened.
    let masks: [NSDragOperation] = [[.move], [.copy], [.generic], [.copy, .move], [.copy, .move, .generic]]
    let modifiers: [NSEvent.ModifierFlags] = [[], [.option], [.command]]
    for flags in modifiers {
      let moveOnly = MainFlutterWindow.negotiateDragOperations(sourceMask: [.move], modifierFlags: flags)
      #expect(moveOnly.intent == [])
      #expect(moveOnly.appKitOperation == [])
      for mask in masks {
        let appKit = MainFlutterWindow.negotiateDragOperations(
          sourceMask: mask,
          modifierFlags: flags
        ).appKitOperation
        #expect(appKit != .move)
      }
    }
  }

  @Test func windowFrameClampingFitsActiveVisibleBounds() {
    let primary = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let secondary = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
    let minSize = NSSize(width: 960, height: 640)

    // Partially off-screen to the right and bottom on primary display.
    let offscreen = NSRect(x: 800, y: -120, width: 1000, height: 700)
    let clampedPrimary = MainFlutterWindow.clampedWindowFrame(
      offscreen,
      visibleFrames: [primary],
      minSize: minSize
    )
    #expect(clampedPrimary.minX >= primary.minX)
    #expect(clampedPrimary.maxX <= primary.maxX)
    #expect(clampedPrimary.minY >= primary.minY)
    #expect(clampedPrimary.maxY <= primary.maxY)
    #expect(clampedPrimary.width == 1000)
    #expect(clampedPrimary.height == 700)

    // Undersized and oversized frames respect minSize and screen bounds.
    let tooSmall = NSRect(x: 50, y: 50, width: 400, height: 300)
    let expanded = MainFlutterWindow.clampedWindowFrame(
      tooSmall,
      visibleFrames: [primary],
      minSize: minSize
    )
    #expect(expanded.size == minSize)

    let tooBig = NSRect(x: 1500, y: 50, width: 2500, height: 1500)
    let shrunk = MainFlutterWindow.clampedWindowFrame(
      tooBig,
      visibleFrames: [primary, secondary],
      minSize: minSize
    )
    #expect(shrunk.origin.x >= secondary.minX)
    #expect(shrunk.size == secondary.size)
  }

  @Test func zoomRestoreFrameClampsToVisibleBoundsAndFallsBackWhenOffscreen() {
    let primary = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let secondary = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
    let minSize = NSSize(width: 960, height: 640)

    // Oversized / partially off-screen restoreFrame is clamped into visible bounds.
    let unclamped = NSRect(x: 700, y: -150, width: 1100, height: 950)
    let clamped = MainFlutterWindow.clampedRestoreFrame(
      unclamped,
      fallbackVisible: primary,
      visibleFrames: [primary],
      minSize: minSize
    )
    #expect(clamped.minX >= primary.minX)
    #expect(clamped.maxX <= primary.maxX)
    #expect(clamped.minY >= primary.minY)
    #expect(clamped.maxY <= primary.maxY)
    #expect(clamped.width == 1100)
    #expect(clamped.height == 900)

    // Disconnected-display restoreFrame falls back to defaultFrame on active screen.
    let disconnected = NSRect(x: 4000, y: 0, width: 1200, height: 800)
    let fallback = MainFlutterWindow.clampedRestoreFrame(
      disconnected,
      fallbackVisible: primary,
      visibleFrames: [primary, secondary],
      minSize: minSize
    )
    #expect(fallback == WindowGeometry.defaultFrame(visible: primary, minimum: minSize))

    // Nil restoreFrame also falls back to defaultFrame.
    let fromNil = MainFlutterWindow.clampedRestoreFrame(
      nil,
      fallbackVisible: primary,
      visibleFrames: [primary],
      minSize: minSize
    )
    #expect(fromNil == WindowGeometry.defaultFrame(visible: primary, minimum: minSize))
  }

  @Test func trafficLightOriginXMirrorsForRightToLeftTitlebar() {
    let containerWidth: CGFloat = 1000
    let leftInset: CGFloat = 22
    let pitch: CGFloat = 20
    let buttonWidth: CGFloat = 14

    let ltr = (0..<3).map {
      MainFlutterWindow.trafficLightOriginX(
        index: $0,
        buttonWidth: buttonWidth,
        containerWidth: containerWidth,
        leftInset: leftInset,
        buttonPitch: pitch,
        isRightToLeft: false
      )
    }
    #expect(ltr == [22, 42, 62])

    let rtl = (0..<3).map {
      MainFlutterWindow.trafficLightOriginX(
        index: $0,
        buttonWidth: buttonWidth,
        containerWidth: containerWidth,
        leftInset: leftInset,
        buttonPitch: pitch,
        isRightToLeft: true
      )
    }
    #expect(rtl == [964, 944, 924])
    // Close button trailing edge matches leftInset from the container's right edge.
    #expect(containerWidth - (rtl[0] + buttonWidth) == leftInset)
  }

  @Test func inspectPathCapabilitiesDetectsCaseCollisionPermissionsAndSpace() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let existingURL = dir.appendingPathComponent("Notes.md")
    try Data("hello".utf8).write(to: existingURL)

    let candidateURL = dir.appendingPathComponent("notes.md")
    let caps = HostBridgePlugin.inspectPathCapabilities(atPath: candidateURL.path)
    let isCaseSensitive = (caps["isCaseSensitiveVolume"] as? Bool) ?? false
    if !isCaseSensitive {
      #expect((caps["hasCaseOnlyCollision"] as? Bool) == true)
      #expect((caps["collidingName"] as? String) == "Notes.md")
    }
    let availableBytes = (caps["availableBytes"] as? NSNumber)?.int64Value ?? 0
    #expect(availableBytes > 0)

    // Read-only file reports isWritable == false.
    let readOnlyURL = dir.appendingPathComponent("locked.txt")
    try Data("locked".utf8).write(to: readOnlyURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnlyURL.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: readOnlyURL.path) }

    let readOnlyCaps = HostBridgePlugin.inspectPathCapabilities(atPath: readOnlyURL.path)
    #expect((readOnlyCaps["exists"] as? Bool) == true)
    #expect((readOnlyCaps["isWritable"] as? Bool) == false)
  }

  @Test func atomicWriteBytesWritesAndReplacesCleanly() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let targetURL = dir.appendingPathComponent("report.txt")
    let v1 = Data("version 1".utf8)
    #expect(HostBridgePlugin.atomicWriteBytes(v1, to: targetURL.path, trashExisting: false))
    #expect(try Data(contentsOf: targetURL) == v1)

    let v2 = Data("version 2".utf8)
    #expect(HostBridgePlugin.atomicWriteBytes(v2, to: targetURL.path, trashExisting: false))
    #expect(try Data(contentsOf: targetURL) == v2)
  }

  @Test func recoverableReplaceFailsBeforeReplacingWhenTheCopyIsNotFlushed() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("new.txt")
    try Data("new".utf8).write(to: source)
    let destDir = dir.appendingPathComponent("dest", isDirectory: true)
    try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
    let destination = destDir.appendingPathComponent("report.txt")

    let outcome = HostBridgePlugin.recoverableReplace(
      sourcePath: source.path,
      destinationPath: destination.path,
      moveSource: true,
      sync: { _ in -1 }
    )

    #expect(outcome == .failed)
    // Nothing was put in place, the staged copy is gone and the source stays.
    #expect(try FileManager.default.contentsOfDirectory(atPath: destDir.path).isEmpty)
    #expect(try Data(contentsOf: source) == Data("new".utf8))
  }

  @Test func recoverableReplaceRefusesTwoPathsToOneFile() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("report.txt")
    try Data("only".utf8).write(to: file)
    let link = dir.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    let dotted = "\(dir.path)/../\(dir.lastPathComponent)/report.txt"

    for (source, destination) in [
      (file.path, file.path), (dotted, file.path), (link.path, file.path), (file.path, link.path),
    ] {
      #expect(
        HostBridgePlugin.recoverableReplace(
          sourcePath: source, destinationPath: destination, moveSource: true
        ) == .failed
      )
      #expect(try Data(contentsOf: file) == Data("only".utf8))
    }
  }

  @Test func recoverableReplaceKeepsTheSourceUntilTheRenameIsFlushed() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("new.txt")
    try Data("new".utf8).write(to: source)
    let destination = dir.appendingPathComponent("report.txt")
    var flushes = 0

    let outcome = HostBridgePlugin.recoverableReplace(
      sourcePath: source.path,
      destinationPath: destination.path,
      moveSource: true,
      sync: { _ in
        flushes += 1
        return flushes == 1 ? 0 : -1  // the file flushes, its directory does not
      }
    )

    #expect(outcome == .replacedSourceKept)
    #expect(try Data(contentsOf: destination) == Data("new".utf8))
    #expect(FileManager.default.fileExists(atPath: source.path))
  }

  @Test func recoverableReplaceReportsAMoveThatLeftItsSourceBehind() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let lockedDir = dir.appendingPathComponent("locked", isDirectory: true)
    try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
    let source = lockedDir.appendingPathComponent("new.txt")
    try Data("new".utf8).write(to: source)
    let destination = dir.appendingPathComponent("report.txt")
    // A file cannot be removed from a read-only directory.
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path) }

    let kept = HostBridgePlugin.recoverableReplace(
      sourcePath: source.path,
      destinationPath: destination.path,
      moveSource: true
    )
    #expect(kept == .replacedSourceKept)
    #expect(try Data(contentsOf: destination) == Data("new".utf8))
    #expect(FileManager.default.fileExists(atPath: source.path))

    // A move that removes its source, and a copy, are plain successes.
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
    let copied = dir.appendingPathComponent("copied.txt")
    #expect(
      HostBridgePlugin.recoverableReplace(
        sourcePath: source.path, destinationPath: copied.path, moveSource: false
      ) == .replaced
    )
    #expect(FileManager.default.fileExists(atPath: source.path))
    let moved = dir.appendingPathComponent("moved.txt")
    #expect(
      HostBridgePlugin.recoverableReplace(
        sourcePath: source.path, destinationPath: moved.path, moveSource: true
      ) == .replaced
    )
    #expect(!FileManager.default.fileExists(atPath: source.path))
    #expect(try Data(contentsOf: moved) == Data("new".utf8))
  }

  @Test func contextMenuUsesPrecomputedExistingAppPaths() {
    let target = MenuSelectionTarget()
    let apps: [[String: Any]] = [
      ["name": "App One", "path": "/Applications/FakeOne.app", "isDefault": true],
      ["name": "App Two", "path": "/Applications/FakeTwo.app", "isDefault": false],
    ]
    let menu = HostBridgePlugin.buildContextMenu(
      items: [["id": "openWith", "title": "Open With", "enabled": true]],
      openWithApps: apps,
      target: target,
      existingAppPaths: Set(["/Applications/FakeOne.app"])
    )
    let openWithItem = menu.items.first
    let submenuItems = openWithItem?.submenu?.items.filter { !$0.isSeparatorItem } ?? []
    #expect(submenuItems.count == 2)
    #expect(submenuItems.first?.isEnabled == true)
    #expect(submenuItems.last?.isEnabled == false)
  }

  @Test func playerOpenCoordinatorCoalescesAndDeduplicatesSimultaneousOpens() async {
    let iinaURL = URL(fileURLWithPath: "/Applications/IINA.app")
    let fileA = URL(fileURLWithPath: "/tmp/video_a.mp4")
    let fileB = URL(fileURLWithPath: "/tmp/video_b.mp4")
    var batches: [([URL], URL?)] = []
    let lock = NSLock()

    let coordinator = PlayerOpenCoordinator(
      coalesceDelay: 0.03,
      warmSettleDelay: 0.01,
      coldLaunchSettleDelay: 0.01,
      openTimeout: 1.0,
      isApplicationRunning: { _ in true },
      openHandler: { urls, appURL, completion in
        #expect(Thread.isMainThread)
        lock.lock()
        batches.append((urls, appURL))
        lock.unlock()
        completion(true)
      }
    )

    let results = await withCheckedContinuation { continuation in
      let resultLock = NSLock()
      var collected = [Bool?](repeating: nil, count: 3)
      var remaining = 3
      for (idx, fileURL) in [fileA, fileB, fileA].enumerated() {
        coordinator.enqueue(fileURL: fileURL, appURL: iinaURL) { ok in
          #expect(Thread.isMainThread)
          resultLock.lock()
          collected[idx] = ok
          remaining -= 1
          let done = remaining == 0
          resultLock.unlock()
          if done {
            continuation.resume(returning: collected.compactMap { $0 })
          }
        }
      }
    }

    #expect(results == [true, true, true])
    let recorded = lock.withLock { batches }
    #expect(recorded.count == 1)
    #expect(recorded.first?.0 == [fileA, fileB])
    #expect(recorded.first?.1 == iinaURL)
  }

  @Test func playerOpenCoordinatorSerializesAndPacesColdLaunch() async {
    let iinaURL = URL(fileURLWithPath: "/Applications/IINA.app")
    let fileA = URL(fileURLWithPath: "/tmp/cold_a.mp4")
    let fileB = URL(fileURLWithPath: "/tmp/cold_b.mp4")
    let fileC = URL(fileURLWithPath: "/tmp/cold_c.mp4")

    let lock = NSLock()
    var inFlight = 0
    var maxInFlight = 0
    var launchTimes: [Date] = []
    var batches: [[URL]] = []
    var running = false
    var releaseFirstBatch: (() -> Void)?

    let coordinator = PlayerOpenCoordinator(
      coalesceDelay: 0.0,
      warmSettleDelay: 0.01,
      coldLaunchSettleDelay: 0.12,
      openTimeout: 2.0,
      isApplicationRunning: { _ in
        lock.lock()
        let current = running
        lock.unlock()
        return current
      },
      openHandler: { urls, _, completion in
        lock.lock()
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        launchTimes.append(Date())
        batches.append(urls)
        let isFirst = batches.count == 1
        if isFirst {
          running = true
        }
        lock.unlock()

        if isFirst {
          releaseFirstBatch = {
            lock.lock()
            inFlight -= 1
            lock.unlock()
            completion(true)
          }
        } else {
          lock.lock()
          inFlight -= 1
          lock.unlock()
          completion(true)
        }
      }
    )

    let allResults = await withCheckedContinuation { continuation in
      let resultLock = NSLock()
      var results: [Bool] = []
      let record: (Bool) -> Void = { ok in
        resultLock.lock()
        results.append(ok)
        let done = results.count == 3
        resultLock.unlock()
        if done {
          continuation.resume(returning: results)
        }
      }

      coordinator.enqueue(fileURL: fileA, appURL: iinaURL, completion: record)
      // Enqueue fileB and fileC while batch 1 is still in flight.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
        coordinator.enqueue(fileURL: fileB, appURL: iinaURL, completion: record)
        coordinator.enqueue(fileURL: fileC, appURL: iinaURL, completion: record)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
          releaseFirstBatch?()
        }
      }
    }

    #expect(allResults == [true, true, true])
    let (observedMax, observedBatches, observedTimes) = lock.withLock {
      (maxInFlight, batches, launchTimes)
    }

    #expect(observedMax == 1)
    #expect(observedBatches.count == 2)
    #expect(observedBatches[0] == [fileA])
    #expect(observedBatches[1] == [fileB, fileC])
    #expect(observedTimes[1].timeIntervalSince(observedTimes[0]) >= 0.10)
  }

  @Test func playerOpenCoordinatorRecoversFromTimeoutAndDispose() async {
    let iinaURL = URL(fileURLWithPath: "/Applications/IINA.app")
    let hungFile = URL(fileURLWithPath: "/tmp/hung.mp4")
    let nextFile = URL(fileURLWithPath: "/tmp/next.mp4")
    var callCount = 0

    let coordinator = PlayerOpenCoordinator(
      coalesceDelay: 0.0,
      warmSettleDelay: 0.0,
      coldLaunchSettleDelay: 0.0,
      openTimeout: 0.08,
      isApplicationRunning: { _ in true },
      openHandler: { _, _, completion in
        callCount += 1
        if callCount == 1 {
          // Simulate hung player that never invokes NSWorkspace completion.
          return
        }
        completion(true)
      }
    )

    let firstResult = await withCheckedContinuation { continuation in
      coordinator.enqueue(fileURL: hungFile, appURL: iinaURL) { ok in
        continuation.resume(returning: ok)
      }
    }
    #expect(!firstResult)

    let secondResult = await withCheckedContinuation { continuation in
      coordinator.enqueue(fileURL: nextFile, appURL: iinaURL) { ok in
        continuation.resume(returning: ok)
      }
    }
    #expect(secondResult)

    coordinator.dispose()
    let afterDisposeResult = await withCheckedContinuation { continuation in
      coordinator.enqueue(fileURL: nextFile, appURL: iinaURL) { ok in
        continuation.resume(returning: ok)
      }
    }
    #expect(!afterDisposeResult)
  }

  @MainActor
  @Test func accessibilityHandlerEmitsOnDisplayOptionsChange() {
    let center = NotificationCenter()
    var settings = AccessibilityDisplaySettings(
      increaseContrast: false,
      reduceMotion: false,
      reduceTransparency: false,
      differentiateWithoutColor: false
    )
    let handler = AccessibilityDisplayStreamHandler(
      notificationCenter: center,
      readSettings: { settings }
    )
    var events: [[String: Bool]] = []
    #expect(handler.onListen(withArguments: nil) { event in
      if let payload = event as? [String: Bool] {
        events.append(payload)
      }
    } == nil)
    #expect(events == [settings.payload])

    settings = AccessibilityDisplaySettings(
      increaseContrast: true,
      reduceMotion: true,
      reduceTransparency: true,
      differentiateWithoutColor: true
    )
    center.post(
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil
    )
    #expect(events.count == 2)
    #expect(events.last == [
      "increaseContrast": true,
      "reduceMotion": true,
      "reduceTransparency": true,
      "differentiateWithoutColor": true,
    ])

    #expect(handler.onCancel(withArguments: nil) == nil)
    center.post(
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil
    )
    #expect(events.count == 2)
  }

  @Test func playerOpenCoordinatorKeepsQueueBusyUntilTimedOutOpenReturns() async {
    let iinaURL = playerTestAppURL
    let lock = NSLock()
    var calls: [String] = []
    var firstCompletion: ((Bool) -> Void)?
    let coordinator = PlayerOpenCoordinator(
      coalesceDelay: 0.0,
      warmSettleDelay: 0.0,
      coldLaunchSettleDelay: 0.0,
      openTimeout: 0.1,
      hardCap: .infinity,  // never armed, so only the first open's completion can release the queue
      isApplicationRunning: { _ in true },
      openHandler: { urls, _, completion in
        lock.lock()
        calls.append(urls[0].lastPathComponent)
        let isFirst = calls.count == 1
        if isFirst { firstCompletion = completion }
        lock.unlock()
        if !isFirst { completion(true) }
      }
    )
    let first = await withCheckedContinuation { continuation in
      coordinator.enqueue(fileURL: playerTestFile("a.mp4"), appURL: iinaURL) { continuation.resume(returning: $0) }
    }
    #expect(!first)
    coordinator.enqueue(fileURL: playerTestFile("b.mp4"), appURL: iinaURL) { _ in
      // The queued open is never awaited here; its result is not checked.
    }
    try? await Task.sleep(nanoseconds: 200_000_000)
    let release = lock.withLock {
      #expect(calls == ["a.mp4"])
      return firstCompletion
    }
    release?(true)
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
      let n = lock.withLock { calls.count }
      if n >= 2 { break }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    lock.withLock {
      #expect(calls == ["a.mp4", "b.mp4"])
    }
    coordinator.dispose()
  }

  @Test func playerOpenCoordinatorHardCapReleasesQueueWhenOpenNeverReturns() async {
    let iinaURL = playerTestAppURL
    let lock = NSLock()
    var calls: [String] = []
    let coordinator = PlayerOpenCoordinator(
      coalesceDelay: 0.0,
      warmSettleDelay: 0.0,
      coldLaunchSettleDelay: 0.0,
      openTimeout: 0.05,
      hardCap: 0.2,
      isApplicationRunning: { _ in true },
      openHandler: { urls, _, completion in
        lock.lock()
        calls.append(urls[0].lastPathComponent)
        let isFirst = calls.count == 1
        lock.unlock()
        // The first open never reports back.
        if !isFirst { completion(true) }
      }
    )
    let first = await withCheckedContinuation { continuation in
      coordinator.enqueue(fileURL: playerTestFile("a.mp4"), appURL: iinaURL) { continuation.resume(returning: $0) }
    }
    #expect(!first)
    let second = await withCheckedContinuation { continuation in
      coordinator.enqueue(fileURL: playerTestFile("b.mp4"), appURL: iinaURL) { continuation.resume(returning: $0) }
    }
    #expect(second)
    lock.withLock {
      #expect(calls == ["a.mp4", "b.mp4"])
    }
    coordinator.dispose()
  }

  @MainActor
  @Test func glassSurfaceFactoryConfiguresLiquidGlassAndPassthroughOnMacOS27() throws {
    let factory = DriveGlassSurfaceFactory()
    for variant in ["sidebar", "toolbar", "hud", "popover"] {
      let view = factory.create(
        withViewIdentifier: 1,
        arguments: [
          "variant": variant,
          "cornerRadius": 16.0,
          "brightness": "dark",
        ]
      )
      let passthrough = try #require(view as? PassthroughGlassContainerView)
      #expect(passthrough.hitTest(NSPoint(x: 10, y: 10)) == nil)

      if #available(macOS 26.0, *) {
        let container = try #require(passthrough.subviews.first as? NSGlassEffectContainerView)
        let glassView = try #require(container.contentView as? NSGlassEffectView)
        #expect(glassView.cornerRadius == 16.0)
        #expect(passthrough.layer?.masksToBounds != true)
        #expect((passthrough.layer?.cornerRadius ?? 0) == 0)
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
          #expect(!glassView.effectIsInteractive)
        }
        #endif
      }
    }

    let unknownBrightness = factory.create(
      withViewIdentifier: 2,
      arguments: ["variant": "sidebar", "brightness": "system"]
    )
    #expect(unknownBrightness.appearance == nil)

    let lightView = factory.create(
      withViewIdentifier: 3,
      arguments: ["variant": "sidebar", "brightness": "light"]
    )
    #expect(lightView.appearance?.name == .aqua)

    let darkView = factory.create(
      withViewIdentifier: 4,
      arguments: ["variant": "sidebar", "brightness": "dark"]
    )
    #expect(darkView.appearance?.name == .darkAqua)
  }

  @Test func currentRiskyMountsIsSafeUnderConcurrentCalls() async {
    await withTaskGroup(of: Bool.self) { group in
      for _ in 0..<8 {
        group.addTask {
          let mounts = ThumbnailVideoLanes.currentRiskyMounts()
          return mounts.allSatisfy { !$0.isEmpty }
        }
      }
      for await ok in group {
        #expect(ok)
      }
    }
  }

  @Test func playerOpenCoordinatorChecksRunningStateOffMainAndReleasesOnDispose() async {
    let iinaURL = playerTestAppURL
    let testFile = playerTestFile("offmain.mp4")
    var checkedOnMain: Bool?
    var openedOnMain: Bool?
    var hungCompletion: ((Bool) -> Void)?
    let lock = NSLock()
    weak var weakCoordinator: PlayerOpenCoordinator?

    do {
      let coordinator = PlayerOpenCoordinator(
        coalesceDelay: 0.0,
        warmSettleDelay: 0.0,
        coldLaunchSettleDelay: 0.0,
        openTimeout: 1.0,
        hardCap: 2.0,
        isApplicationRunning: { _ in
          let onMain = Thread.isMainThread
          lock.withLock { checkedOnMain = onMain }
          return true
        },
        openHandler: { _, _, completion in
          let onMain = Thread.isMainThread
          lock.withLock {
            openedOnMain = onMain
            hungCompletion = completion
          }
        }
      )
      weakCoordinator = coordinator

      var results: [Bool] = []
      coordinator.enqueue(fileURL: testFile, appURL: iinaURL) { ok in
        lock.withLock { results.append(ok) }
      }
      let deadline = Date().addingTimeInterval(2.0)
      while Date() < deadline {
        if lock.withLock({ openedOnMain != nil }) {
          break
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
      }
      #expect(lock.withLock { checkedOnMain } == false)
      #expect(lock.withLock { openedOnMain } == true)

      coordinator.dispose()
      let disposeDeadline = Date().addingTimeInterval(1.0)
      while Date() < disposeDeadline {
        if lock.withLock({ !results.isEmpty }) {
          break
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
      }
      #expect(lock.withLock { results } == [false])

      let completion = lock.withLock {
        let cb = hungCompletion
        hungCompletion = nil
        return cb
      }
      completion?(true)
      try? await Task.sleep(nanoseconds: 50_000_000)
      #expect(lock.withLock { results } == [false])
    }

    let releaseDeadline = Date().addingTimeInterval(1.0)
    while Date() < releaseDeadline && weakCoordinator != nil {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    #expect(weakCoordinator == nil)
  }

  @Test func contextMenuUsesPrecomputedAppIconsWithoutMainThreadFallback() {
    let target = MenuSelectionTarget()
    let providedIcon = NSImage(size: NSSize(width: 24, height: 24))
    let apps: [[String: Any]] = [
      ["name": "Provided Icon App", "path": "/Applications/Provided.app", "isDefault": true],
      ["name": "Missing Icon App", "path": "/Applications/Missing.app", "isDefault": false],
    ]
    let menu = HostBridgePlugin.buildContextMenu(
      items: [["id": "openWith", "title": "Open With", "enabled": true]],
      openWithApps: apps,
      target: target,
      existingAppPaths: Set(["/Applications/Provided.app"]),
      appIcons: ["/Applications/Provided.app": providedIcon]
    )
    let submenuItems = menu.items.first?.submenu?.items.filter { !$0.isSeparatorItem } ?? []
    #expect(submenuItems.count == 2)
    #expect(submenuItems[0].image === providedIcon)
    #expect(submenuItems[0].image?.size == NSSize(width: 16, height: 16))
    #expect(submenuItems[1].image == nil)
  }

  private static let quickLookPathA = "/tmp/a.jpg"
  private static let quickLookPathB = "/tmp/b.jpg"
  private static let quickLookPathC = "/tmp/c.jpg"
  private static let quickLookMissingPath = "/tmp/missing.jpg"

  private func quickLookSelection(
    _ paths: [String],
    initialIndex: Int,
    fileExists: (String) -> Bool = { _ in true }
  ) -> (urls: [URL], initialIndex: Int) {
    HostBridgePlugin.resolveQuickLookSelection(
      filePaths: paths,
      initialIndex: initialIndex,
      fileExists: fileExists
    )
  }

  @Test func quickLookSelectionPreservesExactIndexWhenDuplicatePathsExist() {
    let paths = [Self.quickLookPathA, Self.quickLookPathB, Self.quickLookPathA]
    let first = quickLookSelection(paths, initialIndex: 0)
    #expect(first.urls.map(\.path) == paths)
    #expect(first.initialIndex == 0)

    let second = quickLookSelection(paths, initialIndex: 2)
    #expect(second.initialIndex == 2)

    let missingTarget = quickLookSelection(
      [Self.quickLookMissingPath, Self.quickLookPathB, Self.quickLookPathC],
      initialIndex: 0,
      fileExists: { $0 != Self.quickLookMissingPath }
    )
    #expect(missingTarget.urls.map(\.path) == [Self.quickLookPathB, Self.quickLookPathC])
    #expect(missingTarget.initialIndex == 0)
  }
}

/// The window's arrangement maths. These frames are what the Window menu, the
/// green button and a double-click on the title bar apply, so they are checked
/// without a window on screen.
@Suite struct WindowGeometryTests {
  private let display = NSRect(x: 0, y: 0, width: 1710, height: 1074)

  @Test func minimumSizeNeverExceedsWhatAHalfTileLeaves() {
    let minimum = WindowGeometry.minimumSize(visibleFrames: [display])
    #expect(minimum.width == 843)
    #expect(minimum.height == 525)
  }

  @Test func minimumSizeKeepsTheDesignFloorOnALargeDisplay() {
    let minimum = WindowGeometry.minimumSize(
      visibleFrames: [NSRect(x: 0, y: 0, width: 2560, height: 1440)]
    )
    #expect(minimum == WindowGeometry.designMinimum)
  }

  @Test func minimumSizeFollowsTheSmallestDisplay() {
    let minimum = WindowGeometry.minimumSize(
      visibleFrames: [NSRect(x: 0, y: 0, width: 2560, height: 1440), display]
    )
    #expect(minimum.width == 843)
  }

  @Test func minimumSizeFallsBackToTheDesignFloorWithoutScreens() {
    #expect(WindowGeometry.minimumSize(visibleFrames: []) == WindowGeometry.designMinimum)
  }

  @Test func fillTakesTheWholeVisibleFrame() {
    let frame = WindowGeometry.frame(for: .fill, in: display, minimum: NSSize(width: 843, height: 525))
    #expect(frame == display)
    #expect(WindowGeometry.isFilled(frame, in: display))
  }

  @Test func fillKeepsTheSystemMarginsAndStillCountsAsFilled() {
    let frame = WindowGeometry.frame(
      for: .fill, in: display, minimum: NSSize(width: 843, height: 525),
      fillGutter: WindowGeometry.tileGutter
    )
    #expect(frame == display.insetBy(dx: 8, dy: 8))
    #expect(WindowGeometry.isFilled(frame, in: display))
  }

  @Test func onlyASystemFrameIsLeftOutOfThePreviousSize() {
    let minimum = NSSize(width: 843, height: 525)
    for target in WindowArrangement.allCases {
      let frame = WindowGeometry.frame(for: target, in: display, minimum: minimum)
      #expect(WindowGeometry.isArranged(frame, in: display))
    }
    #expect(WindowGeometry.isArranged(display.insetBy(dx: 8, dy: 8), in: display))
    let quarter = NSRect(
      x: display.minX + 8, y: display.minY + 8,
      width: WindowGeometry.halfTileWidth(display), height: WindowGeometry.halfTileHeight(display)
    )
    #expect(WindowGeometry.isArranged(quarter, in: display))

    let own = WindowGeometry.defaultFrame(visible: display, minimum: minimum)
    #expect(!WindowGeometry.isArranged(own, in: display))
    // The size of a tile, but moved off its place by the user.
    #expect(!WindowGeometry.isArranged(quarter.offsetBy(dx: 60, dy: 40), in: display))
  }

  @MainActor
  @Test func aFilledWindowReturnsToItsOwnSizeEvenAfterARelaunch() throws {
    let visible = try #require(NSScreen.main).visibleFrame
    let defaults = UserDefaults.standard
    let keys = ["GlassDriveWindowFrame", "GlassDriveWindowFreeFrame"]
    let previous = keys.map { defaults.string(forKey: $0) }
    defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
    keys.forEach(defaults.removeObject(forKey:))
    func makeWindow(_ frame: NSRect) -> MainFlutterWindow {
      let window = MainFlutterWindow(
        contentRect: frame, styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true
      )
      window.isReleasedWhenClosed = false
      window.setFrame(frame, display: false)
      return window
    }
    let own = NSRect(x: visible.minX + 60, y: visible.minY + 50, width: 900, height: 600)

    let first = makeWindow(own)
    first.arrange(.fill, animate: false)
    #expect(WindowGeometry.isFilled(first.frame, in: visible))
    first.prepareForTermination()

    let relaunched = makeWindow(first.frame)
    relaunched.zoomWindow()
    #expect(MainFlutterWindow.framesMatch(relaunched.frame, own))
  }

  @MainActor
  @Test func aStaleFillNeverReplacesTheUsersOwnSize() throws {
    let visible = try #require(NSScreen.main).visibleFrame
    let defaults = UserDefaults.standard
    let key = "GlassDriveWindowFreeFrame"
    let previous = defaults.string(forKey: key)
    defer { defaults.set(previous, forKey: key) }
    defaults.removeObject(forKey: key)
    let own = NSRect(x: visible.minX + 60, y: visible.minY + 50, width: 900, height: 600)
    let window = MainFlutterWindow(
      contentRect: own, styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true
    )
    window.isReleasedWhenClosed = false
    window.setFrame(own, display: false)

    window.arrange(.fill, animate: false)
    // The Dock changed: the old fill no longer matches the screen.
    window.setFrame(visible.insetBy(dx: 30, dy: 30), display: false)
    window.arrange(.fill, animate: false)

    #expect(defaults.string(forKey: key) == NSStringFromRect(own))
  }

  @MainActor
  @Test func restoreIsIgnoredDuringAFullScreenTransition() throws {
    let visible = try #require(NSScreen.main).visibleFrame
    let defaults = UserDefaults.standard
    let keys = ["GlassDriveWindowFrame", "GlassDriveWindowFreeFrame"]
    let previous = keys.map { defaults.string(forKey: $0) }
    defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
    let start = NSRect(x: visible.minX + 60, y: visible.minY + 50, width: 900, height: 600)
    let window = MainFlutterWindow(
      contentRect: start, styleMask: [.titled, .resizable], backing: .buffered, defer: true
    )
    window.isReleasedWhenClosed = false
    window.setFrame(start, display: false)

    window.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
    defaults.set(NSStringFromRect(start.offsetBy(dx: 40, dy: 30)), forKey: keys[1])
    window.restoreWindowSize()

    #expect(window.frame == start)
  }

  @Test func tilesTakeHalfEachWithAGutter() {
    let minimum = NSSize(width: 843, height: 525)
    let left = WindowGeometry.frame(for: .tileLeft, in: display, minimum: minimum)
    let right = WindowGeometry.frame(for: .tileRight, in: display, minimum: minimum)

    #expect(left.width == 843)
    #expect(right.width == 843)
    #expect(left.minX == display.minX + WindowGeometry.tileGutter)
    #expect(right.maxX == display.maxX - WindowGeometry.tileGutter)
    #expect(left.height == display.height - 2 * WindowGeometry.tileGutter)
    #expect(left.minY == display.minY + WindowGeometry.tileGutter)
    // The two halves do not overlap and leave one gutter between them.
    #expect(right.minX - left.maxX >= WindowGeometry.tileGutter - 1)
  }

  @Test func aTileNeverGoesBelowTheWindowMinimum() {
    let narrow = NSRect(x: 0, y: 0, width: 1400, height: 900)
    let frame = WindowGeometry.frame(
      for: .tileLeft,
      in: narrow,
      minimum: NSSize(width: 960, height: 640)
    )
    #expect(frame.width == 960)
    #expect(frame.height == narrow.height - 2 * WindowGeometry.tileGutter)
    #expect(frame.maxX <= narrow.maxX)
  }

  @Test func anArrangedFrameIsNotReportedAsFilledUnlessItCoversTheScreen() {
    let tile = WindowGeometry.frame(for: .tileLeft, in: display, minimum: NSSize(width: 843, height: 525))
    #expect(!WindowGeometry.isFilled(tile, in: display))
  }

  @Test func theLegacyAutosaveRestoresTheUntiledFrame() {
    // What AppKit wrote for the window that could no longer be resized.
    let autosave = """
      8 8 960 648 0 0 1710 1074 {"tilingState":{"tilingPosition":3,\
      "normalizedSize":1,"untiledFrame":"{{344, 234}, {961, 649}}"}}
      """
    let frame = WindowGeometry.legacyFrame(fromAutosave: autosave)
    #expect(frame == NSRect(x: 344, y: 234, width: 961, height: 649))
  }

  @Test func theLegacyAutosaveWithoutATilingStateKeepsItsFrame() {
    let frame = WindowGeometry.legacyFrame(fromAutosave: "120 140 1280 800 0 0 1710 1074")
    #expect(frame == NSRect(x: 120, y: 140, width: 1280, height: 800))
  }

  @Test func aLegacyAutosaveThatCannotBeReadIsIgnored() {
    for text in ["", "   ", "not a frame", "0 0 0 0"] {
      #expect(WindowGeometry.legacyFrame(fromAutosave: text) == nil)
    }
  }

  @Test func aStoredFrameRoundTrips() {
    let frame = NSRect(x: 100, y: -20, width: 1200, height: 780)
    #expect(WindowGeometry.frame(fromStored: NSStringFromRect(frame)) == frame)
    #expect(WindowGeometry.frame(fromStored: "") == nil)
  }

  @Test func doubleClickFollowsAppleActionOnDoubleClick() {
    #expect(WindowGeometry.titlebarDoubleClickAction("Minimize") == .minimize)
    #expect(WindowGeometry.titlebarDoubleClickAction("None") == .none)
    #expect(WindowGeometry.titlebarDoubleClickAction("Maximize") == .maximize)
    // Unset or unrecognised is macOS's own default.
    #expect(WindowGeometry.titlebarDoubleClickAction(nil) == .maximize)
    #expect(WindowGeometry.titlebarDoubleClickAction("Collapse") == .maximize)
  }

  @MainActor
  @Test func defaultFrameDerivesItsSizeFromTheVisibleFrame() {
    // A 1710x1080 visible frame: 70% is 1197x756, so both floors apply.
    let laptop = NSRect(x: 0, y: 0, width: 1710, height: 1080)
    let laptopFrame = WindowGeometry.defaultFrame(visible: laptop, minimum: NSSize(width: 843, height: 525))
    #expect(laptopFrame.width == WindowGeometry.defaultWidthFloor)
    #expect(laptopFrame.height == WindowGeometry.defaultHeightFloor)
    #expect(laptopFrame.midX == laptop.midX)
    #expect(laptopFrame.midY == laptop.midY)

    // A 2560x1415 frame: 70% is 1792x990, above both floors.
    let large = NSRect(x: 0, y: 0, width: 2560, height: 1415)
    let largeFrame = WindowGeometry.defaultFrame(visible: large, minimum: NSSize(width: 843, height: 525))
    #expect(largeFrame.width == 1792)
    #expect(largeFrame.height == 990)

    // Never larger than the frame it is centred in, minus the margin.
    let small = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let smallFrame = WindowGeometry.defaultFrame(visible: small, minimum: NSSize(width: 843, height: 525))
    #expect(smallFrame.width <= small.width - WindowGeometry.defaultFrameMargin)
    #expect(smallFrame.height <= small.height - WindowGeometry.defaultFrameMargin)
    #expect(smallFrame.width >= 843)
    #expect(smallFrame.height >= 525)
  }

  @MainActor
  @Test func defaultFrameRespectsATinyScreen() {
    let tiny = NSRect(x: 0, y: 0, width: 900, height: 600)
    let frame = WindowGeometry.defaultFrame(visible: tiny, minimum: NSSize(width: 843, height: 525))
    #expect(frame.width == 860)
    #expect(frame.height == 560)
    #expect(frame.width <= tiny.width)
    #expect(frame.height <= tiny.height)
  }

  @MainActor
  @Test func aLegacyDefaultFrameIsNotTreatedAsAUserChoice() {
    #expect(MainFlutterWindow.isLegacyDefaultSize(NSSize(width: 1320, height: 840)))
    #expect(MainFlutterWindow.isLegacyDefaultSize(NSSize(width: 1321, height: 841)))
    #expect(!MainFlutterWindow.isLegacyDefaultSize(NSSize(width: 1400, height: 840)))
    #expect(!MainFlutterWindow.isLegacyDefaultSize(NSSize(width: 1320, height: 900)))
  }
}
