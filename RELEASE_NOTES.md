## Otherform 2.2.0

### File conversion
- Convert Again reuses the originals and leaves previous exports in place. Save beside the original, on the Desktop, in Downloads or in a folder you choose.
- Enter a size limit in KB or MB for supported images and videos. Otherform checks the final size before saving and reports when a limit cannot be met.
- PNG keeps transparency. Enable **Allow smaller dimensions** to reduce resolution when necessary. WebP also has a lossless option.
- Video exports retain compatible audio and subtitle tracks. Otherform reports incompatible tracks instead of silently dropping them.
- Export one Excel worksheet or save each sheet as a separate file. Table exports use cell values and do not preserve workbook styling or formulas.

### Workflow and reliability
- Drag files to reorder them, or right-click a tile for Quick Look, Finder, retry and ordering actions. Arrow keys select files and Shift–Arrow moves them.
- Improved Dock drops, conversion progress, cancellation and handling of moved or disconnected files. Completion sound is optional and off by default.
- Interrupted queues reopen for review. Conversions prevent idle sleep and adjust concurrency to available memory and workload.
- FFmpeg, FFprobe and WebP ship inside the app. No media tool download is required. The build checks the tools and their linked libraries.
- Added format-specific output checks and checks for common personal metadata when stripping is enabled.

### Updates and installation
This release introduces Ed25519 verification for future in-app updates. The DMG includes an ad-hoc signed app. Apple notarisation is separate and macOS may prompt on first launch.

Download **Otherform-2.2.0-arm64.dmg** for Apple Silicon and drag Otherform into Applications. For Homebrew, use `brew install --cask theo777s/tap/otherform` or `brew upgrade --cask otherform`.

The `.sha256` and `.sig` files accompany the DMG. **MediaSources.zip** contains third-party notices, build recipes and links to the corresponding upstream sources.
