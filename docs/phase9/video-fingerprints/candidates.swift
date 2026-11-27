// Candidate set from the cached Drive thumbnail alone: videos in a pair with dHash distance <= T,
// different md5, excluding near-uniform frames (hash shared by >= 10 videos). Counts and bytes only.
import Foundation
import ImageIO
import CoreGraphics
let a = CommandLine.arguments
let rows = try! String(contentsOfFile: a[1], encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ") }
func dhash(_ img: CGImage) -> UInt64 {
  var px = [UInt8](repeating: 0, count: 72)
  let ctx = CGContext(data: &px, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
  ctx.draw(img, in: CGRect(x: 0, y: 0, width: 9, height: 8))
  var h: UInt64 = 0
  for y in 0..<8 { for x in 0..<8 { h = (h << 1) | (px[y*9+x] < px[y*9+x+1] ? 1 : 0) } }
  return h
}
var v: [(UInt64, String, Double)] = []
for r in rows {
  guard let d = FileManager.default.contents(atPath: "\(a[2])/\(r[0]).jpg"),
        let s = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { continue }
  v.append((dhash(i), String(r[1]), Double(r[2])!))
}
var freq: [UInt64: Int] = [:]; for x in v { freq[x.0, default: 0] += 1 }
for t in [0, 4, 8] {
  var set = Set<Int>(); var pairs = 0
  for i in 0..<v.count where freq[v[i].0]! < 10 { for j in (i+1)..<v.count where freq[v[j].0]! < 10 {
    if (v[i].0 ^ v[j].0).nonzeroBitCount <= t && !(v[i].1 != "-" && v[i].1 == v[j].1) { pairs += 1; set.insert(i); set.insert(j) } } }
  let gb = set.reduce(0.0) { $0 + min(v[$1].2, 10 * 22e6) } / 1e9
  print("T=\(t) pairs=\(pairs) videos=\(set.count) verify8frames_GB=\(String(format: "%.1f", gb))")
}
// Recall check on exact copies, and the cost of videos the pre-filter cannot cover.
var allSame = 0; var hit = [0: 0, 4: 0, 8: 0]
for i in 0..<v.count { for j in (i+1)..<v.count where v[i].1 != "-" && v[i].1 == v[j].1 {
  allSame += 1; let d = (v[i].0 ^ v[j].0).nonzeroBitCount
  for t in [0, 4, 8] where d <= t { hit[t]! += 1 } } }
print("sameMd5 pairs with thumbs=\(allSame) withinT0=\(hit[0]!) T4=\(hit[4]!) T8=\(hit[8]!)")
let excl = v.filter { freq[$0.0]! >= 10 }
print("excluded uniform-hash videos=\(excl.count) direct8_GB=\(String(format: "%.1f", excl.reduce(0.0) { $0 + min($1.2, 10 * 22e6) } / 1e9))")
