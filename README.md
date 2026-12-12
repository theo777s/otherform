<p align="center">
  <a href="https://getotherform.pages.dev/"><img src="Assets/Logo/otherform-word-box.svg" alt="Otherform" width="240"></a>
</p>
<p align="center">
  <strong>Convert files locally on your Mac.</strong><br>
  Apple Silicon · macOS 14 Sonoma or later
</p>
<p align="center">
  <a href="https://github.com/theo777s/otherform/releases/latest"><strong>Download</strong></a> ·
  <a href="#install">Homebrew</a> ·
  <a href="#command-line">CLI</a> ·
  <a href="https://getotherform.pages.dev/">Website</a>
</p>

<p align="center">
  <img src="Assets/convert.png" alt="Otherform with two JPEGs and a PNG ready to convert to WebP in the same folder" width="480">
</p>

## Features

- **Private by design.** Convert files offline on your Mac. No uploads, accounts or subscriptions.
- **One app for everyday formats.** Convert photos and video, extract audio, merge PDFs, read scanned text with OCR or split Excel sheets into separate tables.
- **Fit a file under a size limit.** Set a KB or MB target for supported images and videos. Otherform checks the final size before saving.
- **Keep the tracks you need.** Video exports carry over compatible audio and subtitles and flag anything that can't transfer.
- **Work in batches.** Drop files onto the Dock icon, reorder them and choose where to save. Use **Convert Again** to try another format without overwriting earlier exports.
- **Automate repeat jobs.** Use the command line to convert files, inspect media and get JSON results for scripts.

## Install

**Homebrew** installs the Mac app and the `otherform` command together.

```sh
brew install --cask theo777s/tap/otherform
```

**Prefer a disk image?** Open the [latest release](https://github.com/theo777s/otherform/releases/latest), download the file ending in `-arm64.dmg`, then open it and drag **Otherform** into **Applications**. Launch the app from there.

<details>
<summary>First launch and updates</summary>

The app is ad-hoc signed and hasn't been notarised by Apple. If macOS blocks the first launch, check that you downloaded the official release before choosing **System Settings → Privacy & Security → Open Anyway**.

To update a Homebrew install, run `brew upgrade --cask otherform`. From 2.2.0 onward, Otherform verifies the Ed25519 signature of in-app updates before opening the disk image.

</details>

## Convert a file

1. Drop files onto the window or Dock icon. You can also paste an image with **⌘V**.
2. Choose an output format and destination. Open the sliders to adjust settings for that format.
3. Click **Convert**. Use **Convert Again** to try another format with the same originals. Earlier exports stay in place.

## Formats

| Start with | Try |
| --- | --- |
| Images and vectors | Convert HEIC to JPEG, SVG to PNG or photos to lossless WebP. Extract text with Vision OCR. |
| Video and audio | Convert MOV to MP4, make a GIF, extract audio or render a waveform. |
| PDFs and documents | Merge PDFs, export a page range as images, read scanned text or save DOCX as PDF. |
| Tables and data | Convert XLSX, CSV, TSV, JSON, YAML, XML and property lists. Export one or all XLSX sheets without LibreOffice. Table exports keep values only and omit formulas and styling. |
| Subtitles | Convert SRT to WebVTT or save a plain text transcript. |

<details>
<summary>More formats and requirements</summary>

Available outputs depend on the source, macOS encoders and installed tools. For a batch, the app shows formats shared by the selected files.

- **Images** include JPEG, PNG, HEIC, AVIF, WebP, GIF, TIFF, BMP, ICO, JPEG 2000 and supported camera RAW inputs.
- **Video** includes MP4, MOV, MKV, WebM, AVI and M4V. Export a still as PNG, JPEG or WebP.
- **Audio** includes MP3, WAV, FLAC, AAC, M4A, Opus and AIFF. Export a waveform or spectrogram as PNG, JPEG, WebP or PDF.
- **Documents** include Markdown, TXT, RTF, HTML, DOCX and ODT. Complex layouts can change during conversion.
- **Office** conversions from XLS, ODS, PPT, PPTX and ODP require a separate LibreOffice installation.

</details>

## Command line

After installing with Homebrew, run these examples from a folder containing your files. Replace the sample names with your own. For Excel exports from another folder, use an absolute input path.

```sh
# See what a file can become
otherform targets photo.heic

# Convert a photo and strip metadata
otherform photo.heic --to webp --strip-metadata --target-mb 1

# Inspect a video for a script
otherform probe clip.mov --json

# Export the first three PDF pages
otherform report.pdf --to png --pages 1-3 --dpi 144

# Turn a CSV into an Excel workbook
otherform table.csv --to xlsx
```

Use `--out-dir` to choose a destination. By default, files are saved beside the originals. Run `otherform --help` for options or `otherform formats --json` for a machine-readable list.

## Privacy

Otherform is free and open source. Conversions run on your Mac. FFmpeg, FFprobe and WebP tools ship with the app, so you can convert offline. Otherform contacts GitHub to check for updates. Unfinished queues store file paths locally for recovery, and pasted images may be cached on disk.

## Build from source

Use an Apple Silicon Mac with Apple's command-line developer tools, Python 3 and Homebrew in `/opt/homebrew`. From the repository root, run

```sh
brew install ffmpeg webp
./build.sh
./test.sh
```

Open `dist/Otherform.app` or run `./otherform --help` to use the local build.

[Contributing](CONTRIBUTING.md) · [MIT licence](LICENSE) · [Third-party licences](THIRD-PARTY.md) · [Release history](https://github.com/theo777s/otherform/releases)
