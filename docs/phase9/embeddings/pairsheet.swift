// Manual spot check (not run by run.sh): image pairs with feature-print distance <= 0.5 (md5 differs) side by side in pairs.png in the cwd, for a precision spot check. Keep the PNG in scratch; never commit or share it.
// It does not keep one file per md5, so exact-duplicate groups show up as repeated rows.
import Foundation; import ImageIO; import CoreGraphics; import UniformTypeIdentifiers
let fp = try! Data(contentsOf: URL(fileURLWithPath: "fp.bin")), dh = try! Data(contentsOf: URL(fileURLWithPath: "dh.bin"))
let paths = try! String(contentsOfFile: "all.txt", encoding: .utf8).split(separator: "\n").map(String.init)
let md5 = try! String(contentsOfFile: "md5.txt", encoding: .utf8).split(separator: "\n").map(String.init)
let v: [Float] = fp.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }; let h: [UInt64] = dh.withUnsafeBytes { Array($0.bindMemory(to: UInt64.self)) }
let n = h.count; var pairs: [(Int, Int, Float, Int)] = []
for i in 0..<n { for j in (i+1)..<n where md5[i] != md5[j] {
  var dot: Float = 0; for k in 0..<768 { dot += v[i*768+k]*v[j*768+k] }; let d = sqrt(max(0, 2-2*dot))
  if d <= 0.5 { pairs.append((i, j, d, (h[i]^h[j]).nonzeroBitCount)) } } }
pairs.sort { $0.2 < $1.2 }
let cell = 160, rows = pairs.count
let ctx = CGContext(data: nil, width: cell*2+10, height: cell*rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: cell*2+10, height: cell*rows))
for (r, p) in pairs.enumerated() { for (c, idx) in [p.0, p.1].enumerated() {
  let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: paths[idx]) as CFURL, nil)!; let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
  ctx.draw(img, in: CGRect(x: c*(cell+10), y: (rows-1-r)*cell, width: cell, height: cell)) }
  print(String(format: "row %d fp %.3f dhash %d", r, p.2, p.3)) }
let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "pairs.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dst, ctx.makeImage()!, nil); CGImageDestinationFinalize(dst)
