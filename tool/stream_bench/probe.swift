// Headless streaming probe: AVFoundation first-frame and seek timings plus raw
// byte-level reads, against a file path or an http(s) URL. No window, no audio.
// Prints one JSON object on stdout. Built by run_bench.sh with swiftc -O.
//
//   probe av   <src> <frac,frac,...>   open + first frame + keyframe seeks
//   probe raw  <src> <frac,frac,...>   first 1 MB / 8 MB, then 2 MB at each frac
//   probe seq  <src> <secs> [frac] [maxBytes]  sequential 1 MiB reads for <secs> s
//   probe atoms <src>                  top-level box layout (moov before mdat?)
import AVFoundation
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else {
  FileHandle.standardError.write("usage: probe av|raw|seq|atoms <src> ...\n".data(using: .utf8)!)
  exit(2)
}
let mode = args[1]
let src = args[2]
let isHTTP = src.hasPrefix("http://") || src.hasPrefix("https://")
let url = isHTTP ? URL(string: src)! : URL(fileURLWithPath: src)
let fracs = args.count > 3 ? args[3].split(separator: ",").compactMap { Double($0) } : []

// Hard timeout: a hung read must not stall the whole bench.
let timeoutSecs = Double(ProcessInfo.processInfo.environment["PROBE_TIMEOUT"] ?? "") ?? 120
DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSecs) {
  print("{\"error\":\"timeout\",\"timeoutSecs\":\(timeoutSecs)}")
  exit(3)
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func r1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
func emit(_ obj: [String: Any]) {
  let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
  print(String(data: data, encoding: .utf8)!)
}

// ---------- byte reader (file or http range) ----------
final class Reader {
  let fh: FileHandle?
  let session = URLSession(configuration: .ephemeral)
  init() throws { fh = isHTTP ? nil : try FileHandle(forReadingFrom: url) }

  func size() throws -> Int64 {
    if let fh { return Int64(try fh.seekToEnd()) }
    var req = URLRequest(url: url)
    req.httpMethod = "HEAD"
    let (_, resp) = try sync { try await self.session.data(for: req) }
    return (resp as! HTTPURLResponse).expectedContentLength
  }

  // Reads exactly n bytes at off (fewer only at EOF); returns bytes read.
  func read(_ off: Int64, _ n: Int) throws -> Int {
    if let fh {
      try fh.seek(toOffset: UInt64(off))
      var got = 0
      while got < n {
        let d = try fh.read(upToCount: min(1 << 20, n - got)) ?? Data()
        if d.isEmpty { break }
        got += d.count
      }
      return got
    }
    var req = URLRequest(url: url)
    req.setValue("bytes=\(off)-\(off + Int64(n) - 1)", forHTTPHeaderField: "Range")
    let (d, _) = try sync { try await self.session.data(for: req) }
    return d.count
  }
}

func sync<T>(_ body: @escaping () async throws -> T) throws -> T {
  let sem = DispatchSemaphore(value: 0)
  nonisolated(unsafe) var out: Result<T, Error>!
  Task {
    do { out = .success(try await body()) } catch { out = .failure(error) }
    sem.signal()
  }
  sem.wait()
  return try out.get()
}

func fourcc(_ v: FourCharCode) -> String {
  let bytes = [24, 16, 8, 0].map { UInt8((v >> $0) & 0xff) }
  return String(bytes: bytes, encoding: .ascii) ?? "\(v)"
}

switch mode {
case "raw":
  let r = try Reader()
  let size = try r.size()
  var t = now()
  _ = try r.read(0, 1 << 20)
  let first1 = now() - t
  _ = try r.read(1 << 20, 7 << 20)  // continue to 8 MB, as a player would
  let first8 = now() - t
  var seeks: [[String: Any]] = []
  for f in fracs {
    let off = Int64(Double(size - (2 << 20)) * f)
    t = now()
    _ = try r.read(off, 2 << 20)
    seeks.append(["frac": f, "ms": r1(now() - t)])
  }
  emit(["mode": "raw", "size": size, "first1MBms": r1(first1), "first8MBms": r1(first8), "seeks": seeks])

case "seq":
  let secs = Double(args.count > 3 ? args[3] : "60") ?? 60
  let startFrac = Double(args.count > 4 ? args[4] : "0") ?? 0
  let maxBytes = Int(args.count > 5 ? args[5] : "") ?? Int.max  // warm re-read stays inside what cold fetched
  let r = try Reader()
  let size = try r.size()
  var off = Int64(Double(size) * startFrac)
  var total = 0
  var firstMBms = -1.0
  var maxGapMs = 0.0
  let t0 = now()
  var last = t0
  if let fh = r.fh {
    try fh.seek(toOffset: UInt64(off))
    while now() - t0 < secs * 1000 && total < maxBytes {
      let d = try fh.read(upToCount: min(1 << 20, maxBytes - total)) ?? Data()
      if d.isEmpty { break }
      total += d.count
      let t = now()
      if firstMBms < 0 { firstMBms = t - t0 }
      maxGapMs = max(maxGapMs, t - last)
      last = t
    }
  } else {
    // Stream one open-ended range and count bytes until the deadline.
    var req = URLRequest(url: url)
    let end = maxBytes == Int.max ? "" : String(off + Int64(maxBytes) - 1)
    req.setValue("bytes=\(off)-\(end)", forHTTPHeaderField: "Range")
    let (stream, _) = try sync { try await r.session.bytes(for: req) }
    try sync {
      var chunk = 0
      for try await _ in stream {
        chunk += 1
        if chunk == 1 << 16 {
          total += chunk
          chunk = 0
          let t = now()
          if firstMBms < 0 { firstMBms = t - t0 }
          maxGapMs = max(maxGapMs, t - last)
          last = t
          if t - t0 >= secs * 1000 { break }
        }
      }
      total += chunk
    }
    off += Int64(total)
  }
  let elapsed = (now() - t0) / 1000
  emit([
    "mode": "seq", "size": size, "bytes": total, "secs": r1(elapsed),
    "MBps": r1(Double(total) / 1e6 / elapsed), "firstMBms": r1(firstMBms), "maxGapMs": r1(maxGapMs),
  ])

case "atoms":
  // Top-level ISO-BMFF boxes; mkv and others report their magic instead.
  let r = try Reader()
  let size = try r.size()
  var boxes: [String] = []
  var off: Int64 = 0
  let fh = r.fh!
  while off < size && boxes.count < 32 {
    try fh.seek(toOffset: UInt64(off))
    let h = try fh.read(upToCount: 16) ?? Data()
    if h.count < 8 { break }
    var len = Int64(h[0..<4].reduce(0) { $0 << 8 | UInt64($1) })
    let type = String(bytes: h[4..<8], encoding: .ascii) ?? "?"
    if len == 1 && h.count >= 16 { len = Int64(h[8..<16].reduce(0) { $0 << 8 | UInt64($1) }) }
    if len == 0 { len = size - off }
    if len < 8 || type.unicodeScalars.contains(where: { $0.value < 32 || $0.value > 126 }) {
      boxes.append("notbmff")
      break
    }
    boxes.append(type)
    off += len
  }
  let moov = boxes.firstIndex(of: "moov") ?? -1
  let mdat = boxes.firstIndex(of: "mdat") ?? -1
  emit(["mode": "atoms", "size": size, "boxes": boxes, "moovFirst": moov >= 0 && (mdat < 0 || moov < mdat)])

case "av":
  let t0 = now()
  let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
  let (duration, tracks) = try await asset.load(.duration, .tracks)
  let openMs = now() - t0
  var codec = "none"
  var bitrate = 0.0
  var dims = ""
  for tr in tracks where tr.mediaType == .video {
    let (fds, rate, sz) = try await tr.load(.formatDescriptions, .estimatedDataRate, .naturalSize)
    if let fd = fds.first { codec = fourcc(CMFormatDescriptionGetMediaSubType(fd)) }
    bitrate = Double(rate)
    dims = "\(Int(sz.width))x\(Int(sz.height))"
    break
  }
  let gen = AVAssetImageGenerator(asset: asset)
  gen.appliesPreferredTrackTransform = false
  gen.maximumSize = CGSize(width: 320, height: 320)  // decode cost should not dominate
  // Keyframe seeks, like a timeline click in a player.
  gen.requestedTimeToleranceBefore = .positiveInfinity
  gen.requestedTimeToleranceAfter = .positiveInfinity
  var t = now()
  _ = try await gen.image(at: .zero)
  let firstFrame = now() - t
  let secs = duration.seconds
  var seeks: [[String: Any]] = []
  for f in fracs {
    t = now()
    _ = try await gen.image(at: CMTime(seconds: secs * f, preferredTimescale: 600))
    seeks.append(["frac": f, "ms": r1(now() - t)])
  }
  emit([
    "mode": "av", "openMs": r1(openMs), "firstFrameMs": r1(firstFrame), "ttffMs": r1(openMs + firstFrame),
    "codec": codec, "dims": dims, "durationS": r1(secs), "videoMbps": r1(bitrate / 1e6), "seeks": seeks,
  ])

default:
  FileHandle.standardError.write("unknown mode \(mode)\n".data(using: .utf8)!)
  exit(2)
}
exit(0)
