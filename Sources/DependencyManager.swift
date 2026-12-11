import Foundation

struct ToolStatus: Equatable {
    let hasFFmpeg: Bool
    let hasFFprobe: Bool
    let hasWebP: Bool
    let hasHomebrew: Bool
    let ffmpegSource: String
    let webpSource: String

    var allReady: Bool { hasFFmpeg && hasFFprobe && hasWebP }
    var missingNames: [String] {
        var names: [String] = []
        if !hasFFmpeg || !hasFFprobe { names.append("FFmpeg") }
        if !hasWebP { names.append("WebP") }
        return names
    }
}

enum DependencyManager {
    private static let lastCheckKey = "OtherformLastToolCheck"
    private static let webpVersion = "1.5.0"

    static func brewExecutable() -> URL? {
        for path in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    static func inspect() -> ToolStatus {
        let ff = Engine.tool("ffmpeg")
        let fp = Engine.tool("ffprobe")
        let cw = Engine.tool("cwebp")
        let dw = Engine.tool("dwebp")

        func describe(_ url: URL?) -> String {
            guard let path = url?.path else { return "Not installed" }
            if path.contains(".app/Contents/Resources/tools") { return "Bundled" }
            if path.contains("Application Support/Otherform/tools") { return "Managed by Otherform" }
            if path.hasPrefix("/opt/homebrew") || path.hasPrefix("/usr/local") { return "Homebrew" }
            return "System"
        }

        return ToolStatus(
            hasFFmpeg: ff != nil,
            hasFFprobe: fp != nil,
            hasWebP: cw != nil && dw != nil,
            hasHomebrew: brewExecutable() != nil,
            ffmpegSource: describe(ff),
            webpSource: describe(cw)
        )
    }

    static func installOrUpdate(
        updateExisting: Bool,
        status: @escaping (String) -> Void,
        completion: @escaping (Result<ToolStatus, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let current = inspect()
                if let brew = brewExecutable() {
                    try runBrew(brew, current: current, updateExisting: updateExisting, status: status)
                } else {
                    try installDirectBinaries(current: current, forceUpdate: updateExisting, status: status)
                }
                Engine.clearToolCache()
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
                let updated = inspect()
                DispatchQueue.main.async { completion(.success(updated)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    static func shouldSuggestPeriodicUpdate() -> Bool {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        if last == 0 {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
            return false
        }
        return Date().timeIntervalSince1970 - last > 14 * 86400
    }

    // MARK: - Homebrew Path

    private static func runBrew(
        _ brew: URL,
        current: ToolStatus,
        updateExisting: Bool,
        status: @escaping (String) -> Void
    ) throws {
        var toInstall: [String] = []
        var toUpgrade: [String] = []

        if !current.hasFFmpeg || !current.hasFFprobe {
            toInstall.append("ffmpeg")
        } else if updateExisting && current.ffmpegSource == "Homebrew" {
            toUpgrade.append("ffmpeg")
        }

        if !current.hasWebP {
            toInstall.append("webp")
        } else if updateExisting && current.webpSource == "Homebrew" {
            toUpgrade.append("webp")
        }

        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("otherform-brew-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        if !toInstall.isEmpty {
            DispatchQueue.main.async { status("Installing \(toInstall.joined(separator: " & ")) via Homebrew…") }
            try runSimple(brew, ["install"] + toInstall)
        }
        if !toUpgrade.isEmpty {
            DispatchQueue.main.async { status("Updating \(toUpgrade.joined(separator: " & ")) via Homebrew…") }
            // `brew upgrade` returns non-zero only on real failure; already-latest succeeds cleanly.
            try runSimple(brew, ["upgrade"] + toUpgrade)
        }
    }

    // MARK: - Direct Apple Silicon Binary Install (No Homebrew Required)

    private static func installDirectBinaries(
        current: ToolStatus,
        forceUpdate: Bool,
        status: @escaping (String) -> Void
    ) throws {
        let fm = FileManager.default
        let toolsDir = Engine.appSupportToolsDir
        try fm.createDirectory(at: toolsDir, withIntermediateDirectories: true)

        let staging = fm.temporaryDirectory.appendingPathComponent("otherform-tools-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        if !current.hasWebP || forceUpdate {
            DispatchQueue.main.async { status("Downloading WebP tools…") }
            let webpURL = URL(string: "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-\(webpVersion)-mac-arm64.tar.gz")!
            let archive = staging.appendingPathComponent("libwebp.tar.gz")
            try downloadFile(from: webpURL, to: archive)
            let extract = staging.appendingPathComponent("webp", isDirectory: true)
            try fm.createDirectory(at: extract, withIntermediateDirectories: true)
            try runSimple(URL(fileURLWithPath: "/usr/bin/tar"), ["-xzf", archive.path, "-C", extract.path])
            for bin in ["cwebp", "dwebp"] {
                if let found = findBinary(named: bin, inside: extract) {
                    try installBinary(found, to: toolsDir.appendingPathComponent(bin))
                }
            }
        }

        if !current.hasFFmpeg || !current.hasFFprobe || forceUpdate {
            for (name, urlStr) in [
                ("ffmpeg", "https://www.osxexperts.net/ffmpeg71arm.zip"),
                ("ffprobe", "https://www.osxexperts.net/ffprobe71arm.zip")
            ] {
                DispatchQueue.main.async { status("Downloading \(name) for Apple Silicon…") }
                let zipURL = staging.appendingPathComponent("\(name).zip")
                try downloadFile(from: URL(string: urlStr)!, to: zipURL)
                let extract = staging.appendingPathComponent(name, isDirectory: true)
                try fm.createDirectory(at: extract, withIntermediateDirectories: true)
                try runSimple(URL(fileURLWithPath: "/usr/bin/ditto"), ["-xk", zipURL.path, extract.path])
                guard let found = findBinary(named: name, inside: extract) else {
                    throw OtherformError("Downloaded archive did not contain \(name).")
                }
                try installBinary(found, to: toolsDir.appendingPathComponent(name))
            }
        }
    }

    private static func downloadFile(from url: URL, to dest: URL) throws {
        let sem = DispatchSemaphore(value: 0)
        var downloadError: Error?
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.setValue("Otherform/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")

        let task = URLSession.shared.downloadTask(with: req) { tmp, response, err in
            defer { sem.signal() }
            if let err { downloadError = err; return }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                downloadError = OtherformError("Download returned HTTP \(http.statusCode).")
                return
            }
            guard let tmp else {
                downloadError = OtherformError("Empty download response.")
                return
            }
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
            } catch {
                downloadError = error
            }
        }
        task.resume()
        sem.wait()
        if let downloadError { throw downloadError }
    }

    private static func findBinary(named name: String, inside dir: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return nil }
        for case let url as URL in enumerator {
            if url.lastPathComponent == name { return url }
        }
        return nil
    }

    private static func installBinary(_ src: URL, to dest: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        try fm.copyItem(at: src, to: dest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
        _ = try? runSimple(URL(fileURLWithPath: "/usr/bin/xattr"), ["-d", "com.apple.quarantine", dest.path])
    }

    private static func runSimple(_ executable: URL, _ args: [String]) throws {
        let p = Process()
        let errPipe = Pipe()
        p.executableURL = executable
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errPipe
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw OtherformError(errText.isEmpty ? "\(executable.lastPathComponent) exited with status \(p.terminationStatus)." : String(errText.suffix(400)))
        }
    }
}
