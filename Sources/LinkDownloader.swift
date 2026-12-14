import Foundation
import Darwin

enum DownloadQuality: String, CaseIterable, Identifiable, Equatable {
    case best = "best"
    case p2160 = "2160"
    case p1080 = "1080"
    case p720 = "720"
    case p480 = "480"
    case audioOnly = "audio"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .best: return "Best"
        case .p2160: return "2160p (4K)"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p480: return "480p"
        case .audioOnly: return "Audio only"
        }
    }
}

struct LinkMetadata: Equatable {
    let title: String
    let host: String
    let thumbnailURL: URL?
    let duration: Double?
    let ext: String?
}

enum LinkDownloader {
    enum NormalizationPlan: Equatable {
        case none
        case stripMetadataOnly
        case remuxToMP4
        case remuxVideoTranscodeAudioToMP4
        case transcodeToH264MP4
        case transcodeAudioToM4A
    }

    private static let quickTimeVideoContainers: Set<String> = ["mp4", "mov", "m4v"]
    private static let quickTimeMP4VideoCodecs: Set<String> = ["h264", "hevc"]
    private static let quickTimeMOVVideoCodecs: Set<String> = ["h264", "hevc", "prores"]
    private static let quickTimeMP4AudioCodecs: Set<String> = ["aac", "mp3", "alac"]
    private static let quickTimeMOVAudioCodecs: Set<String> = ["aac", "mp3", "alac", "pcm_s16le", "pcm_s16be"]
    private static let nonQuickTimeAudioContainers: Set<String> = ["webm", "opus", "ogg", "mka"]

    /// Recognizes a single-line HTTP(S) web URL suitable for media download (X/Twitter, YouTube, etc.).
    static func extractWebURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isNewline),
              !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              host.contains(".") else {
            return nil
        }
        return url
    }

    /// Returns a clean display hostname (e.g. "youtube.com", "x.com").
    static func cleanedHost(for url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        for prefix in ["www.", "m.", "mobile."] {
            if host.hasPrefix(prefix), host.count > prefix.count {
                host = String(host.dropFirst(prefix.count))
                break
            }
        }
        return host
    }

    /// Builds yt-dlp arguments for fetching single-item metadata JSON without downloading media.
    static func buildMetadataArguments(for url: URL) -> [String] {
        [
            "--dump-single-json",
            "--ignore-config",
            "--no-playlist",
            "--playlist-items", "1",
            "--no-warnings",
            "--skip-download",
            url.absoluteString
        ]
    }

    /// Builds yt-dlp arguments for downloading media into a staging directory while preferring
    /// QuickTime/macOS-playable codecs and preserving each site's natural container when possible.
    static func buildArguments(
        for url: URL,
        stagingDirectory: URL,
        quality: DownloadQuality,
        ffmpegDirectory: String? = nil
    ) -> [String] {
        var args = [
            "--ignore-config",
            "--no-playlist",
            "--playlist-items", "1",
            "--no-warnings",
            "--newline",
            "--restrict-filenames",
            "--no-mtime",
            "--progress-template", "download:OTHERFORM_PROGRESS:%(progress._percent_str)s",
            "--print", "after_move:OTHERFORM_FILE:%(filepath)s",
            "-o", "%(title).80s [%(id)s].%(ext)s",
            "-P", stagingDirectory.path
        ]

        switch quality {
        case .audioOnly:
            args += [
                "-f", "bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio/best",
                "-x",
                "--audio-format", "m4a"
            ]
        case .best:
            args += [
                "-S", "vcodec:h265,acodec:aac,ext:mp4:m4a",
                "-f", "bv*+ba/b"
            ]
        case .p2160:
            args += [
                "-S", "res:2160,vcodec:h265,acodec:aac,ext:mp4:m4a",
                "-f", "bv*+ba/b"
            ]
        case .p1080:
            args += [
                "-S", "res:1080,vcodec:h264,acodec:aac,ext:mp4:m4a",
                "-f", "bv*+ba/b"
            ]
        case .p720:
            args += [
                "-S", "res:720,vcodec:h264,acodec:aac,ext:mp4:m4a",
                "-f", "bv*+ba/b"
            ]
        case .p480:
            args += [
                "-S", "res:480,vcodec:h264,acodec:aac,ext:mp4:m4a",
                "-f", "bv*+ba/b"
            ]
        }

        if let ffmpegDirectory, !ffmpegDirectory.isEmpty {
            args += ["--ffmpeg-location", ffmpegDirectory]
        }
        args.append(url.absoluteString)
        return args
    }

    /// Parses yt-dlp `--dump-single-json` stdout into `LinkMetadata`.
    static func parseMetadataJSON(_ data: Data, fallbackURL: URL) throws -> LinkMetadata {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OtherformError("Could not read link metadata.")
        }
        let firstEntry = (root["entries"] as? [[String: Any]])?.first

        func stringField(_ keys: [String]) -> String? {
            for dict in [root, firstEntry].compactMap({ $0 }) {
                for key in keys {
                    if let raw = dict[key] as? String {
                        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    }
                }
            }
            return nil
        }

        func validHTTPURL(_ raw: String?) -> URL? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  let parsed = URL(string: raw),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  parsed.host != nil else {
                return nil
            }
            return parsed
        }

        func numericDouble(_ raw: Any?) -> Double? {
            if let d = raw as? Double { return d }
            if let i = raw as? Int { return Double(i) }
            return nil
        }

        func numericInt(_ raw: Any?) -> Int? {
            if let i = raw as? Int { return i }
            if let d = raw as? Double, d.isFinite { return Int(d) }
            return nil
        }

        func bestThumbnailURL() -> URL? {
            for dict in [root, firstEntry].compactMap({ $0 }) {
                if let direct = validHTTPURL(dict["thumbnail"] as? String) {
                    return direct
                }
                if let list = dict["thumbnails"] as? [[String: Any]], !list.isEmpty {
                    var best: (url: URL, preference: Double, area: Int, index: Int)?
                    for (index, item) in list.enumerated() {
                        guard let thumbURL = validHTTPURL(item["url"] as? String) else { continue }
                        let pref = numericDouble(item["preference"]) ?? 0
                        let width = numericInt(item["width"]) ?? 0
                        let height = numericInt(item["height"]) ?? 0
                        let area = max(0, width) * max(0, height)
                        if let current = best {
                            let isBetter: Bool
                            if pref != current.preference {
                                isBetter = pref > current.preference
                            } else if area != current.area {
                                isBetter = area > current.area
                            } else {
                                isBetter = index > current.index
                            }
                            if isBetter {
                                best = (thumbURL, pref, area, index)
                            }
                        } else {
                            best = (thumbURL, pref, area, index)
                        }
                    }
                    if let best { return best.url }
                }
            }
            return nil
        }

        var duration: Double?
        for dict in [root, firstEntry].compactMap({ $0 }) {
            if let value = numericDouble(dict["duration"]), value.isFinite, value > 0 {
                duration = value
                break
            }
        }

        let host = cleanedHost(for: fallbackURL)
        let title = stringField(["title", "fulltitle"]) ?? (host.isEmpty ? "Web Link" : host)
        let ext = stringField(["ext"])?.lowercased()

        return LinkMetadata(
            title: title,
            host: host,
            thumbnailURL: bestThumbnailURL(),
            duration: duration,
            ext: ext
        )
    }

    /// Fetches link metadata (title, host, thumbnail URL, duration, ext) without downloading media.
    static func fetchMetadata(_ url: URL, cancellation: Cancellation) throws -> LinkMetadata {
        try cancellation.check()
        guard let ytdlp = Engine.tool("yt-dlp") else {
            throw OtherformError("yt-dlp is not installed. Use Settings → Update yt-dlp to download it.")
        }

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(".otherform-meta-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let outFile = tempDir.appendingPathComponent("meta.json")
        let errFile = tempDir.appendingPathComponent("meta.err")
        try Data().write(to: outFile)
        try Data().write(to: errFile)

        let outHandle = try FileHandle(forWritingTo: outFile)
        let errHandle = try FileHandle(forWritingTo: errFile)
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }

        let p = Process()
        p.executableURL = ytdlp
        p.arguments = buildMetadataArguments(for: url)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = outHandle
        p.standardError = errHandle

        var env = ProcessInfo.processInfo.environment
        env["TMPDIR"] = tempDir.path + "/"
        p.environment = env

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }

        try cancellation.attach(p)
        defer { cancellation.detach(p) }

        try p.run()
        if cancellation.isCancelled, p.isRunning { p.terminate() }

        let waitResult = done.wait(timeout: .now() + 30)
        if waitResult == .timedOut {
            if p.isRunning { p.terminate() }
            if done.wait(timeout: .now() + 2.0) == .timedOut, p.isRunning {
                kill(p.processIdentifier, SIGKILL)
                if done.wait(timeout: .now() + 2.0) == .timedOut { p.waitUntilExit() }
            }
            throw OtherformError("Timed out fetching link information.")
        }

        try cancellation.check()

        try? outHandle.synchronize()
        try? errHandle.synchronize()

        if p.terminationStatus != 0 {
            let errText = ((try? String(contentsOf: errFile, encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lastLine = errText.split(whereSeparator: \.isNewline).last.map(String.init) ?? "Could not inspect this link."
            throw OtherformError(lastLine)
        }

        let data = try Data(contentsOf: outFile)
        guard !data.isEmpty else {
            throw OtherformError("No metadata returned for this link.")
        }
        return try parseMetadataJSON(data, fallbackURL: url)
    }

    /// Determines what normalization (if any) is required for a downloaded file to be natively
    /// playable in macOS QuickTime Player and Finder Quick Look.
    static func normalizationPlan(ext rawExt: String, probe: MediaProbe, stripMetadata: Bool) -> NormalizationPlan {
        let ext = rawExt.lowercased()

        if probe.videoCount > 0 {
            let v = probe.videoCodec?.lowercased() ?? ""
            let a = probe.audioCodec?.lowercased()

            let containerOK = quickTimeVideoContainers.contains(ext)
            let videoOKForMP4 = quickTimeMP4VideoCodecs.contains(v)
            let videoOK = ext == "mov" ? quickTimeMOVVideoCodecs.contains(v) : videoOKForMP4

            let audioOKForMP4 = probe.audioCount == 0 || (a.map { quickTimeMP4AudioCodecs.contains($0) } ?? false)
            let audioOK = ext == "mov"
                ? (probe.audioCount == 0 || (a.map { quickTimeMOVAudioCodecs.contains($0) } ?? false))
                : audioOKForMP4

            if containerOK && videoOK && audioOK {
                return stripMetadata ? .stripMetadataOnly : .none
            }
            if videoOKForMP4 {
                return audioOKForMP4 ? .remuxToMP4 : .remuxVideoTranscodeAudioToMP4
            }
            return .transcodeToH264MP4
        }

        if probe.audioCount > 0 {
            if nonQuickTimeAudioContainers.contains(ext) {
                return .transcodeAudioToM4A
            }
            return stripMetadata ? .stripMetadataOnly : .none
        }

        return .none
    }

    /// Inspects a staged downloaded file with `MediaEngine.probe` and remuxes or transcodes it once
    /// inside `workspace` if it is not natively QuickTime-playable (or if `stripMetadata` is requested).
    /// Removes the unplayable intermediate inside `workspace` so only one clean playable file remains.
    static func normalizeForQuickTime(
        _ fileURL: URL,
        stripMetadata: Bool,
        workspace: URL,
        cancellation: Cancellation,
        progress: @escaping (Double) -> Void = { _ in }
    ) throws -> URL {
        try cancellation.check()
        let probe = MediaEngine.probe(fileURL, workspace: workspace, cancellation: cancellation)
        let ext = fileURL.pathExtension.lowercased()
        let plan = normalizationPlan(ext: ext, probe: probe, stripMetadata: stripMetadata)

        guard plan != .none else {
            return fileURL
        }

        guard let ffmpeg = Engine.tool("ffmpeg") else {
            // If ffprobe/ffmpeg are unavailable, return the original file rather than failing unexpectedly.
            return fileURL
        }

        let fm = FileManager.default
        let baseArgs = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-protocol_whitelist", "file,pipe", "-i", fileURL.path]
        let metaArgs = stripMetadata ? ["-map_metadata", "-1", "-map_metadata:s", "-1"] : []
        let hevcTagArgs = probe.videoCodec?.lowercased() == "hevc" ? ["-tag:v", "hvc1"] : []
        let targetExt: String
        switch plan {
        case .none, .stripMetadataOnly:
            targetExt = ext
        case .remuxToMP4, .remuxVideoTranscodeAudioToMP4, .transcodeToH264MP4:
            targetExt = "mp4"
        case .transcodeAudioToM4A:
            targetExt = "m4a"
        }

        let tempOut = workspace.appendingPathComponent(".normalized-\(UUID().uuidString)." + targetExt)
        defer { try? fm.removeItem(at: tempOut) }

        switch plan {
        case .none:
            return fileURL

        case .stripMetadataOnly:
            var args = baseArgs
            if probe.videoCount > 0 {
                args += ["-map", "0:V:0", "-map", "0:a?", "-c", "copy"] + hevcTagArgs + metaArgs
                if quickTimeVideoContainers.contains(targetExt) { args += ["-movflags", "+faststart"] }
            } else {
                args += ["-map", "0:a", "-c", "copy"] + metaArgs
                if ["m4a", "mp4", "mov", "m4v"].contains(targetExt) { args += ["-movflags", "+faststart"] }
            }
            args.append(tempOut.path)
            try Engine.runFFmpeg(ffmpeg, args, duration: probe.duration, workspace: workspace, cancellation: cancellation, progress: progress)

        case .remuxToMP4:
            var args = baseArgs + ["-map", "0:V:0"]
            if probe.audioCount > 0 {
                args += ["-map", "0:a?", "-c:v", "copy", "-c:a", "copy"]
            } else {
                args += ["-an", "-c:v", "copy"]
            }
            args += hevcTagArgs + metaArgs + ["-movflags", "+faststart", tempOut.path]
            try Engine.runFFmpeg(ffmpeg, args, duration: probe.duration, workspace: workspace, cancellation: cancellation, progress: progress)

        case .remuxVideoTranscodeAudioToMP4:
            let args = baseArgs + [
                "-map", "0:V:0",
                "-map", "0:a?",
                "-c:v", "copy"
            ] + hevcTagArgs + [
                "-c:a", "aac", "-b:a", "192k"
            ] + metaArgs + [
                "-movflags", "+faststart",
                tempOut.path
            ]
            try Engine.runFFmpeg(ffmpeg, args, duration: probe.duration, workspace: workspace, cancellation: cancellation, progress: progress)

        case .transcodeToH264MP4:
            let audioArgs = probe.audioCount > 0 ? ["-map", "0:a?", "-c:a", "aac", "-b:a", "192k"] : ["-an"]
            let vf = "pad=ceil(iw/2)*2:ceil(ih/2)*2"
            let hwArgs = baseArgs + [
                "-map", "0:V:0"
            ] + audioArgs + [
                "-c:v", "h264_videotoolbox", "-q:v", "65",
                "-pix_fmt", "yuv420p",
                "-vf", vf
            ] + metaArgs + [
                "-movflags", "+faststart",
                tempOut.path
            ]
            do {
                try Engine.runFFmpeg(ffmpeg, hwArgs, duration: probe.duration, workspace: workspace, cancellation: cancellation, progress: progress)
            } catch {
                try cancellation.check()
                try? fm.removeItem(at: tempOut)
                let swArgs = baseArgs + [
                    "-map", "0:V:0"
                ] + audioArgs + [
                    "-c:v", "libx264", "-preset", "veryfast", "-crf", "20",
                    "-pix_fmt", "yuv420p",
                    "-vf", vf
                ] + metaArgs + [
                    "-movflags", "+faststart",
                    tempOut.path
                ]
                try Engine.runFFmpeg(ffmpeg, swArgs, duration: probe.duration, workspace: workspace, cancellation: cancellation, progress: progress)
            }

        case .transcodeAudioToM4A:
            let args = baseArgs + [
                "-vn", "-map", "0:a",
                "-c:a", "aac", "-b:a", "192k"
            ] + metaArgs + [
                "-movflags", "+faststart",
                tempOut.path
            ]
            try Engine.runFFmpeg(ffmpeg, args, duration: probe.duration, workspace: workspace, cancellation: cancellation, progress: progress)
        }

        try cancellation.check()
        guard let outSize = try? tempOut.resourceValues(forKeys: [.fileSizeKey]).fileSize, outSize > 0 else {
            throw OtherformError("Could not normalize downloaded media for QuickTime playback.")
        }

        // Remove the unplayable intermediate before placing the normalized file at the clean stem.
        try? fm.removeItem(at: fileURL)

        let stem = fileURL.deletingPathExtension().lastPathComponent
        let desired = workspace.appendingPathComponent(stem + (targetExt.isEmpty ? "" : "." + targetExt))
        let finalStaged: URL
        if fm.fileExists(atPath: desired.path) {
            finalStaged = uniqueDestination(for: fileURL, ext: targetExt, in: workspace)
        } else {
            finalStaged = desired
        }

        try fm.moveItem(at: tempOut, to: finalStaged)
        return finalStaged
    }

    private static func uniqueDestination(for stagedFile: URL, ext: String, in directory: URL) -> URL {
        if !ext.isEmpty {
            return Engine.uniqueDestination(stagedFile, ext: ext, dir: directory)
        }
        let stem = stagedFile.lastPathComponent
        var n = 0
        while true {
            let candidate = directory.appendingPathComponent(stem + (n == 0 ? "" : " (\(n))"))
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    static func validatedStagedFile(_ rawPath: String, inside stagingDir: URL) -> URL? {
        let candidate = URL(fileURLWithPath: rawPath)
        guard let values = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
              values.isSymbolicLink != true, values.isRegularFile == true else { return nil }
        let staging = stagingDir.resolvingSymlinksInPath().standardizedFileURL
        let file = candidate.resolvingSymlinksInPath().standardizedFileURL
        return file.path.hasPrefix(staging.path + "/") ? file : nil
    }

    /// Downloads media from a web URL using the bundled or updated yt-dlp + ffmpeg,
    /// ensures QuickTime/macOS playability in a staging workspace, and commits atomically into `directory`.
    static func download(
        _ url: URL,
        to directory: URL,
        quality: DownloadQuality = .best,
        stripMetadata: Bool = false,
        cancellation: Cancellation,
        progress: @escaping (Double?) -> Void
    ) throws -> [URL] {
        try cancellation.check()
        guard let ytdlp = Engine.tool("yt-dlp") else {
            throw OtherformError("yt-dlp is not installed. Use Settings → Update yt-dlp to download it.")
        }

        let fm = FileManager.default
        let targetDir = directory.standardizedFileURL
        let pathComponents = targetDir.pathComponents
        if pathComponents.count > 2, pathComponents[1] == "Volumes", !fm.fileExists(atPath: "/Volumes/" + pathComponents[2]) {
            throw OtherformError("Destination disconnected. Reconnect the drive or choose another folder.")
        }
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        guard fm.isWritableFile(atPath: targetDir.path) else {
            throw OtherformError("Choose a writable output folder.")
        }

        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Downloading media")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        // Stage inside a temporary directory on the destination volume so cancellations leave
        // zero `.part` files and zero duplicates, and final commits are atomic via renamex_np.
        let stagingDir = targetDir.appendingPathComponent(".otherform-dl-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stagingDir) }

        let ffmpegDir = Engine.tool("ffmpeg")?.deletingLastPathComponent().path
        let args = buildArguments(for: url, stagingDirectory: stagingDir, quality: quality, ffmpegDirectory: ffmpegDir)

        let p = Process()
        p.executableURL = ytdlp
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        var env = ProcessInfo.processInfo.environment
        env["TMPDIR"] = stagingDir.path + "/"
        p.environment = env

        let lock = NSLock()
        var stdoutBuffer = ""
        var stderrText = ""
        var downloadedPaths: [String] = []
        let outEOF = DispatchSemaphore(value: 0)
        let errEOF = DispatchSemaphore(value: 0)

        func parseLine(_ line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("OTHERFORM_PROGRESS:") {
                let raw = trimmed.dropFirst("OTHERFORM_PROGRESS:".count)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " %"))
                if let pct = Double(raw), pct.isFinite {
                    progress(min(0.90, max(0.0, (pct / 100.0) * 0.90)))
                }
            } else if trimmed.hasPrefix("OTHERFORM_FILE:") {
                let path = String(trimmed.dropFirst("OTHERFORM_FILE:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty {
                    lock.lock()
                    downloadedPaths.append(path)
                    lock.unlock()
                }
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                lock.lock()
                let tail = stdoutBuffer
                stdoutBuffer = ""
                lock.unlock()
                if !tail.isEmpty {
                    for line in tail.split(whereSeparator: \.isNewline) {
                        parseLine(String(line))
                    }
                }
                outEOF.signal()
                return
            }
            guard let chunk = String(data: data, encoding: .utf8) else { return }
            lock.lock()
            stdoutBuffer += chunk
            let lines = stdoutBuffer.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            stdoutBuffer = String(lines.last ?? "")
            let complete = lines.dropLast().map(String.init)
            lock.unlock()
            for line in complete { parseLine(line) }
        }

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                errEOF.signal()
                return
            }
            guard let chunk = String(data: data, encoding: .utf8) else { return }
            lock.lock()
            if stderrText.count < 4000 { stderrText += chunk }
            lock.unlock()
        }

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }

        try cancellation.attach(p)
        defer {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            cancellation.detach(p)
        }

        try p.run()
        if cancellation.isCancelled, p.isRunning { p.terminate() }
        if done.wait(timeout: .now() + 7200) == .timedOut {
            if p.isRunning { p.terminate() }
            throw OtherformError("Download exceeded the two-hour safety limit.")
        }

        // Wait briefly for readability handlers to drain final buffered bytes to EOF.
        _ = outEOF.wait(timeout: .now() + 2.0)
        _ = errEOF.wait(timeout: .now() + 1.0)
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil

        lock.lock()
        let remaining = stdoutBuffer
        stdoutBuffer = ""
        lock.unlock()
        if !remaining.isEmpty {
            for line in remaining.split(whereSeparator: \.isNewline) {
                parseLine(String(line))
            }
        }

        try cancellation.check()

        if p.terminationStatus != 0 {
            lock.lock()
            let err = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            lock.unlock()
            let lastLine = err.split(whereSeparator: \.isNewline).last.map(String.init) ?? "Download failed."
            throw OtherformError("\(lastLine) Try Settings → Update yt-dlp if this site changed.")
        }

        lock.lock()
        let reportedPaths = downloadedPaths
        lock.unlock()

        var seen = Set<String>()
        var stagedFiles: [URL] = []
        for rawPath in reportedPaths {
            guard let fileURL = validatedStagedFile(rawPath, inside: stagingDir) else {
                throw OtherformError("The downloader reported an invalid file or a path outside the staging directory.")
            }
            let ext = fileURL.pathExtension.lowercased()
            guard ext != "part", ext != "ytdl",
                  fm.isReadableFile(atPath: fileURL.path),
                  seen.insert(fileURL.path).inserted else {
                continue
            }
            stagedFiles.append(fileURL)
        }

        // Fallback scan of staging directory if yt-dlp produced a file without printing after_move.
        if reportedPaths.isEmpty,
           let entries = try? fm.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = entry.pathExtension.lowercased()
                if !["part", "ytdl", "temp", "log", "json"].contains(ext),
                   let file = validatedStagedFile(entry.path, inside: stagingDir) {
                    stagedFiles.append(file)
                }
            }
        }

        guard !stagedFiles.isEmpty else {
            throw OtherformError("No valid media file was found in the download staging directory.")
        }

        // Normalize each staged file once for guaranteed macOS/QuickTime playability.
        var normalizedFiles: [URL] = []
        let totalCount = Double(stagedFiles.count)
        for (index, stagedFile) in stagedFiles.enumerated() {
            try cancellation.check()
            let normalized = try normalizeForQuickTime(
                stagedFile,
                stripMetadata: stripMetadata,
                workspace: stagingDir,
                cancellation: cancellation
            ) { frac in
                let slice = (Double(index) + frac) / totalCount
                progress(min(0.99, 0.90 + slice * 0.09))
            }
            normalizedFiles.append(normalized)
        }

        // Atomically commit normalized files into `targetDir` without ever overwriting existing files.
        var committed: [URL] = []
        do {
            for stagedFile in normalizedFiles {
                try cancellation.check()
                let ext = stagedFile.pathExtension
                var moved = false
                for _ in 0..<100 {
                    let dest = uniqueDestination(for: stagedFile, ext: ext, in: targetDir)
                    if renamex_np(stagedFile.path, dest.path, UInt32(RENAME_EXCL)) == 0 {
                        committed.append(dest)
                        moved = true
                        break
                    }
                    let code = errno
                    if code != EEXIST {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                    }
                }
                if !moved {
                    throw OtherformError("Could not reserve a download filename.")
                }
            }
        } catch {
            for url in committed { try? fm.removeItem(at: url) }
            throw error
        }

        progress(1.0)
        return committed
    }
}
