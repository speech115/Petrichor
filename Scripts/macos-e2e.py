#!/usr/bin/env python3
"""Reproducible isolated macOS E2E smoke runner using cua-driver (background, no focus steal).

Launches a built `Petrichor.app/Contents/MacOS/Petrichor` binary inside an
isolated `CFFIXED_USER_HOME` directory (never modifying ~/Library/Application Support
or ~/Library/Preferences), drives the core user journey in Light and Dark mode,
tests `1000x650` window resize and playback relaunch restore, captures window
screenshots and an optional scroll video, and optionally runs `check-e2e-frames.py`.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def run_cua(tool: str, args: dict, *, screenshot_out: Path | None = None) -> dict:
    cmd = ["cua-driver", "call", tool, json.dumps(args)]
    if screenshot_out is not None:
        screenshot_out.parent.mkdir(parents=True, exist_ok=True)
        cmd.extend(["--screenshot-out-file", str(screenshot_out)])
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"cua-driver {tool} failed ({proc.returncode}): {proc.stderr.strip()}")
    if not proc.stdout.strip():
        return {}
    return json.loads(proc.stdout)


def extract_structured(resp: dict) -> dict:
    if isinstance(resp, dict) and "structuredContent" in resp and isinstance(resp["structuredContent"], dict):
        return resp["structuredContent"]
    return resp if isinstance(resp, dict) else {}


def find_default_app() -> Path | None:
    cache_root = Path.home() / "Library/Caches/Petrichor"
    candidates = sorted(
        list(cache_root.glob("dd-*/Build/Products/Release/Petrichor.app"))
        + list(cache_root.glob("dd-*/Build/Products/Debug/Petrichor.app")),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    return candidates[0] if candidates else None


def wait_for_window(pid: int, session: str, timeout_s: float = 20.0) -> tuple[int, dict]:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        resp = extract_structured(run_cua("list_windows", {"pid": pid, "session": session}))
        windows = resp.get("windows") or []
        normal = [
            w for w in windows
            if w.get("layer") == 0 and w.get("kind") != "window_sharing_indicator"
            and (w.get("bounds") or {}).get("width", 0) >= 300
        ]
        if normal:
            return int(normal[0]["window_id"]), normal[0]
        time.sleep(0.4)
    raise RuntimeError(f"Timed out waiting for Petrichor window (pid={pid})")


def snapshot_window(
    pid: int,
    window_id: int,
    session: str,
    *,
    screenshot_out: Path | None = None,
    query: str | None = None,
) -> dict:
    payload: dict = {
        "pid": pid,
        "window_id": window_id,
        "tree_format": "elements",
        "max_elements": 600,
        "session": session,
    }
    if query:
        payload["query"] = query
    return extract_structured(run_cua("get_window_state", payload, screenshot_out=screenshot_out))


def find_element_token(state: dict, candidates: list[str], *, roles: set[str] | None = None) -> str | None:
    elements = state.get("elements") or []
    lowered = [c.lower() for c in candidates]
    for needle in lowered:
        for el in elements:
            role = (el.get("role") or "").lower()
            if roles and role not in roles:
                continue
            text = " ".join(
                str(el.get(k) or "") for k in ("label", "value", "automation_id")
            ).lower()
            if needle in text and el.get("element_token"):
                return str(el["element_token"])
    return None


def click_any(pid: int, window_id: int, session: str, candidates: list[str], *, wait_s: float = 0.8) -> bool:
    state = snapshot_window(pid, window_id, session)
    token = find_element_token(state, candidates)
    if not token:
        return False
    run_cua("click", {"element_token": token, "session": session})
    time.sleep(wait_s)
    return True


def prepare_isolated_home(home_dir: Path, seed_home: Path | None, color_mode: str) -> None:
    app_support = home_dir / "Library/Application Support/org.Petrichor"
    prefs_dir = home_dir / "Library/Preferences"
    app_support.mkdir(parents=True, exist_ok=True)
    prefs_dir.mkdir(parents=True, exist_ok=True)
    if seed_home is not None:
        seed_support = seed_home / "Library/Application Support/org.Petrichor"
        if seed_support.exists():
            shutil.copytree(seed_support, app_support, dirs_exist_ok=True)
        seed_plist = seed_home / "Library/Preferences/org.Petrichor.plist"
        if seed_plist.exists():
            shutil.copy2(seed_plist, prefs_dir / "org.Petrichor.plist")
    plist_path = prefs_dir / "org.Petrichor.plist"
    subprocess.run(
        ["defaults", "write", str(plist_path), "colorMode", "-string", color_mode],
        check=False,
    )


def launch_isolated(app_path: Path, home_dir: Path, color_mode: str, language: str = "en") -> subprocess.Popen:
    binary = app_path / "Contents/MacOS/Petrichor"
    if not binary.exists():
        raise FileNotFoundError(f"Petrichor binary not found at {binary}")
    env = os.environ.copy()
    env["CFFIXED_USER_HOME"] = str(home_dir)
    args = [
        str(binary),
        "-colorMode", color_mode,
        "-AppleLanguages", f"({language})",
    ]
    return subprocess.Popen(args, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run_mode_journey(
    app_path: Path,
    out_dir: Path,
    color_mode: str,
    seed_home: Path | None,
    *,
    record_scroll_video: bool,
) -> dict:
    mode_tag = color_mode.lower()
    shots_dir = out_dir / f"{mode_tag}_screenshots"
    shots_dir.mkdir(parents=True, exist_ok=True)
    isolated_home = out_dir / f"isolated_home_{mode_tag}"
    prepare_isolated_home(isolated_home, seed_home, color_mode)

    session = f"petrichor-macos-e2e-{mode_tag}-{os.getpid()}"
    proc = launch_isolated(app_path, isolated_home, color_mode)
    captured: list[str] = []
    video_path: str | None = None

    try:
        wid, _ = wait_for_window(proc.pid, session)
        time.sleep(1.5)

        def snap(name: str) -> dict:
            path = shots_dir / f"{mode_tag}_{name}.png"
            st = snapshot_window(proc.pid, wid, session, screenshot_out=path)
            captured.append(str(path))
            return st

        snap("01_home")

        for label, candidates in [
            ("02_discover", ["Discover", "Открытия"]),
            ("03_artists", ["Artists", "Артисты"]),
            ("04_albums", ["Albums", "Альбомы"]),
            ("05_all_tracks", ["Songs", "All Songs", "Все треки"]),
            ("06_favorites", ["Favorites", "Favorite Songs", "Любимые песни"]),
        ]:
            if click_any(proc.pid, wid, session, candidates, wait_s=1.0):
                snap(label)

        # Scroll video capture on the active table/grid
        if record_scroll_video:
            rec_dir = out_dir / f"{mode_tag}_video"
            rec_dir.mkdir(parents=True, exist_ok=True)
            try:
                run_cua(
                    "start_recording",
                    {
                        "output_dir": str(rec_dir),
                        "record_video": True,
                        "include_accessibility_tree": False,
                        "session": session,
                    },
                )
                state = snapshot_window(proc.pid, wid, session)
                scroll_token = find_element_token(state, ["Songs", "Tracks", "Albums", "Table", "Scroll"])
                scroll_args = {"pid": proc.pid, "direction": "down", "amount": 12, "session": session}
                if scroll_token:
                    scroll_args["element_token"] = scroll_token
                for _ in range(4):
                    run_cua("scroll", scroll_args)
                    time.sleep(0.35)
                stop_resp = extract_structured(run_cua("stop_recording", {"session": session}))
                if stop_resp.get("last_video_path"):
                    video_path = str(stop_resp["last_video_path"])
                snap("07_scrolled")
            except RuntimeError as exc:
                print(f"warning: video recording skipped ({exc})", file=sys.stderr)

        # Resize window to 1000x650 and capture layout check
        run_cua("set_window_frame", {"pid": proc.pid, "window_id": wid, "width": 1000, "height": 650, "session": session})
        time.sleep(0.8)
        snap("08_resized_1000x650")

        # Relaunch restore check
        proc.terminate()
        proc.wait(timeout=10)
        proc = launch_isolated(app_path, isolated_home, color_mode)
        wid, _ = wait_for_window(proc.pid, session)
        time.sleep(1.5)
        snap("09_relaunch_restore")

    finally:
        try:
            run_cua("end_session", {"session": session})
        except RuntimeError:
            pass
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()

    return {
        "mode": color_mode,
        "screenshots": captured,
        "video": video_path,
        "isolated_home": str(isolated_home),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Isolated macOS E2E smoke harness via cua-driver.")
    parser.add_argument("--app", type=Path, default=None, help="Path to Petrichor.app (auto-detected if omitted)")
    parser.add_argument("--seed-home", type=Path, default=None, help="Optional isolated home to copy DB/preferences from")
    parser.add_argument("--out-dir", type=Path, default=None, help="Output directory for screenshots/videos")
    parser.add_argument("--modes", nargs="+", default=["Light", "Dark"], choices=["Light", "Dark"], help="Color modes to run")
    parser.add_argument("--no-video", action="store_true", help="Skip ScreenCaptureKit scroll video capture")
    parser.add_argument("--verify", action="store_true", help="Run Scripts/check-e2e-frames.py --strict on artifacts")
    parser.add_argument("--dry-run", action="store_true", help="Resolve app path and print plan without launching")
    args = parser.parse_args()

    app_path = args.app or find_default_app()
    if app_path is None or not app_path.exists():
        print("error: Petrichor.app not found. Build with `./Scripts/xc.sh build-mac` or pass --app.", file=sys.stderr)
        return 1

    out_dir = args.out_dir or Path(tempfile.mkdtemp(prefix="petrichor-macos-e2e-"))
    out_dir.mkdir(parents=True, exist_ok=True)

    if args.dry_run:
        print(json.dumps({
            "app": str(app_path),
            "out_dir": str(out_dir),
            "modes": args.modes,
            "seed_home": str(args.seed_home) if args.seed_home else None,
            "record_video": not args.no_video,
        }, indent=2))
        return 0

    results = []
    for mode in args.modes:
        results.append(
            run_mode_journey(
                app_path,
                out_dir,
                mode,
                args.seed_home,
                record_scroll_video=not args.no_video,
            )
        )

    summary_path = out_dir / "macos_e2e_summary.json"
    summary_path.write_text(json.dumps({"app": str(app_path), "runs": results}, indent=2), encoding="utf-8")
    print(f"macOS E2E summary written to {summary_path}")

    if args.verify:
        checker = Path(__file__).resolve().parent / "check-e2e-frames.py"
        artifacts: list[str] = []
        for r in results:
            artifacts.extend(r["screenshots"])
            if r["video"]:
                artifacts.append(r["video"])
        if artifacts:
            subprocess.run(
                [sys.executable, str(checker), *artifacts, "--strict", "--json-out", str(out_dir / "frame_check.json")],
                check=True,
            )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
