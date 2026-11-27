// CPU cost per frame: decode a cached JPEG thumbnail (stand-in for one AVFoundation frame),
// downsample to 9x8 gray, 64-bit dHash. Then all-pairs Hamming cost. Prints counts and timings only.
import Foundation
import ImageIO
import CoreGraphics

let args = CommandLine.arguments
let list = try! String(contentsOfFile: args[1], encoding: .utf8).split(separator: "\n")
let dir = args[2]
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

func dhash(_ img: CGImage) -> UInt64 {
  var px = [UInt8](repeating: 0, count: 9 * 8)
  let ctx = CGContext(data: &px, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
  ctx.interpolationQuality = .medium
  ctx.draw(img, in: CGRect(x: 0, y: 0, width: 9, height: 8))
  var h: UInt64 = 0
  for y in 0..<8 { for x in 0..<8 { h = (h << 1) | (px[y * 9 + x] < px[y * 9 + x + 1] ? 1 : 0) } }
  return h
}

var decodeMs: [Double] = [], hashMs: [Double] = [], bytes = 0, dims: [Int] = []
var hashes: [(UInt64, String)] = []
for line in list {
  let p = line.split(separator: " "); let id = String(p[0]); let md5 = String(p[1])
  let path = "\(dir)/\(id).jpg"
  guard let data = FileManager.default.contents(atPath: path) else { continue }
  bytes += data.count
  let t0 = now()
  guard let src = CGImageSourceCreateWithData(data as CFData, nil),
        let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
  else { continue }
  let t1 = now()
  let h = dhash(img)
  let t2 = now()
  decodeMs.append(t1 - t0); hashMs.append(t2 - t1); dims.append(max(img.width, img.height))
  hashes.append((h, md5))
}
func pct(_ a: [Double], _ q: Double) -> Double { let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count) * q))] }
let n = decodeMs.count
print("frames=\(n) avgJpegKB=\(bytes / max(n,1) / 1024) medianLongEdge=\(dims.sorted()[n/2])")
print(String(format: "decode ms p50=%.2f p90=%.2f mean=%.2f", pct(decodeMs,0.5), pct(decodeMs,0.9), decodeMs.reduce(0,+)/Double(n)))
print(String(format: "hash ms p50=%.3f p90=%.3f mean=%.3f", pct(hashMs,0.5), pct(hashMs,0.9), hashMs.reduce(0,+)/Double(n)))

// All-pairs at 8 frames/video: compare frame i of A to frame i of B (8 popcounts per pair).
let frames = 8
var fp = [UInt64](); for (h, _) in hashes { for k in 0..<frames { fp.append(h &+ UInt64(k)) } }
let t3 = now(); var near = 0
for a in 0..<n { for b in (a+1)..<n {
  var d = 0; for k in 0..<frames { d += (fp[a*frames+k] ^ fp[b*frames+k]).nonzeroBitCount }
  if d <= 8 * frames { near += 1 } } }
print(String(format: "allpairs videos=%d pairs=%d ms=%.0f (sink %d)", n, n*(n-1)/2, now()-t3, near))

// Single-thumbnail signal: pairs within distance <= t, split by same md5 (exact copies) vs different.
for t in [0, 4, 8] {
  var same = 0, diff = 0
  for a in 0..<n { for b in (a+1)..<n where (hashes[a].0 ^ hashes[b].0).nonzeroBitCount <= t {
    if hashes[a].1 != "-" && hashes[a].1 == hashes[b].1 { same += 1 } else { diff += 1 } } }
  print("thumb dHash dist<=\(t): pairs sameMd5=\(same) differentMd5=\(diff)")
}
// How concentrated are the identical hashes (blank or near-uniform first frames)?
var freq: [UInt64: Int] = [:]; for (h, _) in hashes { freq[h, default: 0] += 1 }
let top = freq.values.sorted(by: >).prefix(5)
print("distinct hashes=\(freq.count) top bucket sizes=\(Array(top)) zeroHash=\(freq[0] ?? 0)")
