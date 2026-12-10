import AppKit
import Foundation

struct ReleaseUpdate: Equatable {
    let version: String
    let notes: String
    let downloadURL: URL
    let releasePageURL: URL
}

enum Updater {
    static let repo = "theo777s/otherform"
    static let latestAPI = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
    }

    static func compareVersions(_ a: String, _ b: String) -> Int {
        let pa = a.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0) ?? 0 }
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va < vb ? -1 : 1 }
        }
        return 0
    }

    static func checkForUpdates(completion: @escaping (Result<ReleaseUpdate?, Error>) -> Void) {
        var req = URLRequest(url: latestAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Otherform/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let http = response as? HTTPURLResponse else {
                DispatchQueue.main.async { completion(.success(nil)) }
                return
            }
            if http.statusCode == 404 {
                DispatchQueue.main.async { completion(.success(nil)) }
                return
            }
            guard http.statusCode == 200, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let htmlURLStr = json["html_url"] as? String,
                  let htmlURL = URL(string: htmlURLStr) else {
                DispatchQueue.main.async { completion(.success(nil)) }
                return
            }

            let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            guard compareVersions(currentVersion, latest) < 0 else {
                DispatchQueue.main.async { completion(.success(nil)) }
                return
            }

            let assets = (json["assets"] as? [[String: Any]]) ?? []
            let dmgURLStr = assets.first(where: {
                let name = ($0["name"] as? String)?.lowercased() ?? ""
                return name.hasSuffix(".dmg")
            })?["browser_download_url"] as? String
            let downloadURL = dmgURLStr.flatMap(URL.init(string:)) ?? htmlURL
            let notes = (json["body"] as? String) ?? ""

            let update = ReleaseUpdate(version: latest, notes: notes, downloadURL: downloadURL, releasePageURL: htmlURL)
            DispatchQueue.main.async { completion(.success(update)) }
        }.resume()
    }

    static func downloadAndInstall(_ update: ReleaseUpdate, status: @escaping (String) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        guard update.downloadURL.pathExtension.lowercased() == "dmg" else {
            NSWorkspace.shared.open(update.releasePageURL)
            completion(.success(()))
            return
        }

        DispatchQueue.main.async { status("Downloading Otherform \(update.version)…") }

        var req = URLRequest(url: update.downloadURL, timeoutInterval: 120)
        req.setValue("Otherform/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.downloadTask(with: req) { tempFile, _, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let tempFile else {
                DispatchQueue.main.async { completion(.failure(OtherformError("Download failed."))) }
                return
            }

            let fm = FileManager.default
            let workDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("otherform-update-\(UUID().uuidString)", isDirectory: true)
            let dmgURL = workDir.appendingPathComponent("Otherform-\(update.version).dmg")

            do {
                try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
                try fm.moveItem(at: tempFile, to: dmgURL)

                let currentApp = Bundle.main.bundleURL
                let parentDir = currentApp.deletingLastPathComponent()
                let canReplaceInPlace = currentApp.pathExtension == "app"
                    && !currentApp.path.hasPrefix("/Volumes/Otherform")
                    && fm.isWritableFile(atPath: parentDir.path)

                if !canReplaceInPlace {
                    // Open DMG cleanly if running from read-only volume
                    NSWorkspace.shared.open(dmgURL)
                    DispatchQueue.main.async { completion(.success(())) }
                    return
                }

                DispatchQueue.main.async { status("Installing Otherform \(update.version)…") }

                let mountPoint = workDir.appendingPathComponent("mount", isDirectory: true)
                try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)

                let attach = Process()
                attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                attach.arguments = ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountPoint.path]
                attach.standardOutput = FileHandle.nullDevice
                attach.standardError = FileHandle.nullDevice
                try attach.run()
                attach.waitUntilExit()
                guard attach.terminationStatus == 0 else {
                    throw OtherformError("Could not mount update image.")
                }

                defer {
                    let detach = Process()
                    detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                    detach.arguments = ["detach", mountPoint.path, "-quiet"]
                    try? detach.run()
                    detach.waitUntilExit()
                }

                let newApp = mountPoint.appendingPathComponent("Otherform.app")
                guard fm.fileExists(atPath: newApp.path) else {
                    throw OtherformError("Update image does not contain Otherform.app.")
                }

                let stagedApp = parentDir.appendingPathComponent(".Otherform-new-\(UUID().uuidString).app")
                try fm.copyItem(at: newApp, to: stagedApp)

                // Strip quarantine attribute if present
                let xattr = Process()
                xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                xattr.arguments = ["-dr", "com.apple.quarantine", stagedApp.path]
                try? xattr.run()
                xattr.waitUntilExit()

                _ = try fm.replaceItemAt(currentApp, withItemAt: stagedApp)
                try? fm.removeItem(at: workDir)

                // Relaunch updated app cleanly
                let relaunch = Process()
                relaunch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                relaunch.arguments = ["-n", currentApp.path]
                try relaunch.run()

                DispatchQueue.main.async {
                    completion(.success(()))
                    NSApp.terminate(nil)
                }
            } catch {
                try? fm.removeItem(at: workDir)
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }.resume()
    }
}
