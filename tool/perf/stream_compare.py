"""Diff run_bench.sh JSONL against a baseline. Run: python3 -I stream_compare.py base.jsonl new.jsonl

Per (kind, profile, transport, args) it compares, over every (video, rep) sample:
TTFF cold p50, seek cold p50/p90, sequential MB/s cold p50 and warm re-watch
(TTFF warm p50, MB/s warm p50). Delta is new vs baseline; the verdict follows each
metric's direction (lower is better for ms, higher for MB/s). Exit 0 always: it reports.
"""
import json
import sys
from collections import defaultdict


def pct(xs, q):
    xs = sorted(x for x in xs if x is not None)
    if not xs:
        return None
    k = (len(xs) - 1) * q
    lo = int(k)
    hi = min(lo + 1, len(xs) - 1)
    return xs[lo] + (xs[hi] - xs[lo]) * (k - lo)


def seeks(rec, state):
    return [s["ms"] for s in (rec.get(state) or {}).get("seeks", []) if s.get("ok", True)]


def val(rec, state, key):
    side = rec.get(state) or {}
    return [] if "error" in side else [side.get(key)]


# (label, kinds, samples(rec), quantile, lower_is_better)
METRICS = [
    ("TTFF cold p50 ms", ("mpv", "av"), lambda r: val(r, "cold", "ttffMs"), 0.5, True),
    ("seek cold p50 ms", ("mpv", "av"), lambda r: seeks(r, "cold") if "error" not in (r.get("cold") or {}) else [], 0.5, True),
    ("seek cold p90 ms", ("mpv", "av"), lambda r: seeks(r, "cold") if "error" not in (r.get("cold") or {}) else [], 0.9, True),
    ("seq cold MB/s p50", ("seq",), lambda r: val(r, "cold", "MBps"), 0.5, False),
    ("re-watch TTFF warm p50 ms", ("mpv", "av"), lambda r: val(r, "warm", "ttffMs"), 0.5, True),
    ("re-watch seq warm MB/s p50", ("seq",), lambda r: val(r, "warm", "MBps"), 0.5, False),
]


def load(path):
    with open(path) as f:
        return [json.loads(line) for line in f if line.strip()]


def table(recs):
    """{(kind, profile, transport, args): {label: value}}"""
    groups = defaultdict(list)
    for r in recs:
        if r.get("kind") in ("mpv", "av", "seq"):
            groups[(r["kind"], r["profile"], r.get("transport", "nfs"), r.get("args", ""))].append(r)
    out = {}
    for key, rs in groups.items():
        row = {}
        for label, kinds, fn, q, _ in METRICS:
            if key[0] in kinds:
                v = pct([x for r in rs for x in fn(r)], q)
                if v is not None:
                    row[label] = v
        out[key] = row
    return out


def compare(base, new):
    lines = ["| cell | metric | baseline | new | delta | |", "|---|---|---|---|---|---|"]
    better = {m[0]: m[4] for m in METRICS}
    for key in sorted(new):
        for label, nv in new[key].items():
            bv = base.get(key, {}).get(label)
            cell = " ".join(p for p in key if p)
            if bv is None:
                lines.append(f"| {cell} | {label} | – | {nv:.1f} | new | |")
                continue
            d = (nv - bv) / bv * 100 if bv else 0.0
            good = d <= 0 if better[label] else d >= 0
            verdict = "same" if abs(d) < 5 else ("better" if good else "WORSE")
            lines.append(f"| {cell} | {label} | {bv:.1f} | {nv:.1f} | {d:+.0f}% | {verdict} |")
    return "\n".join(lines)


def main(argv):
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 64
    print(compare(table(load(argv[0])), table(load(argv[1]))))
    return 0


def _selfcheck():
    def rec(ttff, mbps=None, kind="mpv"):
        return {"kind": kind, "profile": "p", "transport": "nfs", "args": "0",
                "cold": {"ttffMs": ttff, "MBps": mbps, "seeks": [{"ms": ttff, "ok": True}]},
                "warm": {"ttffMs": ttff / 2, "MBps": mbps}}
    out = compare(table([rec(200), rec(220)]), table([rec(100), rec(110)]))
    assert "| -50% | better |" in out, out
    out = compare(table([rec(0, 10, "seq")]), table([rec(0, 5, "seq")]))
    assert "seq cold MB/s p50 | 10.0 | 5.0 | -50% | WORSE" in out, out


if __name__ == "__main__":
    if sys.argv[1:] == ["--selfcheck"]:
        _selfcheck()
        print("ok")
    else:
        sys.exit(main(sys.argv[1:]))
