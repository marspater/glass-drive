import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import Vision

struct ThumbnailScoreResult {
  let score: Double
  let isBad: Bool
  let phash: Int
  let reason: String

  func toDictionary() -> [String: Any] {
    return [
      "score": score,
      "isBad": isBad,
      "phash": phash,
      "reason": reason,
    ]
  }
}

struct VideoFrameSampleResult {
  let success: Bool
  let unsupported: Bool
  let bestScore: Double
  let phash: Int
  let timestampMs: Int

  func toDictionary() -> [String: Any] {
    if !success {
      return [
        "success": false,
        "unsupported": unsupported,
      ]
    }
    return [
      "success": true,
      "bestScore": bestScore,
      "phash": phash,
      "timestampMs": timestampMs,
    ]
  }
}

struct ExtractFrameResult {
  let success: Bool
  let unsupported: Bool
  let score: Double
  let isBad: Bool
  let phash: Int
  let timestampMs: Int

  func toDictionary() -> [String: Any] {
    if !success {
      return [
        "success": false,
        "unsupported": unsupported,
      ]
    }
    return [
      "success": true,
      "score": score,
      "isBad": isBad,
      "phash": phash,
      "timestampMs": timestampMs,
    ]
  }
}

enum ThumbnailQuality {
  static let defaultSamplePositions: [Double] = [0.1, 0.25, 0.5, 0.75, 0.9]
  static let badScoreThreshold: Double = 0.45
  /// A sampled frame at or above this ends the search for a better one.
  static let goodEnoughScore: Double = 0.65
  static let unsupportedExtensions: Set<String> = ["mkv", "webm", "wmv"]

  static func scoreThumbnail(atPath path: String) -> ThumbnailScoreResult {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          FileManager.default.isReadableFile(atPath: trimmed),
          let cgImage = loadCGImage(atPath: trimmed, maxPixelSize: 256)
    else {
      return ThumbnailScoreResult(score: 0.0, isBad: true, phash: 0, reason: "unreadable")
    }
    // Text is unreadable at the 256 px analysis size, so read it from a larger copy.
    return score(cgImage: cgImage, textImage: loadCGImage(atPath: trimmed, maxPixelSize: 640))
  }

  private static let textModelLock = NSLock()
  nonisolated(unsafe) private static var textModelReady = false
  private static let textModelQueue = DispatchQueue(label: "com.driveglass.text_model", qos: .userInitiated)

  /// macOS compiles the text model the first time an app reads text, and again
  /// once its cache is gone (an OS update): that took 50 to 105 s. Runs once,
  /// on a picture with text in it, as finding none skips half of the model.
  private static let textModelLoad: Void = {
    if let sample = textSample() {
      _ = isIntroCard(cgImage: sample)
    }
    textModelLock.lock()
    textModelReady = true
    textModelLock.unlock()
  }()

  static var isTextModelReady: Bool {
    textModelLock.lock()
    defer { textModelLock.unlock() }
    return textModelReady
  }

  /// Loads the text model off the caller's thread, then calls [then].
  static func loadTextModel(then: @escaping @Sendable () -> Void = {}) {
    textModelQueue.async {
      _ = textModelLoad
      then()
    }
  }

  private static func textSample() -> CGImage? {
    guard let context = CGContext(
      data: nil,
      width: 640,
      height: 360,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else { return nil }
    let attributes = [
      kCTFontAttributeName: CTFontCreateWithName("Helvetica-Bold" as CFString, 48, nil),
      kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1),
    ] as CFDictionary
    guard let text = CFAttributedStringCreate(nil, "Glass Drive" as CFString, attributes) else { return nil }
    context.textPosition = CGPoint(x: 180, y: 160)
    CTLineDraw(CTLineCreateWithAttributedString(text), context)
    return context.makeImage()
  }

  /// A studio intro can be sharp and well lit, so pixels alone pass it. This
  /// reads the frame's text and reports a title card: a centred web address
  /// or legal notice, a large centred logotype, or a frame that is mostly text.
  /// Corner watermarks are off-centre and small, so they do not count.
  static func isIntroCard(cgImage: CGImage) -> Bool {
    let request = VNRecognizeTextRequest()
    if #available(macOS 27.0, *) {
      // On macOS 27.3+, Vision's .accurate text recognizer stalls in
      // VNCRImageReaderDetector and fails; .fast completes in <1s.
      request.recognitionLevel = .fast
    } else {
      request.recognitionLevel = .accurate
    }
    request.usesLanguageCorrection = false
    do {
      try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
    } catch {
      NSLog("Glass Drive: isIntroCard Vision request failed: %@", error.localizedDescription)
      return false
    }

    let marker = #"(https?://|www\.|\.(com|org|net|to|tv|xxx|co|io)\b|copyright|all rights reserved|©|presents\b|unauthori[sz]ed|2257)"#
    var textArea = 0.0
    for observation in request.results ?? [] {
      guard let text = observation.topCandidates(1).first, text.confidence > 0.3 else { continue }
      let box = observation.boundingBox
      textArea += Double(box.width * box.height)
      guard box.midX >= 0.3, box.midX <= 0.7 else { continue }
      if box.height >= 0.18, box.width >= 0.08 { return true }
      if box.width >= 0.15,
         text.string.range(of: marker, options: [.regularExpression, .caseInsensitive]) != nil {
        return true
      }
    }
    return textArea >= 0.12
  }

  /// [textImage] is the copy searched for intro-card text; defaults to [cgImage].
  static func score(cgImage: CGImage, textImage: CGImage? = nil) -> ThumbnailScoreResult {
    let phash = computeDHash(cgImage: cgImage)

    guard let buffer = renderGrayscaleAnalysisBuffer(cgImage: cgImage) else {
      return ThumbnailScoreResult(score: 0.0, isBad: true, phash: phash, reason: "unreadable")
    }

    let width = buffer.width
    let height = buffer.height
    let pixels = buffer.pixels
    let count = pixels.count
    guard count > 0, width >= 3, height >= 3 else {
      return ThumbnailScoreResult(score: 0.0, isBad: true, phash: phash, reason: "unreadable")
    }

    var sumLum = 0.0
    var sumLumSq = 0.0
    var crushed = 0
    var blown = 0
    var histogram = [Int](repeating: 0, count: 32)
    var luminances = [Double](repeating: 0.0, count: count)
    let inv255 = 1.0 / 255.0

    for i in 0..<count {
      let lum = Double(pixels[i]) * inv255
      luminances[i] = lum
      sumLum += lum
      sumLumSq += lum * lum
      if lum < 0.06 { crushed += 1 }
      if lum > 0.94 { blown += 1 }
      histogram[min(31, Int(pixels[i]) / 8)] += 1
    }

    let invCount = 1.0 / Double(count)
    let meanLum = sumLum * invCount
    let stdDev = sqrt(max(0.0, sumLumSq * invCount - meanLum * meanLum))
    let clipped = Double(max(crushed, blown)) * invCount

    // Bits of tonal information: near 0 for a blank frame, ~4.4 for a photo.
    var entropy = 0.0
    for bin in histogram where bin > 0 {
      let p = Double(bin) * invCount
      entropy -= p * log2(p)
    }

    var sumLap = 0.0
    var sumLapSq = 0.0
    var lapCount = 0
    for y in 1..<(height - 1) {
      let rowOffset = y * width
      for x in 1..<(width - 1) {
        let idx = rowOffset + x
        let lap = 4.0 * luminances[idx]
          - luminances[idx - 1]
          - luminances[idx + 1]
          - luminances[idx - width]
          - luminances[idx + width]
        sumLap += lap
        sumLapSq += lap * lap
        lapCount += 1
      }
    }
    let meanLap = sumLap / Double(max(1, lapCount))
    let lapVariance = max(0.0, sumLapSq / Double(max(1, lapCount)) - meanLap * meanLap)

    // Share of a 6x6 grid that holds any content: low for a title card, a logo
    // on black, or a letterboxed sliver.
    let grid = 6
    var activeCells = 0
    for gy in 0..<grid {
      for gx in 0..<grid {
        var sum = 0.0
        var sumSq = 0.0
        var n = 0
        for y in (gy * height / grid)..<((gy + 1) * height / grid) {
          for x in (gx * width / grid)..<((gx + 1) * width / grid) {
            let lum = luminances[y * width + x]
            sum += lum
            sumSq += lum * lum
            n += 1
          }
        }
        guard n > 0 else { continue }
        let mean = sum / Double(n)
        if sqrt(max(0.0, sumSq / Double(n) - mean * mean)) > 0.03 {
          activeCells += 1
        }
      }
    }
    let coverage = Double(activeCells) / Double(grid * grid)

    // Ramp ends are fitted to a real library of 4,666 thumbnails so the median
    // lands near 0.8 instead of nearly every image scoring a flat 1.0.
    let darkScore = ramp(meanLum, 0.03, 0.25)
    let brightScore = ramp(1.0 - meanLum, 0.05, 0.25)
    let exposureScore = darkScore * brightScore * (1.0 - ramp(clipped, 0.45, 0.90))
    let contrastScore = ramp(stdDev, 0.03, 0.26)
    let sharpnessScore = ramp(log(max(lapVariance, 1e-9)), log(0.0004), log(0.02))
    let coverageScore = ramp(coverage, 0.15, 0.85)
    let detailScore = ramp(entropy, 1.5, 4.5)

    let weighted = 0.20 * exposureScore + 0.20 * contrastScore + 0.30 * sharpnessScore
      + 0.15 * coverageScore + 0.15 * detailScore
    let bottleneck = min(
      exposureScore,
      min(contrastScore, min(sharpnessScore, min(coverageScore, detailScore)))
    )
    var score = clamp(0.5 * weighted + 0.5 * bottleneck, 0.0, 1.0)

    if meanLum < 0.05 || meanLum > 0.95 || stdDev < 0.02 {
      score = min(score, 0.20)
    }

    // Checked only for frames that would otherwise pass: text reading is the
    // slow step (~25 ms). Skipped until the text model has loaded, so a frame
    // the user is waiting for never waits for that.
    var introCard = false
    if score >= badScoreThreshold {
      if isTextModelReady {
        introCard = isIntroCard(cgImage: textImage ?? cgImage)
      } else {
        loadTextModel()
      }
    }
    if introCard {
      score = min(score, 0.25)
    }

    let isBad = score < badScoreThreshold
    let reason: String
    if !isBad {
      reason = "ok"
    } else if introCard {
      reason = "intro"
    } else if stdDev < 0.04 && meanLum >= 0.08 && meanLum <= 0.92 {
      reason = "flat"
    } else if bottleneck == exposureScore {
      reason = darkScore <= brightScore && crushed >= blown ? "dark" : "bright"
    } else if bottleneck == contrastScore {
      reason = "flat"
    } else if bottleneck == sharpnessScore {
      reason = "blurry"
    } else {
      reason = "empty"
    }

    return ThumbnailScoreResult(
      score: score,
      isBad: isBad,
      phash: phash,
      reason: reason
    )
  }

  /// Computes a 64-bit difference hash (dHash) from a 9x8 grayscale downsample
  /// using 8x8 area averaging per cell to prevent aliasing across resolutions.
  static func computeDHash(cgImage: CGImage) -> Int {
    let gridW = 9
    let gridH = 8
    let blockSize = 8
    let sampleW = gridW * blockSize
    let sampleH = gridH * blockSize
    var pixels = [UInt8](repeating: 0, count: sampleW * sampleH)
    guard let context = CGContext(
      data: &pixels,
      width: sampleW,
      height: sampleH,
      bitsPerComponent: 8,
      bytesPerRow: sampleW,
      space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else {
      return 0
    }
    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

    var grid = [Int](repeating: 0, count: gridW * gridH)
    for gy in 0..<gridH {
      for gx in 0..<gridW {
        var sum = 0
        let baseY = gy * blockSize
        let baseX = gx * blockSize
        for dy in 0..<blockSize {
          let rowStart = (baseY + dy) * sampleW + baseX
          for dx in 0..<blockSize {
            sum += Int(pixels[rowStart + dx])
          }
        }
        grid[gy * gridW + gx] = sum
      }
    }

    var hash: UInt64 = 0
    for y in 0..<8 {
      let rowOffset = y * gridW
      for x in 0..<8 {
        if grid[rowOffset + x] > grid[rowOffset + x + 1] {
          hash |= (UInt64(1) << (y * 8 + x))
        }
      }
    }
    return Int(Int64(bitPattern: hash))
  }

  static func hammingDistance(_ a: Int, _ b: Int) -> Int {
    let ua = UInt64(bitPattern: Int64(a))
    let ub = UInt64(bitPattern: Int64(b))
    return (ua ^ ub).nonzeroBitCount
  }

  static func sampleVideoFrames(
    videoPath: String,
    positions: [Double],
    destPath: String
  ) -> VideoFrameSampleResult {
    let trimmedVideo = videoPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedDest = destPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedVideo.isEmpty, !trimmedDest.isEmpty else {
      return VideoFrameSampleResult(
        success: false,
        unsupported: true,
        bestScore: 0.0,
        phash: 0,
        timestampMs: 0
      )
    }

    let videoURL = URL(fileURLWithPath: trimmedVideo)
    let ext = videoURL.pathExtension.lowercased()
    if unsupportedExtensions.contains(ext) {
      return VideoFrameSampleResult(
        success: false,
        unsupported: true,
        bestScore: 0.0,
        phash: 0,
        timestampMs: 0
      )
    }

    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: trimmedVideo, isDirectory: &isDirectory),
          !isDirectory.boolValue,
          FileManager.default.isReadableFile(atPath: trimmedVideo)
    else {
      return VideoFrameSampleResult(
        success: false,
        unsupported: true,
        bestScore: 0.0,
        phash: 0,
        timestampMs: 0
      )
    }

    let effectivePositions = (positions.isEmpty ? defaultSamplePositions : positions)
      .map { clamp($0, 0.0, 1.0) }

    let sampled = sampleFramesWithAsset(
      videoURL: videoURL,
      positions: effectivePositions,
      destPath: trimmedDest
    )
    if sampled.success {
      return sampled
    }

    return VideoFrameSampleResult(
      success: false,
      unsupported: true,
      bestScore: 0.0,
      phash: 0,
      timestampMs: 0
    )
  }

  static func extractFrameAt(
    videoPath: String,
    timestampMs: Int,
    destPath: String
  ) -> ExtractFrameResult {
    let trimmedVideo = videoPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedDest = destPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedVideo.isEmpty, !trimmedDest.isEmpty else {
      return ExtractFrameResult(
        success: false,
        unsupported: true,
        score: 0.0,
        isBad: true,
        phash: 0,
        timestampMs: 0
      )
    }

    let videoURL = URL(fileURLWithPath: trimmedVideo)
    let ext = videoURL.pathExtension.lowercased()
    if unsupportedExtensions.contains(ext) {
      return ExtractFrameResult(
        success: false,
        unsupported: true,
        score: 0.0,
        isBad: true,
        phash: 0,
        timestampMs: 0
      )
    }

    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: trimmedVideo, isDirectory: &isDirectory),
          !isDirectory.boolValue,
          FileManager.default.isReadableFile(atPath: trimmedVideo)
    else {
      return ExtractFrameResult(
        success: false,
        unsupported: true,
        score: 0.0,
        isBad: true,
        phash: 0,
        timestampMs: 0
      )
    }

    let clampedMs = max(0, timestampMs)

    if let extracted = extractSingleFrame(
      videoURL: videoURL,
      timestampMs: clampedMs,
      destPath: trimmedDest
    ) {
      return extracted
    }

    return ExtractFrameResult(
      success: false,
      unsupported: true,
      score: 0.0,
      isBad: true,
      phash: 0,
      timestampMs: 0
    )
  }

  // MARK: - Private Helpers

  private enum ReadSampleResult: Sendable {
    case sample(bytes: [UInt8], presentationTimeStamp: CMTime)
    case skipped
    case endOfStream
  }

  private final class ResultBox<Value>: @unchecked Sendable {
    // Written strictly before done.signal() and read strictly after done.wait().
    var value: Result<Value, Error>?
  }

  private final class SequentialBox<Value>: @unchecked Sendable {
    // Accessed sequentially by a single caller between done.signal()/done.wait().
    let value: Value
    init(_ value: Value) { self.value = value }
  }

  private final class DecodedImageBox: @unchecked Sendable {
    // Written by VTDecompressionSessionDecodeFrame before WaitForAsynchronousFrames returns.
    var image: CGImage?
  }

  /// Runs async AVFoundation work from the synchronous thumbnail lanes. Blocks
  /// the calling thread, so never call it on the main thread or inside a task.
  private static func wait<T: Sendable>(
    for work: @escaping @Sendable () async throws -> T
  ) throws -> T {
    let done = DispatchSemaphore(value: 0)
    let box = ResultBox<T>()
    Task.detached(priority: Task.currentPriority) {
      do {
        box.value = .success(try await work())
      } catch {
        box.value = .failure(error)
      }
      done.signal()
    }
    done.wait()
    return try box.value!.get()
  }

  /// Seconds of video in [asset]; nil when it has no video track or length.
  private static func videoDuration(of asset: AVAsset) -> Double? {
    let assetBox = SequentialBox(asset)
    do {
      let seconds = try wait {
        try await assetBox.value.loadTracks(withMediaType: .video).isEmpty
          ? 0.0
          : assetBox.value.load(.duration).seconds
      }
      return seconds.isFinite && seconds > 0.0 ? seconds : nil
    } catch {
      NSLog("Glass Drive: could not read video tracks: %@", error.localizedDescription)
      return nil
    }
  }

  private static func image(
    from generator: AVAssetImageGenerator,
    at time: CMTime
  ) throws -> (CGImage, CMTime) {
    let generatorBox = SequentialBox(generator)
    let frame = try wait { try await generatorBox.value.image(at: time) }
    return (frame.image, frame.actualTime)
  }

  private static func extractEncodedSample(from sample: CMSampleBuffer) -> ReadSampleResult {
    guard let block = CMSampleBufferGetDataBuffer(sample) else { return .skipped }
    let total = CMBlockBufferGetDataLength(block)
    guard total > 0 else { return .skipped }
    var bytes = [UInt8](repeating: 0, count: total)
    guard CMBlockBufferCopyDataBytes(
      block,
      atOffset: 0,
      dataLength: total,
      destination: &bytes
    ) == noErr else { return .skipped }
    return .sample(
      bytes: bytes,
      presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample)
    )
  }

  /// Starts [reader] on [output] and returns a function that reads the next
  /// encoded sample's bytes and PTS without escaping the underlying CMSampleBuffer.
  private static func startReading(
    _ reader: AVAssetReader,
    _ output: AVAssetReaderTrackOutput
  ) throws -> () throws -> ReadSampleResult {
    // The macOS 26 reader API first shipped with Swift 6.2 (Xcode 26).
    #if compiler(>=6.2)
      if #available(macOS 26.0, *) {
        let providerBox = SequentialBox(reader.outputProvider(for: output))
        try reader.start()
        return {
          try wait {
            guard let next = try await providerBox.value.next() else {
              return .endOfStream
            }
            return next.withUnsafeSampleBuffer { sample in
              extractEncodedSample(from: sample)
            }
          }
        }
      }
    #endif
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else {
      throw reader.error ?? CocoaError(.fileReadUnknown)
    }
    return {
      guard let sample = output.copyNextSampleBuffer() else {
        return .endOfStream
      }
      return extractEncodedSample(from: sample)
    }
  }

  private static func sampleFramesWithAsset(
    videoURL: URL,
    positions: [Double],
    destPath: String
  ) -> VideoFrameSampleResult {
    // A plain file URL, not a byte-capped loader: a cap spent in file order
    // ran out before the first seek, so no video over ~20 MB was ever fixed.
    let asset = AVURLAsset(url: videoURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])

    do {
      guard let durationSeconds = videoDuration(of: asset) else {
        return VideoFrameSampleResult(
          success: false,
          unsupported: true,
          bestScore: 0.0,
          phash: 0,
          timestampMs: 0
        )
      }

      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 1280, height: 720)
      let toleranceSec = min(1.0, max(0.05, durationSeconds * 0.05))
      let tolerance = CMTime(seconds: toleranceSec, preferredTimescale: 600)
      generator.requestedTimeToleranceBefore = tolerance
      generator.requestedTimeToleranceAfter = tolerance

      var bestFrame: (image: CGImage, score: ThumbnailScoreResult, timestampMs: Int)?

      // Each seek on a cloud mount pulls its read-ahead (tens of MB), so try
      // the middle of the video first and stop at the first clearly good frame.
      for pos in positions.sorted(by: { abs($0 - 0.5) < abs($1 - 0.5) }) {
        if let best = bestFrame, best.score.score >= goodEnoughScore {
          break
        }
        let targetSec = clamp(durationSeconds * pos, 0.0, max(0.0, durationSeconds - 0.01))
        let requestedTime = CMTime(seconds: targetSec, preferredTimescale: 600)
        var actualTime = CMTime.zero
        var cgImage: CGImage?
        do {
          (cgImage, actualTime) = try image(from: generator, at: requestedTime)
        } catch {
          NSLog("Glass Drive: sampleVideoFrames image failed at %.2fs: %@", targetSec, error.localizedDescription)
          cgImage = decodeKeyframe(asset: asset, at: requestedTime, actualTime: &actualTime)
        }
        guard let cgImage else {
          continue
        }
        // Vision and CoreGraphics autorelease per frame; drain between samples.
        let scored = autoreleasepool { score(cgImage: cgImage) }
        let resolvedSeconds = actualTime.isValid && actualTime.seconds.isFinite
          ? max(0.0, actualTime.seconds)
          : targetSec
        let timestampMs = Int((resolvedSeconds * 1000.0).rounded())

        if let currentBest = bestFrame {
          if scored.score > currentBest.score.score {
            bestFrame = (cgImage, scored, timestampMs)
          }
        } else {
          bestFrame = (cgImage, scored, timestampMs)
        }
      }

      guard let winner = bestFrame,
            writeJPEG(cgImage: winner.image, toPath: destPath)
      else {
        return VideoFrameSampleResult(
          success: false,
          unsupported: true,
          bestScore: 0.0,
          phash: 0,
          timestampMs: 0
        )
      }

      return VideoFrameSampleResult(
        success: true,
        unsupported: false,
        bestScore: winner.score.score,
        phash: winner.score.phash,
        timestampMs: winner.timestampMs
      )
    }
  }

  private static func extractSingleFrame(
    videoURL: URL,
    timestampMs: Int,
    destPath: String
  ) -> ExtractFrameResult? {
    // No byte cap: the capped loader serves reads in file order, so its budget
    // is spent before a seek and every frame past the first ~20 MB failed.
    // A file URL lets AVFoundation range-read only the index and one GOP.
    let asset = AVURLAsset(url: videoURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])

    do {
      guard let durationSeconds = videoDuration(of: asset) else {
        return nil
      }

      let requestedSec = clamp(Double(timestampMs) / 1000.0, 0.0, max(0.0, durationSeconds - 0.005))
      let requestedTime = CMTime(seconds: requestedSec, preferredTimescale: 600)

      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 1280, height: 720)
      let tolerance = CMTime(seconds: 0.05, preferredTimescale: 600)
      generator.requestedTimeToleranceBefore = tolerance
      generator.requestedTimeToleranceAfter = tolerance

      var actualTime = CMTime.zero
      var cgImage: CGImage?
      do {
        (cgImage, actualTime) = try image(from: generator, at: requestedTime)
      } catch {
        NSLog("Glass Drive: extractSingleFrame image failed at %dms: %@", timestampMs, error.localizedDescription)
        cgImage = decodeKeyframe(asset: asset, at: requestedTime, actualTime: &actualTime)
      }
      guard let cgImage,
            writeJPEG(cgImage: cgImage, toPath: destPath)
      else {
        return nil
      }

      let scored = score(cgImage: cgImage)
      let resolvedSec = actualTime.isValid && actualTime.seconds.isFinite
        ? max(0.0, actualTime.seconds)
        : requestedSec
      return ExtractFrameResult(
        success: true,
        unsupported: false,
        score: scored.score,
        isBad: scored.isBad,
        phash: scored.phash,
        timestampMs: Int((resolvedSec * 1000.0).rounded())
      )
    }
  }

  /// Decodes one H.264 keyframe at or after [time] using the parameter sets
  /// carried inside the stream, for files whose header describes only the
  /// first frames (spliced recordings), which AVAssetImageGenerator rejects.
  // shortcut: ignores track rotation and output size, and is H.264 only;
  // extend if rotated or HEVC recordings of this kind show up.
  static func decodeKeyframe(
    asset: AVAsset,
    at time: CMTime,
    actualTime: inout CMTime
  ) -> CGImage? {
    let reader: AVAssetReader
    let formats: [CMFormatDescription]
    let nextSample: () throws -> ReadSampleResult
    do {
      let assetBox = SequentialBox(asset)
      let loaded = try wait { () -> (SequentialBox<AVAssetTrack>, [CMFormatDescription])? in
        guard let track = try await assetBox.value.loadTracks(withMediaType: .video).first else {
          return nil
        }
        return (SequentialBox(track), try await track.load(.formatDescriptions))
      }
      guard let loaded else { return nil }
      formats = loaded.1
      reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(track: loaded.0.value, outputSettings: nil)
      guard reader.canAdd(output) else { return nil }
      reader.timeRange = CMTimeRange(start: time, duration: CMTime(seconds: 30, preferredTimescale: 600))
      nextSample = try startReading(reader, output)
    } catch {
      NSLog("Glass Drive: decodeKeyframe could not start reading: %@", error.localizedDescription)
      return nil
    }
    defer { reader.cancelReading() }

    var lengthSize: Int32 = 4
    var sps: [UInt8]?
    var pps: [UInt8]?
    if let d = formats.first {
      guard CMFormatDescriptionGetMediaSubType(d) == kCMVideoCodecType_H264 else { return nil }
      var paramCount = 0
      CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        d,
        parameterSetIndex: 0,
        parameterSetPointerOut: nil,
        parameterSetSizeOut: nil,
        parameterSetCountOut: &paramCount,
        nalUnitHeaderLengthOut: &lengthSize
      )
      for idx in 0..<paramCount {
        var ptr: UnsafePointer<UInt8>?
        var size = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          d,
          parameterSetIndex: idx,
          parameterSetPointerOut: &ptr,
          parameterSetSizeOut: &size,
          parameterSetCountOut: nil,
          nalUnitHeaderLengthOut: nil
        ) == noErr, let ptr, size > 0 else { continue }
        switch ptr.pointee & 0x1F {
        case 7: sps = Array(UnsafeBufferPointer(start: ptr, count: size))
        case 8: pps = Array(UnsafeBufferPointer(start: ptr, count: size))
        default: break
        }
      }
    }
    let n = Int(lengthSize)
    guard n >= 1 && n <= 4 else { return nil }

    func readSample() -> ReadSampleResult {
      do {
        return try nextSample()
      } catch {
        NSLog("Glass Drive: decodeKeyframe read failed: %@", error.localizedDescription)
        return .endOfStream
      }
    }
    var scanned = 0
    while scanned < 900 {
      let readResult = readSample()
      let bytes: [UInt8]
      let presentationTimeStamp: CMTime
      switch readResult {
      case .endOfStream:
        return nil
      case .skipped:
        scanned += 1
        continue
      case .sample(let sampleBytes, let pts):
        scanned += 1
        bytes = sampleBytes
        presentationTimeStamp = pts
      }
      let total = bytes.count
      guard total > n else { continue }
      let hasIDR = scanNALUnits(bytes, lengthSize: n, sps: &sps, pps: &pps)
      guard hasIDR, let currentSps = sps, let currentPps = pps else { continue }

      var block: CMBlockBuffer?
      guard CMBlockBufferCreateWithMemoryBlock(
        allocator: nil,
        memoryBlock: nil,
        blockLength: total,
        blockAllocator: nil,
        customBlockSource: nil,
        offsetToData: 0,
        dataLength: total,
        flags: 0,
        blockBufferOut: &block
      ) == noErr, let block else { continue }
      let copied = bytes.withUnsafeBytes { raw -> OSStatus in
        guard let baseAddress = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
        return CMBlockBufferReplaceDataBytes(
          with: baseAddress,
          blockBuffer: block,
          offsetIntoDestination: 0,
          dataLength: total
        )
      }
      guard copied == noErr else { continue }

      var format: CMFormatDescription?
      let made = currentSps.withUnsafeBufferPointer { s in currentPps.withUnsafeBufferPointer { p in
        CMVideoFormatDescriptionCreateFromH264ParameterSets(
          allocator: nil,
          parameterSetCount: 2,
          parameterSetPointers: [s.baseAddress!, p.baseAddress!],
          parameterSetSizes: [currentSps.count, currentPps.count],
          nalUnitHeaderLength: lengthSize,
          formatDescriptionOut: &format
        )
      } }
      guard made == noErr, let format else { continue }

      var frame: CMSampleBuffer?
      var size = total
      guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &frame) == noErr, let frame else { continue }

      var session: VTDecompressionSession?
      guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil, imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session) == noErr, let session else { continue }
      defer { VTDecompressionSessionInvalidate(session) }
      let decoded = DecodedImageBox()
      VTDecompressionSessionDecodeFrame(session, sampleBuffer: frame, flags: [], infoFlagsOut: nil) { status, _, buffer, _, _ in
        if status == noErr, let buffer {
          VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &decoded.image)
        }
      }
      // The decoder may deliver the frame asynchronously; wait before reading [decoded.image].
      VTDecompressionSessionWaitForAsynchronousFrames(session)
      if let image = decoded.image {
        actualTime = presentationTimeStamp
        return image
      }
    }
    return nil
  }

  /// Walks one length-prefixed H.264 sample: replaces [sps] and [pps] with
  /// any parameter sets it carries and leaves them alone otherwise, so sets
  /// seen in an earlier sample still decode a later keyframe. True when the
  /// sample holds an IDR slice.
  static func scanNALUnits(
    _ bytes: [UInt8],
    lengthSize n: Int,
    sps: inout [UInt8]?,
    pps: inout [UInt8]?
  ) -> Bool {
    let total = bytes.count
    var hasIDR = false
    var i = 0
    while i + n <= total {
      var len = 0
      for k in 0..<n { len = (len << 8) | Int(bytes[i + k]) }
      i += n
      guard len > 0, i + len <= total else { break }
      switch bytes[i] & 0x1F {
      case 7: sps = Array(bytes[i..<(i + len)])
      case 8: pps = Array(bytes[i..<(i + len)])
      case 5: hasIDR = true
      default: break
      }
      i += len
    }
    return hasIDR
  }

  /// Transcodes an image (e.g. PNG or HEIC) to a normalized JPEG file using ImageIO,
  /// applying EXIF orientation transforms so custom thumbnails never store raw PNG/HEIC
  /// bytes under a `.jpg` extension.
  static func transcodeToJPEG(
    fromPath sourcePath: String,
    toPath destPath: String,
    maxPixelSize: Int = 2560
  ) -> Bool {
    let trimmedSource = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedDest = destPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedSource.isEmpty,
          !trimmedDest.isEmpty,
          FileManager.default.isReadableFile(atPath: trimmedSource),
          let cgImage = loadCGImage(atPath: trimmedSource, maxPixelSize: maxPixelSize)
    else {
      return false
    }
    return writeJPEG(cgImage: cgImage, toPath: trimmedDest)
  }

  private static func loadCGImage(atPath path: String, maxPixelSize: Int) -> CGImage? {
    let url = URL(fileURLWithPath: path)
    let sourceOptions: [CFString: Any] = [
      kCGImageSourceShouldCache: false,
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
      return nil
    }
    let thumbOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
      return thumb
    }
    return CGImageSourceCreateImageAtIndex(source, 0, sourceOptions as CFDictionary)
  }

  private static func renderGrayscaleAnalysisBuffer(
    cgImage: CGImage
  ) -> (width: Int, height: Int, pixels: [UInt8])? {
    let srcW = max(1, cgImage.width)
    let srcH = max(1, cgImage.height)
    let maxDim = 160
    let scale: Double
    if max(srcW, srcH) > maxDim {
      scale = Double(maxDim) / Double(max(srcW, srcH))
    } else if min(srcW, srcH) < 16 {
      scale = 16.0 / Double(min(srcW, srcH))
    } else {
      scale = 1.0
    }
    let width = max(16, min(maxDim, Int((Double(srcW) * scale).rounded())))
    let height = max(16, min(maxDim, Int((Double(srcH) * scale).rounded())))

    var pixels = [UInt8](repeating: 0, count: width * height)
    guard let context = CGContext(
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
    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return (width, height, pixels)
  }

  private static func writeJPEG(cgImage: CGImage, toPath destPath: String) -> Bool {
    let destURL = URL(fileURLWithPath: destPath)
    let parentDir = destURL.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
    } catch {
      return false
    }

    guard let destination = CGImageDestinationCreateWithURL(
      destURL as CFURL,
      UTType.jpeg.identifier as CFString,
      1,
      nil
    ) else {
      return false
    }
    let properties: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: 0.85,
    ]
    CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
    return CGImageDestinationFinalize(destination)
  }

  /// 0 at [low], 1 at [high], linear between.
  private static func ramp(_ value: Double, _ low: Double, _ high: Double) -> Double {
    clamp((value - low) / (high - low), 0.0, 1.0)
  }

  private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
    return min(high, max(low, value))
  }
}
