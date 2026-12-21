#!/usr/bin/env python3
"""Reusable E2E frame, video-motion, placeholder, and Before->After verifier.

Uses ffmpeg/ffprobe + Python stdlib only (no PIL/numpy dependency).
Detects:
  1. Blank / solid-white / solid-black / low-variance PNG screenshots and ALL
     native MP4/MOV video frames (prior to any fps downsampling).
  2. Video frame-diff mid-motion stalls (frozen runs flanked closely by motion) and
     sudden motion-jump spikes, plus per-video contact sheets.
  3. Stuck neutral-gray artwork placeholder patches on settled screenshots.
  4. Optional Before->After side-by-side comparison PNGs (`--compare <before> <after>`).

Run `python3 Scripts/check-e2e-frames.py --self-test` for synthetic verification.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

IMAGE_EXTS = {".png", ".jpg", ".jpeg"}
VIDEO_EXTS = {".mp4", ".mov", ".m4v"}


def probe_video(path: Path) -> dict:
    cmd = [
        "ffprobe",
        "-v", "error",
        "-select_streams", "v:0",
        "-show_entries", "stream=width,height,r_frame_rate,avg_frame_rate,nb_frames,duration",
        "-of", "json",
        str(path),
    ]
    out = subprocess.check_output(cmd, text=True)
    data = json.loads(out)
    stream = (data.get("streams") or [{}])[0]
    rate_str = stream.get("r_frame_rate") or stream.get("avg_frame_rate") or "30/1"
    if "/" in rate_str:
        num_s, den_s = rate_str.split("/", 1)
        den_f = float(den_s)
        fps = float(num_s) / den_f if den_f else 30.0
    else:
        fps = float(rate_str or 30.0)
    return {
        "width": int(stream.get("width") or 0),
        "height": int(stream.get("height") or 0),
        "fps": fps,
        "duration": float(stream.get("duration") or 0.0),
    }


def decode_rgb_frames(
    path: Path,
    scale_w: int = 180,
    fps: float | None = None,
) -> tuple[int, int, list[bytes]]:
    info = probe_video(path)
    src_w, src_h = info["width"], info["height"]
    if src_w <= 0 or src_h <= 0:
        return 0, 0, []
    scale_h = max(2, int(round(src_h * (scale_w / src_w) / 2.0)) * 2)
    vf = f"scale={scale_w}:{scale_h}:flags=area"
    if fps is not None:
        vf = f"fps={fps:.4f},{vf}"
    cmd = [
        "ffmpeg",
        "-xerror",
        "-v", "error",
        "-i", str(path),
        "-vf", vf,
    ]
    if fps is None:
        cmd.extend(["-fps_mode", "passthrough"])
    cmd.extend([
        "-f", "rawvideo",
        "-pix_fmt", "rgb24",
        "-",
    ])
    raw = subprocess.check_output(cmd)
    frame_bytes = scale_w * scale_h * 3
    if frame_bytes == 0:
        return scale_w, scale_h, []
    n_frames = len(raw) // frame_bytes
    return scale_w, scale_h, [raw[i * frame_bytes:(i + 1) * frame_bytes] for i in range(n_frames)]


def analyze_image_frame(frame: bytes, w: int, h: int, *, detect_placeholders: bool = False) -> dict:
    total_px = w * h
    if total_px == 0:
        return {"is_blank_or_flat": True}

    sum_luma = 0.0
    sum_luma_sq = 0.0
    white_px = 0
    black_px = 0
    colorful_px = 0
    neutral_mid_px = 0

    for i in range(0, len(frame), 3):
        r, g, b = frame[i], frame[i + 1], frame[i + 2]
        luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        sum_luma += luma
        sum_luma_sq += luma * luma
        if r >= 245 and g >= 245 and b >= 245:
            white_px += 1
        elif r <= 12 and g <= 12 and b <= 12:
            black_px += 1
        chroma = max(r, g, b) - min(r, g, b)
        if chroma >= 25:
            colorful_px += 1
        elif chroma <= 8 and 35 < luma < 215:
            neutral_mid_px += 1

    mean_luma = sum_luma / total_px
    var_luma = max(0.0, (sum_luma_sq / total_px) - mean_luma * mean_luma)
    std_luma = math.sqrt(var_luma)
    white_frac = white_px / total_px
    black_frac = black_px / total_px
    colorful_frac = colorful_px / total_px
    neutral_mid_frac = neutral_mid_px / total_px

    is_blank = std_luma < 4.0 or white_frac > 0.975 or black_frac > 0.975

    result = {
        "mean_luma": round(mean_luma, 2),
        "std_luma": round(std_luma, 2),
        "white_frac": round(white_frac, 4),
        "black_frac": round(black_frac, 4),
        "colorful_frac": round(colorful_frac, 4),
        "neutral_mid_frac": round(neutral_mid_frac, 4),
        "is_blank_or_flat": is_blank,
    }

    if detect_placeholders:
        neutral_boxes = count_neutral_placeholder_patches(frame, w, h)
        result["neutral_placeholder_boxes"] = neutral_boxes
        result["potential_placeholder_stall"] = neutral_boxes >= 6 and colorful_frac < 0.02

    return result


def count_neutral_placeholder_patches(frame: bytes, w: int, h: int, grid: int = 8) -> int:
    """Count uniform mid-gray patches typical of unloaded artwork placeholders."""
    cell_w = max(4, w // grid)
    cell_h = max(4, h // grid)
    neutral_boxes = 0
    for gy in range(grid):
        y0 = gy * cell_h
        y1 = min(h, y0 + cell_h)
        for gx in range(grid):
            x0 = gx * cell_w
            x1 = min(w, x0 + cell_w)
            n = 0
            neutral_mid = 0
            colorful = 0
            luma_sum = 0.0
            luma_sq = 0.0
            for y in range(y0, y1):
                row_off = y * w * 3
                for x in range(x0, x1):
                    idx = row_off + x * 3
                    r, g, b = frame[idx], frame[idx + 1], frame[idx + 2]
                    luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    luma_sum += luma
                    luma_sq += luma * luma
                    chroma = max(r, g, b) - min(r, g, b)
                    if chroma >= 20:
                        colorful += 1
                    elif chroma <= 8 and 70 <= luma <= 195:
                        neutral_mid += 1
                    n += 1
            if n == 0:
                continue
            mean_y = luma_sum / n
            std_y = math.sqrt(max(0.0, (luma_sq / n) - mean_y * mean_y))
            if (neutral_mid / n) > 0.75 and (colorful / n) < 0.03 and std_y < 16.0:
                neutral_boxes += 1
    return neutral_boxes


def frame_mad(a: bytes, b: bytes, step: int = 2) -> float:
    n = min(len(a), len(b))
    if n == 0:
        return 0.0
    total = 0
    sampled = 0
    stride = 3 * step
    for i in range(0, n - 2, stride):
        total += abs(a[i] - b[i]) + abs(a[i + 1] - b[i + 1]) + abs(a[i + 2] - b[i + 2])
        sampled += 3
    return total / max(sampled, 1)


def contact_sheet_path_for(path: Path, contact_dir: Path, used_names: set[str] | None = None) -> Path:
    parent_parts = [part.strip() for part in path.parent.parts[-2:] if part.strip() and part not in ("/", "\\")]
    prefix = "_".join(parent_parts)
    base = f"{prefix}_{path.stem}" if prefix else path.stem
    candidate = f"{base}_contact.png"
    if used_names is not None:
        if candidate.casefold() in used_names:
            digest = hashlib.sha256(str(path.resolve()).encode("utf-8")).hexdigest()[:6]
            candidate = f"{base}_{digest}_contact.png"
        used_names.add(candidate.casefold())
    return contact_dir / candidate


def analyze_video(
    path: Path,
    contact_dir: Path | None = None,
    *,
    used_sheet_names: set[str] | None = None,
    sheet_path: Path | None = None,
) -> dict:
    resolved_sheet_path: Path | None = None
    if contact_dir is not None:
        resolved_sheet_path = sheet_path or contact_sheet_path_for(path, contact_dir, used_sheet_names)
        resolved_sheet_path.unlink(missing_ok=True)

    info = probe_video(path)
    src_fps = info["fps"] if info["fps"] > 0 else 30.0

    # Pass 1: Check ALL native frames for blank/white/black/flat flashes before any fps downsampling.
    w, h, native_frames = decode_rgb_frames(path, scale_w=160, fps=None)
    blank_indices: list[int] = []
    for idx, frame in enumerate(native_frames):
        st = analyze_image_frame(frame, w, h)
        if st["is_blank_or_flat"]:
            blank_indices.append(idx)

    # Pass 2: Always resample via `fps=` filter so VFR timestamps preserve true wall-clock timing
    # and mid-motion freezes (e.g. a 0.5s-2.5s held frame) are detected deterministically.
    sample_fps = min(max(src_fps, 1.0), 30.0)
    _, _, motion_frames = decode_rgb_frames(path, scale_w=160, fps=sample_fps)

    diffs = [frame_mad(motion_frames[i - 1], motion_frames[i]) for i in range(1, len(motion_frames))]
    motion_thresh = 1.2
    frozen_thresh = 0.20
    active_indices = [i for i, d in enumerate(diffs) if d > motion_thresh]

    stalls: list[dict] = []
    if active_indices:
        first_active = active_indices[0]
        last_active = active_indices[-1]
        i = first_active
        while i <= last_active:
            if diffs[i] < frozen_thresh:
                j = i
                while j <= last_active and diffs[j] < frozen_thresh:
                    j += 1
                run_len = j - i
                has_motion_before = any(diffs[k] > motion_thresh for k in range(max(0, i - 3), i))
                has_motion_after = any(diffs[k] > motion_thresh for k in range(j, min(len(diffs), j + 3)))
                if run_len >= 2 and has_motion_before and has_motion_after:
                    stalls.append({
                        "start_frame": i,
                        "end_frame": j,
                        "frozen_frames": run_len,
                        "duration_ms": round(run_len * 1000.0 / sample_fps, 1),
                    })
                i = j
            else:
                i += 1

    active_vals = sorted(d for d in diffs if d > motion_thresh)
    median_active = active_vals[len(active_vals) // 2] if active_vals else 0.0
    max_diff = max(diffs) if diffs else 0.0
    spikes = [
        {"frame": i, "mad": round(d, 2)}
        for i, d in enumerate(diffs)
        if median_active > 0 and d > max(median_active * 3.0, 25.0)
    ]

    contact_sheet = None
    contact_sheet_error = None
    if resolved_sheet_path is not None:
        if not native_frames:
            resolved_sheet_path.unlink(missing_ok=True)
            contact_sheet_error = f"{path.name}: zero decoded frames for contact sheet"
        else:
            resolved_sheet_path.parent.mkdir(parents=True, exist_ok=True)
            dur = max(info["duration"], 0.5)
            fps_tile = min(4.0, 12.0 / dur)
            cmd = [
                "ffmpeg",
                "-y",
                "-v", "error",
                "-i", str(path),
                "-vf", f"fps={fps_tile:.5f},scale=360:-2,tile=4x3",
                "-frames:v", "1",
                str(resolved_sheet_path),
            ]
            proc = subprocess.run(cmd, check=False, capture_output=True, text=True)
            if proc.returncode != 0 or not resolved_sheet_path.exists():
                resolved_sheet_path.unlink(missing_ok=True)
                detail = proc.stderr.strip() or "output missing"
                contact_sheet_error = f"{path.name}: ffmpeg exit {proc.returncode}: {detail}"
            else:
                contact_sheet = str(resolved_sheet_path)

    return {
        "file": str(path),
        "width": info["width"],
        "height": info["height"],
        "duration_s": round(info["duration"], 2),
        "fps": round(sample_fps, 2),
        "native_frames_checked": len(native_frames),
        "frames_analyzed": len(motion_frames),
        "blank_frames": len(blank_indices),
        "blank_frame_indices": blank_indices[:10],
        "active_motion_frames": len(active_vals),
        "median_motion_mad": round(median_active, 2),
        "max_mad": round(max_diff, 2),
        "mid_motion_stalls": stalls,
        "motion_spikes": spikes[:10],
        "contact_sheet": contact_sheet,
        "contact_sheet_error": contact_sheet_error,
    }


def generate_before_after_sheets(before_dir: Path, after_dir: Path, out_dir: Path) -> tuple[list[str], list[str]]:
    out_dir.mkdir(parents=True, exist_ok=True)
    before_pngs = {p.name: p for p in sorted(before_dir.glob("*.png"))}
    after_pngs = {p.name: p for p in sorted(after_dir.glob("*.png"))}
    common = sorted(set(before_pngs) & set(after_pngs))
    pairs: list[tuple[Path, Path, str]]
    if common:
        pairs = [(before_pngs[name], after_pngs[name], Path(name).stem) for name in common]
    else:
        b_list = sorted(before_dir.glob("*.png"))
        a_list = sorted(after_dir.glob("*.png"))
        pairs = [(b, a, f"{idx + 1:02d}_{b.stem}_vs_{a.stem}") for idx, (b, a) in enumerate(zip(b_list, a_list))]

    if not pairs:
        return [], [f"no PNG pairs found between {before_dir} and {after_dir}"]

    generated: list[str] = []
    errors: list[str] = []
    for b_path, a_path, label in pairs:
        out_path = out_dir / f"{label}_before_after.png"
        out_path.unlink(missing_ok=True)
        cmd = [
            "ffmpeg",
            "-y",
            "-v", "error",
            "-i", str(b_path),
            "-i", str(a_path),
            "-filter_complex", "[0:v]scale=720:-2[b];[1:v]scale=720:-2[a];[b][a]hstack=inputs=2",
            "-frames:v", "1",
            str(out_path),
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if proc.returncode != 0 or not out_path.exists():
            out_path.unlink(missing_ok=True)
            detail = proc.stderr.strip() or "output missing"
            errors.append(f"{label}: ffmpeg exit {proc.returncode}: {detail}")
        else:
            generated.append(str(out_path))
    return generated, errors


def expand_inputs(raw_paths: list[str]) -> tuple[list[Path], list[str], list[str]]:
    collected: list[Path] = []
    missing: list[str] = []
    empty_dirs: list[str] = []
    seen: set[Path] = set()
    for raw in raw_paths:
        p = Path(raw)
        if not p.exists():
            missing.append(raw)
            continue
        if p.is_dir():
            dir_hits = 0
            for child in sorted(p.rglob("*")):
                if not child.is_file():
                    continue
                if "frames" in child.parts and child.parent.name == "frames":
                    continue
                if child.name.endswith("_contact.png") or child.name.endswith("_before_after.png"):
                    continue
                if child.suffix.lower() not in IMAGE_EXTS and child.suffix.lower() not in VIDEO_EXTS:
                    continue
                dir_hits += 1
                if child not in seen:
                    seen.add(child)
                    collected.append(child)
            if dir_hits == 0:
                empty_dirs.append(raw)
        elif p.is_file() and p not in seen:
            seen.add(p)
            collected.append(p)
    return collected, missing, empty_dirs


def run_self_test() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        nested = root / "light_screenshots"
        nested.mkdir()
        good_png = nested / "good.png"
        white_png = root / "white.png"
        black_png = root / "black.png"
        flat_png = root / "flat.png"
        stalled_mp4 = root / "stalled.mp4"
        flash60_mp4 = root / "flash60.mp4"
        contacts = root / "contacts"

        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:duration=1", "-frames:v", "1", str(good_png)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "color=c=white:size=320x240:duration=1", "-frames:v", "1", str(white_png)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "color=c=black:size=320x240:duration=1", "-frames:v", "1", str(black_png)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "color=c=gray:size=320x240:duration=1", "-frames:v", "1", str(flat_png)],
            check=True,
        )

        seg1 = root / "seg1.mp4"
        seg_hold = root / "hold.mp4"
        seg2 = root / "seg2.mp4"
        concat_txt = root / "concat.txt"
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=0.8", "-pix_fmt", "yuv420p", str(seg1)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-loop", "1", "-framerate", "30", "-i", str(good_png), "-t", "0.3", "-pix_fmt", "yuv420p", str(seg_hold)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=0.8", "-pix_fmt", "yuv420p", str(seg2)],
            check=True,
        )
        concat_txt.write_text(f"file '{seg1}'\nfile '{seg_hold}'\nfile '{seg2}'\n", encoding="utf-8")
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", str(concat_txt), "-c:v", "libx264", "-pix_fmt", "yuv420p", str(stalled_mp4)],
            check=True,
        )

        # 60fps video with a single white flash frame (caught by native-frame pass before 30fps sampling)
        flash1 = root / "f1.mp4"
        flash_w = root / "fw.mp4"
        flash2 = root / "f2.mp4"
        flash_txt = root / "flash.txt"
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=60:duration=0.25", "-pix_fmt", "yuv420p", str(flash1)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-loop", "1", "-framerate", "60", "-i", str(white_png), "-frames:v", "1", "-pix_fmt", "yuv420p", str(flash_w)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=60:duration=0.25", "-pix_fmt", "yuv420p", str(flash2)],
            check=True,
        )
        flash_txt.write_text(f"file '{flash1}'\nfile '{flash_w}'\nfile '{flash2}'\n", encoding="utf-8")
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", str(flash_txt), "-c:v", "libx264", "-pix_fmt", "yuv420p", str(flash60_mp4)],
            check=True,
        )

        good_w, good_h, good_f = decode_rgb_frames(good_png, scale_w=180)
        good_res = analyze_image_frame(good_f[0], good_w, good_h)
        white_w, white_h, white_f = decode_rgb_frames(white_png, scale_w=180)
        white_res = analyze_image_frame(white_f[0], white_w, white_h)
        black_w, black_h, black_f = decode_rgb_frames(black_png, scale_w=180)
        black_res = analyze_image_frame(black_f[0], black_w, black_h)
        flat_w, flat_h, flat_f = decode_rgb_frames(flat_png, scale_w=180)
        flat_res = analyze_image_frame(flat_f[0], flat_w, flat_h, detect_placeholders=True)
        vid_res = analyze_video(stalled_mp4, contact_dir=contacts)
        flash_res = analyze_video(flash60_mp4)
        nested_files, missing, empty_dirs = expand_inputs([str(root), str(root / "does_not_exist")])

        assert good_png in nested_files, "recursive expand_inputs missed nested screenshot"
        assert len(missing) == 1, "missing input path not tracked"
        assert not empty_dirs, f"unexpected empty dirs: {empty_dirs}"
        assert not good_res["is_blank_or_flat"], f"good.png flagged blank: {good_res}"
        assert white_res["is_blank_or_flat"], f"white.png missed: {white_res}"
        assert black_res["is_blank_or_flat"], f"black.png missed: {black_res}"
        assert flat_res["is_blank_or_flat"], f"flat.png missed: {flat_res}"
        assert vid_res["blank_frames"] == 0, f"unexpected blank video frames: {vid_res}"
        assert len(vid_res["mid_motion_stalls"]) >= 1, f"synthetic mid-motion stall missed: {vid_res}"
        assert flash_res["blank_frames"] >= 1, f"1-frame 60fps flash missed: {flash_res}"
        assert vid_res["contact_sheet"] and Path(vid_res["contact_sheet"]).exists(), "contact sheet missing"

        # Verify standalone --compare --strict passes and missing paths fail even without --strict.
        cmp_before = root / "cmp_before"
        cmp_after = root / "cmp_after"
        cmp_out = root / "cmp_out"
        cmp_before.mkdir()
        cmp_after.mkdir()
        subprocess.run(["cp", str(good_png), str(cmp_before / "01_home.png")], check=True)
        subprocess.run(["cp", str(good_png), str(cmp_after / "01_home.png")], check=True)
        assert main(["--compare", str(cmp_before), str(cmp_after), "--compare-out", str(cmp_out), "--strict"]) == 0
        assert main([str(root / "does_not_exist")]) == 1
        assert main(["--compare", str(cmp_before), str(root / "missing_after"), "--compare-out", str(cmp_out)]) == 1

        # Verify stale _before_after.png cannot mask an ffmpeg failure.
        cmp_bad_after = root / "cmp_bad_after"
        cmp_bad_after.mkdir()
        (cmp_bad_after / "01_home.png").write_bytes(b"corrupt_png_payload")
        stale_sheet = cmp_out / "01_home_before_after.png"
        assert stale_sheet.exists()
        assert main(["--compare", str(cmp_before), str(cmp_bad_after), "--compare-out", str(cmp_out)]) == 1
        assert not stale_sheet.exists()

        # Verify stale _contact.png cannot mask an ffmpeg failure when --contact-dir is requested.
        stale_contact = Path(vid_res["contact_sheet"])
        assert stale_contact.exists()
        real_run = subprocess.run

        def fail_contact_tile(cmd, *a, **kw):
            if any("tile=4x3" in str(part) for part in cmd):
                return subprocess.CompletedProcess(cmd, 1, stdout="", stderr="injected contact-sheet ffmpeg error")
            return real_run(cmd, *a, **kw)

        try:
            subprocess.run = fail_contact_tile
            assert main([str(stalled_mp4), "--contact-dir", str(contacts)]) == 1
        finally:
            subprocess.run = real_run
        assert not stale_contact.exists()

        # Verify stale _contact.png cannot mask a probe/decode failure when --contact-dir is requested.
        bad_mp4 = root / "light_video" / "bad.mp4"
        bad_mp4.parent.mkdir(parents=True, exist_ok=True)
        bad_mp4.write_bytes(b"corrupt_mp4_payload")
        stale_bad_contact = contact_sheet_path_for(bad_mp4, contacts)
        stale_bad_contact.parent.mkdir(parents=True, exist_ok=True)
        stale_bad_contact.write_bytes(b"stale")
        assert main([str(bad_mp4), "--contact-dir", str(contacts)]) == 1
        assert not stale_bad_contact.exists()

        # Verify two videos sharing immediate parent dir (before/light_video vs after/light_video) never collide.
        vid_before = root / "before" / "light_video" / "window_scroll.mp4"
        vid_after = root / "after" / "light_video" / "window_scroll.mp4"
        vid_before.parent.mkdir(parents=True, exist_ok=True)
        vid_after.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["cp", str(stalled_mp4), str(vid_before)], check=True)
        subprocess.run(["cp", str(stalled_mp4), str(vid_after)], check=True)
        dedup_contacts = root / "dedup_contacts"
        assert main([str(vid_before), str(vid_after), "--contact-dir", str(dedup_contacts), "--strict"]) == 0
        sheets = sorted(p.name for p in dedup_contacts.glob("*_contact.png"))
        assert len(sheets) == 2, f"Expected 2 distinct contact sheets, got {sheets}"

        # Case-insensitive APFS contact-sheet collision test (2025/Before vs 2026/before)
        vid_ci_a = root / "2025" / "Before" / "light_video" / "window_scroll.mp4"
        vid_ci_b = root / "2026" / "before" / "light_video" / "window_scroll.mp4"
        vid_ci_a.parent.mkdir(parents=True, exist_ok=True)
        vid_ci_b.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["cp", str(stalled_mp4), str(vid_ci_a)], check=True)
        subprocess.run(["cp", str(stalled_mp4), str(vid_ci_b)], check=True)
        ci_contacts = root / "ci_contacts"
        assert main([str(vid_ci_a), str(vid_ci_b), "--contact-dir", str(ci_contacts), "--strict"]) == 0
        ci_sheets = sorted(p.name for p in ci_contacts.glob("*_contact.png"))
        assert len(ci_sheets) == 2, f"Case-insensitive collision in contact sheets: {ci_sheets}"

        # Synthetic VFR MP4 containing a single 10ms white flash frame (must not be dropped by passthrough decode)
        vfr_seg1 = root / "vfr1.mp4"
        vfr_flash = root / "vfr_w.mp4"
        vfr_seg2 = root / "vfr2.mp4"
        vfr_txt = root / "vfr_concat.txt"
        vfr_mp4 = root / "vfr_flash.mp4"
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=0.3", "-video_track_timescale", "1000", "-pix_fmt", "yuv420p", str(vfr_seg1)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-loop", "1", "-framerate", "100", "-i", str(white_png), "-frames:v", "1", "-video_track_timescale", "1000", "-pix_fmt", "yuv420p", str(vfr_flash)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=0.3", "-video_track_timescale", "1000", "-pix_fmt", "yuv420p", str(vfr_seg2)],
            check=True,
        )
        vfr_txt.write_text(f"file '{vfr_seg1}'\nfile '{vfr_flash}'\nfile '{vfr_seg2}'\n", encoding="utf-8")
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", str(vfr_txt), "-fps_mode", "vfr", "-video_track_timescale", "1000", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(vfr_mp4)],
            check=True,
        )
        vfr_res = analyze_video(vfr_mp4)
        assert vfr_res["native_frames_checked"] == 19, f"Expected 19 VFR frames, got {vfr_res}"
        assert vfr_res["blank_frames"] >= 1, f"VFR single white frame missed: {vfr_res}"
        assert main([str(vfr_mp4), "--strict"]) == 1

        # Synthetic 2.5s VFR freeze MP4 (0.4s active -> single frame held 2.5s -> 0.4s active)
        frz1 = root / "frz1.mp4"
        frz_hold = root / "frz_hold.mp4"
        frz2 = root / "frz2.mp4"
        frz_txt = root / "frz_concat.txt"
        vfr_freeze_mp4 = root / "vfr_freeze.mp4"
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=15:duration=0.4", "-video_track_timescale", "1000", "-pix_fmt", "yuv420p", str(frz1)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-loop", "1", "-framerate", "0.4", "-i", str(good_png), "-frames:v", "1", "-video_track_timescale", "1000", "-pix_fmt", "yuv420p", str(frz_hold)],
            check=True,
        )
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=15:duration=0.4", "-video_track_timescale", "1000", "-pix_fmt", "yuv420p", str(frz2)],
            check=True,
        )
        frz_txt.write_text(f"file '{frz1}'\nfile '{frz_hold}'\nfile '{frz2}'\n", encoding="utf-8")
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "concat", "-safe", "0", "-i", str(frz_txt), "-fps_mode", "vfr", "-video_track_timescale", "1000", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(vfr_freeze_mp4)],
            check=True,
        )
        vfr_frz_res = analyze_video(vfr_freeze_mp4)
        assert vfr_frz_res["mid_motion_stalls"], f"2.5s VFR freeze missed: {vfr_frz_res}"
        assert main([str(vfr_freeze_mp4), "--strict", "--fail-on-stalls"]) == 1

        # Fragmented MP4 with a corrupted frame packet (triggers ffmpeg -xerror non-zero exit)
        corrupt_mp4 = root / "corrupt_frag.mp4"
        subprocess.run(
            ["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=15:duration=1.0",
             "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+frag_keyframe+empty_moov", str(corrupt_mp4)],
            check=True,
        )
        corrupt_bytes = bytearray(corrupt_mp4.read_bytes())
        mid = (len(corrupt_bytes) * 2) // 3
        for idx in range(mid, min(mid + 64, len(corrupt_bytes))):
            corrupt_bytes[idx] ^= 0xFF
        corrupt_mp4.write_bytes(corrupt_bytes)
        assert main([str(corrupt_mp4), "--strict"]) == 1

        print(
            f"check-e2e-frames self-test passed (nested=ok, missing=flagged, white/black/flat=flagged, "
            f"stalls={len(vid_res['mid_motion_stalls'])}, flash60={flash_res['blank_frames']}, contact_sheet=ok, compare_strict=ok)."
        )
        return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify E2E screenshots and videos for blank/flat/stalled frames.")
    parser.add_argument("paths", nargs="*", help="PNG/JPG screenshots, MP4/MOV videos, or directories")
    parser.add_argument("--contact-dir", type=Path, default=None, help="Directory for video contact sheets")
    parser.add_argument("--json-out", type=Path, default=None, help="Write JSON report to file")
    parser.add_argument("--check-placeholders", action="store_true", help="Flag neutral-gray stuck artwork patches")
    parser.add_argument("--strict", action="store_true", help="Exit 1 on missing/empty inputs, blank/flat frames, or 0-frame videos")
    parser.add_argument("--fail-on-stalls", action="store_true", help="Treat video mid_motion_stalls as failures under --strict")
    parser.add_argument("--require-motion", action="store_true", help="Fail under --strict if a video has zero active motion frames")
    parser.add_argument("--compare", nargs=2, type=Path, metavar=("BEFORE_DIR", "AFTER_DIR"), help="Generate Before->After sheets")
    parser.add_argument("--compare-out", type=Path, default=None, help="Output directory for Before->After sheets")
    parser.add_argument("--self-test", action="store_true", help="Run synthetic verification with ffmpeg lavfi")
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_test()

    if not args.paths and not args.compare:
        parser.error("Provide at least one path/directory, --compare, or --self-test")

    contact_dir = args.contact_dir
    screenshots: list[dict] = []
    videos: list[dict] = []
    unreadable_images: list[str] = []
    expanded, missing_inputs, empty_dirs = expand_inputs(args.paths)

    used_sheet_names: set[str] = set()
    for p in expanded:
        ext = p.suffix.lower()
        if ext in IMAGE_EXTS:
            try:
                w, h, frames = decode_rgb_frames(p, scale_w=180)
            except subprocess.CalledProcessError:
                frames = []
                w = h = 0
            if frames:
                res = analyze_image_frame(frames[0], w, h, detect_placeholders=args.check_placeholders)
                res["file"] = str(p)
                screenshots.append(res)
            else:
                unreadable_images.append(str(p))
        elif ext in VIDEO_EXTS:
            planned_sheet = contact_sheet_path_for(p, contact_dir, used_sheet_names) if contact_dir is not None else None
            if planned_sheet is not None:
                planned_sheet.unlink(missing_ok=True)
            try:
                videos.append(analyze_video(p, contact_dir=contact_dir, sheet_path=planned_sheet))
            except subprocess.CalledProcessError as exc:
                entry = {
                    "file": str(p),
                    "native_frames_checked": 0,
                    "frames_analyzed": 0,
                    "blank_frames": 0,
                    "mid_motion_stalls": [],
                    "contact_sheet": None,
                }
                if contact_dir is not None:
                    entry["contact_sheet_error"] = f"{p.name}: video probe/decode failed ({exc})"
                videos.append(entry)

    comparisons: list[str] = []
    compare_errors: list[str] = []
    if args.compare:
        for cmp_dir in args.compare:
            if not cmp_dir.is_dir():
                missing_inputs.append(str(cmp_dir))
        if all(cmp_dir.is_dir() for cmp_dir in args.compare):
            out_dir = args.compare_out or Path("before_after_sheets")
            comparisons, compare_errors = generate_before_after_sheets(args.compare[0], args.compare[1], out_dir)

    blank_shots = [s["file"] for s in screenshots if s.get("is_blank_or_flat")]
    placeholder_shots = [s["file"] for s in screenshots if s.get("potential_placeholder_stall")]
    blank_videos = [v["file"] for v in videos if v.get("blank_frames", 0) > 0]
    zero_frame_videos = [v["file"] for v in videos if v.get("native_frames_checked", 0) == 0]
    static_videos = [v["file"] for v in videos if v.get("active_motion_frames", 0) == 0]
    stalled_videos = [v["file"] for v in videos if v.get("mid_motion_stalls")]
    contact_sheet_errors = [v["contact_sheet_error"] for v in videos if v.get("contact_sheet_error")]

    report = {
        "summary": {
            "missing_inputs": missing_inputs,
            "empty_directories": empty_dirs,
            "unreadable_images": unreadable_images,
            "screenshots_checked": len(screenshots),
            "videos_checked": len(videos),
            "blank_or_flat_screenshots": blank_shots,
            "placeholder_stalled_screenshots": placeholder_shots,
            "videos_with_blank_frames": blank_videos,
            "videos_with_zero_frames": zero_frame_videos,
            "videos_with_zero_motion": static_videos,
            "videos_with_mid_motion_stalls": stalled_videos,
            "before_after_sheets": comparisons,
            "compare_errors": compare_errors,
            "contact_sheet_errors": contact_sheet_errors,
        },
        "screenshots": screenshots,
        "videos": videos,
    }

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(report, indent=2), encoding="utf-8")

    print(json.dumps(report, indent=2))

    if args.strict:
        no_analyzed_artifacts = (len(screenshots) + len(videos) == 0) and not comparisons
        missing_comparisons = bool(args.compare) and not comparisons
        failed = bool(
            missing_inputs
            or empty_dirs
            or unreadable_images
            or no_analyzed_artifacts
            or missing_comparisons
            or compare_errors
            or contact_sheet_errors
            or blank_shots
            or blank_videos
            or zero_frame_videos
        )
        if args.check_placeholders and placeholder_shots:
            failed = True
        if args.fail_on_stalls and stalled_videos:
            failed = True
        if args.require_motion and static_videos:
            failed = True
        if failed:
            return 1
    if missing_inputs or compare_errors or contact_sheet_errors:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
