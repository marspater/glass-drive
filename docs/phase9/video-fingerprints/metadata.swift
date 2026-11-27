// Zero-network yield and precision proxies. Input: rows.txt (id md5 size duration_ms w h), thumbs dir.
// Prints counts and GB only.
import Foundation
import ImageIO
import CoreGraphics
let a = CommandLine.arguments
struct V { let h: UInt64?; let md5: String; let size: Double; let dur: Int; let w: Int; let hgt: Int }
func dhash(_ img: CGImage) -> UInt64 {
  var px = [UInt8](repeating: 0, count: 72)
  let ctx = CGContext(data: &px, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
  ctx.draw(img, in: CGRect(x: 0, y: 0, width: 9, height: 8))
  var h: UInt64 = 0
  for y in 0..<8 { for x in 0..<8 { h = (h << 1) | (px[y*9+x] < px[y*9+x+1] ? 1 : 0) } }
  return h
}
var v: [V] = []
for line in try! String(contentsOfFile: a[1], encoding: .utf8).split(separator: "\n") {
  let r = line.split(separator: " ").map(String.init)
  var h: UInt64? = nil
  if let d = FileManager.default.contents(atPath: "\(a[2])/\(r[0]).jpg"),
     let s = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) { h = dhash(i) }
  v.append(V(h: h, md5: r[1], size: Double(r[2])!, dur: Int(r[3])!, w: Int(r[4])!, hgt: Int(r[5])!))
}
var freq: [UInt64: Int] = [:]; for x in v { if let h = x.h { freq[h, default: 0] += 1 } }
func durMatch(_ x: V, _ y: V, _ tolMs: Int) -> Bool {
  x.dur >= 10_000 && y.dur >= 10_000 && abs(x.dur - y.dur) <= max(tolMs, max(x.dur, y.dur) / 200)
}
func aspect(_ x: V, _ y: V) -> Bool {
  guard x.w > 0, y.w > 0, x.hgt > 0, y.hgt > 0 else { return false }
  let ax = Double(max(x.w, x.hgt)) / Double(min(x.w, x.hgt)), ay = Double(max(y.w, y.hgt)) / Double(min(y.w, y.hgt))
  return abs(ax - ay) < 0.02
}
func same(_ x: V, _ y: V) -> Bool { x.md5 != "-" && x.md5 == y.md5 }
func gb(_ s: Set<Int>) -> String { String(format: "%.1f", s.reduce(0.0) { $0 + v[$1].size } / 1e9) }
var t8 = 0, t8dur = 0, t8durAsp = 0
var durPairs = 0, durAspPairs = 0, durThumb4 = 0, durThumb8 = 0, durWithThumbs = 0
var strongHist = [Int](repeating: 0, count: 9); var tight = 0
var smallerDA = Set<Int>(), smallerStrong = Set<Int>(), videosStrong = Set<Int>()
for i in 0..<v.count { for j in (i+1)..<v.count where !same(v[i], v[j]) {
  let x = v[i], y = v[j]
  let dm = durMatch(x, y, 1000), da = dm && aspect(x, y)
  var dist: Int? = nil
  if let hx = x.h, let hy = y.h, freq[hx]! < 10, freq[hy]! < 10 { dist = (hx ^ hy).nonzeroBitCount }
  if let d = dist, d <= 8 { t8 += 1; if dm { t8dur += 1 }; if da { t8durAsp += 1 } }
  if dm { durPairs += 1 }
  if da {
    durAspPairs += 1; smallerDA.insert(x.size <= y.size ? i : j)
    if let d = dist { durWithThumbs += 1; if d <= 4 { durThumb4 += 1 }; if d <= 8 { durThumb8 += 1; strongHist[d] += 1; if abs(x.dur - y.dur) <= 200 { tight += 1 }
      smallerStrong.insert(x.size <= y.size ? i : j); videosStrong.insert(i); videosStrong.insert(j) } }
  }
} }
print("thumbT8 pairs=\(t8) durMatch=\(t8dur) durMatch+aspect=\(t8durAsp)")
print("durMatch pairs=\(durPairs) +aspect=\(durAspPairs) smallerOfPair videos=\(smallerDA.count) GB=\(gb(smallerDA))")
print("durMatch+aspect with usable thumbs=\(durWithThumbs) withinT4=\(durThumb4) withinT8=\(durThumb8)")
print("strong pairs by thumb distance 0..8=\(strongHist) within200ms=\(tight) chanceExpected=\(String(format: "%.1f", Double(t8) * Double(durAspPairs) / Double(v.count * (v.count - 1) / 2)))")
let verifyGB = videosStrong.reduce(0.0) { $0 + min(v[$1].size, 10 * 22e6) } / 1e9
print("strong verify 8 frames GB=\(String(format: "%.1f", verifyGB)) whole GB=\(gb(videosStrong))")
print("strong (dur+aspect+thumbT8) videos=\(videosStrong.count) smallerOfPair=\(smallerStrong.count) GB=\(gb(smallerStrong))")
// Tight-duration pre-filter: duration survives re-encodes and resizes, the Drive thumbnail may not.
var tp = 0, tpT8 = 0, tpAsp = 0; var tv = Set<Int>()
for i in 0..<v.count { for j in (i+1)..<v.count where !same(v[i], v[j]) && v[i].dur >= 10_000 && v[j].dur >= 10_000 && abs(v[i].dur - v[j].dur) <= 200 {
  tp += 1; tv.insert(i); tv.insert(j); if aspect(v[i], v[j]) { tpAsp += 1 }
  if let hx = v[i].h, let hy = v[j].h, freq[hx]! < 10, freq[hy]! < 10, (hx ^ hy).nonzeroBitCount <= 8 { tpT8 += 1 } } }
print("tight200ms pairs=\(tp) +aspect=\(tpAsp) alsoThumbT8=\(tpT8) videos=\(tv.count) verify8frames_GB=\(String(format: "%.1f", tv.reduce(0.0) { $0 + min(v[$1].size, 10 * 22e6) } / 1e9))")
// Matching cost: aligned 8 vs any-frame 8x8 over all pairs, random hashes.
var rng = SystemRandomNumberGenerator()
let fp = (0..<v.count).map { _ in (0..<8).map { _ in UInt64.random(in: 0...UInt64.max, using: &rng) } }
var t0 = Date(); var hits = 0
for i in 0..<fp.count { for j in (i+1)..<fp.count { var s = 0; for k in 0..<8 { s += (fp[i][k] ^ fp[j][k]).nonzeroBitCount }; if s <= 80 { hits += 1 } } }
print("aligned ms=\(Int(Date().timeIntervalSince(t0)*1000)) hits=\(hits)")
t0 = Date(); hits = 0
for i in 0..<fp.count { for j in (i+1)..<fp.count { var m = 0
  for p in 0..<8 { for q in 0..<8 where (fp[i][p] ^ fp[j][q]).nonzeroBitCount <= 8 { m += 1 } }
  if m >= 3 { hits += 1 } } }
print("anyframe8x8 ms=\(Int(Date().timeIntervalSince(t0)*1000)) hits=\(hits)")
