### What's New

#### Made for Agents (CLI Overhaul)
- **Direct CLI invocation:** Run `otherform` directly with `convert`, `merge`, `probe`, `targets`, `formats`, `engines`, or `--to` — no `--cli` wrapper needed (backwards-compatible with `--cli`).
- **Structured `--json` output everywhere:** Machine-readable JSON responses (`ok`, `results`, `inputBytes`, `outputBytes`, `savedPercent`, `durationMs`, `errors`) with deterministic exit codes (`0` / `1` / `2`) for AI agents and scripts.
- **File inspection (`probe`):** Inspect image dimensions, PDF page counts, audio/video codecs & duration, and valid output targets in one JSON call.
- **Parallel batching + full flag parity:** Supports concurrent multi-file conversion, `merge`, `--strip-metadata`, `--target-mb`, `--quiet`, and all 47 output formats.

#### Workflow & UI
- **Drag converted files straight out:** Drag any completed tile directly from Otherform into Slack, Mail, Finder, or a browser.
- **Clipboard paste (`⌘V`):** Paste copied files, screenshots/images, or raw JSON/CSV/Markdown/text straight into the window to convert immediately.
- **Before → After size delta:** Completed tiles display output size and savings (e.g. `3.1 MB (−89%)`).
- **Quick Look (`Spacebar`):** Press Space or double-click any tile to preview the original or converted output natively.
- **Tabler Icons & live file tracking:** Switched all UI icons across the app (including the new top-right settings gear and refined done badge) to [Tabler Icons](https://github.com/tabler/tabler-icons), and added live output checks — if a converted file is moved or deleted, the tile updates to a dotted `?` indicator (`Item moved or deleted`).

#### Privacy & Power Features
- **Strip metadata (`EXIF & GPS`):** Remove camera EXIF, GPS location, and container tags from images, video, and audio in one toggle (or `--strip-metadata` via CLI).
- **Multi-file Merge PDF:** Drop 2+ images or PDFs together to surface a **Merge PDF** chip and combine them into one PDF.
- **Target file size (`Fit under 8 / 25 / 50 MB`):** Automatically tune video bitrate or image compression to land cleanly under upload caps (or `--target-mb` via CLI).
- **macOS Shortcuts (`AppIntents`):** Native **Convert File** action built into Apple's Shortcuts app.

#### Speed & Media Tools
- **Parallel batch conversion:** Converts multiple files concurrently on Apple Silicon with clean multi-process cancellation.
- **Automatic Media Tools manager:** Detects missing `ffmpeg` / `ffprobe` / `cwebp` on first launch and offers one-click install and updates (via Homebrew or direct Apple Silicon binaries into Application Support).
- **Modular Swift architecture:** Split `App.swift` into focused modules (`AppState`, `FileTileView`, `MainView`, `WindowController`, `DependencyManager`, `ShortcutsIntents`).

---

### Install

**Homebrew (recommended — no Gatekeeper prompt):**
```sh
brew install --cask theo777s/tap/otherform
```

**Direct DMG:** Download `Otherform-2.1.0-arm64.dmg` below, drag **Otherform** into **Applications**, and on first launch click **Done** → **System Settings → Privacy & Security → Open Anyway**.
