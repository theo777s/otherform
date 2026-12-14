import Foundation

struct MediaProbe {
    var duration: Double = 0
    var videoCount = 0
    var audioCount = 0
    var subtitles: [String] = []
    var personalTags = false
    var languages = [String: String]()
    var hdr = false
    var channelCounts: [Int] = []
    var videoCodec: String? = nil
    var audioCodec: String? = nil
}

enum MediaEngine {
    // MARK: - ffprobe inspection (cached by path + size + mtime to avoid duplicate probes)

    private static let probeLock = NSLock()
    private static var probeCache: [String: MediaProbe] = [:]

    private static func probeCacheKey(for url: URL) -> String? {
        let std = url.standardizedFileURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: std.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        return "\(std.path)|\(size.int64Value)|\(mtime.timeIntervalSinceReferenceDate)"
    }

    static func probe(_ input: URL, workspace: URL, cancellation: Cancellation) -> MediaProbe {
        guard let ffprobe = Engine.tool("ffprobe") else { return MediaProbe() }
        let cacheKey = probeCacheKey(for: input)
        if let cacheKey {
            probeLock.lock()
            let cached = probeCache[cacheKey]
            probeLock.unlock()
            if let cached { return cached }
        }
        let outURL = workspace.appendingPathComponent("probe-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: outURL) }
        do {
            try Engine.run(
                ffprobe,
                ["-protocol_whitelist", "file,pipe", "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", input.path],
                workspace: workspace,
                cancellation: cancellation,
                stdout: outURL
            )
            let data = try Data(contentsOf: outURL)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return MediaProbe() }
            var result = MediaProbe()
            func personal(_ entry: [String: Any]?) -> Bool {
                let tags = entry?["tags"] as? [String: String] ?? [:]
                return tags.keys.contains { key in
                    ["location","gps","author","artist","creation_time","make","model","serial","com.apple.quicktime"].contains { key.lowercased().contains($0) }
                }
            }
            result.personalTags = personal(json["format"] as? [String: Any])
            if let format = json["format"] as? [String: Any],
               let durStr = format["duration"] as? String,
               let dur = Double(durStr), dur.isFinite, dur > 0 {
                result.duration = dur
            }
            if let streams = json["streams"] as? [[String: Any]] {
                for s in streams {
                    let type = s["codec_type"] as? String
                    let codec = s["codec_name"] as? String
                    result.personalTags = result.personalTags || personal(s)
                    if let language = (s["tags"] as? [String: String])?["language"] {
                        if type == "audio" { result.languages["a:\(result.audioCount)"] = language }
                        if type == "subtitle" { result.languages["s:\(result.subtitles.count)"] = language }
                    }
                    if type == "audio" {
                        result.audioCount += 1
                        result.channelCounts.append(s["channels"] as? Int ?? 0)
                    }
                    if type == "subtitle" { result.subtitles.append(codec ?? "unknown") }
                    if ["smpte2084","arib-std-b67"].contains(s["color_transfer"] as? String ?? "") { result.hdr = true }
                    if type == "video", (s["disposition"] as? [String: Any])?["attached_pic"] as? Int != 1 {
                        result.videoCount += 1
                        if result.videoCodec == nil { result.videoCodec = codec }
                    }
                    if type == "audio" && result.audioCodec == nil { result.audioCodec = codec }
                }
            }
            if let cacheKey {
                probeLock.lock()
                if probeCache.count >= 64 { probeCache.removeAll(keepingCapacity: true) }
                probeCache[cacheKey] = result
                probeLock.unlock()
            }
            return result
        } catch {
            return MediaProbe()
        }
    }

    // MARK: - Output extension mapping (e.g. hevc -> mp4, prores -> mov)

    static func outputExtension(for target: String) -> String {
        switch target {
        case "hevc": return "mp4"
        case "prores": return "mov"
        case "sheet": return "png"
        default: return target
        }
    }

    // MARK: - Main Media Dispatch

    static func convert(
        _ input: URL,
        family: Family,
        to target: String,
        options: Options,
        workspace: URL,
        cancellation: Cancellation,
        progress: @escaping (Double) -> Void
    ) throws -> [(URL, String)] {
        guard let ffmpeg = Engine.tool("ffmpeg") else {
            throw OtherformError("FFmpeg is not available.")
        }

        let targetFamily = Engine.formatByID[target]?.family
        let outExt = outputExtension(for: target)
        let out = workspace.appendingPathComponent("converted." + outExt)

        // Subtitle -> Plain text transcript
        if family == .subtitle && target == "txt" {
            let srtURL = workspace.appendingPathComponent("sub.srt")
            try Engine.run(
                ffmpeg,
                ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-protocol_whitelist", "file,pipe", "-i", input.path, "-map", "0:s:0", "-c:s", "srt", srtURL.path],
                workspace: workspace,
                cancellation: cancellation
            )
            let raw = try DataEngine.loadUTF8(srtURL)
            let transcript = extractSubtitleText(raw)
            try transcript.write(to: out, atomically: false, encoding: .utf8)
            return [(out, "")]
        }

        // Audio -> Waveform or Spectrogram Image / PDF
        if family == .audio && (targetFamily == .image || target == "pdf") {
            let pngURL = target == "png" ? out : workspace.appendingPathComponent("waveform.png")
            let width = options.maxDimension > 0 ? max(320, min(4096, options.maxDimension)) : 1920
            let height = max(180, width / 3)
            let filter: String
            if options.spectrogram {
                filter = "showspectrumpic=s=\(width)x\(height):legend=disabled:color=intensity"
            } else {
                filter = "showwavespic=s=\(width)x\(height):colors=#38BDF8|#818CF8:split_channels=0:scale=sqrt"
            }
            let args = [
                "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                "-protocol_whitelist", "file,pipe",
                "-i", input.path,
                "-lavfi", filter,
                "-frames:v", "1",
                pngURL.path
            ]
            try Engine.run(ffmpeg, args, workspace: workspace, cancellation: cancellation)
            if target != "png" {
                try DocumentEngine.convertImage(pngURL, to: target, options: options, workspace: workspace, cancellation: cancellation, output: out)
            }
            return [(out, "")]
        }

        // Audio -> Black Square Video (MP4 / MOV / MKV / WebM)
        if family == .audio && targetFamily == .video {
            let info = probe(input, workspace: workspace, cancellation: cancellation)
            let rawSize = options.maxDimension > 0 ? max(256, min(2160, options.maxDimension)) : 1080
            let size = rawSize % 2 == 0 ? rawSize : rawSize - 1
            let inputArgs = [
                "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                "-f", "lavfi", "-i", "color=c=black:s=\(size)x\(size):r=2",
                "-protocol_whitelist", "file,pipe", "-i", input.path,
                "-map", "0:v:0", "-map", "1:a:0", "-shortest", "-pix_fmt", "yuv420p"
            ]
            if target == "webm" {
                let args = inputArgs + ["-c:v", "libvpx-vp9", "-crf", "36", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4", "-c:a", "libopus", "-b:a", "160k", out.path]
                try Engine.runFFmpeg(ffmpeg, args, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
                return [(out, "")]
            }
            var hwArgs = inputArgs + ["-c:v", "h264_videotoolbox", "-q:v", "65", "-c:a", "aac", "-b:a", "192k"]
            if ["mp4", "mov"].contains(target) { hwArgs += ["-movflags", "+faststart"] }
            hwArgs.append(out.path)
            do {
                try Engine.runFFmpeg(ffmpeg, hwArgs, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
                return [(out, "")]
            } catch {
                if cancellation.isCancelled { throw error }
                try? FileManager.default.removeItem(at: out)
                var swArgs = inputArgs + ["-c:v", "libx264", "-tune", "stillimage", "-preset", "veryfast", "-crf", "28", "-c:a", "aac", "-b:a", "192k"]
                if ["mp4", "mov"].contains(target) { swArgs += ["-movflags", "+faststart"] }
                swArgs.append(out.path)
                try Engine.runFFmpeg(ffmpeg, swArgs, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
                return [(out, "")]
            }
        }

        // Video -> Contact Sheet (Adaptive 1x1 / 2x2 / 3x3 / 4x4 PNG grid)
        if family == .video && target == "sheet" {
            let info = probe(input, workspace: workspace, cancellation: cancellation)
            let cols: Int
            let rows: Int
            if info.duration >= 12 { cols = 4; rows = 4 }
            else if info.duration >= 4 { cols = 3; rows = 3 }
            else if info.duration >= 0.6 { cols = 2; rows = 2 }
            else { cols = 1; rows = 1 }
            let totalFrames = cols * rows
            let cellMax = options.maxDimension > 0 ? max(120, min(960, options.maxDimension / cols)) : 480
            var args = [
                "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                "-protocol_whitelist", "file,pipe"
            ]
            if info.duration >= 0.6 {
                let offset = min(info.duration * 0.05, info.duration / Double(totalFrames * 2))
                args += ["-ss", String(format: "%.3f", offset)]
            }
            let effectiveDuration = max(0.2, info.duration - (info.duration >= 0.6 ? min(info.duration * 0.05, info.duration / Double(totalFrames * 2)) : 0))
            let vf: String
            if totalFrames == 1 {
                vf = "scale='min(\(cellMax),iw)':'min(\(cellMax),ih)':flags=lanczos:force_original_aspect_ratio=decrease"
            } else {
                let fpsValue = String(format: "%.4f", Double(totalFrames) / effectiveDuration)
                vf = "fps=\(fpsValue),scale='min(\(cellMax),iw)':'min(\(cellMax),ih)':flags=lanczos:force_original_aspect_ratio=decrease,tile=\(cols)x\(rows):padding=6:margin=8:color=0x141414"
            }
            args += [
                "-i", input.path,
                "-an", "-sn",
                "-vf", vf,
                "-frames:v", "1",
                out.path
            ]
            try Engine.runFFmpeg(ffmpeg, args, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
            return [(out, "-sheet")]
        }

        // Video -> Poster / Thumbnail Image
        if family == .video && (targetFamily == .image || target == "pdf") && target != "gif" {
            let pngURL = target == "png" ? out : workspace.appendingPathComponent("frame.png")
            var vf = "thumbnail=n=24"
            if options.maxDimension > 0 {
                vf += ",scale='min(\(options.maxDimension),iw)':'min(\(options.maxDimension),ih)':force_original_aspect_ratio=decrease"
            }
            let args = [
                "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                "-protocol_whitelist", "file,pipe",
                "-i", input.path,
                "-vf", vf,
                "-frames:v", "1",
                pngURL.path
            ]
            try Engine.run(ffmpeg, args, workspace: workspace, cancellation: cancellation)
            if target != "png" {
                try DocumentEngine.convertImage(pngURL, to: target, options: options, workspace: workspace, cancellation: cancellation, output: out)
            }
            return [(out, "")]
        }

        let info = probe(input, workspace: workspace, cancellation: cancellation)
        let baseArgs = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-protocol_whitelist", "file,pipe", "-i", input.path]
        let metaArgs = options.stripMetadata ? ["-map_metadata", "-1", "-map_metadata:s", "-1"] : []

        // Audio output (from Audio or Video)
        if targetFamily == .audio {
            if family == .video && info.audioCodec == nil && Engine.tool("ffprobe") != nil {
                throw OtherformError("This video file does not contain an audio track.")
            }
            var args = baseArgs + ["-map", "0:a:0", "-vn", "-sn"] + metaArgs
            args += audioCodecArgs(for: target)
            args.append(out.path)
            try Engine.runFFmpeg(ffmpeg, args, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
            return [(out, "")]
        }

        // Subtitle output
        if family == .subtitle {
            let codec = target == "vtt" ? "webvtt" : "srt"
            let args = baseArgs + ["-map", "0:s:0", "-c:s", codec, out.path]
            try Engine.runFFmpeg(ffmpeg, args, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
            return [(out, "")]
        }

        // Video -> Animated GIF
        if target == "gif" {
            let maxW = options.maxDimension > 0 ? min(1280, options.maxDimension) : 640
            let vf = "fps=15,scale='min(\(maxW),iw)':-1:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=3"
            let args = baseArgs + metaArgs + ["-an", "-vf", vf, out.path]
            try Engine.runFFmpeg(ffmpeg, args, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
            return [(out, "")]
        }

        guard info.videoCodec != nil else { throw OtherformError("Cannot read the video. Check the source file and media tools.") }
        let mapping = ["-map", "0:V", "-map", "0:a?", "-map", "0:s?"]
        var captions: [String] = []
        if options.stripMetadata {
            // Keep language labels while discarding other per-stream tags.
            for (stream, language) in info.languages {
                captions += ["-metadata:s:" + stream, "language=" + language]
            }
        }
        for (index, codec) in info.subtitles.enumerated() {
            let text = ["subrip","ass","ssa","mov_text","text","webvtt"].contains(codec)
            let encoder: String
            switch target {
            case "mkv": encoder = ["mov_text","text"].contains(codec) ? "srt" : "copy"
            case "webm" where text: encoder = "webvtt"
            case "mp4","mov","m4v","hevc","prores":
                guard text else { throw OtherformError("Image subtitles need MKV. Choose MKV to keep them.") }
                encoder = "mov_text"
            default: throw OtherformError("Choose MKV to preserve the subtitle tracks.")
            }
            captions += ["-c:s:\(index)", encoder]
        }
        func verifiedTracks() throws {
            let encoded = probe(out, workspace: workspace, cancellation: cancellation)
            try cancellation.check()
            guard encoded.videoCount == info.videoCount, encoded.audioCount == info.audioCount, encoded.subtitles.count == info.subtitles.count,
                  !zip(encoded.channelCounts, info.channelCounts).contains(where: { $0 < $1 }) else {
                throw OtherformError("This format can’t retain all tracks or channels. Try MKV.")
            }
        }

        // Video -> Video: Smart Stream-Copy Remuxing when codecs already match and no resize/custom quality/target cap
        if canStreamCopy(inputExt: input.pathExtension.lowercased(), target: target, info: info, options: options) {
            var copyArgs = baseArgs + mapping + metaArgs + ["-c", "copy"] + captions
            if ["mp4", "mov", "m4v", "hevc"].contains(target) { copyArgs += ["-movflags", "+faststart"] }
            copyArgs.append(out.path)
            if (try? Engine.runFFmpeg(ffmpeg, copyArgs, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)) != nil {
                try verifiedTracks()
                return [(out, "")]
            }
            try? FileManager.default.removeItem(at: out)
        }
        if info.videoCount > 1 { throw OtherformError("Multiple video tracks need stream copy. Try MKV at original size without a limit.") }
        if info.hdr { throw OtherformError("Re-encoding would lose HDR. Try MKV with original size, default quality and no limit.") }

        // Video -> Video: Hardware VideoToolbox first (Apple Silicon Media Engine), with automatic software fallback
        let vf = options.maxDimension > 0
            ? "scale='min(\(options.maxDimension),iw)':'min(\(options.maxDimension),ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
            : "pad=ceil(iw/2)*2:ceil(ih/2)*2"

        let limit = options.byteLimit
        var budget = limit > 0 && info.duration > 0 ? min(500_000, Double(limit) * 0.00736 / info.duration) : 0
        let audio = budget < 400 ? 64 : 128
        let reserved = info.audioCount * audio
        for attempt in 0..<(limit == 0 ? 1 : 3) {
            try cancellation.check()
            let rate: (video: Int, audio: Int)? = budget > 0 ? (max(32, Int(budget) - reserved), audio) : nil
            let filter = attempt > 0 && options.allowResize
                ? vf + ",scale=trunc(iw*0.\(attempt == 1 ? 75 : 5)/2)*2:trunc(ih*0.\(attempt == 1 ? 75 : 5)/2)*2" : vf
            let hw = hardwareVideoArgs(for: target, quality: options.quality, vf: filter, targetBitrate: rate)
            let sw = softwareVideoArgs(for: target, quality: options.quality, vf: filter, targetBitrate: rate)
            func encode(_ codec: [String]) throws {
                var args = baseArgs + mapping + metaArgs + codec + captions
                if ["mp4","mov","m4v","hevc","prores"].contains(target) { args += ["-movflags", "+faststart"] }
                try Engine.runFFmpeg(ffmpeg, args + [out.path], duration: info.duration, workspace: workspace, cancellation: cancellation) {
                    progress(limit == 0 ? $0 : min(0.97, (Double(attempt) + $0) / 3))
                }
            }
            if let hw, attempt == 0 {
                do { try encode(hw) } catch { try cancellation.check(); try encode(sw) }
            } else { try encode(sw) }
            let bytes = try FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int ?? 0
            if limit == 0 || bytes <= limit || attempt == 2 { break }
            budget *= min(0.9, Double(limit) / Double(bytes) * 0.95)
        }
        try verifiedTracks()
        return [(out, "")]
    }

    private static func canStreamCopy(inputExt: String, target: String, info: MediaProbe, options: Options) -> Bool {
        guard options.maxDimension == 0, options.quality == 85, options.byteLimit == 0, inputExt != target else { return false }
        guard let v = info.videoCodec else { return false }
        let a = info.audioCodec
        switch target {
        case "mp4", "m4v":
            let vOK = ["h264", "hevc"].contains(v)
            let aOK = a == nil || ["aac", "mp3", "alac"].contains(a!)
            return vOK && aOK
        case "mov":
            let vOK = ["h264", "hevc", "prores"].contains(v)
            let aOK = a == nil || ["aac", "pcm_s16le", "pcm_s16be", "alac"].contains(a!)
            return vOK && aOK
        case "mkv":
            return true
        case "hevc":
            let aOK = a == nil || ["aac", "mp3"].contains(a!)
            return v == "hevc" && aOK
        default:
            return false
        }
    }

    private static func audioCodecArgs(for target: String) -> [String] {
        switch target {
        case "mp3":  return ["-c:a", "libmp3lame", "-q:a", "2"]
        case "wav":  return ["-c:a", "pcm_s16le"]
        case "flac": return ["-c:a", "flac"]
        case "m4a":  return ["-c:a", "aac", "-b:a", "192k"]
        case "aac":  return ["-c:a", "aac", "-b:a", "192k"]
        case "opus": return ["-c:a", "libopus", "-b:a", "160k"]
        case "ogg":  return ["-c:a", "libopus", "-b:a", "160k"]
        case "aiff": return ["-c:a", "pcm_s16be"]
        case "caf":  return ["-c:a", "pcm_s16le"]
        default:     return []
        }
    }

    private static func hardwareVideoArgs(for target: String, quality: Int, vf: String, targetBitrate: (video: Int, audio: Int)?) -> [String]? {
        let vtQuality = String(max(25, min(90, Int(Double(quality) * 0.85))))
        let rateArgs: [String] = targetBitrate.map {
            ["-b:v", "\($0.video)k", "-maxrate", "\(Int(Double($0.video) * 1.25))k", "-bufsize", "\($0.video * 2)k"]
        } ?? ["-q:v", vtQuality]
        let audioRate = targetBitrate.map { "\($0.audio)k" } ?? "192k"

        switch target {
        case "mp4", "mov", "mkv", "m4v":
            return ["-c:v", "h264_videotoolbox"] + rateArgs + ["-pix_fmt", "yuv420p", "-vf", vf, "-c:a", "aac", "-b:a", audioRate]
        case "hevc":
            return ["-c:v", "hevc_videotoolbox"] + rateArgs + ["-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-vf", vf, "-c:a", "aac", "-b:a", audioRate]
        case "prores":
            return ["-c:v", "prores_videotoolbox", "-profile:v", "2", "-vf", vf, "-c:a", "pcm_s16le"]
        default:
            return nil
        }
    }

    private static func softwareVideoArgs(for target: String, quality: Int, vf: String, targetBitrate: (video: Int, audio: Int)?) -> [String] {
        let audioRate = targetBitrate.map { "\($0.audio)k" } ?? "192k"
        switch target {
        case "webm":
            let crf = String(max(18, 63 - quality / 2))
            let rate = targetBitrate.map { ["-b:v", "\($0.video)k", "-maxrate", "\(Int(Double($0.video) * 1.25))k"] } ?? ["-crf", crf, "-b:v", "0"]
            return ["-c:v", "libvpx-vp9"] + rate + ["-row-mt", "1", "-deadline", "good", "-cpu-used", "2", "-pix_fmt", "yuv420p", "-vf", vf, "-c:a", "libopus", "-b:a", targetBitrate.map { "\($0.audio)k" } ?? "160k"]
        case "avi":
            let rate = targetBitrate.map { ["-b:v", "\($0.video)k"] } ?? ["-q:v", "3"]
            return ["-c:v", "mpeg4"] + rate + ["-pix_fmt", "yuv420p", "-vf", vf, "-c:a", "libmp3lame", "-q:a", "2"]
        case "hevc":
            let crf = String(max(18, 42 - quality / 4))
            let rate = targetBitrate.map { ["-b:v", "\($0.video)k", "-maxrate", "\(Int(Double($0.video) * 1.25))k", "-bufsize", "\($0.video * 2)k"] } ?? ["-crf", crf]
            return ["-c:v", "libx265", "-preset", "fast"] + rate + ["-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-vf", vf, "-c:a", "aac", "-b:a", audioRate]
        case "prores":
            return ["-c:v", "prores_ks", "-profile:v", "2", "-vf", vf, "-c:a", "pcm_s16le"]
        default:
            let crf = String(max(15, 40 - quality / 4))
            let rate = targetBitrate.map { ["-b:v", "\($0.video)k", "-maxrate", "\(Int(Double($0.video) * 1.25))k", "-bufsize", "\($0.video * 2)k"] } ?? ["-crf", crf]
            return ["-c:v", "libx264", "-preset", "medium"] + rate + ["-pix_fmt", "yuv420p", "-vf", vf, "-c:a", "aac", "-b:a", audioRate]
        }
    }

    private static func extractSubtitleText(_ srt: String) -> String {
        let lines = srt.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var out: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.allSatisfy(\.isNumber) { continue }
            if trimmed.contains("-->") { continue }
            let cleaned = trimmed.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            if !cleaned.isEmpty { out.append(cleaned) }
        }
        return out.joined(separator: "\n") + "\n"
    }
}
