# Petrichor E2E Multimodal Visual Audit Checklist (Before -> After)

Use this checklist for every UI/visual/storage PR (`PR 4`, `PR 5`, `PR 6`, `PR 7`, and combined `SCOREBOARD_AFTER`).
All checks MUST be reviewed across **both Light Mode and Dark Mode** on real-cover / long-list data using actual PNG screenshots, video contact sheets, and `Scripts/check-e2e-frames.py` output — never from code inspection alone.

## 0. Automated Pre-Check (`Scripts/check-e2e-frames.py`)
- [ ] `python3 Scripts/check-e2e-frames.py <artifacts_dir> --strict --check-placeholders --contact-dir <contacts_dir> --json-out <report.json>` exits `0`.
- [ ] `blank_or_flat_screenshots`: `[]` (`0` blank/white/black/flat PNGs).
- [ ] `videos_with_blank_frames`: `[]` (`0` blank frames in any MP4/MOV).
- [ ] `mid_motion_stalls`: `0` unexpected freezes inside active scroll/transition spans.
- [ ] `placeholder_stalled_screenshots`: `[]` (`0` settled screens stuck on neutral-gray placeholder notes).
- [ ] Side-by-side Before -> After comparison sheets generated via `--compare <before_dir> <after_dir> --compare-out <sheets_dir>`.

---

## 1. Layout & Alignment
- [ ] **macOS Home / TrackTable bottom clearance:** Floating `PlayerView` capsule never clips or covers the bottom track row, Home `Artists` avatars/names, or scroll content.
- [ ] **macOS `1000x650` & Open Right Inspector:** No clipping of `Shuffle` / left capsule controls, LCD progress bar, or bottom sidebar items (`All Songs` / `Все треки` reachable and unclipped).
- [ ] **iOS Home / Lists / TabBar & MiniPlayer:** Scrollable content clears translucent `MiniPlayer` and floating `TabBar` with readable scroll-edge clearance; TabBar does not jump/collapse unexpectedly on short lists.
- [ ] **iOS Favorites Header:** Large star artwork does not collide with `.searchable` bar on open or with status bar / Dynamic Island on scroll.

## 2. Text Truncation & Contrast (Light & Dark Mode)
- [ ] **Theme propagation:** Dark Mode screenshots genuinely render Dark surfaces (`mean_luma` appropriately dark, light text, dark chrome); Light Mode renders crisp Light surfaces.
- [ ] **macOS & iOS truncation:** Titles/subtitles truncate cleanly with ellipses (`...`) rather than mid-glyph edge clipping; sidebar/row labels remain legible.
- [ ] **iOS Lyrics / Now Playing contrast:** Action links (e.g. `Enable Online Lyrics`), volume track (`NowPlayingVolumeRow`), and secondary labels stay clearly legible against dynamic `PlayerBackground` palettes.
- [ ] **macOS Light Immersive & MiniPlayer glass:** Top-right Immersive chrome and `PlayerView` controls remain crisp over light gradients and bright list artwork.

## 3. Blur & Material Artifacts
- [ ] **iOS Favorites scroll-blur:** Smooth static-layer cross-fade with zero offscreen `CG Raster Data` / `IOSurface` spike, zero blurred red blob over Dynamic Island, zero left-edge vertical seam.
- [ ] **iOS Playlist & Queue edge fades:** Top bar pill blur does not bleed noisy row text halos; `NowPlayingQueuePanel` History/Playing Next edges fade smoothly without hard artwork slicing.
- [ ] **macOS Immersive backdrop:** Tinted/blurred cover ambiance present in both Light and Dark modes (no flat `#FFFFFF` void).

## 4. Artwork Loading & Scroll Flicker
- [ ] **Header collages:** `Все треки` / `All Songs` 2x2 header collage renders consistently on macOS (`PlaylistDetailView`) and iOS.
- [ ] **Discover initial render:** `DiscoverView` / `Открытия` populates tracks immediately (`< 100 ms`) in both Light and Dark modes with zero empty-table flash.
- [ ] **Fast scroll pop-in:** Scrolling long playlists (`TrackTable` / `Perf Big`) loads thumbnails promptly with zero stuck placeholder notes once settled.

## 5. Metadata, Play-State & Accessibility Sync
- [ ] **Play/Pause parity (iOS Search & Lists vs MiniPlayer):** `Top Result` badge (`||` vs `▶`) matches `MiniPlayer` and `NowPlayingScreen` immediately on every toggle.
- [ ] **Active indicator vs selection:** Paused active tracks do not display misleading live-playing animations; macOS row selection and playing indicator stay consistent.
- [ ] **Queue History & NowPlaying titles:** Track switches update `History` / `Playing Next` and title transitions cleanly without overlapping text.
- [ ] **A11y isolation:** When iOS `NowPlayingScreen` `.fullScreenCover` is open, underlying `TabView` / `MiniPlayer` elements are hidden from accessibility focus.

## 6. Overall Visual Polish & Verdict
- [ ] **Before -> After delta:** Every Blocker and Major defect targeted by the PR is visibly resolved in both Light and Dark frames with zero newly introduced regressions.
- [ ] **Reviewer Verdict:** `PASS` / `FAIL` (with specific frame filenames cited for each checked dimension).
