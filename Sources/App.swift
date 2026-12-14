import AppKit
import Foundation
import ImageIO

// MARK: - Entry Point & Agent-Ready CLI

@main enum OtherformMain {
    private static let cliSubcommands: Set<String> = [
        "--cli", "--help", "-h", "--version", "-v",
        "convert", "merge", "targets", "engines", "formats", "probe", "help", "version"
    ]

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if shouldRunCLI(args) {
            let cliArgs = args.first == "--cli" ? Array(args.dropFirst()) : args
            CLI.run(cliArgs)
            return
        }
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
        withExtendedLifetime(delegate) {}
    }

    private static func shouldRunCLI(_ args: [String]) -> Bool {
        guard let first = args.first else { return false }
        if cliSubcommands.contains(first) { return true }
        if args.contains("--to") || args.contains("--json") || args.contains("--help") || args.contains("-h") || args.contains("--version") || args.contains("-v") {
            return true
        }
        return false
    }
}

enum CLI {
    static func run(_ rawArgs: [String]) {
        let jsonMode = rawArgs.contains("--json")
        let quiet = rawArgs.contains("--quiet") || rawArgs.contains("-q")
        let args = rawArgs.filter { $0 != "--json" && $0 != "--quiet" && $0 != "-q" }

        do {
            if args.isEmpty || args.contains("--help") || args.contains("-h") || args.first == "help" {
                printHelp(json: jsonMode)
                return
            }

            if args.first == "--version" || args.first == "-v" || args.first == "version" {
                if jsonMode {
                    emitJSON([
                        "ok": true,
                        "name": "otherform",
                        "version": Updater.currentVersion,
                        "arch": "arm64"
                    ])
                } else {
                    print("otherform \(Updater.currentVersion)")
                }
                return
            }

            if args.first == "engines" {
                runEngines(json: jsonMode)
                return
            }

            if args.first == "formats" {
                runFormats(json: jsonMode)
                return
            }

            if args.first == "targets" {
                guard args.count == 2 else { throw OtherformError("Usage: otherform targets FILE [--json]") }
                runTargets(URL(fileURLWithPath: args[1]), json: jsonMode)
                return
            }

            if args.first == "probe" {
                guard args.count == 2 else { throw OtherformError("Usage: otherform probe FILE [--json]") }
                try runProbe(URL(fileURLWithPath: args[1]), json: jsonMode)
                return
            }

            // Convert or Merge subcommand (optional `convert` / `merge` prefix)
            var workArgs = args
            var forcedTarget: String? = nil
            if workArgs.first == "convert" {
                workArgs.removeFirst()
            } else if workArgs.first == "merge" {
                workArgs.removeFirst()
                forcedTarget = Model.mergePDFTargetID
            }

            try runConvert(workArgs, forcedTarget: forcedTarget, json: jsonMode, quiet: quiet)
        } catch let err as OtherformError {
            emitError(err.message, json: jsonMode)
            exit(2)
        } catch {
            emitError(error.localizedDescription, json: jsonMode)
            exit(2)
        }
    }

    // MARK: - Subcommands

    private static func printHelp(json: Bool) {
        if json {
            emitJSON([
                "ok": true,
                "name": "otherform",
                "version": Updater.currentVersion,
                "commands": ["convert", "merge", "targets", "probe", "engines", "formats", "version"],
                "flags": ["--to", "--out-dir", "--quality", "--max-size", "--target-mb", "--dpi", "--pages", "--first-frame", "--spectrogram", "--strip-metadata", "--json", "--quiet"]
            ])
            return
        }
        print("""
        otherform \(Updater.currentVersion) — 100% local, hardware-accelerated file converter for macOS.

        Usage:
          otherform [convert] FILE… --to FORMAT [OPTIONS]
          otherform merge FILE1 FILE2… [--to merge-gif|merge-tiff] [OPTIONS]
          otherform targets FILE [--json]
          otherform probe FILE [--json]
          otherform formats [--json]
          otherform engines [--json]
          otherform --version [--json]

        Options:
          --to FORMAT        Output format (png, jpg, webp, avif, heic, pdf, txt, mp4, hevc,
                             mov, prores, gif, mp3, flac, wav, m4a, csv, json, xlsx, yaml,
                             xml, plist, md, html, docx, icns, sheet, …)
          --out-dir DIR      Output directory (default: beside each input file)
          --quality 1…100    Compression quality for images/video (default: 85)
          --max-size PX      Maximum width/height in pixels
          --target-mb N      Fit supported video or image under N megabytes
          --dpi 36…600       PDF rasterization resolution (default: 144)
          --pages A-B        PDF page range (e.g. 1-3 or 2)
          --first-frame      Use only the first frame of animated/multipage images
          --spectrogram      Render audio-to-image as a spectrogram instead of waveform
          --strip-metadata   Strip EXIF, GPS, XMP, and container metadata
          --json             Emit structured JSON output (ideal for agents & scripts)
          --quiet, -q        Suppress non-error stdout

        Special formats:
          icns               macOS icon from an image
          sheet              Contact sheet PNG of frames from a video
          merge-pdf          Combine images and PDFs into one PDF (default for merge)
          merge-gif          Combine images into one animated GIF
          merge-tiff         Combine images into one multi-page TIFF
        """)
    }

    private static func runEngines(json: Bool) {
        let names = ["ffmpeg", "ffprobe", "cwebp", "dwebp", "yt-dlp", "iconutil", "soffice"]
        if json {
            var tools: [String: Any] = [:]
            for name in names {
                tools[name] = Engine.tool(name)?.path ?? NSNull()
            }
            emitJSON([
                "ok": true,
                "tools": tools,
                "imageIO": Engine.writableImages.sorted()
            ])
        } else {
            for name in names {
                print("\(name): \(Engine.tool(name)?.path ?? "unavailable")")
            }
            print("ImageIO: \(Engine.writableImages.sorted().joined(separator: ", "))")
        }
    }

    private static func runFormats(json: Bool) {
        if json {
            emitJSON([
                "ok": true,
                "inputs": [
                    "image": Engine.imageInputs.sorted(),
                    "video": Engine.videoInputs.sorted(),
                    "audio": Engine.audioInputs.sorted(),
                    "pdf": ["pdf"],
                    "document": Engine.documentInputs.sorted(),
                    "table": Engine.tableInputs.sorted(),
                    "subtitle": ["ass", "srt", "ssa", "vtt"],
                    "office": Engine.officeInputs.sorted()
                ],
                "outputs": Engine.formats.map { ["id": $0.id, "name": $0.name, "family": $0.family.rawValue] }
                    + mergeTargets.map { ["id": $0.id, "name": $0.name, "family": $0.family] }
            ])
        } else {
            for f in Engine.formats {
                print("\(f.id)\t\(f.family.rawValue)\t\(f.name)")
            }
            for m in mergeTargets {
                print("\(m.id)\t\(m.family)\t\(m.name)")
            }
        }
    }

    private static let mergeTargets: [(id: String, name: String, family: String)] = [
        (Model.mergePDFTargetID, "Merge multiple images/PDFs into one PDF", "PDF"),
        (Model.mergeGIFTargetID, "Merge multiple images into one animated GIF", "Image"),
        (Model.mergeTIFFTargetID, "Merge multiple images into one multi-page TIFF", "Image")
    ]

    private static func runTargets(_ url: URL, json: Bool) {
        let fam = Engine.family(url)
        let list = Engine.targets(url)
        if json {
            emitJSON([
                "ok": true,
                "input": url.path,
                "family": fam.rawValue,
                "targets": list.map(\.id)
            ])
        } else {
            print(list.map(\.id).joined(separator: " "))
        }
    }

    private static func runProbe(_ url: URL, json: Bool) throws {
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw OtherformError("File not readable: \(url.path)")
        }
        let fam = Engine.family(url)
        let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let targetIDs = Engine.targets(url).map(\.id)
        var details: [String: Any] = [
            "ok": true,
            "path": url.path,
            "name": url.lastPathComponent,
            "extension": url.pathExtension.lowercased(),
            "family": fam.rawValue,
            "bytes": bytes,
            "targets": targetIDs
        ]

        if fam == .image, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            if let w = props[kCGImagePropertyPixelWidth] as? Int { details["width"] = w }
            if let h = props[kCGImagePropertyPixelHeight] as? Int { details["height"] = h }
            details["frames"] = CGImageSourceGetCount(src)
        } else if fam == .pdf, let doc = CGPDFDocument(url as CFURL) {
            details["pages"] = doc.numberOfPages
            details["unlocked"] = doc.isUnlocked
        } else if (fam == .video || fam == .audio), Engine.tool("ffprobe") != nil {
            let ws = FileManager.default.temporaryDirectory.appendingPathComponent("otherform-probe-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: ws) }
            let media = MediaEngine.probe(url, workspace: ws, cancellation: Cancellation())
            if media.duration > 0 { details["durationSeconds"] = round(media.duration * 100) / 100 }
            if let vc = media.videoCodec { details["videoCodec"] = vc }
            if let ac = media.audioCodec { details["audioCodec"] = ac }
        }

        if json {
            emitJSON(details)
        } else {
            print("\(url.lastPathComponent) [\(fam.rawValue)] \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
            if let w = details["width"], let h = details["height"] { print("dimensions: \(w)x\(h)") }
            if let p = details["pages"] { print("pages: \(p)") }
            if let d = details["durationSeconds"] { print("duration: \(d)s") }
            if let vc = details["videoCodec"] { print("video: \(vc)") }
            if let ac = details["audioCodec"] { print("audio: \(ac)") }
            print("targets: \(targetIDs.joined(separator: " "))")
        }
    }

    private static func runConvert(_ args: [String], forcedTarget: String?, json: Bool, quiet: Bool) throws {
        var options = Options()
        var paths: [String] = []
        var target = forcedTarget ?? ""
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--first-frame" {
                options.firstFrame = true
            } else if arg == "--spectrogram" {
                options.spectrogram = true
            } else if arg == "--strip-metadata" {
                options.stripMetadata = true
            } else if arg.hasPrefix("--") {
                guard i + 1 < args.count else { throw OtherformError("Missing value for \(arg)") }
                i += 1
                let value = args[i]
                switch arg {
                case "--to":
                    target = value.lowercased()
                    if target == "jpeg" { target = "jpg" }
                    if target == "tif" { target = "tiff" }
                    if target == "yml" { target = "yaml" }
                    if target == "h265" { target = "hevc" }
                case "--out-dir":
                    options.outputDirectory = URL(fileURLWithPath: value)
                case "--quality":
                    guard let n = Int(value) else { throw OtherformError("Invalid quality") }
                    options.quality = n
                case "--max-size":
                    guard let n = Int(value) else { throw OtherformError("Invalid size") }
                    options.maxDimension = n
                case "--target-mb":
                    guard let n = Int(value), n >= 0 else { throw OtherformError("Invalid target MB") }
                    options.targetSizeMB = n
                case "--dpi":
                    guard let n = Int(value) else { throw OtherformError("Invalid DPI") }
                    options.dpi = n
                case "--pages":
                    let p = value.split(separator: "-")
                    guard let first = p.first.flatMap({ Int($0) }), p.count <= 2 else { throw OtherformError("Use --pages FIRST-LAST") }
                    options.firstPage = first
                    options.lastPage = p.count == 2 ? Int(p[1]) ?? -1 : first
                default:
                    throw OtherformError("Unknown option \(arg)")
                }
            } else {
                paths.append(arg)
            }
            i += 1
        }

        guard !target.isEmpty, !paths.isEmpty else {
            throw OtherformError("Supply files and --to FORMAT; use --help for usage.")
        }

        // Merge multiple images/PDFs into one PDF, multi-page TIFF, or animated GIF
        if Model.isMergeTarget(target) {
            let t0 = Date()
            let inputURLs = paths.map { URL(fileURLWithPath: $0) }
            let inputBytes = inputURLs.reduce(Int64(0)) { sum, u in
                sum + Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            let merged: URL
            switch target {
            case Model.mergeGIFTargetID:
                merged = try Engine.mergeToGIF(inputURLs, options: options)
            case Model.mergeTIFFTargetID:
                merged = try Engine.mergeToTIFF(inputURLs, options: options)
            default:
                merged = try Engine.mergeToPDF(inputURLs, options: options)
            }
            let outBytes = Int64((try? merged.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            if json {
                emitJSON([
                    "ok": true,
                    "target": target,
                    "results": [[
                        "inputs": paths,
                        "inputBytes": inputBytes,
                        "outputs": [merged.path],
                        "outputBytes": outBytes,
                        "durationMs": ms
                    ]],
                    "errors": []
                ])
            } else if !quiet {
                print(merged.path)
            }
            return
        }

        // Convert one or many files (concurrently when >1 file)
        let lock = NSLock()
        var results: [[String: Any]] = []
        var errors: [[String: Any]] = []

        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = Engine.parallelism(paths.map { URL(fileURLWithPath: $0) })

        let group = DispatchGroup()
        for path in paths {
            group.enter()
            queue.addOperation {
                defer { group.leave() }
                let t0 = Date()
                let url = URL(fileURLWithPath: path)
                let inBytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                do {
                    let outputs = try Engine.convert(url, to: target, options: options)
                    let outBytes = outputs.reduce(Int64(0)) { sum, o in
                        sum + Int64((try? o.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    }
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    let savedPct: Double = inBytes > 0 ? round(Double(inBytes - outBytes) / Double(inBytes) * 1000) / 10 : 0
                    lock.lock()
                    results.append([
                        "input": path,
                        "inputBytes": inBytes,
                        "outputs": outputs.map(\.path),
                        "outputBytes": outBytes,
                        "savedPercent": savedPct,
                        "durationMs": ms
                    ])
                    if !json && !quiet {
                        for o in outputs { print(o.path) }
                    }
                    lock.unlock()
                } catch {
                    lock.lock()
                    errors.append(["input": path, "error": error.localizedDescription])
                    if !json {
                        FileHandle.standardError.write(Data("\(path): \(error.localizedDescription)\n".utf8))
                    }
                    lock.unlock()
                }
            }
        }
        group.wait()

        if json {
            emitJSON([
                "ok": errors.isEmpty,
                "target": target,
                "results": results,
                "errors": errors
            ])
        }
        if !errors.isEmpty { exit(1) }
    }

    // MARK: - JSON Helpers

    private static func emitJSON(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    private static func emitError(_ message: String, json: Bool) {
        if json {
            emitJSON(["ok": false, "error": message])
        } else {
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
    }
}
