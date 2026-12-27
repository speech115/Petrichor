#!/usr/bin/env python3
"""Decide whether a failed CI run died of runner infrastructure, and rerun it.

Usage: rerun-infra-failures.py <owner/repo> <run id> [--attempt N] [--dry-run]
       rerun-infra-failures.py --self-test

GitHub regularly fails to hand out a macOS runner ("The job was not acquired
by Runner"), and the 3-core VM it does hand out sometimes times out inside
XCUITest itself. Neither says anything about the code. The failed jobs are
rerun only when EVERY failing required job is explained by one of the
signatures below; one real assertion, compiler error or audit finding keeps
the run red. `MAX_ATTEMPTS` bounds the reruns.
"""

import argparse
import json
import re
import subprocess
import sys

MAX_ATTEMPTS = 4

# Derived verdict, and a signal that never gates (see ci-summary.sh).
IGNORED_JOBS = {"CI Summary", "Benchmark (iOS)"}

NOT_ACQUIRED = "The job was not acquired by Runner"
INFRA = re.compile(
    r"Failed to launch <XCUIApplicationImpl.*Timed out while launching application"
    r"|Timed out while evaluating UI query"
    r"|Timed out while acquiring background assertion"
    r"|kAXErrorServerNotFound"
    r"|accessibilityAudit Code=-56",
    re.DOTALL,
)
# The runner's echo of the failing step; carries no cause of its own.
EXIT_CODE = re.compile(r"^Process completed with exit code \d+\.$")


def is_infra(conclusion, messages):
    """True when a failing job's error annotations are all infrastructure."""
    if any(m.startswith(NOT_ACQUIRED) for m in messages):
        return True
    if conclusion != "failure":
        return False
    causes = [m for m in messages if not EXIT_CODE.match(m.strip())]
    return bool(causes) and all(INFRA.search(m) for m in causes)


def verdict(jobs, attempt):
    """(rerun?, reason) for [(name, conclusion, error messages)]."""
    failed = [
        job for job in jobs
        if job[1] not in ("success", "skipped", "neutral") and job[0] not in IGNORED_JOBS
    ]
    if not failed:
        return False, "no failed required job"
    real = [name for name, conclusion, messages in failed if not is_infra(conclusion, messages)]
    if real:
        return False, "not infrastructure: " + ", ".join(real)
    names = ", ".join(name for name, _, _ in failed)
    if attempt >= MAX_ATTEMPTS:
        return False, f"infrastructure again after {attempt} attempts, giving up: {names}"
    return True, f"infrastructure only: {names}"


def gh_api(path, jq):
    out = subprocess.run(
        ["gh", "api", "--paginate", path, "-q", jq], check=True, capture_output=True, text=True
    ).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip()]


def load_jobs(repo, run_id, attempt):
    jobs = gh_api(
        f"repos/{repo}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100",
        ".jobs[] | {id, name, conclusion} | tojson",
    )
    loaded = []
    for job in jobs:
        messages = []
        if job["conclusion"] not in ("success", "skipped", "neutral") and job["name"] not in IGNORED_JOBS:
            messages = gh_api(
                f"repos/{repo}/check-runs/{job['id']}/annotations?per_page=100",
                '.[] | select(.annotation_level == "failure") | .message | tojson',
            )
        loaded.append((job["name"], job["conclusion"], messages))
    return loaded


def self_test():
    exit_code = "Process completed with exit code 65."
    launch = "    testHome, Failed to launch <XCUIApplicationImpl: 0x1 app> via Xcode: Timed out while launching application via Xcode."
    query = "    testNowPlaying, Failed to get matching snapshots: Timed out while evaluating UI query."
    audit = '    testTrackList, failed: caught error: "Error Domain=com.apple.xcode.xctest.accessibilityAudit Code=-56 "Audit failed"'
    contrast = "    testSettings, Contrast failed"
    lost = NOT_ACQUIRED + " of type hosted even after multiple attempts"
    summary = ("CI Summary", "failure", [])
    cases = [
        ("runner never came", [("iOS Build", "cancelled", [lost]), summary], 1, True),
        ("launch timeout", [("a11y", "failure", [launch, exit_code]), summary], 1, True),
        ("query and audit timeouts", [("a11y", "failure", [query, audit, exit_code])], 2, True),
        ("real finding", [("a11y", "failure", [contrast, exit_code])], 1, False),
        ("real finding next to a timeout", [("a11y", "failure", [query, contrast, exit_code])], 1, False),
        ("real finding next to a lost runner", [("a11y", "failure", [contrast]), ("unit", "cancelled", [lost])], 1, False),
        ("no stated cause", [("iOS Build", "failure", [exit_code])], 1, False),
        ("superseded run", [("a11y", "cancelled", ["Canceling since a higher priority waiting request exists"])], 1, False),
        ("only the benchmark", [("Benchmark (iOS)", "failure", [exit_code])], 1, False),
        ("attempts used up", [("a11y", "failure", [launch])], MAX_ATTEMPTS, False),
    ]
    wrong = [name for name, jobs, attempt, expected in cases if verdict(jobs, attempt)[0] != expected]
    if wrong:
        print("rerun-infra-failures self-test FAILED: " + ", ".join(wrong), file=sys.stderr)
        return 1
    print(f"rerun-infra-failures self-test passed ({len(cases)} cases).")
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("repo", nargs="?")
    parser.add_argument("run_id", nargs="?")
    parser.add_argument("--attempt", type=int, default=1)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.repo or not args.run_id:
        parser.error("repo and run id are required")
    rerun, reason = verdict(load_jobs(args.repo, args.run_id, args.attempt), args.attempt)
    print(f"run {args.run_id} attempt {args.attempt}: {'rerun' if rerun else 'leave'} ({reason})")
    if rerun and not args.dry_run:
        subprocess.run(
            ["gh", "api", "-X", "POST", f"repos/{args.repo}/actions/runs/{args.run_id}/rerun-failed-jobs"],
            check=True,
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
