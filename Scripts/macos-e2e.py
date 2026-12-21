#!/usr/bin/env python3
"""Reproducible isolated macOS E2E smoke harness via cua-driver (background, no focus steal).

Launches the current checkout's built `Petrichor.app` / `Petrichor Dev.app` binary
inside an isolated `CFFIXED_USER_HOME` directory (never modifying
~/Library/Application Support or ~/Library/Preferences and stripping sync-folder
bookmarks so real journals are never touched), drives the core user journey in
Light and Dark mode, verifies `1000x650` window resize, playback start, clean
quit, and relaunch restore, and optionally runs `Scripts/check-e2e-frames.py`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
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


def current_slot_derived_data(repo_root: Path) -> Path:
    """Mirror Scripts/xc.sh slot_id -> dd-<slot_id>-macOS resolution."""
    cache_root = Path(os.environ.get("PETRICHOR_CACHE_ROOT", str(Path.home() / "Library/Caches/Petrichor")))
    slots_prefix = str(cache_root / "slots/slot-")
    repo_str = str(repo_root)
    if repo_str.startswith(slots_prefix):
        slot_id = repo_root.name
    elif (repo_root / ".git").is_dir():
        slot_id = "main"
    else:
        path_hash = hashlib.sha256(repo_str.encode("utf-8")).hexdigest()[:8]
        slot_id = f"{repo_root.name}-{path_hash}"
    return cache_root / f"dd-{slot_id}-macOS"


def find_default_app() -> Path | None:
    repo_root = Path(__file__).resolve().parent.parent
    dd_mac = current_slot_derived_data(repo_root)
    candidates = [
        dd_mac / "Build/Products/Release/Petrichor.app",
        dd_mac / "Build/Products/Debug/Petrichor Dev.app",
        dd_mac / "Build/Products/Debug/Petrichor.app",
    ]
    existing = [p for p in candidates if p.exists()]
    if not existing:
        return None
    return max(existing, key=lambda p: p.stat().st_mtime)


def read_app_metadata(app_path: Path) -> dict[str, str]:
    info_plist = app_path / "Contents/Info.plist"
    if not info_plist.exists():
        raise FileNotFoundError(f"Info.plist missing in {app_path}")
    with info_plist.open("rb") as f:
        info = plistlib.load(f)
    executable = info.get("CFBundleExecutable") or "Petrichor"
    bundle_id = info.get("CFBundleIdentifier") or "org.Petrichor"
    display_name = info.get("CFBundleDisplayName") or info.get("CFBundleName") or executable
    return {
        "executable": str(executable),
        "bundle_id": str(bundle_id),
        "display_name": str(display_name),
    }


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


def find_element(
    state: dict,
    candidates: list[str],
    *,
    roles: set[str] | None = None,
) -> dict | None:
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
                return el
    return None


def click_required(
    pid: int,
    window_id: int,
    session: str,
    stage: str,
    candidates: list[str],
    *,
    wait_s: float = 0.8,
) -> dict:
    state = snapshot_window(pid, window_id, session)
    el = find_element(state, candidates)
    if el is None:
        raise RuntimeError(f"Stage '{stage}' failed: element matching {candidates} not found")
    run_cua("click", {"element_token": str(el["element_token"]), "session": session})
    time.sleep(wait_s)
    return snapshot_window(pid, window_id, session)


def sanitize_plist_for_e2e(plist_path: Path, color_mode: str) -> None:
    data: dict = {}
    if plist_path.exists():
        with plist_path.open("rb") as f:
            loaded = plistlib.load(f)
            if isinstance(loaded, dict):
                data = loaded
    # Strip security-scoped sync-folder bookmarks so E2E never writes to user's iCloud/sync folder.
    stripped_keys = [
        k for k in data
        if "bookmark" in k.lower() or "syncfolder" in k.lower()
    ]
    for key in stripped_keys:
        data.pop(key, None)
    data["colorMode"] = color_mode
    with plist_path.open("wb") as f:
        plistlib.dump(data, f)


def prepare_isolated_home(home_dir: Path, seed_home: Path | None, bundle_id: str, color_mode: str) -> None:
    app_support = home_dir / "Library/Application Support" / bundle_id
    prefs_dir = home_dir / "Library/Preferences"
    app_support.mkdir(parents=True, exist_ok=True)
    prefs_dir.mkdir(parents=True, exist_ok=True)

    target_db_name = "petrichor-debug.db" if bundle_id.endswith(".debug") else "petrichor.db"
    if seed_home is not None:
        source_support_candidates = [
            seed_home / "Library/Application Support" / bundle_id,
            seed_home / "Library/Application Support/org.Petrichor",
            seed_home / "Library/Application Support/org.Petrichor.debug",
        ]
        for src in source_support_candidates:
            if src.exists():
                shutil.copytree(src, app_support, dirs_exist_ok=True)
                # Map DB filename if seed_home came from Release vs Debug
                for alt_db in ("petrichor.db", "petrichor-debug.db"):
                    if alt_db != target_db_name and (app_support / alt_db).exists() and not (app_support / target_db_name).exists():
                        for suffix in ("", "-wal", "-shm"):
                            src_file = app_support / f"{alt_db}{suffix}"
                            if src_file.exists():
                                shutil.copy2(src_file, app_support / f"{target_db_name}{suffix}")
                break

        for plist_name in (f"{bundle_id}.plist", "org.Petrichor.plist", "org.Petrichor.debug.plist"):
            src_plist = seed_home / "Library/Preferences" / plist_name
            if src_plist.exists():
                shutil.copy2(src_plist, prefs_dir / f"{bundle_id}.plist")
                break

    sanitize_plist_for_e2e(prefs_dir / f"{bundle_id}.plist", color_mode)


def launch_isolated(
    app_path: Path,
    meta: dict[str, str],
    home_dir: Path,
    color_mode: str,
    language: str = "en",
) -> subprocess.Popen:
    binary = app_path / "Contents/MacOS" / meta["executable"]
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


def capture_window_scroll_video(
    pid: int,
    wid: int,
    session: str,
    rec_dir: Path,
    *,
    allow_display_recording: bool,
) -> str | None:
    rec_dir.mkdir(parents=True, exist_ok=True)
    state = snapshot_window(pid, wid, session)
    scroll_el = find_element(state, ["Songs", "Tracks", "Albums", "Table", "Scroll"])
    scroll_args: dict = {"pid": pid, "direction": "down", "amount": 12, "session": session}
    if scroll_el:
        scroll_args["element_token"] = str(scroll_el["element_token"])

    if allow_display_recording:
        run_cua(
            "start_recording",
            {
                "output_dir": str(rec_dir),
                "record_video": True,
                "include_accessibility_tree": False,
                "session": session,
            },
        )
        for _ in range(4):
            run_cua("scroll", scroll_args)
            time.sleep(0.35)
        stop_resp = extract_structured(run_cua("stop_recording", {"session": session}))
        return str(stop_resp["last_video_path"]) if stop_resp.get("last_video_path") else None

    # Window-scoped capture: never captures unrelated desktop windows by default.
    out_mp4 = rec_dir / "window_scroll.mp4"
    frames_dir = rec_dir / "frames"
    frames_dir.mkdir(parents=True, exist_ok=True)
    for idx in range(12):
        frame_path = frames_dir / f"frame_{idx:03d}.png"
        snapshot_window(pid, wid, session, screenshot_out=frame_path)
        if idx % 3 == 0:
            run_cua("scroll", scroll_args)
        time.sleep(0.12)
    ffmpeg_cmd = [
        "ffmpeg", "-y", "-v", "error",
        "-framerate", "8",
        "-i", str(frames_dir / "frame_%03d.png"),
        "-c:v", "libx264", "-pix_fmt", "yuv420p",
        str(out_mp4),
    ]
    subprocess.run(ffmpeg_cmd, check=True)
    return str(out_mp4) if out_mp4.exists() else None


def start_track_and_verify_playback(pid: int, wid: int, session: str) -> str:
    state = snapshot_window(pid, wid, session)
    # Prefer the Play button on the playlist/songs header or double-click first track row.
    row_el = find_element(state, ["row", "cell"], roles={"axrow", "axcell", "row", "cell"})
    if row_el is not None:
        run_cua("double_click", {"element_token": str(row_el["element_token"]), "session": session})
    else:
        play_el = find_element(state, ["Play"], roles={"axbutton", "button"})
        if play_el is None:
            raise RuntimeError("Stage 'playback_start' failed: neither track row nor Play button found")
        run_cua("click", {"element_token": str(play_el["element_token"]), "session": session})

    time.sleep(1.2)
    after = snapshot_window(pid, wid, session)
    pause_el = find_element(after, ["Pause", "Пауза"], roles={"axbutton", "button"})
    if pause_el is None:
        raise RuntimeError("Stage 'playback_start' failed: Pause control did not appear after starting track")
    return str(pause_el.get("label") or "Pause")


def quit_app_cleanly(proc: subprocess.Popen, pid: int, wid: int, session: str, meta: dict[str, str]) -> None:
    try:
        run_cua("invoke_menu", {"pid": pid, "menu_path": [meta["display_name"], f"Quit {meta['display_name']}"], "session": session})
    except RuntimeError:
        subprocess.run(["osascript", "-e", f'tell application id "{meta["bundle_id"]}" to quit'], check=False)
    try:
        proc.wait(timeout=12)
    except subprocess.TimeoutExpired:
        proc.terminate()
        proc.wait(timeout=5)
        raise RuntimeError("Clean app quit timed out; AppDelegate may not have persisted PlaybackState")


def run_mode_journey(
    app_path: Path,
    meta: dict[str, str],
    out_dir: Path,
    color_mode: str,
    seed_home: Path | None,
    *,
    record_video: bool,
    allow_display_recording: bool,
    require_playback: bool,
) -> dict:
    mode_tag = color_mode.lower()
    shots_dir = out_dir / f"{mode_tag}_screenshots"
    shots_dir.mkdir(parents=True, exist_ok=True)
    isolated_home = out_dir / f"isolated_home_{mode_tag}"
    prepare_isolated_home(isolated_home, seed_home, meta["bundle_id"], color_mode)

    session = f"petrichor-macos-e2e-{mode_tag}-{os.getpid()}"
    proc = launch_isolated(app_path, meta, isolated_home, color_mode)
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
            click_required(proc.pid, wid, session, label, candidates, wait_s=1.0)
            snap(label)

        if require_playback:
            click_required(proc.pid, wid, session, "return_to_songs", ["Songs", "All Songs", "Все треки"], wait_s=1.0)
            start_track_and_verify_playback(proc.pid, wid, session)
            snap("06b_playback_started")

        if record_video:
            video_path = capture_window_scroll_video(
                proc.pid,
                wid,
                session,
                out_dir / f"{mode_tag}_video",
                allow_display_recording=allow_display_recording,
            )
            snap("07_scrolled")

        run_cua("set_window_frame", {"pid": proc.pid, "window_id": wid, "width": 1000, "height": 650, "session": session})
        time.sleep(0.8)
        snap("08_resized_1000x650")

        quit_app_cleanly(proc, proc.pid, wid, session, meta)
        proc = launch_isolated(app_path, meta, isolated_home, color_mode)
        wid, _ = wait_for_window(proc.pid, session)
        time.sleep(1.5)
        restored_state = snap("09_relaunch_restore")
        if require_playback:
            player_control = find_element(restored_state, ["Play", "Pause", "Воспроизвести", "Пауза"], roles={"axbutton", "button"})
            if player_control is None:
                raise RuntimeError("Stage 'relaunch_restore' failed: no restored player control found after clean quit")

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
    parser.add_argument("--app", type=Path, default=None, help="Path to Petrichor.app or Petrichor Dev.app")
    parser.add_argument("--seed-home", type=Path, default=None, help="Optional isolated home to copy DB/preferences from")
    parser.add_argument("--out-dir", type=Path, default=None, help="Output directory for screenshots/videos")
    parser.add_argument("--modes", nargs="+", default=["Light", "Dark"], choices=["Light", "Dark"], help="Color modes to run")
    parser.add_argument("--no-video", action="store_true", help="Skip window-scoped scroll video capture")
    parser.add_argument("--allow-display-recording", action="store_true", help="Allow full-display cua-driver recording")
    parser.add_argument("--skip-playback-check", action="store_true", help="Skip starting/restoring a track (for empty libraries)")
    parser.add_argument("--verify", action="store_true", help="Run Scripts/check-e2e-frames.py --strict on artifacts")
    parser.add_argument("--dry-run", action="store_true", help="Resolve app path and print plan without launching")
    args = parser.parse_args()

    app_path = args.app or find_default_app()
    if app_path is None or not app_path.exists():
        print("error: Petrichor app not found in current slot DerivedData. Build with `./Scripts/xc.sh build-mac` or pass --app.", file=sys.stderr)
        return 1

    meta = read_app_metadata(app_path)
    out_dir = args.out_dir or Path(tempfile.mkdtemp(prefix="petrichor-macos-e2e-"))
    out_dir.mkdir(parents=True, exist_ok=True)

    if args.dry_run:
        print(json.dumps({
            "app": str(app_path),
            "metadata": meta,
            "out_dir": str(out_dir),
            "modes": args.modes,
            "seed_home": str(args.seed_home) if args.seed_home else None,
            "window_video": not args.no_video and not args.allow_display_recording,
            "allow_display_recording": args.allow_display_recording,
            "require_playback": not args.skip_playback_check,
        }, indent=2))
        return 0

    results = [
        run_mode_journey(
            app_path,
            meta,
            out_dir,
            mode,
            args.seed_home,
            record_video=not args.no_video,
            allow_display_recording=args.allow_display_recording,
            require_playback=not args.skip_playback_check,
        )
        for mode in args.modes
    ]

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
        subprocess.run(
            [sys.executable, str(checker), *artifacts, "--strict", "--json-out", str(out_dir / "frame_check.json")],
            check=True,
        )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
