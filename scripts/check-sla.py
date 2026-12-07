#!/usr/bin/env python3
"""
Validates Apache JMeter CSV/JTL results against SLA thresholds in config/sla-thresholds.json.
Supports writing a GitHub Actions Markdown Step Summary.
"""

import argparse
import csv
import json
import math
import sys
from collections import defaultdict
from pathlib import Path


def percentile(sorted_values: list[float], pct: float) -> float:
    if not sorted_values:
        return 0.0
    idx = max(0, min(len(sorted_values) - 1, math.ceil((pct / 100.0) * len(sorted_values)) - 1))
    return sorted_values[idx]


def main() -> int:
    parser = argparse.ArgumentParser(description="Validate JMeter JTL against SLA thresholds.")
    parser.add_argument("--jtl", required=True, help="Path to JMeter results.jtl (CSV format)")
    parser.add_argument("--config", default="config/sla-thresholds.json", help="Path to SLA JSON config")
    parser.add_argument("--profile", default="smoke", help="Load profile name")
    parser.add_argument("--markdown-summary", default="", help="Optional path to append Markdown summary")
    args = parser.parse_args()

    jtl_path = Path(args.jtl)
    if not jtl_path.exists():
        print(f"ERROR: JTL file not found: {jtl_path}", file=sys.stderr)
        return 1

    with open(args.config, "r", encoding="utf-8") as fh:
        cfg = json.load(fh)

    thresholds = dict(cfg.get("defaults", {}))
    thresholds.update(cfg.get("profiles", {}).get(args.profile, {}))

    elapsed_all: list[float] = []
    by_label: dict[str, dict] = defaultdict(lambda: {"elapsed": [], "errors": 0})
    min_ts = float("inf")
    max_end_ts = float("-inf")
    errors = 0

    with open(jtl_path, "r", encoding="utf-8", newline="") as fh:
        reader = csv.DictReader(fh)
        for row in reader:
            el = float(row["elapsed"])
            ts = float(row["timeStamp"])
            ok = str(row["success"]).strip().lower() == "true"
            label = row["label"]

            elapsed_all.append(el)
            by_label[label]["elapsed"].append(el)
            if not ok:
                errors += 1
                by_label[label]["errors"] += 1

            min_ts = min(min_ts, ts)
            max_end_ts = max(max_end_ts, ts + el)

    total = len(elapsed_all)
    if total == 0:
        print("ERROR: JTL file has 0 samples.", file=sys.stderr)
        return 1

    elapsed_all.sort()
    avg_ms = round(sum(elapsed_all) / total, 2)
    p90_ms = round(percentile(elapsed_all, 90), 2)
    p95_ms = round(percentile(elapsed_all, 95), 2)
    p99_ms = round(percentile(elapsed_all, 99), 2)
    err_pct = round((errors / total) * 100.0, 2)
    duration_s = max((max_end_ts - min_ts) / 1000.0, 0.001)
    rps = round(total / duration_s, 2)

    checks = [
        ("Error Rate (%)", err_pct, f"<= {thresholds['maxErrorRatePercent']}%", err_pct <= thresholds["maxErrorRatePercent"]),
        ("Avg Latency (ms)", avg_ms, f"<= {thresholds['maxAvgResponseMs']} ms", avg_ms <= thresholds["maxAvgResponseMs"]),
        ("P90 Latency (ms)", p90_ms, f"<= {thresholds['maxP90ResponseMs']} ms", p90_ms <= thresholds["maxP90ResponseMs"]),
        ("P95 Latency (ms)", p95_ms, f"<= {thresholds['maxP95ResponseMs']} ms", p95_ms <= thresholds["maxP95ResponseMs"]),
        ("P99 Latency (ms)", p99_ms, f"<= {thresholds['maxP99ResponseMs']} ms", p99_ms <= thresholds["maxP99ResponseMs"]),
        ("Throughput (req/s)", rps, f">= {thresholds['minThroughputRps']} req/s", rps >= thresholds["minThroughputRps"]),
    ]

    passed = all(c[3] for c in checks)

    md_lines = [
        f"## JMeter Performance Report (`{args.profile}`)",
        "",
        f"- **Status:** {'PASSED' if passed else 'FAILED'}",
        f"- **Total Samples:** {total} | **Errors:** {errors} ({err_pct}%) | **Duration:** {duration_s:.2f}s",
        "",
        "### SLA Gate Results",
        "| Metric | Actual | Threshold | Result |",
        "| --- | ---: | ---: | :---: |",
    ]
    for name, actual, limit, ok in checks:
        md_lines.append(f"| {name} | {actual} | {limit} | {'PASS' if ok else 'FAIL'} |")

    md_lines.extend([
        "",
        "### Per-Transaction Breakdown",
        "| Transaction / Sampler | Samples | Errors | Avg (ms) | P95 (ms) | P99 (ms) |",
        "| --- | ---: | ---: | ---: | ---: | ---: |",
    ])
    for label, stats in sorted(by_label.items()):
        vals = sorted(stats["elapsed"])
        l_avg = round(sum(vals) / len(vals), 2)
        l_p95 = round(percentile(vals, 95), 2)
        l_p99 = round(percentile(vals, 99), 2)
        md_lines.append(f"| {label} | {len(vals)} | {stats['errors']} | {l_avg} | {l_p95} | {l_p99} |")

    report_text = "\n".join(md_lines) + "\n"
    print(report_text)

    if args.markdown_summary:
        with open(args.markdown_summary, "a", encoding="utf-8") as fh:
            fh.write(report_text)

    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
