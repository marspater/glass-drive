// Decode cost of one AVFoundation frame from a LOCAL synthetic H.264/HEVC file (no user content, no network).
// usage: framebench <w> <h> <codec avc1|hvc1> <out.mov>
import Foundation
import AVFoundation
import CoreVideo

let a = CommandLine.arguments
let w = Int(a[1])!, h = Int(a[2])!, codec: AVVideoCodecType = a[3] == "hvc1" ? .hevc : .h264
let url = URL(fileURLWithPath: a[4]); try? FileManager.default.removeItem(at: url)
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

let fps: Int32 = 30, secs = 60
let writer = try! AVAssetWriter(outputURL: url, fileType: .mov)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
  AVVideoCodecKey: codec, AVVideoWidthKey: w, AVVideoHeightKey: h,
  AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 60]])
let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
  kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w,
  kCVPixelBufferHeightKey as String: h])
writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
var seed: UInt32 = 1
for f in 0..<(Int(fps) * secs) {
  while !input.isReadyForMoreMediaData { usleep(1000) }
  var pb: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
  CVPixelBufferLockBaseAddress(pb!, [])
  let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self)
  let bpr = CVPixelBufferGetBytesPerRow(pb!)
  for y in 0..<h { for x in 0..<w {
    seed = seed &* 1664525 &+ 1013904223
    let o = y * bpr + x * 4; let g = UInt8(truncatingIfNeeded: (x + y + f * 4) / 4)
    base[o] = g; base[o+1] = g &+ UInt8(truncatingIfNeeded: seed >> 28); base[o+2] = UInt8(truncatingIfNeeded: x / 8 + f); base[o+3] = 255 } }
  CVPixelBufferUnlockBaseAddress(pb!, [])
  ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps))
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0); writer.finishWriting { done.signal() }; done.wait()
let size = (try! FileManager.default.attributesOfItem(atPath: url.path)[.size] as! NSNumber).intValue

let asset = AVURLAsset(url: url)
let gen = AVAssetImageGenerator(asset: asset)
gen.maximumSize = CGSize(width: 320, height: 320)
gen.requestedTimeToleranceBefore = .positiveInfinity; gen.requestedTimeToleranceAfter = .positiveInfinity
let sem = DispatchSemaphore(value: 0)
Task {
  _ = try await gen.image(at: .zero)  // warm decoder session
  var ms: [Double] = []
  for rep in 0..<3 { for k in 0..<8 {
    let t = now(); _ = try await gen.image(at: CMTime(seconds: Double(secs) * (Double(k) + 0.5 + Double(rep) * 0.1) / 8.5, preferredTimescale: 600)); ms.append(now() - t) } }
  let s = ms.sorted()
  print(String(format: "%@ %dx%d file=%.1fMB frames=%d ms p50=%.1f p90=%.1f max=%.1f", a[3], w, h, Double(size)/1e6, s.count, s[s.count/2], s[Int(Double(s.count)*0.9)], s.last!))
  sem.signal()
}
sem.wait()
try? FileManager.default.removeItem(at: url)
