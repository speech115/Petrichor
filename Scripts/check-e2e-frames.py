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
        "-v", "error",
        "-i", str(path),
        "-vf", vf,
        "-f", "rawvideo",
        "-pix_fmt", "rgb24",
        "-",
    ]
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


def analyze_video(path: Path, contact_dir: Path | None = None) -> dict:
    info = probe_video(path)
    src_fps = info["fps"] if info["fps"] > 0 else 30.0

    # Pass 1: Check ALL native frames for blank/white/black/flat flashes before any fps downsampling.
    w, h, native_frames = decode_rgb_frames(path, scale_w=160, fps=None)
    blank_indices: list[int] = []
    for idx, frame in enumerate(native_frames):
        st = analyze_image_frame(frame, w, h)
        if st["is_blank_or_flat"]:
            blank_indices.append(idx)

    # Pass 2: Sample at <= 30 fps for motion / stall / spike analysis (reuse Pass 1 if already <= 30 fps).
    if src_fps > 30.0:
        sample_fps = 30.0
        _, _, motion_frames = decode_rgb_frames(path, scale_w=160, fps=sample_fps)
    else:
        sample_fps = src_fps
        motion_frames = native_frames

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
    if contact_dir is not None and native_frames:
        contact_dir.mkdir(parents=True, exist_ok=True)
        parent_tag = path.parent.name.strip()
        sheet_name = f"{parent_tag}_{path.stem}_contact.png" if parent_tag else f"{path.stem}_contact.png"
        sheet_path = contact_dir / sheet_name
        dur = max(info["duration"], 0.5)
        fps_tile = min(4.0, 12.0 / dur)
        cmd = [
            "ffmpeg",
            "-y",
            "-v", "error",
            "-i", str(path),
            "-vf", f"fps={fps_tile:.5f},scale=360:-2,tile=4x3",
            "-frames:v", "1",
            str(sheet_path),
        ]
        subprocess.run(cmd, check=False)
        if sheet_path.exists():
            contact_sheet = str(sheet_path)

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
    }


def generate_before_after_sheets(before_dir: Path, after_dir: Path, out_dir: Path) -> list[str]:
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

    generated: list[str] = []
    for b_path, a_path, label in pairs:
        out_path = out_dir / f"{label}_before_after.png"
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
        subprocess.run(cmd, check=False)
        if out_path.exists():
            generated.append(str(out_path))
    return generated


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

        print(
            f"check-e2e-frames self-test passed (nested=ok, missing=flagged, white/black/flat=flagged, "
            f"stalls={len(vid_res['mid_motion_stalls'])}, flash60={flash_res['blank_frames']}, contact_sheet=ok)."
        )
        return 0


def main() -> int:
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
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    if not args.paths and not args.compare:
        parser.error("Provide at least one path/directory, --compare, or --self-test")

    contact_dir = args.contact_dir
    screenshots: list[dict] = []
    videos: list[dict] = []
    unreadable_images: list[str] = []
    expanded, missing_inputs, empty_dirs = expand_inputs(args.paths)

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
            try:
                videos.append(analyze_video(p, contact_dir=contact_dir))
            except subprocess.CalledProcessError:
                videos.append({"file": str(p), "native_frames_checked": 0, "frames_analyzed": 0, "blank_frames": 0, "mid_motion_stalls": []})

    comparisons: list[str] = []
    if args.compare:
        out_dir = args.compare_out or Path("before_after_sheets")
        comparisons = generate_before_after_sheets(args.compare[0], args.compare[1], out_dir)

    blank_shots = [s["file"] for s in screenshots if s.get("is_blank_or_flat")]
    placeholder_shots = [s["file"] for s in screenshots if s.get("potential_placeholder_stall")]
    blank_videos = [v["file"] for v in videos if v.get("blank_frames", 0) > 0]
    zero_frame_videos = [v["file"] for v in videos if v.get("native_frames_checked", 0) == 0]
    static_videos = [v["file"] for v in videos if v.get("active_motion_frames", 0) == 0]
    stalled_videos = [v["file"] for v in videos if v.get("mid_motion_stalls")]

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
        },
        "screenshots": screenshots,
        "videos": videos,
    }

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(report, indent=2), encoding="utf-8")

    print(json.dumps(report, indent=2))

    if args.strict:
        failed = bool(
            missing_inputs
            or empty_dirs
            or unreadable_images
            or (len(screenshots) + len(videos) == 0)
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
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
