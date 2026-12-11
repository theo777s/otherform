import Foundation

struct MediaProbe {
    var duration: Double = 0
    var videoCodec: String? = nil
    var audioCodec: String? = nil
}

enum MediaEngine {
    // MARK: - ffprobe inspection

    static func probe(_ input: URL, workspace: URL, cancellation: Cancellation) -> MediaProbe {
        guard let ffprobe = Engine.tool("ffprobe") else { return MediaProbe() }
        let outURL = workspace.appendingPathComponent("probe.json")
        do {
            try Engine.run(
                ffprobe,
                ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", input.path],
                workspace: workspace,
                cancellation: cancellation,
                stdout: outURL
            )
            let data = try Data(contentsOf: outURL)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return MediaProbe() }
            var result = MediaProbe()
            if let format = json["format"] as? [String: Any],
               let durStr = format["duration"] as? String,
               let dur = Double(durStr), dur.isFinite, dur > 0 {
                result.duration = dur
            }
            if let streams = json["streams"] as? [[String: Any]] {
                for s in streams {
                    let type = s["codec_type"] as? String
                    let codec = s["codec_name"] as? String
                    if type == "video" && result.videoCodec == nil { result.videoCodec = codec }
                    if type == "audio" && result.audioCodec == nil { result.audioCodec = codec }
                }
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

        let targetFamily = Engine.formats.first(where: { $0.id == target })?.family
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

        // Video -> Poster / Thumbnail Image
        if family == .video && targetFamily == .image && target != "gif" {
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
        let metaArgs = options.stripMetadata ? ["-map_metadata", "-1"] : []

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

        // Video -> Video: Smart Stream-Copy Remuxing when codecs already match and no resize/custom quality/target cap
        if canStreamCopy(inputExt: input.pathExtension.lowercased(), target: target, info: info, options: options) {
            var copyArgs = baseArgs + ["-map", "0:v:0", "-map", "0:a:0?", "-sn"] + metaArgs + ["-c", "copy"]
            if ["mp4", "mov", "m4v", "hevc"].contains(target) { copyArgs += ["-movflags", "+faststart"] }
            copyArgs.append(out.path)
            if (try? Engine.runFFmpeg(ffmpeg, copyArgs, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)) != nil {
                return [(out, "")]
            }
            try? FileManager.default.removeItem(at: out)
        }

        // Video -> Video: Hardware VideoToolbox first (Apple Silicon Media Engine), with automatic software fallback
        let vf = options.maxDimension > 0
            ? "scale='min(\(options.maxDimension),iw)':'min(\(options.maxDimension),ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
            : "pad=ceil(iw/2)*2:ceil(ih/2)*2"

        let targetBitrate = targetVideoBitrateKbps(targetSizeMB: options.targetSizeMB, duration: info.duration)

        if let hwArgs = hardwareVideoArgs(for: target, quality: options.quality, vf: vf, targetBitrate: targetBitrate) {
            var args = baseArgs + ["-map", "0:v:0", "-map", "0:a:0?", "-sn"] + metaArgs + hwArgs
            if ["mp4", "mov", "m4v", "hevc", "prores"].contains(target) { args += ["-movflags", "+faststart"] }
            args.append(out.path)
            do {
                try Engine.runFFmpeg(ffmpeg, args, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
                return [(out, "")]
            } catch {
                if cancellation.isCancelled { throw error }
                try? FileManager.default.removeItem(at: out)
                // Fall through cleanly to software encoder
            }
        }

        var swArgs = baseArgs + ["-map", "0:v:0", "-map", "0:a:0?", "-sn"] + metaArgs + softwareVideoArgs(for: target, quality: options.quality, vf: vf, targetBitrate: targetBitrate)
        if ["mp4", "mov", "m4v", "hevc", "prores"].contains(target) { swArgs += ["-movflags", "+faststart"] }
        swArgs.append(out.path)
        try Engine.runFFmpeg(ffmpeg, swArgs, duration: info.duration, workspace: workspace, cancellation: cancellation, progress: progress)
        return [(out, "")]
    }

    // MARK: - Codec & Remux Helpers

    private static func targetVideoBitrateKbps(targetSizeMB: Int, duration: Double) -> (video: Int, audio: Int)? {
        guard targetSizeMB > 0, duration > 0.2 else { return nil }
        let totalBits = Double(targetSizeMB) * 8_000_000.0 * 0.92
        let totalKbps = Int(totalBits / duration / 1000.0)
        let audioKbps = totalKbps < 400 ? 64 : 128
        let videoKbps = max(120, totalKbps - audioKbps)
        return (videoKbps, audioKbps)
    }

    private static func canStreamCopy(inputExt: String, target: String, info: MediaProbe, options: Options) -> Bool {
        guard options.maxDimension == 0, options.quality == 85, options.targetSizeMB == 0, inputExt != target else { return false }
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
