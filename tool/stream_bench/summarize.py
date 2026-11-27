"""Markdown tables from run_bench.sh JSONL. Run with: python3 -I summarize.py out.jsonl [...]

Per (kind, profile, transport, vpn, args): p50/p90 over every (video, rep) sample, cold and
warm, plus Drive bytes per cell. Then a per-video table for each kind.
"""
import json
import sys
from collections import defaultdict


def pct(xs, q):
    xs = sorted(x for x in xs if x is not None)
    if not xs:
        return None
    k = (len(xs) - 1) * q
    lo, hi = int(k), min(int(k) + 1, len(xs) - 1)
    return xs[lo] + (xs[hi] - xs[lo]) * (k - lo)


def fmt(v, unit=""):
    if v is None:
        return "–"
    if abs(v) >= 100:
        return f"{v:.0f}{unit}"
    return f"{v:.1f}{unit}" if abs(v) >= 10 else f"{v:.2f}{unit}"


def seeks(rec, state):
    return [s["ms"] for s in (rec.get(state) or {}).get("seeks", []) if s.get("ok", True)]


# Metric extractors per kind: (column, state, fn(rec) -> list of samples).
METRICS = {
    "raw": [
        ("1 MB cold", "cold", lambda r: [r["cold"].get("first1MBms")]),
        ("8 MB cold", "cold", lambda r: [r["cold"].get("first8MBms")]),
        ("2 MB seek cold p50", "cold", lambda r: seeks(r, "cold")),
        ("2 MB seek cold p90", "cold", lambda r: seeks(r, "cold")),
        ("8 MB warm", "warm", lambda r: [r["warm"].get("first8MBms")]),
        ("2 MB seek warm p50", "warm", lambda r: seeks(r, "warm")),
    ],
    "mpv": [
        ("TTFF cold p50", "cold", lambda r: [r["cold"].get("ttffMs")]),
        ("TTFF cold p90", "cold", lambda r: [r["cold"].get("ttffMs")]),
        ("TTFF warm p50", "warm", lambda r: [r["warm"].get("ttffMs")]),
        ("seek cold p50", "cold", lambda r: seeks(r, "cold")),
        ("seek cold p90", "cold", lambda r: seeks(r, "cold")),
        ("seek warm p50", "warm", lambda r: seeks(r, "warm")),
        ("stalls cold", "cold", lambda r: [r["cold"].get("stalls")]),
    ],
    "av": [
        ("TTFF cold p50", "cold", lambda r: [r["cold"].get("ttffMs")]),
        ("TTFF cold p90", "cold", lambda r: [r["cold"].get("ttffMs")]),
        ("TTFF warm p50", "warm", lambda r: [r["warm"].get("ttffMs")]),
        ("seek cold p50", "cold", lambda r: seeks(r, "cold")),
        ("seek cold p90", "cold", lambda r: seeks(r, "cold")),
        ("seek warm p50", "warm", lambda r: seeks(r, "warm")),
    ],
    "seq": [
        ("MB/s cold p50", "cold", lambda r: [r["cold"].get("MBps")]),
        ("MB/s cold min", "cold", lambda r: [r["cold"].get("MBps")]),
        ("headroom cold", "cold", lambda r: [headroom(r, "cold")]),
        ("max gap ms cold", "cold", lambda r: [r["cold"].get("maxGapMs")]),
        ("MB/s warm p50", "warm", lambda r: [r["warm"].get("MBps")]),
    ],
}


def headroom(r, state):
    mbps = (r.get("video_meta") or {}).get("mbps")
    v = (r.get(state) or {}).get("MBps")
    return v * 8 / mbps if v and mbps else None


def cell_bytes(r):
    return r.get("bytesTotal") or (r.get("bytesCold") or 0) + (r.get("bytesWarm") or 0)


def agg(col, xs):
    if col.endswith("p90"):
        return pct(xs, 0.9)
    if col.endswith("min"):
        return min((x for x in xs if x is not None), default=None)
    return pct(xs, 0.5)


def main(paths):
    recs = []
    for p in paths:
        with open(p) as f:
            recs += [json.loads(line) for line in f if line.strip()]
    picks = [r for r in recs if r.get("kind") == "picks"]
    if picks:
        print("### Test videos\n")
        print("| V | container | codec | size MB | Mbit/s | moov first |")
        print("|---|---|---|---|---|---|")
        for v, m in sorted(picks[-1]["videos"].items()):
            print(f"| {v} | {m.get('container', '–')} | {m.get('codec', '–')} | {m.get('sizeMB', '–')} "
                  f"| {m.get('mbps', '–')} | {m.get('moovFirst', '–')} |")
        print()
    cells = [r for r in recs if r.get("kind") in METRICS]
    for kind, cols in METRICS.items():
        groups = defaultdict(list)
        for r in cells:
            if r["kind"] == kind and "error" not in r["cold"]:
                groups[(r["profile"], r["transport"], r["vpn"], r.get("args", ""))].append(r)
        if not groups:
            continue
        print(f"### {kind} (ms unless stated; p50 over videos x reps)\n")
        print("| profile | via | vpn | args | n | " + " | ".join(c for c, _, _ in cols) + " | Drive MB/cell |")
        print("|---" * (len(cols) + 6) + "|")
        for (prof, tr, vpn, args), rs in groups.items():
            row = []
            for col, state, fn in cols:
                xs = [x for r in rs if "error" not in (r.get(state) or {"error": 1}) for x in fn(r)]
                row.append(fmt(agg(col, xs)))
            mb = sum(cell_bytes(r) for r in rs) / len(rs) / 1e6
            print(f"| {prof} | {tr} | {vpn} | {args} | {len(rs)} | " + " | ".join(row) + f" | {mb:.0f} |")
        errs = sum(1 for r in cells if r["kind"] == kind and "error" in r["cold"])
        if errs:
            print(f"\n{errs} {kind} cells failed (excluded).")
        print()
        # Per-video view of the first metric, to show where the time goes.
        col, state, fn = cols[0]
        by = defaultdict(list)
        vids = set()
        for r in cells:
            if r["kind"] == kind and "error" not in (r.get(state) or {"error": 1}):
                by[(r["profile"], r["transport"], r["vpn"], r.get("args", ""), r["video"])] += fn(r)
                vids.add(r["video"])
        vids = sorted(vids)
        print(f"{kind} per video, {col} p50:\n")
        print("| profile | via | vpn | args | " + " | ".join(vids) + " |")
        print("|---" * (len(vids) + 4) + "|")
        for key in groups:
            print(f"| {key[0]} | {key[1]} | {key[2]} | {key[3]} | "
                  + " | ".join(fmt(pct(by.get(key + (v,), []), 0.5)) for v in vids) + " |")
        print()
    for r in recs:
        if r.get("kind") == "evict":
            print(f"evict {r['profile']} {r['video']}: cap {r['capMB']} MB, read {r['read400MB'] / 1e6:.0f} MB, "
                  f"cache {r['cacheKBAfterRead'] / 1e3:.0f} MB after read, {r['cacheKBAfterPoll'] / 1e3:.0f} MB after poll, "
                  f"re-read of start fetched {r['bytesWarm'] / 1e6:.1f} MB, 8 MB in {r['rereadStart'].get('first8MBms')} ms")
    total = sum(cell_bytes(r) for r in recs if r.get("kind") != "safety")
    print(f"\nDrive bytes metered (rclone core/stats): {total / 1e9:.1f} GB")
    for r in recs:
        if r.get("kind") == "safety":
            print(f"safety ({r['vpn']}): pass={r['pass']} aborted={r['budgetAborted']}")


if __name__ == "__main__":
    main(sys.argv[1:])
