// Phase 9 probe: VNClassifyImageRequest + VNRecognizeTextRequest over cached thumbnails.
// Read-only over the thumbs dir. Prints counts and timings only, never labels, text or names.
// usage: vision_probe <thumbsDir> <rowsFile> [n|all] [fast|accurate] [image|video|any] [nopool]
// rowsFile: one "id<TAB>image|video|other<TAB>name" line per file (from run.sh).
import Foundation
import Vision
import ImageIO
import Darwin

func usage() -> rusage { var u = rusage(); getrusage(RUSAGE_SELF, &u); return u }
func cpuS(_ u: rusage) -> Double {
  Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
}
func ms(_ a: UInt64, _ b: UInt64) -> Double { Double(b - a) / 1e6 }
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func tokens(_ s: String) -> Set<String> {
  Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 })
}

let a = CommandLine.arguments
let dir = URL(fileURLWithPath: a[1])
var kind = [String: String](), name = [String: String]()
for line in try String(contentsOfFile: a[2], encoding: .utf8).split(separator: "\n") {
  let f = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
  if f.count == 3 { kind[f[0]] = f[1]; name[f[0]] = f[2] }
}
let level: VNRequestTextRecognitionLevel = (a.count > 4 && a[4] == "fast") ? .fast : .accurate
let only = a.count > 5 ? a[5] : "any"
let pool = !(a.count > 6 && a[6] == "nopool")
let all = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
  .filter { $0.pathExtension == "jpg" }
  .filter { only == "any" || kind[$0.deletingPathExtension().lastPathComponent] == only }
let n = (a.count > 3 && a[3] != "all") ? Int(a[3])! : all.count
let sample = Array(all.shuffled().prefix(n))

final class Acc {
  var n = 0, cls = [Double](), txt = [Double](), withLabel = 0, labels = 0, labels02 = 0
  var withText = 0, lines = 0, chars = 0, nameHit = 0, px = [Int](), failures = 0
  var txtByLines = [String: [Double]]()
}
var acc = ["image": Acc(), "video": Acc(), "other": Acc()]
var labelHits = [String: Int]() // in memory for concentration stats only
let u0 = usage(), wall0 = now()
var firstText = 0.0, stalls = 0, timeouts = 0, done = 0
let limitS = 120.0 // cancel() a request stuck this long; in one hang it did not end the run

func one(_ url: URL) {
  let id = url.deletingPathExtension().lastPathComponent
  let k = acc[kind[id] ?? "other"]!
  k.n += 1
  do {
    if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
       let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
       let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
      k.px.append(max(w, h))
    }
    let h = VNImageRequestHandler(url: url, options: [:])
    let c = VNClassifyImageRequest()
    let t = VNRecognizeTextRequest(); t.recognitionLevel = level; t.usesLanguageCorrection = level == .accurate
    let wd = DispatchWorkItem { [weak c, weak t] in c?.cancel(); t?.cancel(); timeouts += 1 } // weak: a strong capture held every result for 120 s (~1 GB RSS)
    DispatchQueue.global().asyncAfter(deadline: .now() + limitS, execute: wd)
    defer { wd.cancel() }
    var s = now(); try h.perform([c]); k.cls.append(ms(s, now()))
    s = now(); try h.perform([t]); let tm = ms(s, now()); k.txt.append(tm)
    if tm > 5000 && firstText != 0 { stalls += 1 }
    if firstText == 0 { firstText = tm }
    let hi = (c.results ?? []).filter { $0.confidence >= 0.5 }
    k.labels += hi.count; k.labels02 += (c.results ?? []).filter { $0.confidence >= 0.2 }.count
    if !hi.isEmpty { k.withLabel += 1 }
    hi.forEach { labelHits[$0.identifier, default: 0] += 1 }
    let lines = (t.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.5 }
    k.txtByLines[lines.isEmpty ? "0" : lines.count <= 3 ? "1-3" : "4+", default: []].append(tm)
    if !lines.isEmpty {
      k.withText += 1
      let text = lines.map(\.string).joined(separator: " ")
      if !tokens(text).isDisjoint(with: tokens(name[id] ?? "")) { k.nameHit += 1 }
    }
    k.lines += lines.count; k.chars += lines.reduce(0) { $0 + $1.string.count }
  } catch { k.failures += 1 }
}
for url in sample {
  if pool { autoreleasepool { one(url) } } else { one(url) }
  done += 1
  if done % 500 == 0 { FileHandle.standardError.write("\(done) done, \(Int(ms(wall0, now()) / 1000)) s\n".data(using: .utf8)!) }
}

let wall = ms(wall0, now()), cpu = cpuS(usage()) - cpuS(u0)
func med(_ x: [Double]) -> String {
  guard !x.isEmpty else { return "-" }
  let s = x.sorted(); return String(format: "%.1f/%.1f", s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.95))])
}
print("cache \(all.count)  sample \(sample.count)  text \(level == .fast ? "fast" : "accurate")  only \(only)  pool \(pool)")
print(String(format: "wall %.1f s  per-thumb %.1f ms  cpu %.1f s (%.1f ms/thumb)  first-text %.0f ms  peak RSS %.0f MB",
  wall / 1000, wall / Double(sample.count), cpu, cpu * 1000 / Double(sample.count), firstText,
  Double(usage().ru_maxrss) / 1_048_576))
print("text requests over 5 s after the first: \(stalls)  cancelled after \(Int(limitS)) s: \(timeouts)")
for (name, k) in acc.sorted(by: { $0.key < $1.key }) where k.n > 0 {
  let px = k.px.sorted()
  print("[\(name)] n \(k.n)  long-edge px median \(px.isEmpty ? 0 : px[px.count / 2]) max \(px.last ?? 0)  failures \(k.failures)")
  print("  classify ms med/p95 \(med(k.cls))  text ms med/p95 \(med(k.txt))" +
    "  text ms by lines 0:\(med(k.txtByLines["0"] ?? [])) 1-3:\(med(k.txtByLines["1-3"] ?? [])) 4+:\(med(k.txtByLines["4+"] ?? []))" +
    " (n \(k.txtByLines["0"]?.count ?? 0)/\(k.txtByLines["1-3"]?.count ?? 0)/\(k.txtByLines["4+"]?.count ?? 0))")
  print("  labelled(>=0.5) \(k.withLabel)  labels \(k.labels)  labels>=0.2 \(k.labels02)" +
    "  with-text \(k.withText)  lines \(k.lines)  chars \(k.chars)  text-shares-a-name-token \(k.nameHit)")
}
let hits = labelHits.values.sorted(by: >), total = hits.reduce(0, +)
if total > 0 {
  print("labels distinct \(hits.count)  top-5 share \(hits.prefix(5).reduce(0, +) * 100 / total)%" +
    "  median hits/label \(hits[hits.count / 2])  labels with <5 files \(hits.filter { $0 < 5 }.count)")
}
