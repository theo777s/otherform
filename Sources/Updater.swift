import AppKit
import Foundation
import CryptoKit

struct ReleaseUpdate: Equatable {
    let version: String
    let notes: String
    let downloadURL: URL
    let releasePageURL: URL
}

enum Updater {
    static var trustedKey: Curve25519.Signing.PublicKey? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "OtherformUpdateKey") as? String,
              let raw = Data(base64Encoded: value) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    static func verify(_ file: URL, signature: Data, key: Curve25519.Signing.PublicKey) throws {
        let digest = Data(SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)))
        guard key.isValidSignature(signature, for: digest) else { throw OtherformError("Update signature is invalid. Your app was left unchanged.") }
    }

    static let repo = "theo777s/otherform"
    static let latestAPI = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.2.0"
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
            guard latest.range(of: #"^[0-9]+[.][0-9]+[.][0-9]+$"#, options: .regularExpression) != nil,
                  htmlURL.absoluteString == "https://github.com/\(repo)/releases/tag/\(tag)",
                  compareVersions(currentVersion, latest) < 0 else {
                DispatchQueue.main.async { completion(.success(nil)) }
                return
            }

            let assets = (json["assets"] as? [[String: Any]]) ?? []
            let dmgURLStr = assets.first(where: {
                let name = ($0["name"] as? String)?.lowercased() ?? ""
                return name == "otherform-\(latest)-arm64.dmg"
            })?["browser_download_url"] as? String
            let downloadURL = dmgURLStr.flatMap(URL.init(string:)) ?? htmlURL
            let notes = (json["body"] as? String) ?? ""

            let update = ReleaseUpdate(version: latest, notes: notes, downloadURL: downloadURL, releasePageURL: htmlURL)
            DispatchQueue.main.async { completion(.success(update)) }
        }.resume()
    }

    static func downloadAndInstall(_ update: ReleaseUpdate, status: @escaping (String) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let key = trustedKey,
              update.downloadURL.absoluteString == "https://github.com/\(repo)/releases/download/v\(update.version)/Otherform-\(update.version)-arm64.dmg" else {
            NSWorkspace.shared.open(update.releasePageURL)
            completion(.success(()))
            return
        }

        status("Checking update signature…")
        URLSession.shared.dataTask(with: update.downloadURL.appendingPathExtension("sig")) { data, response, _ in
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data, data.count == 64 else {
                DispatchQueue.main.async { completion(.failure(OtherformError("No valid signature was available. Try again later."))) }
                return
            }
            install(update, key: key, signature: data, status: status, completion: completion)
        }.resume()
    }

    private static func install(_ update: ReleaseUpdate, key: Curve25519.Signing.PublicKey, signature: Data,
                                status: @escaping (String) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.main.async { status("Downloading Otherform \(update.version)…") }

        var req = URLRequest(url: update.downloadURL, timeoutInterval: 120)
        req.setValue("Otherform/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.downloadTask(with: req) { tempFile, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard (response as? HTTPURLResponse)?.statusCode == 200, let tempFile else {
                DispatchQueue.main.async { completion(.failure(OtherformError("Download failed."))) }
                return
            }

            let fm = FileManager.default
            let workDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("otherform-update-\(UUID().uuidString)", isDirectory: true)
            let dmgURL = workDir.appendingPathComponent("Otherform-\(update.version).dmg")

            do {
                try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
                try fm.moveItem(at: tempFile, to: dmgURL)

                try verify(dmgURL, signature: signature, key: key)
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

                defer { try? fm.removeItem(at: workDir) }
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
                    do { try detach.run(); detach.waitUntilExit() } catch { NSLog("Could not detach update image.") }
                }

                let newApp = mountPoint.appendingPathComponent("Otherform.app")
                guard fm.fileExists(atPath: newApp.path) else {
                    throw OtherformError("Update image does not contain Otherform.app.")
                }

                let stagedApp = parentDir.appendingPathComponent(".Otherform-new-\(UUID().uuidString).app")
                defer { try? fm.removeItem(at: stagedApp) }
                try fm.copyItem(at: newApp, to: stagedApp)
                guard let bundle = Bundle(url: stagedApp), bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                      bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == update.version,
                      bundle.object(forInfoDictionaryKey: "OtherformUpdateKey") as? String == key.rawRepresentation.base64EncodedString(),
                      compareVersions(currentVersion, update.version) < 0 else {
                    throw OtherformError("The downloaded app identity or version does not match.")
                }
                let check = Process()
                check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                check.arguments = ["--verify", "--deep", "--strict", stagedApp.path]
                try check.run()
                check.waitUntilExit()
                guard check.terminationStatus == 0 else { throw OtherformError("The downloaded app failed verification.") }
                let backupName = ".Otherform-backup-\(UUID().uuidString).app"
                let backup = parentDir.appendingPathComponent(backupName)
                _ = try fm.replaceItemAt(currentApp, withItemAt: stagedApp, backupItemName: backupName, options: [.withoutDeletingBackupItem])
                do {
                    let relaunch = Process()
                    relaunch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    relaunch.arguments = ["-n", currentApp.path]
                    try relaunch.run()
                    relaunch.waitUntilExit()
                    guard relaunch.terminationStatus == 0 else { throw OtherformError("Could not reopen Otherform.") }
                    try? fm.removeItem(at: backup)
                } catch {
                    _ = try fm.replaceItemAt(currentApp, withItemAt: backup)
                    throw error
                }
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
