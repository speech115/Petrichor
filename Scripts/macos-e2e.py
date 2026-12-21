#!/usr/bin/env python3
"""Reproducible isolated macOS E2E smoke harness via cua-driver (background, no focus steal).

Launches the current checkout's built `Petrichor.app` / `Petrichor Dev.app` binary
inside an isolated `CFFIXED_USER_HOME` directory (never modifying
~/Library/Application Support or ~/Library/Preferences and stripping sync-folder
bookmarks so real journals are never touched), drives the core user journey in
Light and Dark mode, verifies content-pane navigation, content-pane scroll
video, `1000x650` resize, playback start, clean PID-scoped quit, and restored
track/position in the player bar on relaunch.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

TIME_LABEL_RE = re.compile(r"^\s*(\d+):([0-5]\d)\s*$")
TABLE_ROLES = frozenset({"axtable", "axrow", "axcell", "table", "row", "cell"})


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
    menu_name = info.get("CFBundleName") or info.get("CFBundleDisplayName") or executable
    return {
        "executable": str(executable),
        "bundle_id": str(bundle_id),
        "menu_name": str(menu_name),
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
    include_accessibility_tree: bool = True,
    query: str | None = None,
) -> dict:
    payload: dict = {
        "pid": pid,
        "window_id": window_id,
        "include_accessibility_tree": include_accessibility_tree,
        "session": session,
    }
    if include_accessibility_tree:
        payload["tree_format"] = "elements"
        payload["max_elements"] = 600
    if query:
        payload["query"] = query
    return extract_structured(run_cua("get_window_state", payload, screenshot_out=screenshot_out))


def element_bounds(el: dict) -> tuple[float, float, float, float] | None:
    frame = el.get("frame")
    if not isinstance(frame, dict):
        return None
    return (
        float(frame.get("x", 0.0)),
        float(frame.get("y", 0.0)),
        float(frame.get("width", 0.0)),
        float(frame.get("height", 0.0)),
    )


def collect_table_bounds(state: dict) -> list[tuple[float, float, float, float]]:
    """Collect bounding boxes of all AXTable/AXRow containers so child texts are excluded."""
    container_roles = {"axtable", "axrow", "table", "row"}
    rects: list[tuple[float, float, float, float]] = []
    for el in state.get("elements") or []:
        role = (el.get("role") or "").lower()
        if role not in container_roles:
            continue
        bounds = element_bounds(el)
        if bounds is not None and bounds[2] > 0.0 and bounds[3] > 0.0:
            rects.append(bounds)
    return rects


def bounds_inside_any(
    bounds: tuple[float, float, float, float],
    rects: list[tuple[float, float, float, float]],
) -> bool:
    cx = bounds[0] + bounds[2] * 0.5
    cy = bounds[1] + bounds[3] * 0.5
    for rx, ry, rw, rh in rects:
        if rx <= cx <= rx + rw and ry <= cy <= ry + rh:
            return True
    return False


def find_element(
    state: dict,
    candidates: list[str],
    *,
    roles: set[str] | None = None,
    exclude_roles: set[str] | frozenset[str] | None = None,
    exact: bool = False,
    min_x: float | None = None,
    min_y: float | None = None,
    max_y: float | None = None,
    exclude_token: str | None = None,
    require_token: bool = True,
    exclude_rects: list[tuple[float, float, float, float]] | None = None,
) -> dict | None:
    elements = state.get("elements") or []
    lowered = [c.lower() for c in candidates]
    for needle in lowered:
        for el in elements:
            token = el.get("element_token")
            if require_token and not token:
                continue
            if exclude_token and token and str(token) == exclude_token:
                continue
            role = (el.get("role") or "").lower()
            if roles and role not in roles:
                continue
            if exclude_roles and role in exclude_roles:
                continue
            bounds = element_bounds(el)
            if min_x is not None and (bounds is None or bounds[0] < min_x):
                continue
            if min_y is not None and (bounds is None or bounds[1] < min_y):
                continue
            if max_y is not None and (bounds is None or bounds[1] > max_y):
                continue
            if exclude_rects and bounds is not None and bounds_inside_any(bounds, exclude_rects):
                continue
            fields = [str(el.get(k) or "").strip().lower() for k in ("label", "value", "automation_id")]
            if exact:
                if any(f == needle for f in fields if f):
                    return el
            else:
                if needle in " ".join(f for f in fields if f):
                    return el
    return None


def compute_content_min_x(window_x: float, sidebar_bounds: tuple[float, float, float, float] | None) -> float:
    """Compute content-pane min_x relative to window origin (never hardcoded screen coords)."""
    if sidebar_bounds is not None:
        sidebar_width = (sidebar_bounds[0] - window_x) + sidebar_bounds[2]
        return window_x + max(sidebar_width - 4.0, 180.0)
    return window_x + 180.0


def find_content_scroll_target(state: dict, *, min_x: float) -> dict | None:
    """Pick the largest scroll/table container in the main content pane (never sidebar)."""
    scroll_roles = {"axtable", "axscrollarea", "axoutline", "table", "scrollarea", "outline"}
    candidates: list[tuple[float, dict]] = []
    for el in state.get("elements") or []:
        token = el.get("element_token")
        role = (el.get("role") or "").lower()
        if not token or role not in scroll_roles:
            continue
        bounds = element_bounds(el)
        if bounds is None:
            continue
        x, _, w, h = bounds
        if x < min_x or w < 200 or h < 150:
            continue
        candidates.append((w * h, el))
    if not candidates:
        return None
    candidates.sort(key=lambda item: item[0], reverse=True)
    return candidates[0][1]


def click_required(
    pid: int,
    window_id: int,
    session: str,
    stage: str,
    candidates: list[str],
    *,
    expected_content: list[str],
    window_x: float = 0.0,
    wait_s: float = 0.9,
) -> tuple[dict, float]:
    state = snapshot_window(pid, window_id, session)
    el = find_element(state, candidates, exact=True)
    if el is None:
        raise RuntimeError(f"Stage '{stage}' failed: exact sidebar element {candidates} not found")

    clicked_token = str(el["element_token"])
    content_min_x = compute_content_min_x(window_x, element_bounds(el))

    run_cua("click", {"element_token": clicked_token, "session": session})
    time.sleep(wait_s)
    after = snapshot_window(pid, window_id, session)

    table_rects = collect_table_bounds(after)
    content_hit = find_element(
        after,
        expected_content,
        exclude_roles=TABLE_ROLES,
        exact=True,
        min_x=content_min_x,
        exclude_token=clicked_token,
        require_token=False,
        exclude_rects=table_rects,
    )
    if content_hit is None:
        raise RuntimeError(
            f"Stage '{stage}' failed: no exact content-pane heading {expected_content} at x>={content_min_x:.0f}"
        )
    return after, content_min_x


def sanitize_plist_for_e2e(plist_path: Path, color_mode: str) -> None:
    data: dict = {}
    if plist_path.exists():
        with plist_path.open("rb") as f:
            loaded = plistlib.load(f)
            if isinstance(loaded, dict):
                data = loaded
    stripped_keys = [k for k in data if "bookmark" in k.lower() or "syncfolder" in k.lower()]
    for key in stripped_keys:
        data.pop(key, None)
    data["colorMode"] = color_mode
    with plist_path.open("wb") as f:
        plistlib.dump(data, f)


def prepare_isolated_home(home_dir: Path, seed_home: Path | None, bundle_id: str, color_mode: str) -> Path:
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

    plist_path = prefs_dir / f"{bundle_id}.plist"
    sanitize_plist_for_e2e(plist_path, color_mode)
    return plist_path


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
    content_min_x: float,
) -> str:
    """Capture window-scoped frames scrolling the content-pane table/scrollarea."""
    rec_dir.mkdir(parents=True, exist_ok=True)
    state = snapshot_window(pid, wid, session)
    scroll_el = find_content_scroll_target(state, min_x=content_min_x)
    if scroll_el is None:
        raise RuntimeError(f"Stage 'scroll_video' failed: no content-pane table/scrollarea at x>={content_min_x:.0f}")
    scroll_args: dict = {
        "pid": pid,
        "direction": "down",
        "amount": 12,
        "element_token": str(scroll_el["element_token"]),
        "session": session,
    }

    out_mp4 = rec_dir / "window_scroll.mp4"
    frames_dir = rec_dir / "frames"
    frames_dir.mkdir(parents=True, exist_ok=True)
    for idx in range(12):
        frame_path = frames_dir / f"frame_{idx:03d}.png"
        # include_accessibility_tree=False keeps scroll_el's element_token valid across iterations.
        snapshot_window(pid, wid, session, screenshot_out=frame_path, include_accessibility_tree=False)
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
    if not out_mp4.exists():
        raise RuntimeError(f"Window scroll video missing at {out_mp4}")
    return str(out_mp4)


def player_bar_y_band(state: dict, window_y: float, window_height: float) -> tuple[float, float]:
    pause_or_play = find_element(
        state,
        ["Pause Playback", "Play", "Пауза", "Воспроизвести"],
        roles={"axbutton", "button"},
        exact=True,
        min_y=window_y + window_height * 0.65,
        require_token=False,
    )
    if pause_or_play is not None:
        bounds = element_bounds(pause_or_play)
        if bounds is not None:
            play_y = bounds[1]
            return (max(window_y, play_y - 36.0), play_y + 44.0)
    return (window_y + window_height * 0.72, window_y + window_height)


def extract_player_bar_elapsed_seconds(
    state: dict,
    min_y: float,
    *,
    max_y: float | None = None,
    exclude_rects: list[tuple[float, float, float, float]] | None = None,
) -> float | None:
    matches: list[tuple[float, float, float]] = []
    for el in state.get("elements") or []:
        role = (el.get("role") or "").lower()
        if role in TABLE_ROLES:
            continue
        bounds = element_bounds(el)
        if bounds is None or bounds[1] < min_y:
            continue
        if max_y is not None and bounds[1] > max_y:
            continue
        if exclude_rects and bounds_inside_any(bounds, exclude_rects):
            continue
        for key in ("label", "value"):
            raw = str(el.get(key) or "").strip()
            if m := TIME_LABEL_RE.match(raw):
                matches.append((bounds[0], bounds[1], float(int(m.group(1)) * 60 + int(m.group(2)))))
                break
    if not matches:
        return None
    matches.sort(key=lambda item: (item[0], item[1]))
    return matches[0][2]


def start_track_and_verify_playback(
    pid: int,
    wid: int,
    session: str,
    *,
    content_min_x: float,
    window_y: float,
    window_height: float,
) -> str:
    state = snapshot_window(pid, wid, session)
    row_el = find_element(state, [""], roles={"axrow", "axcell", "row", "cell"}, exact=False, min_x=content_min_x)
    track_label = ""
    if row_el is not None:
        track_label = str(row_el.get("label") or row_el.get("value") or "").strip()
        run_cua("double_click", {"element_token": str(row_el["element_token"]), "session": session})
    else:
        play_el = find_element(state, ["Play"], roles={"axbutton", "button"}, exact=True, min_x=content_min_x)
        if play_el is None:
            raise RuntimeError("Stage 'playback_start' failed: neither track row nor Play button found in content pane")
        run_cua("click", {"element_token": str(play_el["element_token"]), "session": session})

    time.sleep(1.2)
    after = snapshot_window(pid, wid, session)
    pause_el = find_element(
        after,
        ["Pause Playback", "Pause", "Пауза"],
        roles={"axbutton", "button"},
        exact=True,
    )
    if pause_el is None:
        raise RuntimeError("Stage 'playback_start' failed: Pause Playback control did not appear")
    _ = player_bar_y_band(after, window_y, window_height)
    return track_label


def read_saved_plist_json(plist_path: Path, key: str) -> dict | None:
    if not plist_path.exists():
        return None
    with plist_path.open("rb") as f:
        prefs = plistlib.load(f)
    raw = prefs.get(key)
    if isinstance(raw, (bytes, bytearray)):
        return json.loads(raw.decode("utf-8"))
    if isinstance(raw, str):
        return json.loads(raw)
    return None


def read_saved_playback_state(plist_path: Path) -> dict | None:
    return read_saved_plist_json(plist_path, "SavedPlaybackState")


def read_saved_playback_ui_state(plist_path: Path) -> dict | None:
    return read_saved_plist_json(plist_path, "SavedPlaybackUIState")


def is_empty_library_state(state: dict) -> bool:
    if find_element(state, ["Discover", "Открытия"], exact=True) is not None:
        return False
    return (
        find_element(
            state,
            ["Add Music Folder", "Добавить папку с музыкой"],
            exact=False,
            require_token=False,
        )
        is not None
    )


def quit_app_cleanly_by_pid(proc: subprocess.Popen, pid: int, wid: int, session: str, meta: dict[str, str]) -> None:
    """Quit strictly the spawned test PID (never bundle ID) and require clean exit code 0."""
    menu_candidates = [
        [meta["menu_name"], f"Quit {meta['menu_name']}"],
        ["Petrichor", "Quit Petrichor"],
        ["Petrichor Dev", "Quit Petrichor Dev"],
    ]
    invoked = False
    for path in menu_candidates:
        try:
            run_cua("invoke_menu", {"pid": pid, "window_id": wid, "path": path, "session": session})
            invoked = True
            break
        except RuntimeError:
            continue

    if not invoked:
        swift_quit = (
            "import AppKit; import Foundation; "
            f"let pid = pid_t({pid}); "
            "guard let app = NSRunningApplication(processIdentifier: pid) else { exit(2) }; "
            "exit(app.terminate() ? 0 : 3)"
        )
        res = subprocess.run(["swift", "-e", swift_quit], capture_output=True, text=True, check=False)
        if res.returncode != 0:
            raise RuntimeError(f"Clean PID-scoped terminate failed for pid={pid}: {res.stderr.strip()}")

    try:
        rc = proc.wait(timeout=12)
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"Clean quit timed out for pid={pid}") from exc
    if rc != 0:
        raise RuntimeError(f"Test process pid={pid} exited with non-zero status {rc} on clean quit")


def verify_resize(pid: int, wid: int, session: str, width: int, height: int) -> tuple[float, float, float, float]:
    run_cua("set_window_frame", {"pid": pid, "window_id": wid, "width": width, "height": height, "session": session})
    time.sleep(0.6)
    resp = extract_structured(run_cua("list_windows", {"pid": pid, "session": session}))
    matching = [w for w in (resp.get("windows") or []) if int(w.get("window_id") or -1) == wid]
    if not matching:
        raise RuntimeError(f"Stage 'resize_{width}x{height}' failed: window {wid} missing")
    bounds = matching[0].get("bounds") or {}
    actual_x = float(bounds.get("x", 0.0))
    actual_y = float(bounds.get("y", 0.0))
    actual_w = int(round(bounds.get("width", 0)))
    actual_h = int(round(bounds.get("height", 0)))
    if abs(actual_w - width) > 8 or abs(actual_h - height) > 8:
        raise RuntimeError(f"Stage 'resize_{width}x{height}' failed: actual bounds {actual_w}x{actual_h}")
    return actual_x, actual_y, float(actual_w), float(actual_h)


def verify_relaunch_restore(
    restored_state: dict,
    plist_path: Path,
    saved_before_relaunch: dict | None,
    started_label: str,
    window_y: float,
    window_height: float,
    *,
    hover_ok: bool = True,
) -> None:
    if saved_before_relaunch is None:
        raise RuntimeError("Stage 'relaunch_restore' failed: SavedPlaybackState missing after clean quit")
    saved_id = saved_before_relaunch.get("currentTrackId")
    saved_path = saved_before_relaunch.get("currentTrackPath")
    saved_pos = float(saved_before_relaunch.get("playbackPosition") or 0.0)
    if saved_id is None and not saved_path:
        raise RuntimeError("Stage 'relaunch_restore' failed: SavedPlaybackState lacks track identity")
    if saved_pos < 4.0:
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: saved playbackPosition {saved_pos:.2f}s < 4.0s"
        )

    restored_after = read_saved_playback_state(plist_path)
    if restored_after is None:
        raise RuntimeError("Stage 'relaunch_restore' failed: SavedPlaybackState lost on relaunch")
    if saved_id is not None and restored_after.get("currentTrackId") != saved_id:
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: trackId mismatch ({restored_after.get('currentTrackId')} != {saved_id})"
        )
    if saved_path and restored_after.get("currentTrackPath") != saved_path:
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: trackPath mismatch ({restored_after.get('currentTrackPath')} != {saved_path})"
        )

    table_rects = collect_table_bounds(restored_state)
    bar_min_y, bar_max_y = player_bar_y_band(restored_state, window_y, window_height)
    ui_state_after = read_saved_playback_ui_state(plist_path)
    ui_title = str((ui_state_after or {}).get("trackTitle") or "").strip()
    expected_stem = Path(str(saved_path)).stem if saved_path else ""
    ui_needle = ui_title or started_label or expected_stem
    if ui_needle and find_element(
        restored_state,
        [ui_needle],
        exclude_roles=TABLE_ROLES,
        exact=False,
        min_y=bar_min_y,
        max_y=bar_max_y,
        require_token=False,
        exclude_rects=table_rects,
    ) is None:
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: floating player bar (y in [{bar_min_y:.0f}, {bar_max_y:.0f}]) "
            f"missing restored track '{ui_needle}'"
        )

    if not hover_ok:
        raise RuntimeError("Stage 'relaunch_restore' failed: progress bar cursor hover failed")

    ui_elapsed = extract_player_bar_elapsed_seconds(
        restored_state, bar_min_y, max_y=bar_max_y, exclude_rects=table_rects
    )
    if ui_elapsed is None:
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: player bar elapsed timestamp missing (saved {saved_pos:.1f}s)"
        )
    if ui_elapsed < 1.0:
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: player bar elapsed {ui_elapsed:.1f}s < 1.0s (not restored from {saved_pos:.1f}s)"
        )
    if abs(ui_elapsed - saved_pos) > 3.0:
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: player bar elapsed {ui_elapsed:.1f}s != saved {saved_pos:.1f}s"
        )
    restored_pos = float(restored_after.get("playbackPosition") or 0.0)
    if abs(restored_pos - saved_pos) > 3.0:
        raise RuntimeError(f"Stage 'relaunch_restore' failed: saved position drifted ({restored_pos:.2f}s vs {saved_pos:.2f}s)")


def run_mode_journey(
    app_path: Path,
    meta: dict[str, str],
    out_dir: Path,
    color_mode: str,
    seed_home: Path | None,
    *,
    record_video: bool,
    require_playback: bool,
) -> dict:
    mode_tag = color_mode.lower()
    shots_dir = out_dir / f"{mode_tag}_screenshots"
    shots_dir.mkdir(parents=True, exist_ok=True)
    isolated_home = out_dir / f"isolated_home_{mode_tag}"
    plist_path = prepare_isolated_home(isolated_home, seed_home, meta["bundle_id"], color_mode)

    session = f"petrichor-macos-e2e-{mode_tag}-{os.getpid()}"
    proc = launch_isolated(app_path, meta, isolated_home, color_mode)
    captured: list[str] = []
    video_path: str | None = None

    try:
        wid, win_info = wait_for_window(proc.pid, session)
        bounds = win_info.get("bounds") or {}
        win_x = float(bounds.get("x") or 0.0)
        win_y = float(bounds.get("y") or 0.0)
        win_height = float(bounds.get("height") or 800.0)
        time.sleep(1.5)

        def snap(name: str) -> dict:
            path = shots_dir / f"{mode_tag}_{name}.png"
            st = snapshot_window(proc.pid, wid, session, screenshot_out=path)
            captured.append(str(path))
            return st

        home_state = snap("01_home")

        if not require_playback and is_empty_library_state(home_state):
            snap("02_empty_library")
            win_x, win_y, _, win_height = verify_resize(proc.pid, wid, session, 1000, 650)
            snap("08_resized_1000x650")
            quit_app_cleanly_by_pid(proc, proc.pid, wid, session, meta)
        else:
            nav_stages = [
                ("02_discover", ["Discover", "Открытия"], ["Discover", "Открытия"]),
                ("03_artists", ["Artists", "Артисты"], ["Artists", "Артисты"]),
                ("04_albums", ["Albums", "Альбомы"], ["Albums", "Альбомы"]),
                ("05_all_tracks", ["Songs", "Песни"], ["Songs", "Песни"]),
                ("06_favorites", ["Favorites", "Favorite Songs", "Любимые песни"], ["Favorite Songs", "Любимые песни"]),
            ]
            content_min_x = compute_content_min_x(win_x, None)
            for label, candidates, expected in nav_stages:
                _, content_min_x = click_required(
                    proc.pid, wid, session, label, candidates, expected_content=expected, window_x=win_x, wait_s=1.0
                )
                snap(label)

            started_label = ""
            playback_started_at: float | None = None
            if require_playback or record_video:
                _, content_min_x = click_required(
                    proc.pid, wid, session, "return_to_songs",
                    ["Songs", "Песни"],
                    expected_content=["Songs", "Песни"],
                    window_x=win_x,
                    wait_s=1.0,
                )
            if require_playback:
                started_label = start_track_and_verify_playback(
                    proc.pid, wid, session, content_min_x=content_min_x, window_y=win_y, window_height=win_height
                )
                playback_started_at = time.monotonic()
                snap("06b_playback_started")

            if record_video:
                video_path = capture_window_scroll_video(
                    proc.pid, wid, session, out_dir / f"{mode_tag}_video", content_min_x=content_min_x
                )
                snap("07_scrolled")

            win_x, win_y, _, win_height = verify_resize(proc.pid, wid, session, 1000, 650)
            snap("08_resized_1000x650")

            if playback_started_at is not None:
                remaining_advance = 4.5 - (time.monotonic() - playback_started_at)
                if remaining_advance > 0.0:
                    time.sleep(remaining_advance)

            quit_app_cleanly_by_pid(proc, proc.pid, wid, session, meta)
            saved_before = read_saved_playback_state(plist_path)

            proc = launch_isolated(app_path, meta, isolated_home, color_mode)
            wid, relaunched_info = wait_for_window(proc.pid, session)
            rel_bounds = relaunched_info.get("bounds") or {}
            rel_y = float(rel_bounds.get("y") or win_y)
            rel_w = float(rel_bounds.get("width") or 1000.0)
            rel_h = float(rel_bounds.get("height") or win_height)
            time.sleep(1.5)
            hover_resp = run_cua(
                "move_cursor",
                {
                    "target": {"kind": "window", "pid": proc.pid, "window_id": wid},
                    "x": rel_w * 0.5,
                    "y": rel_h - 32.0,
                    "session": session,
                },
            )
            hover_ok = not bool(hover_resp.get("isError"))
            restored_state = snap("09_relaunch_restore")
            if require_playback:
                verify_relaunch_restore(
                    restored_state, plist_path, saved_before, started_label, rel_y, rel_h, hover_ok=hover_ok
                )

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
            "window_video": not args.no_video,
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
        videos: list[str] = []
        for r in results:
            artifacts.extend(r["screenshots"])
            if r["video"]:
                videos.append(r["video"])
        if artifacts:
            subprocess.run(
                [sys.executable, str(checker), *artifacts, "--strict", "--json-out", str(out_dir / "frame_check_shots.json")],
                check=True,
            )
        if videos:
            subprocess.run(
                [sys.executable, str(checker), *videos, "--strict", "--require-motion", "--json-out", str(out_dir / "frame_check_videos.json")],
                check=True,
            )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
