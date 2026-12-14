# Third-Party Components

Otherform's Swift source code is licensed under the MIT License.

Prebuilt macOS bundles include local copies of the following open-source media tools and their dynamic libraries:

- **yt-dlp** (standalone macOS executable, GPLv3 or later) — <https://github.com/yt-dlp/yt-dlp#licensing>
- **FFmpeg** (`ffmpeg`, `ffprobe`, `libav*`, and linked codecs including `x264`, `x265`, `libvpx`, `SVT-AV1`, `dav1d`, `LAME`, `Opus`, `mpg123`, `libvmaf`) — <https://ffmpeg.org/>
- **libwebp** (`cwebp`, `dwebp`, `libwebp`, `libsharpyuv`) — <https://chromium.googlesource.com/webm/libwebp/>

Apple system frameworks (`AppKit`, `SwiftUI`, `ImageIO`, `CoreGraphics`, `PDFKit`, `CoreText`, `Vision`, `FinderSync`) are provided by macOS.

Corresponding third-party license texts are included inside `Otherform.app/Contents/Resources/Licenses`. Each third-party component remains governed by its own license.

Each release includes MediaSources.zip. For Homebrew components, Source.txt lists the upstream source and available checksum or revision, and Formula.rb contains the Homebrew build recipe. The matching Otherform tag includes scripts/bundle_tools.py, which copies the binaries, adjusts library paths and signs them. The same notices and recipes are in the application’s Contents/Resources/Licenses folder.
