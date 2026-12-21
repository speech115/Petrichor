#!/usr/bin/env python3
"""Automated macOS performance gate runner and parser.

Runs `./Scripts/xc.sh test-mac -only-testing:PetrichorTests/MacPerfGateTests`
with `PETRICHOR_MAC_PERF=1` (and `TEST_RUNNER_PETRICHOR_MAC_PERF=1`), parses
`[MacPerfGate]` metric lines, verifies every threshold, and ensures none of
the heavy gate tests were silently skipped.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

METRIC_RE = re.compile(
    r"\[MacPerfGate\]\s+metric=([^\s]+)\s+value=([0-9.]+)\s+budget=([0-9.]+)\s+unit=([^\s]+)"
)
SKIPPED_RE = re.compile(r"Test .*?(?:MacPerfGateTests|Gate).*?skipped", re.IGNORECASE)

EXPECTED_METRICS = {
    "db_playlist_load_ms",
    "db_home_feed_ms",
    "db_fts_search_ms",
    "tracktable_60_noop_updates_ms",
    "tracktable_20_playback_switches_ms",
    "tracktable_scroll_sweep_ms",
    "playback_state_json_bytes",
    "playback_state_roundtrip_ms",
    "cold_db_restore_2200_ms",
    "footprint_delta_2200_mb",
    "footprint_total_mb",
}


def parse_metrics(log_text: str) -> tuple[list[dict], list[str]]:
    metrics: list[dict] = []
    skipped: list[str] = []
    for line in log_text.splitlines():
        if m := METRIC_RE.search(line):
            name, val_s, budget_s, unit = m.groups()
            value = float(val_s)
            budget = float(budget_s)
            metrics.append({
                "metric": name,
                "value": value,
                "budget": budget,
                "unit": unit,
                "status": "ok" if value < budget else "OVER",
            })
        elif SKIPPED_RE.search(line):
            skipped.append(line.strip())
    return metrics, skipped


def format_table(metrics: list[dict]) -> str:
    rows = [
        f"| {m['metric']} | {m['value']:.2f} {m['unit']} | {m['budget']:.2f} {m['unit']} | {m['status']} |"
        for m in metrics
    ]
    return "\n".join([
        "| Metric | Observed | Budget | Status |",
        "|---|---|---|---|",
        *rows,
    ])


def main() -> int:
    parser = argparse.ArgumentParser(description="Run and verify macOS MacPerfGateTests.")
    parser.add_argument("--parse-log", type=Path, default=None, help="Parse an existing test log instead of running xc.sh")
    parser.add_argument("--json-out", type=Path, default=None, help="Optional JSON report path")
    parser.add_argument("--configuration", default="Debug", choices=["Debug", "Release"], help="Build configuration")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    exit_code = 0

    if args.parse_log is not None:
        log_text = args.parse_log.read_text(encoding="utf-8", errors="replace")
    else:
        env = os.environ.copy()
        env["PETRICHOR_MAC_PERF"] = "1"
        env["TEST_RUNNER_PETRICHOR_MAC_PERF"] = "1"
        cmd = [
            str(repo_root / "Scripts" / "xc.sh"),
            "test-mac",
            "-configuration",
            args.configuration,
            "-only-testing:PetrichorTests/MacPerfGateTests",
        ]
        proc = subprocess.run(
            cmd,
            cwd=repo_root,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            check=False,
        )
        log_text = proc.stdout
        exit_code = proc.returncode
        print(log_text)

    metrics, skipped = parse_metrics(log_text)
    seen_names = {m["metric"] for m in metrics}
    missing = sorted(EXPECTED_METRICS - seen_names)
    over_budget = [m for m in metrics if m["status"] != "ok"]

    if metrics:
        table = format_table(metrics)
        print("\n## macOS Performance Gate\n")
        print(table)
        summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary_path:
            with open(summary_path, "a", encoding="utf-8") as f:
                f.write("## macOS Performance Gate\n\n" + table + "\n")

    if args.json_out is not None:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(
            json.dumps(
                {
                    "exit_code": exit_code,
                    "metrics": metrics,
                    "missing": missing,
                    "skipped": skipped,
                    "over_budget": over_budget,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

    failures: list[str] = []
    if exit_code != 0:
        failures.append(f"xcodebuild exited with code {exit_code}")
    if skipped:
        failures.append(f"Gate tests were skipped under PETRICHOR_MAC_PERF=1: {skipped}")
    if missing:
        failures.append(f"Missing expected [MacPerfGate] metrics: {', '.join(missing)}")
    for item in over_budget:
        failures.append(f"{item['metric']}: {item['value']:.2f} {item['unit']} >= {item['budget']:.2f} {item['unit']}")

    if failures:
        for f_msg in failures:
            print(f"::error::{f_msg}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
