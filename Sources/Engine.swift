import Foundation
import AppKit
import ImageIO
import QuartzCore
import UniformTypeIdentifiers
import Darwin

struct OtherformError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct Options {
    var quality = 85
    var maxDimension = 0
    var dpi = 144
    var firstPage = 1
    var lastPage = 0
    var firstFrame = false
    var spectrogram = false
    var stripMetadata = false
    var targetSizeMB = 0
    var targetSizeKB = 0
    var allowResize = true
    var losslessWebP = false
    var sheetIndex: Int?
    var byteLimit: Int { targetSizeKB > 0 ? targetSizeKB * 1000 : targetSizeMB * 1_000_000 }
    var outputDirectory: URL? = nil
    var namingSource: URL? = nil
}

final class Cancellation {
    private let lock = NSLock()
    private var cancelled = false
    private var processes: [Process] = []

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func check() throws {
        if isCancelled { throw OtherformError("Cancelled") }
    }

    func attach(_ p: Process) throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw OtherformError("Cancelled") }
        processes.append(p)
    }

    func detach(_ p: Process? = nil) {
        lock.lock()
        if let p {
            processes.removeAll { $0 === p }
        } else {
            processes.removeAll()
        }
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let active = processes
        lock.unlock()
        for p in active where p.isRunning {
            p.terminate()
            let pid = p.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                if p.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
}

enum Family: String, CaseIterable {
    case image = "Image"
    case video = "Video"
    case audio = "Audio"
    case pdf = "PDF"
    case document = "Document"
    case table = "Data"
    case subtitle = "Subtitle"
    case unknown = "Unsupported"
}

struct Format: Identifiable, Hashable {
    let id: String
    let name: String
    let family: Family
}

enum Engine {
    static let imageInputs = Set("jpg jpeg png heic heif avif webp gif tiff tif bmp ico icns jp2 j2k tga ppm pgm pbm pnm exr hdr dng cr2 nef arw orf rw2 raf psd svg".split(separator: " ").map(String.init))
    static let videoInputs = Set("mp4 mov mkv webm avi m4v mpg mpeg ts mts m2ts vob ogv wmv flv 3gp mxf".split(separator: " ").map(String.init))
    static let audioInputs = Set("mp3 wav flac aac m4a ogg opus aiff aif caf wma ac3 amr ape alac".split(separator: " ").map(String.init))
    static let documentInputs = Set("txt text md markdown rtf html htm doc docx odt wordml webarchive".split(separator: " ").map(String.init))
    static let tableInputs = Set("csv tsv json yaml yml xml plist xlsx".split(separator: " ").map(String.init))
    static let officeInputs = Set("xls ods pptx ppt odp".split(separator: " ").map(String.init))

    static let imageTypes: [String: String] = [
        "png": "public.png",
        "jpg": "public.jpeg",
        "tiff": "public.tiff",
        "bmp": "com.microsoft.bmp",
        "gif": "com.compuserve.gif",
        "heic": "public.heic",
        "avif": "public.avif",
        "jp2": "public.jpeg-2000",
        "ico": "com.microsoft.ico"
    ]

    static let formats: [Format] = [
        // Images
        Format(id: "png", name: "PNG · lossless", family: .image),
        Format(id: "jpg", name: "JPEG · compact", family: .image),
        Format(id: "webp", name: "WebP", family: .image),
        Format(id: "avif", name: "AVIF", family: .image),
        Format(id: "heic", name: "HEIC", family: .image),
        Format(id: "tiff", name: "TIFF", family: .image),
        Format(id: "bmp", name: "BMP", family: .image),
        Format(id: "gif", name: "GIF", family: .image),
        Format(id: "jp2", name: "JPEG 2000", family: .image),
        Format(id: "ico", name: "Windows icon", family: .image),
        Format(id: "icns", name: "macOS icon", family: .image),
        Format(id: "sheet", name: "Contact sheet · PNG", family: .image),
        // Video
        Format(id: "mp4", name: "MP4 · H.264", family: .video),
        Format(id: "hevc", name: "MP4 · HEVC (H.265)", family: .video),
        Format(id: "mov", name: "MOV · H.264", family: .video),
        Format(id: "prores", name: "MOV · ProRes 422", family: .video),
        Format(id: "mkv", name: "MKV · H.264", family: .video),
        Format(id: "webm", name: "WebM · VP9", family: .video),
        Format(id: "avi", name: "AVI · MPEG-4", family: .video),
        Format(id: "m4v", name: "M4V · H.264", family: .video),
        // Audio
        Format(id: "mp3", name: "MP3", family: .audio),
        Format(id: "wav", name: "WAV · lossless", family: .audio),
        Format(id: "flac", name: "FLAC · lossless", family: .audio),
        Format(id: "m4a", name: "M4A · AAC", family: .audio),
        Format(id: "aac", name: "AAC", family: .audio),
        Format(id: "opus", name: "Opus", family: .audio),
        Format(id: "ogg", name: "OGG · Opus", family: .audio),
        Format(id: "aiff", name: "AIFF · lossless", family: .audio),
        Format(id: "caf", name: "CAF · lossless", family: .audio),
        // PDF & Documents
        Format(id: "pdf", name: "PDF", family: .pdf),
        Format(id: "txt", name: "Plain text", family: .document),
        Format(id: "md", name: "Markdown", family: .document),
        Format(id: "rtf", name: "Rich text", family: .document),
        Format(id: "html", name: "HTML", family: .document),
        Format(id: "docx", name: "Word document", family: .document),
        Format(id: "odt", name: "OpenDocument text", family: .document),
        // Data & Spreadsheets
        Format(id: "csv", name: "CSV", family: .table),
        Format(id: "tsv", name: "TSV", family: .table),
        Format(id: "json", name: "JSON table", family: .table),
        Format(id: "yaml", name: "YAML", family: .table),
        Format(id: "xml", name: "XML table", family: .table),
        Format(id: "plist", name: "Property List", family: .table),
        Format(id: "xlsx", name: "Excel workbook", family: .table),
        Format(id: "ods", name: "OpenDocument sheet", family: .table),
        // Presentations
        Format(id: "pptx", name: "PowerPoint", family: .document),
        Format(id: "odp", name: "OpenDocument slides", family: .document),
        // Subtitles
        Format(id: "srt", name: "SubRip subtitles", family: .subtitle),
        Format(id: "vtt", name: "WebVTT subtitles", family: .subtitle)
    ]

    static let formatByID: [String: Format] = Dictionary(uniqueKeysWithValues: formats.map { ($0.id, $0) })

    static let writableImages: Set<String> = {
        let types = Set(CGImageDestinationCopyTypeIdentifiers() as! [String])
        guard let ctx = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let sample = ctx.makeImage() else { return [] }
        return Set(imageTypes.filter { entry in
            guard types.contains(entry.value) else { return false }
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, entry.value as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(dest, sample, nil)
            return CGImageDestinationFinalize(dest)
        }.map(\.key))
    }()

    // MARK: - Cached Tool Discovery

    private static let toolLock = NSLock()
    private static var toolCache: [String: URL?] = [:]

    static func clearToolCache() {
        toolLock.lock(); toolCache.removeAll(); toolLock.unlock()
    }

    static func clearToolCache(for name: String) {
        toolLock.lock(); toolCache.removeValue(forKey: name); toolLock.unlock()
    }

    static var appSupportToolsDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Otherform/tools", isDirectory: true)
    }

    static func tool(_ name: String) -> URL? {
        toolLock.lock()
        if let cached = toolCache[name] {
            toolLock.unlock()
            return cached
        }
        toolLock.unlock()

        var paths: [String] = []
        if let p = ProcessInfo.processInfo.environment["OTHERFORM_TOOLS"] {
            paths.append(URL(fileURLWithPath: p).appendingPathComponent(name).path)
        }
        if name == "yt-dlp" {
            // Prefer an in-app updated yt-dlp in Application Support over the bundled copy.
            paths.append(appSupportToolsDir.appendingPathComponent(name).path)
        }
        if Bundle.main.bundleURL.pathExtension == "appex" {
            let main = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            paths.append(main.appendingPathComponent("Resources/tools/" + name).path)
        }
        if let p = Bundle.main.resourceURL {
            paths.append(p.appendingPathComponent("tools/" + name).path)
        }
        if name != "yt-dlp" {
            paths.append(appSupportToolsDir.appendingPathComponent(name).path)
        }
        if name == "soffice" {
            let bundleParent = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            paths += [
                bundleParent.appendingPathComponent("tools/LibreOffice.app/Contents/MacOS/soffice").path,
                "/Applications/LibreOffice.app/Contents/MacOS/soffice"
            ]
        }
        paths += ["/opt/homebrew/bin/" + name, "/usr/local/bin/" + name, "/usr/bin/" + name]
        let found = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }).map { URL(fileURLWithPath: $0) }

        toolLock.lock()
        toolCache[name] = found
        toolLock.unlock()
        return found
    }

    // MARK: - Family & Target Resolution

    static func family(_ url: URL) -> Family {
        let ext = url.pathExtension.lowercased()
        if imageInputs.contains(ext) { return .image }
        if videoInputs.contains(ext) { return .video }
        if audioInputs.contains(ext) { return .audio }
        if ext == "pdf" { return .pdf }
        if tableInputs.contains(ext) { return .table }
        if ["srt", "vtt", "ass", "ssa"].contains(ext) { return .subtitle }
        if documentInputs.contains(ext) || officeInputs.contains(ext) { return .document }
        return .unknown
    }

    static func targets(_ url: URL) -> [Format] {
        let ext = url.pathExtension.lowercased()
        let f = family(url)
        let ff = tool("ffmpeg") != nil
        let webp = tool("cwebp") != nil
        let office = tool("soffice") != nil

        return formats.filter { out in
            switch f {
            case .image:
                if out.id == "pdf" || out.id == "txt" { return true }
                if out.id == "icns" { return tool("iconutil") != nil }
                if out.id == "sheet" { return false }
                return out.family == .image && (writableImages.contains(out.id) || (out.id == "webp" && webp) || (out.id == "avif" && ff))
            case .video:
                guard ff else { return false }
                if out.family == .video || out.family == .audio || out.id == "gif" || out.id == "sheet" { return true }
                if ["png", "jpg", "pdf"].contains(out.id) { return true }
                if out.id == "tiff" { return writableImages.contains("tiff") }
                if out.id == "webp" { return webp }
                return false
            case .audio:
                guard ff else { return false }
                if out.family == .audio { return true }
                if ["mp4", "mov", "mkv", "webm"].contains(out.id) { return true }
                if ["png", "jpg", "pdf"].contains(out.id) { return true }
                if out.id == "tiff" { return writableImages.contains("tiff") }
                if out.id == "webp" { return webp }
                return false
            case .pdf:
                if ["png", "jpg", "tiff", "txt", "md", "html", "rtf"].contains(out.id) { return true }
                if out.id == "webp" { return webp }
                if out.id == "heic" { return writableImages.contains("heic") }
                return false
            case .table:
                return ["csv", "tsv", "json", "yaml", "xml", "plist", "xlsx", "html", "md"].contains(out.id)
            case .subtitle:
                return ff && (out.family == .subtitle || out.id == "txt")
            case .document:
                if officeInputs.contains(ext) {
                    if !office { return false }
                    if ["pptx", "ppt", "odp"].contains(ext) { return ["pdf", "pptx", "odp"].contains(out.id) }
                    return ["pdf", "xlsx", "ods", "csv"].contains(out.id)
                }
                return ["txt", "md", "rtf", "html", "docx", "odt", "pdf"].contains(out.id)
            case .unknown:
                return false
            }
        }
    }

    static func commonTargets(_ urls: [URL]) -> [Format] {
        guard !urls.isEmpty else {
            return formats.filter { !["ods", "pptx", "odp"].contains($0.id) }
        }
        var seenExts = Set<String>()
        var uniqueByExt: [URL] = []
        uniqueByExt.reserveCapacity(min(urls.count, 8))
        for url in urls {
            let ext = url.pathExtension.lowercased()
            if seenExts.insert(ext).inserted {
                uniqueByExt.append(url)
            }
        }
        let firstTargets = targets(uniqueByExt[0])
        if uniqueByExt.count == 1 { return firstTargets }
        let otherSets = uniqueByExt.dropFirst().map { Set(targets($0).map(\.id)) }
        return firstTargets.filter { target in
            otherSets.allSatisfy { $0.contains(target.id) }
        }
    }

    // MARK: - Event-Driven Subprocess Runner (Zero Polling)

    static func run(
        _ executable: URL,
        _ args: [String],
        workspace: URL,
        workingDirectory: URL? = nil,
        cancellation: Cancellation,
        stdout: URL? = nil
    ) throws {
        try cancellation.check()
        let p = Process()
        let logURL = workspace.appendingPathComponent("process-\(UUID().uuidString).log")
        try Data().write(to: logURL)
        defer { try? FileManager.default.removeItem(at: logURL) }

        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }

        p.executableURL = executable
        p.arguments = args
        if let workingDirectory { p.currentDirectoryURL = workingDirectory }
        p.standardInput = FileHandle.nullDevice

        var outputHandle: FileHandle? = nil
        if let stdout {
            try Data().write(to: stdout)
            outputHandle = try FileHandle(forWritingTo: stdout)
        }
        defer { try? outputHandle?.close() }

        p.standardOutput = outputHandle ?? log
        p.standardError = log

        var env = ProcessInfo.processInfo.environment
        env["TMPDIR"] = workspace.path + "/"
        p.environment = env

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }

        try cancellation.attach(p)
        defer { cancellation.detach(p) }
        try p.run()
        if cancellation.isCancelled, p.isRunning { p.terminate() }

        let waitResult = done.wait(timeout: .now() + 7200)
        if waitResult == .timedOut {
            p.terminate()
            throw OtherformError("Conversion exceeded the two-hour safety limit.")
        }

        try cancellation.check()
        if p.terminationStatus != 0 {
            let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            throw OtherformError("\(executable.lastPathComponent) failed: \(text.suffix(2500))")
        }
    }

    // MARK: - FFmpeg Runner with Real Progress Streaming

    static func runFFmpeg(
        _ ffmpeg: URL,
        _ args: [String],
        duration: Double,
        workspace: URL,
        cancellation: Cancellation,
        progress: @escaping (Double) -> Void
    ) throws {
        try cancellation.check()
        let p = Process()
        let logURL = workspace.appendingPathComponent("ffmpeg-\(UUID().uuidString).log")
        try Data().write(to: logURL)
        defer { try? FileManager.default.removeItem(at: logURL) }

        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }

        let pipe = Pipe()
        p.executableURL = ffmpeg
        p.arguments = ["-progress", "pipe:1", "-nostats"] + args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = log

        var env = ProcessInfo.processInfo.environment
        env["TMPDIR"] = workspace.path + "/"
        p.environment = env

        var lineBuffer = ""
        var lastEmitTime: Double = 0
        var lastFrac: Double = 0
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            guard duration > 0, let chunk = String(data: data, encoding: .utf8) else { return }
            lineBuffer.append(chunk)
            while let nl = lineBuffer.firstIndex(of: "\n") {
                let line = String(lineBuffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
                lineBuffer.removeSubrange(...nl)
                if line.hasPrefix("out_time_us="),
                   let us = Double(line.dropFirst("out_time_us=".count)), us >= 0 {
                    let frac = min(0.98, max(0.02, (us / 1_000_000.0) / duration))
                    let now = CACurrentMediaTime()
                    if frac - lastFrac >= 0.005 && (now - lastEmitTime) >= 0.025 {
                        lastFrac = frac
                        lastEmitTime = now
                        progress(frac)
                    }
                } else if line == "progress=end" {
                    lastFrac = 0.99
                    progress(0.99)
                }
            }
        }

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }

        try cancellation.attach(p)
        defer {
            pipe.fileHandleForReading.readabilityHandler = nil
            cancellation.detach(p)
        }
        try p.run()
        if cancellation.isCancelled, p.isRunning { p.terminate() }

        let waitResult = done.wait(timeout: .now() + 7200)
        if waitResult == .timedOut {
            p.terminate()
            throw OtherformError("Conversion exceeded the two-hour safety limit.")
        }

        try cancellation.check()
        if p.terminationStatus != 0 {
            let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            throw OtherformError("ffmpeg failed: \(text.suffix(2500))")
        }
    }

    // MARK: - Atomic Output Naming

    static func uniqueDestination(_ source: URL, ext: String, dir: URL, suffix: String = "") -> URL {
        let stem = source.deletingPathExtension().lastPathComponent + suffix
        var n = 0
        while true {
            let url = dir.appendingPathComponent(stem + (n == 0 ? "" : " (\(n))") + "." + ext)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    static func parallelism(_ files: [URL]) -> Int {
        let memory = ProcessInfo.processInfo.physicalMemory >> 30
        let heavy = files.contains { [.video, .pdf, .table].contains(family($0)) ||
            ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 30_000_000 }
        return min(heavy ? 2 : 4, max(1, Int(memory) / (heavy ? 8 : 4)), max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    private struct SourceStamp: Equatable {
        let size: Int?
        let modified: Date?
        init(_ url: URL) throws {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            size = values.fileSize
            modified = values.contentModificationDate
        }
        func validate(_ url: URL) throws {
            guard let latest = try? SourceStamp(URL(fileURLWithPath: url.path)), latest == self else {
                throw OtherformError("The source changed or disconnected. Check the original and retry.")
            }
        }
    }

    private static func prepare(_ directory: URL, files: [URL]) throws {
        let fm = FileManager.default
        for file in files {
            guard fm.isReadableFile(atPath: file.path) else {
                throw OtherformError("Cannot read \(file.lastPathComponent). Reconnect the drive or add the file again.")
            }
        }
        let path = directory.standardizedFileURL.pathComponents
        if path.count > 2, path[1] == "Volumes", !fm.fileExists(atPath: "/Volumes/" + path[2]) {
            throw OtherformError("Destination disconnected. Reconnect the drive or choose another folder.")
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard fm.isWritableFile(atPath: directory.path) else { throw OtherformError("Choose a writable output folder.") }
        if let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           free < 8_000_000 { throw OtherformError("Free up disk space or choose another folder.") }
    }

    static func supportsLimit(_ family: Family, _ target: String) -> Bool {
        (family == .image && ["png","jpg","webp","avif","heic"].contains(target)) ||
        (family == .video && ["mp4","mov","mkv","m4v","webm","avi","hevc"].contains(target))
    }

    private static func verify(_ url: URL, target: String, options: Options, workspace: URL, cancellation: Cancellation) throws {
        try cancellation.check()
        let error = OtherformError("Could not verify the exported \(target.uppercased()). Try another format.")
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if options.byteLimit > 0 && size > options.byteLimit {
            throw OtherformError("Couldn’t fit this file. Increase the size limit or reduce the resolution.")
        }
        if target == "pdf" {
            guard let pdf = CGPDFDocument(url as CFURL), pdf.numberOfPages > 0, pdf.page(at: 1) != nil else { throw error }
        } else if formatByID[target]?.family == .image {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary) != nil else { throw error }
            if options.stripMetadata, let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
                let exif = props["{Exif}"] as? [String: Any] ?? [:]
                let tiff = props["{TIFF}"] as? [String: Any] ?? [:]
                if props["{GPS}"] != nil || ["DateTimeOriginal","BodySerialNumber","LensSerialNumber","UserComment"].contains(where: { exif[$0] != nil }) ||
                    ["Make","Model","Artist","DateTime"].contains(where: { tiff[$0] != nil }) {
                    throw OtherformError("Personal metadata remains. Try another image format.")
                }
            }
        } else if let kind = formatByID[target]?.family, kind == .video || kind == .audio {
            let probe = MediaEngine.probe(url, workspace: workspace, cancellation: cancellation)
            guard kind == .video ? probe.videoCodec != nil : probe.audioCodec != nil else { throw error }
            if options.stripMetadata && probe.personalTags { throw OtherformError("Personal metadata remains. Try another media format.") }
        } else if ["xlsx","docx","odt"].contains(target) {
            try run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-tqq",url.path], workspace: workspace, cancellation: cancellation)
        } else if target == "json" {
            _ = try JSONSerialization.jsonObject(with: Data(contentsOf: url), options: .fragmentsAllowed)
        } else if target == "plist" {
            _ = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        } else if target == "rtf" {
            let data = try Data(contentsOf: url)
            guard data.count >= 5, String(data: data.prefix(5), encoding: .ascii) == "{\\rtf" else { throw error }
        } else if ["txt","csv","tsv","md","html","yaml","xml","srt","vtt"].contains(target) {
            _ = try DataEngine.loadUTF8(url)
        }
    }

    // MARK: - Top-level Convert Dispatcher

    static func convert(
        _ rawInput: URL,
        to target: String,
        options: Options = Options(),
        cancellation: Cancellation = Cancellation(),
        progress: @escaping (Double) -> Void = { _ in }
    ) throws -> [URL] {
        try cancellation.check()
        let input = rawInput.standardizedFileURL
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: input.path),
              !(try input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false) else {
            throw OtherformError("Cannot read this file. Reconnect the drive or select a readable file.")
        }
        guard targets(input).contains(where: { $0.id == target }) else {
            throw OtherformError("No available conversion from \(input.pathExtension.uppercased()) to \(target.uppercased()). Check the conversion tools.")
        }
        guard (0...(Int.max / 1_000_000)).contains(options.targetSizeMB),
              (0...(Int.max / 1000)).contains(options.targetSizeKB),
              options.byteLimit == 0 || supportsLimit(family(input), target) else {
            throw OtherformError("Invalid target size in MB.")
        }
        guard (1...100).contains(options.quality),
              (36...600).contains(options.dpi),
              options.maxDimension >= 0,
              options.maxDimension <= 32768 else {
            throw OtherformError("Quality must be 1–100, DPI 36–600 and maximum size 0–32768.")
        }

        let directory = (options.outputDirectory ?? input.deletingLastPathComponent()).standardizedFileURL
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Converting files")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        try prepare(directory, files: [input])
        let stamp = try SourceStamp(input)

        // Stage on the output volume for atomic final moves. Never expose partial conversions.
        let workspace = directory.appendingPathComponent(".otherform-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: workspace) }

        let outExt = MediaEngine.outputExtension(for: target)
        let out = workspace.appendingPathComponent("converted." + outExt)
        let f = family(input)
        var staged: [(URL, String)] = []

        progress(0.02)

        switch f {
        case .pdf:
            staged = try DocumentEngine.convertPDF(input, to: target, options: options, workspace: workspace, cancellation: cancellation, progress: progress)
        case .image:
            try DocumentEngine.convertImage(input, to: target, options: options, workspace: workspace, cancellation: cancellation, output: out)
            staged = [(out, "")]
        case .table:
            staged = try DataEngine.convert(input, to: target, workspace: workspace, cancellation: cancellation, output: out, sheetIndex: options.sheetIndex)
        case .document:
            staged = try DocumentEngine.convertDocument(input, to: target, workspace: workspace, cancellation: cancellation, output: out)
        case .video, .audio, .subtitle:
            staged = try MediaEngine.convert(input, family: f, to: target, options: options, workspace: workspace, cancellation: cancellation, progress: progress)
        case .unknown:
            throw OtherformError("Unsupported file format.")
        }

        try cancellation.check()
        guard !staged.isEmpty else { throw OtherformError("No output was produced.") }
        for (file, _) in staged {
            try verify(file, target: target, options: options, workspace: workspace, cancellation: cancellation)
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (size > 0 || ["txt","md","csv","tsv"].contains(target)) else {
                throw OtherformError("The engine produced an empty output.")
            }
        }

        let stemSource = (options.namingSource ?? input).standardizedFileURL
        try stamp.validate(input)
        var outputs: [URL] = []
        do {
            for (file, suffix) in staged {
                try cancellation.check()
                var moved = false
                for _ in 0..<100 {
                    let dest = uniqueDestination(stemSource, ext: outExt, dir: directory, suffix: suffix)
                    if renamex_np(file.path, dest.path, UInt32(RENAME_EXCL)) == 0 {
                        outputs.append(dest)
                        moved = true
                        break
                    }
                    let code = errno
                    if code != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
                }
                if !moved { throw OtherformError("Could not reserve an output filename.") }
            }
        } catch {
            for url in outputs { try? fm.removeItem(at: url) }
            throw error
        }

        progress(1.0)
        return outputs
    }

    // MARK: - Multi-File Merge to Single PDF

    static func mergeToPDF(
        _ rawInputs: [URL],
        options: Options = Options(),
        cancellation: Cancellation = Cancellation(),
        progress: @escaping (Double) -> Void = { _ in }
    ) throws -> URL {
        try cancellation.check()
        let inputs = rawInputs.map(\.standardizedFileURL)
        guard inputs.count >= 2 else {
            throw OtherformError("Select at least two images or PDFs to merge.")
        }
        let fm = FileManager.default
        let directory = (options.outputDirectory ?? inputs[0].deletingLastPathComponent()).standardizedFileURL
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Converting files")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        try prepare(directory, files: inputs)
        let stamps = try inputs.map(SourceStamp.init)

        let workspace = directory.appendingPathComponent(".otherform-merge-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: workspace) }

        let staged = workspace.appendingPathComponent("merged.pdf")
        try DocumentEngine.mergeToPDF(inputs, options: options, workspace: workspace, cancellation: cancellation, output: staged, progress: progress)
        try cancellation.check()

        for (stamp, input) in zip(stamps, inputs) { try stamp.validate(input) }
        try verify(staged, target: "pdf", options: options, workspace: workspace, cancellation: cancellation)
        try cancellation.check()
        let stemSource = (options.namingSource ?? inputs[0]).standardizedFileURL
        for _ in 0..<100 {
            let dest = uniqueDestination(stemSource, ext: "pdf", dir: directory, suffix: "-merged")
            if renamex_np(staged.path, dest.path, UInt32(RENAME_EXCL)) == 0 {
                progress(1.0)
                return dest
            }
            let code = errno
            if code != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
        throw OtherformError("Could not reserve an output filename.")
    }

    // MARK: - Multi-Image Animated GIF

    static func mergeToGIF(
        _ rawInputs: [URL],
        options: Options = Options(),
        cancellation: Cancellation = Cancellation(),
        progress: @escaping (Double) -> Void = { _ in }
    ) throws -> URL {
        try cancellation.check()
        let inputs = rawInputs.map(\.standardizedFileURL)
        guard inputs.count >= 2 else {
            throw OtherformError("Select at least two images to create an animated GIF.")
        }
        let fm = FileManager.default
        let directory = (options.outputDirectory ?? inputs[0].deletingLastPathComponent()).standardizedFileURL
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Converting files")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        try prepare(directory, files: inputs)
        let stamps = try inputs.map(SourceStamp.init)

        let workspace = directory.appendingPathComponent(".otherform-gif-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: workspace) }

        let staged = workspace.appendingPathComponent("animated.gif")
        try DocumentEngine.mergeToGIF(inputs, options: options, workspace: workspace, cancellation: cancellation, output: staged, progress: progress)
        try cancellation.check()

        for (stamp, input) in zip(stamps, inputs) { try stamp.validate(input) }
        try verify(staged, target: "gif", options: options, workspace: workspace, cancellation: cancellation)
        guard let src = CGImageSourceCreateWithURL(staged as CFURL, nil), CGImageSourceGetCount(src) >= 2 else {
            throw OtherformError("Could not verify the animated GIF frames.")
        }
        try cancellation.check()
        let stemSource = (options.namingSource ?? inputs[0]).standardizedFileURL
        for _ in 0..<100 {
            let dest = uniqueDestination(stemSource, ext: "gif", dir: directory, suffix: "-animated")
            if renamex_np(staged.path, dest.path, UInt32(RENAME_EXCL)) == 0 {
                progress(1.0)
                return dest
            }
            let code = errno
            if code != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
        throw OtherformError("Could not reserve an output filename.")
    }

    // MARK: - Multi-File Merge to Multi-Page TIFF

    static func mergeToTIFF(
        _ rawInputs: [URL],
        options: Options = Options(),
        cancellation: Cancellation = Cancellation(),
        progress: @escaping (Double) -> Void = { _ in }
    ) throws -> URL {
        try cancellation.check()
        let inputs = rawInputs.map(\.standardizedFileURL)
        guard inputs.count >= 2 else {
            throw OtherformError("Select at least two images or PDFs to merge into a TIFF.")
        }
        let fm = FileManager.default
        let directory = (options.outputDirectory ?? inputs[0].deletingLastPathComponent()).standardizedFileURL
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Converting files")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        try prepare(directory, files: inputs)
        let stamps = try inputs.map(SourceStamp.init)

        let workspace = directory.appendingPathComponent(".otherform-tiff-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: workspace) }

        let staged = workspace.appendingPathComponent("merged.tiff")
        let expectedFrames = try DocumentEngine.mergeToTIFF(inputs, options: options, workspace: workspace, cancellation: cancellation, output: staged, progress: progress)
        try cancellation.check()

        for (stamp, input) in zip(stamps, inputs) { try stamp.validate(input) }
        try verify(staged, target: "tiff", options: options, workspace: workspace, cancellation: cancellation)
        guard let src = CGImageSourceCreateWithURL(staged as CFURL, nil), CGImageSourceGetCount(src) == expectedFrames else {
            throw OtherformError("Could not verify all multi-page TIFF frames.")
        }
        try cancellation.check()
        let stemSource = (options.namingSource ?? inputs[0]).standardizedFileURL
        for _ in 0..<100 {
            let dest = uniqueDestination(stemSource, ext: "tiff", dir: directory, suffix: "-merged")
            if renamex_np(staged.path, dest.path, UInt32(RENAME_EXCL)) == 0 {
                progress(1.0)
                return dest
            }
            let code = errno
            if code != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
        throw OtherformError("Could not reserve an output filename.")
    }
}
