// Measures Vision feature prints vs a 64-bit dHash on N thumbnails. Prints only counts/timings.
import Foundation; import Vision; import CoreImage; import NaturalLanguage; import AppKit
// stdin: one thumbnail path per line (seeded random sample, one file per md5, so no pair is an exact duplicate)
var files: [String] = []; while let l = readLine() { files.append(l) }
let ctx = CIContext()
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds)/1e6 }
func fp(_ img: CGImage) -> VNFeaturePrintObservation {
  let r = VNGenerateImageFeaturePrintRequest(); let h = VNImageRequestHandler(cgImage: img)
  try! h.perform([r]); return r.results!.first as! VNFeaturePrintObservation }
func dhash(_ img: CGImage) -> UInt64 {
  let cs = CGColorSpaceCreateDeviceGray(); var px = [UInt8](repeating: 0, count: 72)
  let c = CGContext(data: &px, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: cs, bitmapInfo: 0)!
  c.interpolationQuality = .medium; c.draw(img, in: CGRect(x:0,y:0,width:9,height:8))
  var h: UInt64 = 0; for y in 0..<8 { for x in 0..<8 { h = h<<1 | (px[y*9+x] < px[y*9+x+1] ? 1:0) } }; return h }
// variant: centre crop (keep) + rescale to 320 wide + JPEG q0.6 (simulates a re-export/near duplicate)
func variant(_ img: CGImage, keep: Double) -> CGImage {
  let w = Double(img.width), h = Double(img.height)
  let m = (1-keep)/2; let cr = img.cropping(to: CGRect(x: w*m, y: h*m, width: w*keep, height: h*keep))!
  let rep = NSBitmapImageRep(cgImage: cr)
  let s = 320.0/Double(cr.width); let ci = CIImage(cgImage: cr).transformed(by: CGAffineTransform(scaleX: s, y: s))
  let small = ctx.createCGImage(ci, from: ci.extent)!; _ = rep
  let d = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.6])!
  return NSBitmapImageRep(data: d)!.cgImage! }
var imgs: [CGImage] = []
for f in files { let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: f) as CFURL, nil)!
  imgs.append(CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)!) } // decode up front so timings exclude JPEG decode
_ = fp(imgs[0]) // warm-up (model load)
var t = now(); let prints = imgs.map(fp); let fpMs = now()-t
t = now(); let hashes = imgs.map(dhash); let dhMs = now()-t
let p0 = prints[0]
print("images \(imgs.count) thumb \(imgs[0].width)x\(imgs[0].height)")
print("featureprint revision \(VNGenerateImageFeaturePrintRequest().revision) elements \(p0.elementCount) type \(p0.elementType == .float ? "float32" : "double") bytes \(p0.data.count)")
print(String(format: "featureprint total %.1f ms, per image %.2f ms (warm, single thread)", fpMs, fpMs/Double(imgs.count)))
print(String(format: "dhash total %.1f ms, per image %.3f ms", dhMs, dhMs/Double(imgs.count)))
func norm(_ o: VNFeaturePrintObservation) -> Float { o.data.withUnsafeBytes { b in sqrt(b.bindMemory(to: Float.self).reduce(0){$0+$1*$1}) } }
print("featureprint L2 norms of 3: \(prints.prefix(3).map{String(format: "%.3f", norm($0))})")
func q(_ a: [Float]) -> String { let s = a.sorted(); return String(format: "min %.3f med %.3f max %.3f", s.first!, s[s.count/2], s.last!) }
func qi(_ a: [Int]) -> String { let s = a.sorted(); return "min \(s.first!) med \(s[s.count/2]) max \(s.last!)" }
for keep in [0.9, 0.7] {
  let vars = imgs.map{variant($0, keep: keep)}; let vp = vars.map(fp); let vh = vars.map(dhash)
  var fpHit = 0, dhHit = 0; var fpSelf: [Float] = [], fpOther: [Float] = [], dhSelf: [Int] = [], dhOther: [Int] = []
  for i in 0..<imgs.count {
    var best = Float.greatestFiniteMagnitude, bi = -1; var bd = Int.max, bdi = -1
    for j in 0..<imgs.count {
      var d: Float = 0; try! vp[i].computeDistance(&d, to: prints[j])
      let hd = (vh[i] ^ hashes[j]).nonzeroBitCount
      if i == j { fpSelf.append(d); dhSelf.append(hd) } else { fpOther.append(d); dhOther.append(hd) }
      if d < best { best = d; bi = j }; if hd < bd { bd = hd; bdi = j } }
    if bi == i { fpHit += 1 }; if bdi == i { dhHit += 1 } }
  print("== crop keep \(keep) + resize + q0.6: nearest is original: featureprint \(fpHit)/\(imgs.count), dhash \(dhHit)/\(imgs.count)")
  print("featureprint dist variant->own \(q(fpSelf)); ->other files \(q(fpOther))")
  print("dhash hamming variant->own \(qi(dhSelf)); ->other files \(qi(dhOther)); other-file pairs <=10 bits: \(dhOther.filter{$0 <= 10}.count) of \(dhOther.count)")
}
// NLEmbedding
if let we = NLEmbedding.wordEmbedding(for: .english) { print("NLEmbedding word en dim \(we.dimension) vocab \(we.vocabularySize)") } else { print("NLEmbedding word en: unavailable") }
if let se = NLEmbedding.sentenceEmbedding(for: .english) {
  let names = (try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8))?.split(separator: "\n").map{ ($0 as NSString).deletingPathExtension } ?? []
  _ = se.vector(for: "warm up"); let t1 = now(); var nn = 0; for s in names { if se.vector(for: s) != nil { nn += 1 } }
  print(String(format: "NLEmbedding sentence en dim %d: %d/%d real names embedded, %.2f ms each, total %.1f s", se.dimension, nn, names.count, (now()-t1)/Double(max(names.count,1)), (now()-t1)/1000))
} else { print("NLEmbedding sentence en: unavailable") }
