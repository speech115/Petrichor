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
import stat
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


def screenshot_scale_factors(state: dict, window_w: float, window_h: float) -> tuple[float, float]:
    ss_size = state.get("screenshot_size")
    if isinstance(ss_size, dict) and window_w > 0.0 and window_h > 0.0:
        ss_w = float(ss_size.get("width") or 0.0)
        ss_h = float(ss_size.get("height") or 0.0)
        if ss_w > 0.0 and ss_h > 0.0:
            return (ss_w / window_w, ss_h / window_h)
    return (1.0, 1.0)


def element_screenshot_bounds(
    el: dict,
    state: dict,
    window_x: float,
    window_y: float,
    window_w: float,
    window_h: float,
) -> tuple[float, float, float, float] | None:
    sf = el.get("screenshot_frame")
    if isinstance(sf, dict):
        return (
            float(sf.get("x", 0.0)),
            float(sf.get("y", 0.0)),
            float(sf.get("width", 0.0)),
            float(sf.get("height", 0.0)),
        )
    bb = element_bounds(el)
    if bb is None:
        return None
    scale_x, scale_y = screenshot_scale_factors(state, window_w, window_h)
    return (
        (bb[0] - window_x) * scale_x,
        (bb[1] - window_y) * scale_y,
        bb[2] * scale_x,
        bb[3] * scale_y,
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
    require_enabled: bool = False,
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
            if require_enabled and el.get("enabled") is False:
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


def paths_overlap(a: Path, b: Path) -> bool:
    ra, rb = a.resolve(), b.resolve()
    anc_a = [ra, *ra.parents]
    anc_b = [rb, *rb.parents]
    norm_a = {os.path.normcase(str(p)).casefold() for p in anc_a}
    norm_b = {os.path.normcase(str(p)).casefold() for p in anc_b}
    if os.path.normcase(str(ra)).casefold() in norm_b or os.path.normcase(str(rb)).casefold() in norm_a:
        return True
    if rb.exists():
        for p in anc_a:
            if p.exists() and os.path.samefile(p, rb):
                return True
    if ra.exists():
        for p in anc_b:
            if p.exists() and os.path.samefile(ra, p):
                return True
    return False


def iter_seed_entries(root: Path, *, ancestors: set[tuple[int, int]] | None = None) -> list[Path]:
    """Walk `root` via os.scandir following symlinks with ancestor-stack cycle detection."""
    if ancestors is None:
        ancestors = set()
    st = root.stat()
    key = (st.st_dev, st.st_ino)
    if key in ancestors:
        return []
    ancestors.add(key)
    entries: list[Path] = []
    try:
        with os.scandir(root) as it:
            for entry in it:
                p = Path(entry.path)
                entries.append(p)
                if entry.is_dir(follow_symlinks=True):
                    entries.extend(iter_seed_entries(p, ancestors=ancestors))
                else:
                    entry_st = entry.stat(follow_symlinks=True)
                    if not stat.S_ISREG(entry_st.st_mode):
                        raise shutil.SpecialFileError(f"seed_home entry ({p}) is not a regular file")
    finally:
        ancestors.remove(key)
    return entries


def copy_tree_no_cycles(src: Path, dst: Path, *, ancestors: set[tuple[int, int]] | None = None) -> None:
    """Copy `src` to `dst` following symlinks using ancestor-stack cycle detection."""
    if ancestors is None:
        ancestors = set()
    st = src.stat()
    key = (st.st_dev, st.st_ino)
    if key in ancestors:
        return
    ancestors.add(key)
    try:
        dst.mkdir(parents=True, exist_ok=True)
        with os.scandir(src) as it:
            for entry in it:
                entry_path = Path(entry.path)
                if entry.is_dir(follow_symlinks=True):
                    copy_tree_no_cycles(entry_path, dst / entry.name, ancestors=ancestors)
                else:
                    shutil.copy2(entry_path, dst / entry.name)
        shutil.copystat(src, dst)
    finally:
        ancestors.remove(key)


def prepare_isolated_home(home_dir: Path, seed_home: Path | None, bundle_id: str, color_mode: str) -> Path:
    lib_dir = home_dir / "Library"
    app_support_root = lib_dir / "Application Support"
    app_support = app_support_root / bundle_id
    prefs_dir = lib_dir / "Preferences"
    plist_path = prefs_dir / f"{bundle_id}.plist"
    if (
        home_dir.is_symlink()
        or lib_dir.is_symlink()
        or app_support_root.is_symlink()
        or prefs_dir.is_symlink()
        or plist_path.is_symlink()
    ):
        raise ValueError(f"isolated_home ({home_dir}) must not be or contain symlinks")
    if app_support_root.exists() and any(p.is_symlink() for p in app_support_root.rglob("*")):
        raise ValueError(f"isolated_home ({home_dir}) must not contain symlinks inside Application Support")

    source_support_candidates: list[Path] = []
    source_plist_candidates: list[Path] = []
    if seed_home is not None:
        raw_seed_home = seed_home
        seed_home = seed_home.resolve(strict=True)
        if not seed_home.is_dir():
            raise NotADirectoryError(f"seed_home ({seed_home}) is not a directory")
        seed_lib = seed_home / "Library"
        seed_app_support = seed_home / "Library/Application Support"
        seed_prefs = seed_home / "Library/Preferences"
        overlap_pairs: list[tuple[Path, Path]] = [
            (raw_seed_home, home_dir),
            (seed_home, home_dir),
            (seed_home, app_support_root),
            (seed_home, prefs_dir),
        ]
        for parent_dir in (seed_lib, seed_app_support, seed_prefs):
            if parent_dir.is_symlink() or parent_dir.exists():
                resolved_parent = parent_dir.resolve(strict=True)
                if not resolved_parent.is_dir():
                    raise NotADirectoryError(f"seed_home parent ({parent_dir}) is not a directory")
                overlap_pairs.extend([
                    (parent_dir, app_support_root),
                    (parent_dir, prefs_dir),
                    (resolved_parent, app_support_root),
                    (resolved_parent, prefs_dir),
                ])
        source_support_candidates = [
            seed_home / "Library/Application Support" / bundle_id,
            seed_home / "Library/Application Support/org.Petrichor",
            seed_home / "Library/Application Support/org.Petrichor.debug",
        ]
        source_plist_candidates = [
            seed_home / "Library/Preferences" / plist_name
            for plist_name in (f"{bundle_id}.plist", "org.Petrichor.plist", "org.Petrichor.debug.plist")
        ]
        for src in source_support_candidates:
            if src.exists() or src.is_symlink():
                src_real = src.resolve(strict=True)
                if not src_real.is_dir():
                    raise NotADirectoryError(f"seed_home support path ({src}) is not a directory")
                overlap_pairs.extend([
                    (src, app_support_root),
                    (src, prefs_dir),
                    (src_real, app_support_root),
                    (src_real, prefs_dir),
                ])
                for entry in iter_seed_entries(src):
                    entry_real = entry.resolve(strict=True)
                    overlap_pairs.extend([
                        (entry_real, app_support_root),
                        (entry_real, prefs_dir),
                    ])
        selected_src_plist: Path | None = None
        for src_plist in source_plist_candidates:
            if src_plist.exists() or src_plist.is_symlink():
                plist_real = src_plist.resolve(strict=True)
                if plist_real.is_dir():
                    raise IsADirectoryError(f"seed_home plist ({src_plist}) is a directory")
                if not stat.S_ISREG(plist_real.stat().st_mode):
                    raise shutil.SpecialFileError(f"seed_home plist ({src_plist}) is not a regular file")
                if selected_src_plist is None:
                    with plist_real.open("rb") as fh:
                        plistlib.load(fh)
                    selected_src_plist = plist_real
                overlap_pairs.extend([
                    (src_plist, app_support_root),
                    (src_plist, prefs_dir),
                    (plist_real, app_support_root),
                    (plist_real, prefs_dir),
                ])
        for a, b in overlap_pairs:
            if paths_overlap(a, b):
                raise ValueError(f"seed_home ({seed_home}) and isolated_home ({home_dir}) must not overlap")

    lib_dir.mkdir(parents=True, exist_ok=True)
    staging_root = Path(tempfile.mkdtemp(dir=lib_dir, prefix=".app_support_staging_"))
    staging_app = staging_root / bundle_id
    staging_app.mkdir(parents=True, exist_ok=True)
    staging_plist = staging_root / f"{bundle_id}.plist"
    target_db_name = "petrichor-debug.db" if bundle_id.endswith(".debug") else "petrichor.db"

    swapped_ok = False
    app_support_existed = app_support_root.exists()
    backup_app = staging_root / ".backup_app_support"
    backup_plist = staging_root / ".backup_plist"
    try:
        if seed_home is not None:
            for src in source_support_candidates:
                if src.exists():
                    copy_tree_no_cycles(src, staging_app)
                    for alt_db in ("petrichor.db", "petrichor-debug.db"):
                        if alt_db != target_db_name and (staging_app / alt_db).exists() and not (staging_app / target_db_name).exists():
                            for suffix in ("", "-wal", "-shm"):
                                src_file = staging_app / f"{alt_db}{suffix}"
                                if src_file.exists():
                                    shutil.copy2(src_file, staging_app / f"{target_db_name}{suffix}")
                    break

            for src_plist in source_plist_candidates:
                if src_plist.exists():
                    shutil.copy2(src_plist, staging_plist)
                    break

        sanitize_plist_for_e2e(staging_plist, color_mode)

        prefs_dir.mkdir(parents=True, exist_ok=True)
        try:
            if app_support_existed:
                app_support_root.replace(backup_app)
            if plist_path.exists():
                plist_path.replace(backup_plist)
            app_support_root.mkdir(parents=True, exist_ok=True)
            staging_app.replace(app_support)
            staging_plist.replace(plist_path)
            swapped_ok = True
        except BaseException:
            if backup_app.exists():
                if app_support_root.exists():
                    shutil.rmtree(app_support_root, ignore_errors=True)
                backup_app.replace(app_support_root)
            elif not app_support_existed and app_support_root.exists():
                shutil.rmtree(app_support_root, ignore_errors=True)
            if backup_plist.exists():
                plist_path.unlink(missing_ok=True)
                backup_plist.replace(plist_path)
            raise
    finally:
        if swapped_ok or (not backup_app.exists() and not backup_plist.exists()):
            shutil.rmtree(staging_root, ignore_errors=True)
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


def player_bar_geometry(state: dict, window_y: float, window_height: float) -> tuple[float, float, float | None]:
    """Return floating player bar (min_y, max_y, play_x). Note PlayerView puts transport left and PlayerLCD right of play_x."""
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
            play_x, play_y = bounds[0], bounds[1]
            return (max(window_y, play_y - 36.0), play_y + 44.0, play_x)
    return (window_y + window_height * 0.72, window_y + window_height, None)


def player_bar_y_band(state: dict, window_y: float, window_height: float) -> tuple[float, float]:
    bar_min_y, bar_max_y, _ = player_bar_geometry(state, window_y, window_height)
    return (bar_min_y, bar_max_y)


def find_player_bar_element_by_id(
    state: dict,
    ident: str,
    min_y: float,
    max_y: float,
    min_x: float,
) -> dict | None:
    for el in state.get("elements") or []:
        el_id = str(
            el.get("automation_id") or el.get("identifier") or el.get("accessibility_identifier") or ""
        ).strip()
        if el_id != ident:
            continue
        bounds = element_bounds(el)
        if bounds is None or bounds[1] < min_y or bounds[1] > max_y or bounds[0] <= min_x:
            continue
        return el
    return None


def extract_player_bar_elapsed_seconds(
    state: dict,
    min_y: float,
    *,
    max_y: float,
    min_x: float,
) -> float | None:
    el = find_player_bar_element_by_id(state, "FloatingPlayerElapsedTime", min_y, max_y, min_x)
    if el is None:
        return None
    for key in ("label", "value"):
        raw = str(el.get(key) or "").strip()
        if m := TIME_LABEL_RE.match(raw):
            return float(int(m.group(1)) * 60 + int(m.group(2)))
    return None


def find_floating_player_track_title(
    state: dict,
    min_y: float,
    max_y: float,
    min_x: float,
) -> dict | None:
    return find_player_bar_element_by_id(state, "FloatingPlayerTrackTitle", min_y, max_y, min_x)


def player_bar_hover_coords(
    state: dict,
    window_x: float,
    window_y: float,
    window_w: float,
    window_h: float,
) -> tuple[float, float]:
    bar_min_y, bar_max_y, play_x = player_bar_geometry(state, window_y, window_h)
    min_x = play_x if play_x is not None else window_x
    scale_x, scale_y = screenshot_scale_factors(state, window_w, window_h)
    bar_el = find_player_bar_element_by_id(state, "FloatingPlayerProgressBar", bar_min_y, bar_max_y, min_x)
    if bar_el is not None and (sf := element_screenshot_bounds(bar_el, state, window_x, window_y, window_w, window_h)) is not None:
        return (sf[0] + sf[2] * 0.5, sf[1] + sf[3] * 0.5)
    title_el = find_floating_player_track_title(state, bar_min_y, bar_max_y, min_x)
    if title_el is not None and (sf := element_screenshot_bounds(title_el, state, window_x, window_y, window_w, window_h)) is not None:
        return (sf[0] + sf[2] * 0.5, sf[1] + sf[3] + 14.0 * scale_y)
    return (window_w * 0.5 * scale_x, (window_h - 32.0) * scale_y)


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
    bar_min_y, _ = player_bar_y_band(state, window_y, window_height)
    row_el = find_element(
        state,
        [""],
        roles={"axrow", "axcell", "row", "cell"},
        exact=False,
        min_x=content_min_x,
        max_y=bar_min_y,
    )
    if row_el is not None:
        run_cua("double_click", {"element_token": str(row_el["element_token"]), "session": session})
    else:
        play_el = find_element(
            state,
            ["Play"],
            roles={"axbutton", "button"},
            exact=True,
            min_x=content_min_x,
            max_y=bar_min_y,
            require_enabled=True,
        )
        if play_el is None:
            raise RuntimeError("Stage 'playback_start' failed: neither track row nor enabled Play button found in content pane")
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
    after_min_y, after_max_y, play_x = player_bar_geometry(after, window_y, window_height)
    if play_x is None:
        raise RuntimeError("Stage 'playback_start' failed: Play/Pause button missing for player bar geometry")
    title_el = find_floating_player_track_title(after, after_min_y, after_max_y, play_x)
    if title_el is None:
        raise RuntimeError("Stage 'playback_start' failed: FloatingPlayerTrackTitle missing in player bar")
    track_label = str(title_el.get("label") or title_el.get("value") or "").strip()
    if not track_label:
        raise RuntimeError("Stage 'playback_start' failed: FloatingPlayerTrackTitle label is empty")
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

    bar_min_y, bar_max_y, play_x = player_bar_geometry(restored_state, window_y, window_height)
    if play_x is None:
        raise RuntimeError("Stage 'relaunch_restore' failed: Play/Pause button missing for player bar geometry")
    ui_state_after = read_saved_playback_ui_state(plist_path)
    ui_title = str((ui_state_after or {}).get("trackTitle") or "").strip()
    expected_stem = Path(str(saved_path)).stem if saved_path else ""
    if started_label and ui_title and started_label.strip().casefold() != ui_title.strip().casefold():
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: SavedPlaybackUIState.trackTitle '{ui_title}' != started '{started_label}'"
        )
    expected_title = (started_label or expected_stem or ui_title).strip()
    title_el = find_floating_player_track_title(restored_state, bar_min_y, bar_max_y, play_x)
    if title_el is None:
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: FloatingPlayerTrackTitle missing in player bar "
            f"(y in [{bar_min_y:.0f}, {bar_max_y:.0f}], x>{play_x:.0f})"
        )
    actual_title = str(title_el.get("label") or title_el.get("value") or "").strip()
    if expected_title and actual_title.casefold() != expected_title.casefold():
        raise RuntimeError(
            f"Stage 'relaunch_restore' failed: FloatingPlayerTrackTitle "
            f"'{actual_title}' != expected '{expected_title}'"
        )

    if not hover_ok:
        raise RuntimeError("Stage 'relaunch_restore' failed: progress bar cursor hover failed")

    ui_elapsed = extract_player_bar_elapsed_seconds(
        restored_state, bar_min_y, max_y=bar_max_y, min_x=play_x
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


def navigate_to_scroll_or_playback_view(
    pid: int,
    wid: int,
    session: str,
    *,
    window_x: float,
    window_y: float,
    window_height: float,
    require_playback: bool,
) -> float:
    """Navigate to built-in Discover (with Albums/Favorites fallback if empty)."""
    state, content_min_x = click_required(
        pid,
        wid,
        session,
        "return_to_discover",
        ["Discover", "Открытия"],
        expected_content=["Discover", "Открытия"],
        window_x=window_x,
        wait_s=1.0,
    )
    empty_discover = find_element(
        state,
        ["No undiscovered tracks", "Нет неизученных треков"],
        exact=False,
        min_x=content_min_x,
        require_token=False,
    )
    if require_playback:
        bar_min_y, _ = player_bar_y_band(state, window_y, window_height)
        has_row = find_element(
            state,
            [""],
            roles={"axrow", "axcell", "row", "cell"},
            exact=False,
            min_x=content_min_x,
            max_y=bar_min_y,
        )
        has_play = find_element(
            state,
            ["Play"],
            roles={"axbutton", "button"},
            exact=True,
            min_x=content_min_x,
            max_y=bar_min_y,
            require_enabled=True,
        )
        if empty_discover is not None or (has_row is None and has_play is None):
            _, content_min_x = click_required(
                pid,
                wid,
                session,
                "fallback_favorites_playback",
                ["Favorite Songs", "Любимые песни", "Favorites"],
                expected_content=["Favorite Songs", "Любимые песни"],
                window_x=window_x,
                wait_s=1.0,
            )
    elif empty_discover is not None or find_content_scroll_target(state, min_x=content_min_x) is None:
        _, content_min_x = click_required(
            pid,
            wid,
            session,
            "fallback_albums_scroll",
            ["Albums", "Альбомы"],
            expected_content=["Albums", "Альбомы"],
            window_x=window_x,
            wait_s=1.0,
        )
    return content_min_x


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
                ("05_favorites", ["Favorite Songs", "Любимые песни", "Favorites"], ["Favorite Songs", "Любимые песни"]),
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
                content_min_x = navigate_to_scroll_or_playback_view(
                    proc.pid,
                    wid,
                    session,
                    window_x=win_x,
                    window_y=win_y,
                    window_height=win_height,
                    require_playback=require_playback,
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
            rel_x = float(rel_bounds["x"]) if rel_bounds.get("x") is not None else win_x
            rel_y = float(rel_bounds["y"]) if rel_bounds.get("y") is not None else win_y
            rel_w = float(rel_bounds.get("width") or 1000.0)
            rel_h = float(rel_bounds.get("height") or win_height)
            time.sleep(1.5)
            pre_hover_state = snapshot_window(proc.pid, wid, session)
            hover_x, hover_y = player_bar_hover_coords(pre_hover_state, rel_x, rel_y, rel_w, rel_h)
            hover_resp = run_cua(
                "move_cursor",
                {
                    "target": {"kind": "window", "pid": proc.pid, "window_id": wid},
                    "x": hover_x,
                    "y": hover_y,
                    "session": session,
                },
            )
            time.sleep(0.3)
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
