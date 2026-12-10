# Contributing

Keep it small, test it hard, show it working.

## Pull requests

- One change per PR.
- Fill in the PR template: **What**, **Why**, **Proof**, **Tested on**, **Checklist**. Keep descriptions short and direct.
- Never delete a section. If one doesn't apply, write `N/A`, and mark any non-applicable checklist item with `(N/A)`. Proof is never `N/A` for a visible UI change.
- **Proof is required for anything visible in Otherform:** a screenshot for static UI changes, or a short screen recording for animations, morphs, and window resizing. Show before and after when changing existing behavior.
- Try to break what you made before opening the PR — test with Light Mode, Dark Mode, Reduce Motion, Reduce Transparency, empty queue, single file, and multi-file mixed batches.
- Build with `./build.sh`, test in the app, and run `./test.sh` before opening a PR.

## Architecture

Otherform is intentionally small and dependency-free. Keep it that way:

- `Sources/Engine.swift` — format registry, cached tool discovery, event-driven subprocess runner, atomic `RENAME_EXCL` staging, and top-level `convert()` dispatcher.
- `Sources/MediaEngine.swift` — `ffprobe` inspection, Apple Silicon VideoToolbox (`h264_videotoolbox`, `hevc_videotoolbox`, `prores_videotoolbox`), stream-copy remuxing, audio codecs, waveforms/spectrograms, black-square video, and subtitles.
- `Sources/DocumentEngine.swift` — `ImageIO`, native SVG rasterization, pure CoreGraphics `CGPDFDocument` rendering, Apple Vision OCR, Markdown, and `textutil` / `CoreText`.
- `Sources/DataEngine.swift` — `UTF8` RFC 4180 CSV/TSV, JSON, YAML, XML, Plist, HTML tables, and native `.xlsx` reader/writer.
- `Sources/App.swift` — SwiftUI Liquid Glass window, file grid, dynamic format chips, menu bar, and `--cli` entrypoint.
- `Sources/Updater.swift` — lightweight GitHub Releases updater.
- `Sources/FinderExtension.swift` — read-only Finder Sync right-click submenu.

## Adding a format or conversion

1. Register input extensions and output formats in `Engine.swift` (`formats`, `family(_:)`, `targets(_:)`).
2. Implement the conversion in the matching engine file (`MediaEngine`, `DocumentEngine`, or `DataEngine`). Never write directly to the destination path — always write into `workspace` so `Engine.convert` moves it atomically.
3. Keep conversions **100% local**. Never introduce network calls inside any conversion path (`ffmpeg` must keep `-protocol_whitelist file,pipe`; `textutil` must keep `-noload -nostore`).
4. Add an end-to-end round-trip or decode verification check in `tests/Integration.swift`.

## Testing

```sh
./build.sh
./test.sh
```

`./test.sh` compiles the engine and runs real file conversions (images, SVG, PDFs, Excel, data formats, Markdown, video/audio codecs, waveforms, cancellation, concurrent atomic writes, and temp cleanup). It exits non-zero if any check fails.

## Releasing

1. Bump `CFBundleShortVersionString` in `scripts/package.py` and commit to `main`.
2. Tag and push:
   ```sh
   git tag v2.1.0 && git push origin v2.1.0
   ```
3. The Release workflow builds `Otherform.app` with Xcode's `actool` (compiling `Assets.car` for Light/Dark/Tinted icons), bundles `ffmpeg` and `libwebp`, runs `./test.sh`, builds `Otherform-<version>-arm64.dmg`, and publishes the GitHub Release.
4. Existing installs detect the new release automatically via **Otherform → Check for Updates…** (or on next launch).

## Commits

- Use [Conventional Commits](https://www.conventionalcommits.org): e.g. `fix(engine): handle rotated PDF pages`, `feat(ui): add spectrogram toggle`.
- Imperative, lowercase, under 72 characters. Add a body only if the diff would be unclear without it.
- No tool or AI attribution trailers (`Co-authored-by: ...`, `Generated with ...`).

## AI tools

Use whatever tools you like. You are responsible for everything you submit: it must work cleanly, respect the codebase's simplicity, and be tested by you.

No slop: no padded PR descriptions, generated summaries, or filler. PRs that read like unchecked AI output will be closed without review.

## Never

- Add telemetry, analytics, accounts, or network calls inside conversion paths.
- Commit build caches (`build/`, `dist/`), personal paths, or someone else's signing certificate.
