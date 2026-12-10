<p align="center">
  <a href="https://getotherform.pages.dev">
    <img src="Assets/Logo/otherform-word-box.svg" alt="otherform" width="240" />
  </a>
</p>

<p align="center">
  <strong>Turn any file to an otherform.</strong><br />
  Fast, lightweight, 100% local file converter for Apple Silicon Macs.<br />
  <a href="https://getotherform.pages.dev">getotherform.pages.dev</a> · <a href="https://github.com/theo777s/otherform/releases/latest">Download</a>
</p>

---

Built with native Swift, SwiftUI Liquid Glass, Apple VideoToolbox, ImageIO, Vision OCR, PDFKit, FFmpeg, and libwebp.

No accounts, no cloud uploads, no telemetry, no subscriptions, and no file limits.

## Install

### Homebrew

```sh
brew install --cask theo777s/tap/otherform
```

### Direct Download

1. Download `Otherform-2.0.0-arm64.dmg` from [GitHub Releases](https://github.com/theo777s/otherform/releases/latest).
2. Drag **Otherform** down into **Applications**.
3. Launch **Otherform** from Applications.

> **Note:** This open-source release is ad-hoc signed rather than notarized with a paid Apple Developer ID. On first DMG launch, click **Done**, then open **System Settings → Privacy & Security → Open Anyway** (or run `xattr -cr /Applications/Otherform.app`). Homebrew installs handle this automatically.

## Supported Conversions

| Category | Inputs | Outputs |
|---|---|---|
| **Images & Vectors** | JPEG, PNG, HEIC/HEIF, AVIF, WebP, GIF, TIFF, BMP, ICO, ICNS, JPEG 2000, SVG, PSD, camera RAW (DNG, CR2, NEF, ARW, ORF, RW2, RAF) | PNG, JPEG, WebP, AVIF, HEIC, TIFF, BMP, GIF, JPEG 2000, ICO, PDF, **TXT (Apple Vision OCR)** |
| **Video** | MP4, MOV, MKV, WebM, AVI, M4V, MPEG, TS/MTS/M2TS, VOB, OGV, WMV, FLV, 3GP, MXF | MP4 (H.264 / HEVC hardware-accelerated), MOV (H.264 / ProRes 422), MKV, WebM (VP9), AVI, M4V, animated GIF, audio extraction, poster frame images (PNG, JPEG, WebP) |
| **Audio** | MP3, WAV, FLAC, AAC, M4A, OGG, Opus, AIFF, CAF, WMA, AC3, AMR, APE, ALAC | MP3, WAV, FLAC, M4A, AAC, Opus, OGG, AIFF, CAF, **Waveform / Spectrogram images (PNG, JPEG, WebP, PDF)**, **Black-square Video (MP4, MOV, MKV, WebM)** |
| **PDF** | Unlocked PDFs | PNG, JPEG, WebP, TIFF, HEIC per page (selectable range & DPI), **TXT (embedded text + automatic Vision OCR for scanned PDFs)** |
| **Documents** | TXT, Markdown (`.md`), RTF, HTML, DOC, DOCX, ODT, WordML, WebArchive | TXT, Markdown, RTF, HTML, DOCX, ODT, PDF |
| **Data & Spreadsheets** | CSV, TSV, JSON, YAML, XML, Plist, **Excel (`.xlsx`)** | CSV, TSV, JSON, YAML, XML, Plist, **Excel (`.xlsx`, native — no LibreOffice required)**, HTML tables |
| **Subtitles** | SRT, WebVTT, ASS/SSA | SRT, WebVTT, TXT (plain transcript) |
| **Optional Office** | XLS, ODS, PPT, PPTX, ODP *(when LibreOffice is installed)* | PDF, XLSX, ODS, CSV, PPTX, ODP |

## Highlights

- **100% local & private:** Zero network access; `ffmpeg` is restricted to `-protocol_whitelist file,pipe` and `textutil` runs with `-noload -nostore`.
- **Hardware-accelerated:** Uses Apple Silicon `VideoToolbox` (`h264_videotoolbox`, `hevc_videotoolbox`, `prores_videotoolbox`) and smart stream-copy remuxing (`-c copy`) whenever codecs already match.
- **Safe atomic writes:** Conversions stage in a temporary folder on the destination volume and move into place atomically with `RENAME_EXCL` — originals are never overwritten.
- **Finder & CLI included:** Right-click any file in Finder (*Otherform* submenu or *Services*) or convert from Terminal:

```sh
./otherform photo.heic --to webp
./otherform clip.mov --to hevc --quality 85 --max-size 1920
./otherform song.flac --to png               # 1920x640 waveform
./otherform song.flac --to jpg --spectrogram # frequency spectrogram
./otherform song.flac --to mp4               # 1080x1080 black-square video
./otherform report.pdf --to png --pages 1-3 --dpi 144
./otherform table.csv --to xlsx
```

## Build from Source

Requires macOS 14+ (macOS 26+ for native Liquid Glass) on Apple Silicon with Apple's Swift command-line tools.

```sh
# 1. Build Otherform.app and OtherformFinder.appex
./build.sh

# 2. (Optional) Bundle Homebrew ffmpeg/ffprobe/cwebp/dwebp into dist/Otherform.app
python3 scripts/bundle_tools.py

# 3. Run the integration test suite
./test.sh

# 4. Build the distributable DMG
./scripts/create_dmg.sh
```

## License

Otherform's source code is released under the [MIT License](LICENSE). See [THIRD-PARTY.md](THIRD-PARTY.md) for licenses of bundled media tools.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).
