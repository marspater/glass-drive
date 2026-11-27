import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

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
  let bytesRead: Int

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
      "bytesRead": bytesRead,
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
  static let defaultMaxBytes: Int = 20 * 1024 * 1024
  static let badScoreThreshold: Double = 0.35
  static let unsupportedExtensions: Set<String> = ["mkv", "webm", "wmv"]

  static func scoreThumbnail(atPath path: String) -> ThumbnailScoreResult {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          FileManager.default.isReadableFile(atPath: trimmed),
          let cgImage = loadCGImage(atPath: trimmed, maxPixelSize: 256)
    else {
      return ThumbnailScoreResult(score: 0.0, isBad: true, phash: 0, reason: "unreadable")
    }
    return score(cgImage: cgImage)
  }

  static func score(cgImage: CGImage) -> ThumbnailScoreResult {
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
    var luminances = [Double](repeating: 0.0, count: count)
    let inv255 = 1.0 / 255.0

    for i in 0..<count {
      let lum = Double(pixels[i]) * inv255
      luminances[i] = lum
      sumLum += lum
      sumLumSq += lum * lum
    }

    let invCount = 1.0 / Double(count)
    let meanLum = sumLum * invCount
    let variance = max(0.0, sumLumSq * invCount - meanLum * meanLum)
    let stdDev = sqrt(variance)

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

    let lapVariance: Double
    if lapCount > 0 {
      let invLap = 1.0 / Double(lapCount)
      let meanLap = sumLap * invLap
      lapVariance = max(0.0, sumLapSq * invLap - meanLap * meanLap)
    } else {
      lapVariance = 0.0
    }

    let darknessScore = clamp(meanLum / 0.16, 0.0, 1.0)
    let flatnessScore = clamp(stdDev / 0.12, 0.0, 1.0)
    let sharpnessScore = clamp(lapVariance / 0.0035, 0.0, 1.0)

    let weighted = 0.25 * darknessScore + 0.35 * flatnessScore + 0.40 * sharpnessScore
    let bottleneck = min(darknessScore, min(flatnessScore, sharpnessScore))
    var score = clamp(0.45 * weighted + 0.55 * bottleneck, 0.0, 1.0)

    if meanLum < 0.05 || stdDev < 0.02 {
      score = min(score, 0.20)
    }

    let isBad = score < badScoreThreshold
    let reason: String
    if !isBad {
      reason = "ok"
    } else if meanLum < 0.08 || (darknessScore <= flatnessScore && darknessScore <= sharpnessScore) {
      reason = "dark"
    } else if stdDev < 0.04 || flatnessScore <= sharpnessScore {
      reason = "flat"
    } else {
      reason = "blurry"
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
    maxBytes: Int,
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
        timestampMs: 0,
        bytesRead: 0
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
        timestampMs: 0,
        bytesRead: 0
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
        timestampMs: 0,
        bytesRead: 0
      )
    }

    let effectivePositions = (positions.isEmpty ? defaultSamplePositions : positions)
      .map { clamp($0, 0.0, 1.0) }
    let byteLimit = maxBytes > 0 ? maxBytes : defaultMaxBytes

    let cappedResult = sampleFramesWithAsset(
      videoURL: videoURL,
      positions: effectivePositions,
      maxBytes: byteLimit,
      destPath: trimmedDest,
      useByteCappedLoader: true
    )
    if cappedResult.success {
      return cappedResult
    }

    // If the file itself is smaller than maxBytes and custom resource loading failed
    // for a container type AVURLAsset only opens natively, retry directly while still
    // guaranteeing <= maxBytes total I/O.
    if let fileSize = fileSizeBytes(at: videoURL), fileSize > 0, fileSize <= byteLimit {
      let directResult = sampleFramesWithAsset(
        videoURL: videoURL,
        positions: effectivePositions,
        maxBytes: byteLimit,
        destPath: trimmedDest,
        useByteCappedLoader: false
      )
      if directResult.success {
        return directResult
      }
    }

    return VideoFrameSampleResult(
      success: false,
      unsupported: true,
      bestScore: 0.0,
      phash: 0,
      timestampMs: 0,
      bytesRead: cappedResult.bytesRead
    )
  }

  static func extractFrameAt(
    videoPath: String,
    timestampMs: Int,
    destPath: String,
    maxBytes: Int = defaultMaxBytes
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

    let byteLimit = maxBytes > 0 ? maxBytes : defaultMaxBytes
    let clampedMs = max(0, timestampMs)

    if let extracted = extractSingleFrame(
      videoURL: videoURL,
      timestampMs: clampedMs,
      maxBytes: byteLimit,
      destPath: trimmedDest,
      useByteCappedLoader: true
    ) {
      return extracted
    }

    if let fileSize = fileSizeBytes(at: videoURL), fileSize > 0, fileSize <= byteLimit,
       let direct = extractSingleFrame(
         videoURL: videoURL,
         timestampMs: clampedMs,
         maxBytes: byteLimit,
         destPath: trimmedDest,
         useByteCappedLoader: false
       ) {
      return direct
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

  private static func sampleFramesWithAsset(
    videoURL: URL,
    positions: [Double],
    maxBytes: Int,
    destPath: String,
    useByteCappedLoader: Bool
  ) -> VideoFrameSampleResult {
    let loaderHolder: ByteCappedAssetResourceLoader?
    let asset: AVURLAsset
    let loaderQueue = DispatchQueue(label: "com.marspater.driveGlass.assetLoader")

    if useByteCappedLoader,
       let loader = ByteCappedAssetResourceLoader(fileURL: videoURL, maxBytes: maxBytes),
       let customURL = loader.customSchemeURL {
      loaderHolder = loader
      asset = AVURLAsset(
        url: customURL,
        options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]
      )
      asset.resourceLoader.setDelegate(loader, queue: loaderQueue)
    } else {
      loaderHolder = nil
      asset = AVURLAsset(
        url: videoURL,
        options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]
      )
    }

    return withExtendedLifetime(loaderHolder) {
      let videoTracks = asset.tracks(withMediaType: .video)
      guard !videoTracks.isEmpty else {
        return VideoFrameSampleResult(
          success: false,
          unsupported: true,
          bestScore: 0.0,
          phash: 0,
          timestampMs: 0,
          bytesRead: loaderHolder?.bytesRead ?? 0
        )
      }

      let durationSeconds = asset.duration.seconds
      guard durationSeconds.isFinite, durationSeconds > 0.0 else {
        return VideoFrameSampleResult(
          success: false,
          unsupported: true,
          bestScore: 0.0,
          phash: 0,
          timestampMs: 0,
          bytesRead: loaderHolder?.bytesRead ?? 0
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

      for pos in positions {
        if let loader = loaderHolder, loader.bytesRead >= maxBytes {
          break
        }
        let targetSec = clamp(durationSeconds * pos, 0.0, max(0.0, durationSeconds - 0.01))
        let requestedTime = CMTime(seconds: targetSec, preferredTimescale: 600)
        var actualTime = CMTime.zero
        guard let cgImage = try? generator.copyCGImage(at: requestedTime, actualTime: &actualTime) else {
          continue
        }
        let scored = score(cgImage: cgImage)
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
          timestampMs: 0,
          bytesRead: loaderHolder?.bytesRead ?? 0
        )
      }

      let measuredBytes = loaderHolder?.bytesRead ?? (fileSizeBytes(at: videoURL) ?? 0)
      return VideoFrameSampleResult(
        success: true,
        unsupported: false,
        bestScore: winner.score.score,
        phash: winner.score.phash,
        timestampMs: winner.timestampMs,
        bytesRead: min(measuredBytes, maxBytes)
      )
    }
  }

  private static func extractSingleFrame(
    videoURL: URL,
    timestampMs: Int,
    maxBytes: Int,
    destPath: String,
    useByteCappedLoader: Bool
  ) -> ExtractFrameResult? {
    let loaderHolder: ByteCappedAssetResourceLoader?
    let asset: AVURLAsset
    let loaderQueue = DispatchQueue(label: "com.marspater.driveGlass.extractLoader")

    if useByteCappedLoader,
       let loader = ByteCappedAssetResourceLoader(fileURL: videoURL, maxBytes: maxBytes),
       let customURL = loader.customSchemeURL {
      loaderHolder = loader
      asset = AVURLAsset(
        url: customURL,
        options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]
      )
      asset.resourceLoader.setDelegate(loader, queue: loaderQueue)
    } else {
      loaderHolder = nil
      asset = AVURLAsset(
        url: videoURL,
        options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]
      )
    }

    return withExtendedLifetime(loaderHolder) {
      guard !asset.tracks(withMediaType: .video).isEmpty else {
        return nil
      }
      let durationSeconds = asset.duration.seconds
      guard durationSeconds.isFinite, durationSeconds > 0.0 else {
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
      guard let cgImage = try? generator.copyCGImage(at: requestedTime, actualTime: &actualTime),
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

  private static func fileSizeBytes(at url: URL) -> Int? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          let sizeNumber = attrs[.size] as? NSNumber
    else {
      return nil
    }
    return sizeNumber.intValue
  }

  private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
    return min(high, max(low, value))
  }
}

/// Byte-capped local file loader for `AVURLAsset` so frame extraction never reads
/// beyond `maxBytes` (important for remote FUSE/rclone mounts).
final class ByteCappedAssetResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
  static let customScheme = "glassdrive-capped"

  private let fileURL: URL
  private let fileSize: Int64
  private let contentType: String
  private let maxBytes: Int
  private let stateLock = NSLock()
  private var _bytesRead: Int = 0
  private let fileHandle: FileHandle?

  var bytesRead: Int {
    stateLock.lock()
    defer { stateLock.unlock() }
    return _bytesRead
  }

  var customSchemeURL: URL? {
    var components = URLComponents()
    components.scheme = Self.customScheme
    components.host = "local"
    let ext = fileURL.pathExtension
    components.path = ext.isEmpty ? "/media" : "/media.\(ext)"
    return components.url
  }

  init?(fileURL: URL, maxBytes: Int) {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
          let sizeNumber = attrs[.size] as? NSNumber,
          sizeNumber.int64Value > 0,
          let handle = try? FileHandle(forReadingFrom: fileURL)
    else {
      return nil
    }
    self.fileURL = fileURL
    self.fileSize = sizeNumber.int64Value
    self.maxBytes = max(1, maxBytes)
    self.fileHandle = handle
    let ext = fileURL.pathExtension.lowercased()
    self.contentType = UTType(filenameExtension: ext)?.identifier ?? UTType.mpeg4Movie.identifier
    super.init()
  }

  deinit {
    try? fileHandle?.close()
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
  ) -> Bool {
    if let infoRequest = loadingRequest.contentInformationRequest {
      infoRequest.contentType = contentType
      infoRequest.contentLength = fileSize
      infoRequest.isByteRangeAccessSupported = true
    }

    guard let dataRequest = loadingRequest.dataRequest else {
      loadingRequest.finishLoading()
      return true
    }

    guard let handle = fileHandle else {
      loadingRequest.finishLoading(
        with: NSError(domain: NSOSStatusErrorDomain, code: Int(paramErr), userInfo: nil)
      )
      return true
    }

    let startOffset = dataRequest.currentOffset
    if startOffset >= fileSize {
      loadingRequest.finishLoading()
      return true
    }

    let totalRequested: Int64
    if dataRequest.requestsAllDataToEndOfResource {
      totalRequested = fileSize - startOffset
    } else {
      totalRequested = min(Int64(dataRequest.requestedLength), fileSize - startOffset)
    }

    var cursor = startOffset
    var remainingToServe = totalRequested
    let chunkSize = 256 * 1024

    while remainingToServe > 0 {
      if loadingRequest.isCancelled {
        return true
      }

      let budgetLeft = remainingBudget()
      if budgetLeft <= 0 {
        loadingRequest.finishLoading(
          with: NSError(
            domain: "com.marspater.driveGlass.ThumbnailQuality",
            code: -42,
            userInfo: [NSLocalizedDescriptionKey: "Exceeded maxBytes read budget"]
          )
        )
        return true
      }

      let toRead = Int(min(Int64(chunkSize), min(remainingToServe, Int64(budgetLeft))))
      do {
        try handle.seek(toOffset: UInt64(cursor))
        guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
          break
        }
        recordRead(chunk.count)
        dataRequest.respond(with: chunk)
        cursor += Int64(chunk.count)
        remainingToServe -= Int64(chunk.count)
      } catch {
        loadingRequest.finishLoading(with: error)
        return true
      }
    }

    loadingRequest.finishLoading()
    return true
  }

  private func remainingBudget() -> Int {
    stateLock.lock()
    defer { stateLock.unlock() }
    return maxBytes - _bytesRead
  }

  private func recordRead(_ count: Int) {
    stateLock.lock()
    _bytesRead += count
    stateLock.unlock()
  }
}
