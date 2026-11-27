// All-pairs analysis of real vectors from backfill: feature print distance (Euclidean on unit vectors,
// as Vision reports) and dHash Hamming. Only the first file of each Drive md5 is kept, so exact duplicates count once.
import Foundation; import Accelerate
let fp = try! Data(contentsOf: URL(fileURLWithPath: "fp.bin")); let dh = try! Data(contentsOf: URL(fileURLWithPath: "dh.bin"))
let md5 = try! String(contentsOfFile: "md5.txt", encoding: .utf8).split(separator: "\n").map(String.init)
let n = dh.count/8, dim = 768
let v: [Float] = fp.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
let h: [UInt64] = dh.withUnsafeBytes { Array($0.bindMemory(to: UInt64.self)) }
var g = [Float](repeating: 0, count: n*n)  // Gram matrix: one SGEMM
let t = DispatchTime.now().uptimeNanoseconds
cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(n), Int32(n), Int32(dim), 1, v, Int32(dim), v, Int32(dim), 0, &g, Int32(n))
print(String(format: "n %d all-pairs gram %.0f ms", n, Double(DispatchTime.now().uptimeNanoseconds-t)/1e6))
let th: [Float] = [0.2, 0.3, 0.4, 0.5]; var fpPairs = [Int](repeating: 0, count: th.count)
var files03 = Set<Int>(); var dhPairs6 = 0, dhPairs10 = 0, both = 0, fpOnly = 0; var nn: [Float] = []
var seen = Set<String>()  // same low-information filter as perceptual-similarity.md, plus one file per md5
let okb = h.indices.map { (12...52).contains(h[$0].nonzeroBitCount) && seen.insert(md5[$0]).inserted }
print("thumbs kept (bit filter, one per md5) \(okb.filter{$0}.count)")
for i in 0..<n where okb[i] { var best = Float.greatestFiniteMagnitude
  for j in 0..<n where j != i && okb[j] { let d = sqrt(max(0, 2-2*g[i*n+j]))
    best = min(best, d)
    if j > i { for k in 0..<th.count where d <= th[k] { fpPairs[k] += 1 }; if d <= 0.3 { files03.insert(i); files03.insert(j) }
      let hd = (h[i]^h[j]).nonzeroBitCount; if hd <= 6 { dhPairs6 += 1; if d <= 0.3 { both += 1 } } else if d <= 0.3 { fpOnly += 1 }; if hd <= 10 { dhPairs10 += 1 } } }
  nn.append(best) }
nn.sort(); func p(_ q: Double) -> Float { nn[Int(Double(nn.count-1)*q)] }
print(String(format: "nearest other-file distance: min %.3f p1 %.3f p5 %.3f p50 %.3f", nn[0], p(0.01), p(0.05), p(0.5)))
for k in 0..<th.count { print("feature-print pairs <= \(th[k]): \(fpPairs[k])") }
print("files in a fp<=0.3 pair \(files03.count)")
print("dHash pairs <= 6 bits: \(dhPairs6) (of which fp <= 0.3: \(both)); fp <= 0.3 but dHash > 6: \(fpOnly); <= 10 bits: \(dhPairs10)")
