#!/usr/bin/env python3
"""Fast (<1s) structural manifest for refactoring targets in Petrichor.

Scans Swift files for large files, untyped Any/[String: Any] usage, and
clusters of `@State private var` Bool/Optional properties. With `--lint`, runs
`swiftlint lint --reporter json --quiet` once and summarizes top offenders.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import subprocess
import sys
from collections import Counter

DEFAULT_DIRS = ("Application", "Core", "iOS", "Managers", "Models", "Utilities", "Views")
EXCLUDED_PARTS = frozenset({".git", ".build", "DerivedData", ".scratch", ".spm"})

ANY_DICT_RE = re.compile(r"\[\s*String\s*:\s*Any\s*\]|as\?\s*\[\s*\[\s*String\s*:\s*Any\s*\]\s*\]|:\s*Any\b\??(?!\w)")
STATE_PROP_RE = re.compile(
    r"^\s*@State\s+(?:private\s+)?var\s+(\w+)\s*(?::\s*([^={]+))?(?:=\s*(.+))?$"
)


def strip_comment(line: str) -> str:
    idx = line.find("//")
    return line if idx == -1 else line[:idx]


def is_bool_or_optional_state(type_ann: str | None, default_expr: str | None) -> bool:
    if type_ann:
        t = type_ann.strip()
        if t == "Bool" or t.endswith("?"):
            return True
    if default_expr:
        d = default_expr.strip()
        if d in ("true", "false", "nil"):
            return True
    return False


def iter_swift_files(root: pathlib.Path, dirs: list[str]) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    for d in dirs:
        target = root / d
        if not target.exists():
            continue
        if target.is_file() and target.suffix == ".swift":
            files.append(target)
            continue
        for p in sorted(target.rglob("*.swift")):
            if any(part in EXCLUDED_PARTS for part in p.parts):
                continue
            files.append(p)
    return files


def scan_repo(root: pathlib.Path, dirs: list[str], min_lines: int, min_state: int) -> dict:
    large_files: list[dict] = []
    any_hits: list[dict] = []
    state_clusters: list[dict] = []

    for path in iter_swift_files(root, dirs):
        rel = path.relative_to(root).as_posix()
        lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()
        n_lines = len(lines)
        if n_lines > min_lines:
            large_files.append({"file": rel, "lines": n_lines})

        state_vars: list[str] = []
        for lineno, raw in enumerate(lines, 1):
            code = strip_comment(raw)
            if not code.strip():
                continue
            if ANY_DICT_RE.search(code):
                any_hits.append({"file": rel, "line": lineno, "text": code.strip()[:120]})
            if m := STATE_PROP_RE.match(code):
                name, type_ann, default_expr = m.groups()
                if is_bool_or_optional_state(type_ann, default_expr):
                    state_vars.append(f"{lineno}:{name}")

        if len(state_vars) >= min_state:
            state_clusters.append({"file": rel, "count": len(state_vars), "vars": state_vars})

    large_files.sort(key=lambda x: (-x["lines"], x["file"]))
    state_clusters.sort(key=lambda x: (-x["count"], x["file"]))
    return {
        "large_files": large_files,
        "any_hits": any_hits,
        "state_clusters": state_clusters,
    }


def collect_lint(root: pathlib.Path, dirs: list[str]) -> dict:
    cmd = ["swiftlint", "lint", "--reporter", "json", "--quiet", *dirs]
    proc = subprocess.run(cmd, cwd=root, capture_output=True, text=True, check=False)
    try:
        items = json.loads(proc.stdout or "[]")
    except json.JSONDecodeError:
        return {"error": proc.stderr.strip() or "Failed to parse swiftlint JSON"}

    by_file: Counter[str] = Counter()
    by_rule: Counter[str] = Counter()
    errors = 0
    for item in items:
        fpath = item.get("file", "")
        try:
            rel = pathlib.Path(fpath).relative_to(root).as_posix()
        except ValueError:
            rel = fpath
        by_file[rel] += 1
        by_rule[item.get("rule_id", "unknown")] += 1
        if item.get("severity") == "Error":
            errors += 1

    return {
        "total": len(items),
        "errors": errors,
        "top_files": [{"file": f, "count": c} for f, c in by_file.most_common(15)],
        "top_rules": [{"rule": r, "count": c} for r, c in by_rule.most_common(15)],
    }


def print_markdown(report: dict, min_lines: int, min_state: int) -> None:
    large = report["large_files"]
    any_hits = report["any_hits"]
    states = report["state_clusters"]

    print(f"## Files > {min_lines} lines ({len(large)})")
    for item in large[:30]:
        print(f"- `{item['file']}`: {item['lines']} lines")
    if len(large) > 30:
        print(f"- ... and {len(large) - 30} more")

    print(f"\n## Untyped Any / [String: Any] hits ({len(any_hits)})")
    for hit in any_hits[:40]:
        print(f"- `{hit['file']}:{hit['line']}` — `{hit['text']}`")
    if len(any_hits) > 40:
        print(f"- ... and {len(any_hits) - 40} more")

    print(f"\n## @State Bool/Optional clusters >= {min_state} ({len(states)})")
    for cl in states[:25]:
        print(f"- `{cl['file']}` ({cl['count']}): {', '.join(cl['vars'])}")

    if "lint" in report:
        lint = report["lint"]
        print("\n## SwiftLint summary")
        if "error" in lint:
            print(f"- Error: {lint['error']}")
        else:
            print(f"- Total: {lint['total']} (errors: {lint['errors']})")
            for f in lint["top_files"]:
                print(f"  - `{f['file']}`: {f['count']}")
            print("- Top rules: " + ", ".join(f"{r['rule']}={r['count']}" for r in lint["top_rules"][:10]))


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate compact refactor manifest.")
    parser.add_argument("dirs", nargs="*", default=list(DEFAULT_DIRS), help="Directories or files to scan")
    parser.add_argument("--min-lines", type=int, default=300)
    parser.add_argument("--min-state", type=int, default=3)
    parser.add_argument("--lint", action="store_true", help="Also summarize swiftlint JSON output")
    parser.add_argument("--json", action="store_true", help="Emit JSON instead of Markdown")
    args = parser.parse_args()

    root = pathlib.Path(__file__).resolve().parent.parent
    report = scan_repo(root, args.dirs, args.min_lines, args.min_state)
    if args.lint:
        report["lint"] = collect_lint(root, args.dirs)

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print_markdown(report, args.min_lines, args.min_state)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
