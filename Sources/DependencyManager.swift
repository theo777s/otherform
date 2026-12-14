import Foundation
import CryptoKit

struct ToolStatus: Equatable {
    let hasFFmpeg: Bool
    let hasFFprobe: Bool
    let hasWebP: Bool
    let hasYTDLP: Bool
    let ytdlpVersion: String?
    let ffmpegVersion: String?
    let webpVersion: String?
    var allReady: Bool { hasFFmpeg && hasFFprobe && hasWebP }
    var missingNames: [String] {
        var names: [String] = []
        if !hasFFmpeg || !hasFFprobe { names.append("FFmpeg") }
        if !hasWebP { names.append("WebP") }
        return names
    }
}

struct ToolUpdateItem: Equatable {
    let name: String
    let installed: String?
    let latest: String
    let canSelfUpdate: Bool
}

struct ToolUpdate: Equatable {
    let items: [ToolUpdateItem]

    var summaryText: String {
        if items.count == 1, let first = items.first {
            return "Tool update available: \(first.name) \(first.latest)"
        }
        return "Tool updates available: \(items.map(\.name).joined(separator: ", "))"
    }

    var hasYTDLP: Bool { items.contains { $0.canSelfUpdate } }
    var bundledNames: [String] { items.filter { !$0.canSelfUpdate }.map(\.name) }
}

enum YTDLPUpdateResult {
    case updated(String)
    case alreadyLatest(String)
}

enum DependencyManager {
    private struct CachedVersion {
        let path: String
        let modified: Date?
        let version: String?
    }

    private static let versionLock = NSLock()
    private static var versionCache: [String: CachedVersion] = [:]

    static func clearVersionCache() {
        versionLock.lock()
        versionCache.removeAll()
        versionLock.unlock()
    }

    static func clearVersionCache(for name: String) {
        versionLock.lock()
        versionCache.removeValue(forKey: name)
        versionLock.unlock()
    }

    private static func toolFingerprint(_ name: String) -> (path: String, modified: Date?)? {
        guard let url = Engine.tool(name) else { return nil }
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return (url.path, modified)
    }

    private static func cachedOrProbeVersion(_ name: String, probe: () -> String?) -> String? {
        guard let fp = toolFingerprint(name) else {
            versionLock.lock()
            versionCache.removeValue(forKey: name)
            versionLock.unlock()
            return nil
        }
        versionLock.lock()
        if let entry = versionCache[name], entry.path == fp.path, entry.modified == fp.modified {
            versionLock.unlock()
            return entry.version
        }
        versionLock.unlock()

        let version = probe()
        versionLock.lock()
        versionCache[name] = CachedVersion(path: fp.path, modified: fp.modified, version: version)
        versionLock.unlock()
        return version
    }

    private static func storeVersion(_ version: String?, for name: String) {
        guard let fp = toolFingerprint(name) else {
            versionLock.lock()
            versionCache.removeValue(forKey: name)
            versionLock.unlock()
            return
        }
        versionLock.lock()
        versionCache[name] = CachedVersion(path: fp.path, modified: fp.modified, version: version)
        versionLock.unlock()
    }

    private static func probeTool(
        _ name: String,
        args: [String],
        timeout: TimeInterval = 5,
        captureOutput: Bool = true
    ) -> (ok: Bool, output: String?) {
        guard let tool = Engine.tool(name) else { return (false, nil) }
        let process = Process()
        let pipe = captureOutput ? Pipe() : nil
        process.executableURL = tool
        process.arguments = args
        process.standardOutput = pipe ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return (false, nil) }

        var outputData = Data()
        let readGroup = DispatchGroup()
        if let handle = pipe?.fileHandleForReading {
            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                outputData = handle.readDataToEndOfFile()
                readGroup.leave()
            }
        }

        guard done.wait(timeout: .now() + timeout) == .success else {
            if process.isRunning { process.terminate() }
            try? pipe?.fileHandleForReading.close()
            return (false, nil)
        }
        guard process.terminationStatus == 0 else {
            try? pipe?.fileHandleForReading.close()
            return (false, nil)
        }
        if pipe != nil {
            _ = readGroup.wait(timeout: .now() + 1)
        }
        let text = captureOutput
            ? String(data: outputData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        return (true, text)
    }

    static func toolOutput(_ name: String, args: [String], timeout: TimeInterval = 5) -> String? {
        let result = probeTool(name, args: args, timeout: timeout, captureOutput: true)
        return result.ok ? result.output : nil
    }

    private static func parseFFmpegVersion(_ output: String?) -> String? {
        guard let first = output?.split(whereSeparator: \.isNewline).first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 3, parts[0] == "ffmpeg", parts[1] == "version" else { return nil }
        return String(parts[2])
    }

    private static func parseWebPVersion(_ output: String?) -> String? {
        guard let first = output?.split(whereSeparator: \.isNewline).first else { return nil }
        let ver = String(first).trimmingCharacters(in: .whitespacesAndNewlines)
        return ver.isEmpty ? nil : ver
    }

    static func ytdlpVersion() -> String? {
        cachedOrProbeVersion("yt-dlp") {
            guard let ver = toolOutput("yt-dlp", args: ["--version"], timeout: 8), !ver.isEmpty else { return nil }
            return ver
        }
    }

    static func ffmpegVersion() -> String? {
        cachedOrProbeVersion("ffmpeg") {
            parseFFmpegVersion(toolOutput("ffmpeg", args: ["-version"]))
        }
    }

    static func webpVersion() -> String? {
        cachedOrProbeVersion("cwebp") {
            parseWebPVersion(toolOutput("cwebp", args: ["-version"]))
        }
    }

    static func inspect() -> ToolStatus {
        var hasFFmpeg = false
        var hasFFprobe = false
        var hasCWebP = false
        var hasDWebP = false
        var ffmpegVer: String?
        var webpVer: String?
        var ytdlpVer: String?
        let lock = NSLock()

        DispatchQueue.concurrentPerform(iterations: 5) { index in
            switch index {
            case 0:
                let res = probeTool("ffmpeg", args: ["-version"], captureOutput: true)
                let ver = res.ok ? parseFFmpegVersion(res.output) : nil
                storeVersion(ver, for: "ffmpeg")
                lock.lock(); hasFFmpeg = res.ok; ffmpegVer = ver; lock.unlock()
            case 1:
                let res = probeTool("ffprobe", args: ["-version"], captureOutput: false)
                lock.lock(); hasFFprobe = res.ok; lock.unlock()
            case 2:
                let res = probeTool("cwebp", args: ["-version"], captureOutput: true)
                let ver = res.ok ? parseWebPVersion(res.output) : nil
                storeVersion(ver, for: "cwebp")
                lock.lock(); hasCWebP = res.ok; webpVer = ver; lock.unlock()
            case 3:
                let res = probeTool("dwebp", args: ["-version"], captureOutput: false)
                lock.lock(); hasDWebP = res.ok; lock.unlock()
            default:
                let res = probeTool("yt-dlp", args: ["--version"], timeout: 8, captureOutput: true)
                let ver = (res.ok && !(res.output ?? "").isEmpty) ? res.output : nil
                storeVersion(ver, for: "yt-dlp")
                lock.lock(); ytdlpVer = ver; lock.unlock()
            }
        }

        return ToolStatus(
            hasFFmpeg: hasFFmpeg,
            hasFFprobe: hasFFprobe,
            hasWebP: hasCWebP && hasDWebP,
            hasYTDLP: ytdlpVer != nil,
            ytdlpVersion: ytdlpVer,
            ffmpegVersion: ffmpegVer,
            webpVersion: webpVer
        )
    }

    /// Checks all bundled tools (yt-dlp, FFmpeg, WebP) concurrently against upstream releases
    /// without blocking the caller's thread.
    static func checkForAllToolUpdates(completion: @escaping (Result<ToolUpdate?, Error>) -> Void) {
        let workQueue = DispatchQueue.global(qos: .userInitiated)
        workQueue.async {
            let group = DispatchGroup()
            let lock = NSLock()
            var found: [Int: ToolUpdateItem] = [:]
            var succeeded = 0
            var lastError: Error?

            func fetchJSON(_ urlString: String, accept: String? = nil, handler: @escaping ([String: Any]?, Error?) -> Void) {
                guard let url = URL(string: urlString) else { handler(nil, nil); return }
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                if let accept { req.setValue(accept, forHTTPHeaderField: "Accept") }
                req.setValue("Otherform/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")
                URLSession.shared.dataTask(with: req) { data, response, error in
                    if let error { handler(nil, error); return }
                    guard let status = (response as? HTTPURLResponse)?.statusCode else {
                        handler(nil, OtherformError("Invalid update server response."))
                        return
                    }
                    guard status == 200 else {
                        handler(nil, OtherformError("Update server returned HTTP \(status)"))
                        return
                    }
                    guard let data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        handler(nil, nil)
                        return
                    }
                    handler(json, nil)
                }.resume()
            }

            let versionGroup = DispatchGroup()
            var installedYTDLP: String?
            var installedFFmpeg: String?
            var installedWebP: String?

            versionGroup.enter()
            workQueue.async {
                let ver = ytdlpVersion()
                lock.lock(); installedYTDLP = ver; lock.unlock()
                versionGroup.leave()
            }
            versionGroup.enter()
            workQueue.async {
                let ver = ffmpegVersion()
                lock.lock(); installedFFmpeg = ver; lock.unlock()
                versionGroup.leave()
            }
            versionGroup.enter()
            workQueue.async {
                let ver = webpVersion()
                lock.lock(); installedWebP = ver; lock.unlock()
                versionGroup.leave()
            }

            var latestYTDLP: String?
            var latestFFmpeg: String?
            var latestWebP: String?

            // 1. yt-dlp (GitHub Releases)
            group.enter()
            fetchJSON("https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest", accept: "application/vnd.github+json") { json, error in
                defer { group.leave() }
                lock.lock(); defer { lock.unlock() }
                if let error { lastError = error; return }
                guard let tag = json?["tag_name"] as? String, !tag.isEmpty else { return }
                succeeded += 1
                latestYTDLP = tag
            }

            // 2. FFmpeg (Homebrew Formula API)
            group.enter()
            fetchJSON("https://formulae.brew.sh/api/formula/ffmpeg.json") { json, error in
                defer { group.leave() }
                lock.lock(); defer { lock.unlock() }
                if let error { lastError = error; return }
                guard let versions = json?["versions"] as? [String: Any],
                      let stable = versions["stable"] as? String, !stable.isEmpty else { return }
                succeeded += 1
                latestFFmpeg = stable
            }

            // 3. WebP (Homebrew Formula API)
            group.enter()
            fetchJSON("https://formulae.brew.sh/api/formula/webp.json") { json, error in
                defer { group.leave() }
                lock.lock(); defer { lock.unlock() }
                if let error { lastError = error; return }
                guard let versions = json?["versions"] as? [String: Any],
                      let stable = versions["stable"] as? String, !stable.isEmpty else { return }
                succeeded += 1
                latestWebP = stable
            }

            let combined = DispatchGroup()
            combined.enter()
            versionGroup.notify(queue: workQueue) { combined.leave() }
            combined.enter()
            group.notify(queue: workQueue) { combined.leave() }

            combined.notify(queue: .main) {
                lock.lock()
                if let tag = latestYTDLP,
                   installedYTDLP == nil || Updater.compareVersions(installedYTDLP!, tag) < 0 {
                    found[0] = ToolUpdateItem(name: "yt-dlp", installed: installedYTDLP, latest: tag, canSelfUpdate: true)
                }
                if let stable = latestFFmpeg,
                   let installed = installedFFmpeg,
                   Updater.compareVersions(installed, stable) < 0 {
                    found[1] = ToolUpdateItem(name: "FFmpeg", installed: installed, latest: stable, canSelfUpdate: false)
                }
                if let stable = latestWebP,
                   let installed = installedWebP,
                   Updater.compareVersions(installed, stable) < 0 {
                    found[2] = ToolUpdateItem(name: "WebP", installed: installed, latest: stable, canSelfUpdate: false)
                }
                let ordered = [0, 1, 2].compactMap { found[$0] }
                let allSucceeded = succeeded == 3
                let err = lastError
                lock.unlock()
                if ordered.isEmpty && !allSucceeded {
                    completion(.failure(err ?? OtherformError("Could not check all tool versions.")))
                } else {
                    completion(.success(ordered.isEmpty ? nil : ToolUpdate(items: ordered)))
                }
            }
        }
    }

    /// Downloads the latest standalone yt-dlp_macos release, verifies its SHA-256 against
    /// GitHub's SHA2-256SUMS, ad-hoc signs it, and installs it to Application Support/Otherform/tools/yt-dlp.
    static func updateYTDLP(
        status: @escaping (String) -> Void,
        completion: @escaping (Result<YTDLPUpdateResult, Error>) -> Void
    ) {
        let workQueue = DispatchQueue.global(qos: .userInitiated)
        let apiURL = URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")!
        var req = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Otherform/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")

        DispatchQueue.main.async { status("Checking yt-dlp release…") }
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  !tag.isEmpty else {
                DispatchQueue.main.async { completion(.failure(OtherformError("Could not read latest yt-dlp release."))) }
                return
            }

            workQueue.async {
                let installed = ytdlpVersion()
                if installed == tag {
                    DispatchQueue.main.async { completion(.success(.alreadyLatest(tag))) }
                    return
                }

                let checksumURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(tag)/SHA2-256SUMS")!
                let binaryURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(tag)/yt-dlp_macos")!

                DispatchQueue.main.async { status("Verifying yt-dlp \(tag) checksum…") }
                URLSession.shared.dataTask(with: checksumURL) { sumData, sumResp, sumErr in
                    if let sumErr {
                        DispatchQueue.main.async { completion(.failure(sumErr)) }
                        return
                    }
                    guard (sumResp as? HTTPURLResponse)?.statusCode == 200,
                          let sumData,
                          let sumText = String(data: sumData, encoding: .utf8) else {
                        DispatchQueue.main.async { completion(.failure(OtherformError("Could not fetch yt-dlp SHA-256 checksums."))) }
                        return
                    }
                    let expectedHash = sumText
                        .split(whereSeparator: \.isNewline)
                        .first(where: { $0.hasSuffix(" yt-dlp_macos") || $0.hasSuffix("*yt-dlp_macos") })
                        .flatMap { $0.split(whereSeparator: \.isWhitespace).first }
                        .map { String($0).lowercased() }
                    guard let expectedHash, expectedHash.count == 64 else {
                        DispatchQueue.main.async { completion(.failure(OtherformError("yt-dlp checksum entry for macOS was not found."))) }
                        return
                    }

                    DispatchQueue.main.async { status("Downloading yt-dlp \(tag)…") }
                    var binReq = URLRequest(url: binaryURL, timeoutInterval: 180)
                    binReq.setValue("Otherform/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")
                    URLSession.shared.downloadTask(with: binReq) { tempFile, binResp, binErr in
                        if let binErr {
                            DispatchQueue.main.async { completion(.failure(binErr)) }
                            return
                        }
                        guard (binResp as? HTTPURLResponse)?.statusCode == 200, let tempFile else {
                            DispatchQueue.main.async { completion(.failure(OtherformError("Could not download yt-dlp \(tag)."))) }
                            return
                        }

                        // Stage immediately before URLSession deletes tempFile on callback return,
                        // then verify/sign/install on the background workQueue.
                        let dir = Engine.appSupportToolsDir
                        let staged = dir.appendingPathComponent(".yt-dlp-\(UUID().uuidString)")
                        do {
                            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                            try FileManager.default.copyItem(at: tempFile, to: staged)
                        } catch {
                            DispatchQueue.main.async { completion(.failure(error)) }
                            return
                        }

                        workQueue.async {
                            let fm = FileManager.default
                            defer { try? fm.removeItem(at: staged) }
                            do {
                                let bytes = try Data(contentsOf: staged, options: .mappedIfSafe)
                                let actualHash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                                guard actualHash == expectedHash else {
                                    throw OtherformError("yt-dlp checksum mismatch. Update aborted.")
                                }
                                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)

                                let sign = Process()
                                sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                                sign.arguments = ["--force", "--sign", "-", staged.path]
                                sign.standardOutput = FileHandle.nullDevice
                                sign.standardError = FileHandle.nullDevice
                                try sign.run()
                                sign.waitUntilExit()

                                let dest = dir.appendingPathComponent("yt-dlp")
                                _ = try fm.replaceItemAt(dest, withItemAt: staged)
                                Engine.clearToolCache(for: "yt-dlp")
                                clearVersionCache(for: "yt-dlp")
                                UserDefaults.standard.set(Date(), forKey: "lastYTDLPCheck")
                                DispatchQueue.main.async { completion(.success(.updated(tag))) }
                            } catch {
                                DispatchQueue.main.async { completion(.failure(error)) }
                            }
                        }
                    }.resume()
                }.resume()
            }
        }.resume()
    }
}
