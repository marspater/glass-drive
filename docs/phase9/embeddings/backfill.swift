// End-to-end backfill: read + decode + feature print + dHash for every path on stdin.
// Writes fp.bin (n x 768 float32) and dh.bin (n x UInt64) next to the cwd. Prints counts/timings only.
import Foundation; import Vision; import ImageIO; import CoreGraphics
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds)/1e6 }
var files: [String] = []; while let l = readLine() { files.append(l) }
func dhash(_ img: CGImage) -> UInt64 {
  var px = [UInt8](repeating: 0, count: 72)
  let c = CGContext(data: &px, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
  c.interpolationQuality = .medium; c.draw(img, in: CGRect(x:0,y:0,width:9,height:8))
  var h: UInt64 = 0; for y in 0..<8 { for x in 0..<8 { h = h<<1 | (px[y*9+x] < px[y*9+x+1] ? 1:0) } }; return h }
var fpOut = Data(), dhOut = Data(); var per: [Double] = [], dec: [Double] = []; var fails = 0
let t0 = now()
for f in files {
  let a = now()
  guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: f) as CFURL, nil),
        let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { fails += 1; continue }
  let b = now()
  let r = VNGenerateImageFeaturePrintRequest()
  guard (try? VNImageRequestHandler(cgImage: img).perform([r])) != nil, let o = r.results?.first as? VNFeaturePrintObservation else { fails += 1; continue }
  var h = dhash(img)
  fpOut.append(o.data); dhOut.append(Data(bytes: &h, count: 8))
  per.append(now()-a); dec.append(b-a)
}
let total = now()-t0
try! fpOut.write(to: URL(fileURLWithPath: "fp.bin")); try! dhOut.write(to: URL(fileURLWithPath: "dh.bin"))
func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s[min(s.count-1, Int(Double(s.count)*p))] }
print(String(format: "files %d ok %d fail %d wall %.1f s; per file p50 %.1f p90 %.1f ms; decode p50 %.2f ms; blob %d B",
  files.count, per.count, fails, total/1000, pct(per,0.5), pct(per,0.9), pct(dec,0.5), fpOut.count))
