#!/usr/bin/env bash
# Streaming benchmark on plans/validate.plan, then the summary tables and an
# optional diff against a baseline JSONL. Headless (no idle gate) but it spends
# real Drive bytes (BUDGET_GB, default 40): run by hand only.
#
#   tool/perf/run_stream_bench.sh <vpn on|off> <out.jsonl> [baseline.jsonl]
set -euo pipefail
cd "$(dirname "$0")/../.."

vpn="${1:?usage: run_stream_bench.sh <vpn on|off> <out.jsonl> [baseline.jsonl]}"
out="${2:?out.jsonl}"
baseline="${3:-}"
[[ -z "$baseline" || -s "$baseline" ]] || { echo "baseline $baseline missing or empty" >&2; exit 64; }

tool/stream_bench/run_bench.sh "$vpn" tool/stream_bench/plans/validate.plan "$out"
python3 -I tool/stream_bench/summarize.py "$out"
[[ -z "$baseline" ]] || python3 -I tool/perf/stream_compare.py "$baseline" "$out"
