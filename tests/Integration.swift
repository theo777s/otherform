import Foundation
import CryptoKit
import AppKit
import ImageIO
import PDFKit

@main enum Tests {
    static var passed = 0
    static func assert(_ condition: Bool, _ label: String) throws {
        if !condition { throw OtherformError("TEST FAILED: " + label) }
        passed += 1
        print("PASS " + label)
    }
    static func rejects(_ label: String, _ action: () throws -> Void) throws {
        do { try action() } catch { try assert(true, label); return }
        throw OtherformError("TEST FAILED (expected rejection): " + label)
    }

    static func main() throws {
        setbuf(stdout, nil)
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let root = cwd.appendingPathComponent("build/test-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let outputs = root.appendingPathComponent("outputs")
        try fm.createDirectory(at: outputs, withIntermediateDirectories: true)
        var options = Options()
        options.outputDirectory = outputs

        // 1. Images
        let ctx = CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.systemTeal.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 48, height: 64))
        let image = ctx.makeImage()!
        let input = root.appendingPathComponent("Photo ' $ (demo) ü.png")
        try DocumentEngine.saveImageIO(image, to: input, target: "png", options: options)
        let original = try Data(contentsOf: input)
        let signer = Curve25519.Signing.PrivateKey()
        let signature = try signer.signature(for: Data(SHA256.hash(data: original)))
        try Updater.verify(input, signature: signature, key: signer.publicKey)
        try assert(true, "valid update signature")
        try rejects("untrusted update signer") {
            try Updater.verify(input, signature: signature, key: Curve25519.Signing.PrivateKey().publicKey)
        }
        let altered = root.appendingPathComponent("altered")
        try (original + Data([1])).write(to: altered)
        try rejects("altered update") { try Updater.verify(altered, signature: signature, key: signer.publicKey) }
        var invalidSize = options
        invalidSize.targetSizeMB = Int.max
        try rejects("target size overflow") {
            _ = try Engine.convert(input, to: "jpg", options: invalidSize)
        }
        if let tools = ProcessInfo.processInfo.environment["OTHERFORM_TOOLS"] {
            for name in ["ffmpeg", "ffprobe", "cwebp", "dwebp"] {
                let expected = URL(fileURLWithPath: tools).appendingPathComponent(name)
                try assert(Engine.tool(name)?.path == expected.path, "bundled " + name)
            }
        }

        for format in Engine.targets(input).filter({ $0.family == .image }) {
            let result = try Engine.convert(input, to: format.id, options: options)[0]
            try assert((try result.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0, "image → \(format.id)")
            if format.id != "webp" {
                let source = CGImageSourceCreateWithURL(result as CFURL, nil)!
                try assert(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil, "decode \(format.id)")
            }
        }
        let result = try Engine.convert(input, to: "jpg", options: options)[0]
        try assert(result.lastPathComponent.contains("(1)"), "collision creates numbered output")
        try assert(try Data(contentsOf: input) == original, "original preserved")

        let webp = outputs.appendingPathComponent(input.deletingPathExtension().lastPathComponent + ".webp")
        _ = try Engine.convert(webp, to: "png", options: options)
        try assert(true, "WebP → PNG")

        options.maxDimension = 32
        let resized = try Engine.convert(input, to: "png", options: options)[0]
        let resizedImage = try DocumentEngine.decodeImageIO(resized, options: Options())
        try assert(resizedImage.width == 32 && resizedImage.height <= 32, "resize respects maximum dimensions")
        options.maxDimension = 0

        // 2. SVG → PNG (native macOS vector rendering)
        let svgFile = cwd.appendingPathComponent("Assets/Logo/of-icon.svg")
        if fm.fileExists(atPath: svgFile.path) {
            options.maxDimension = 256
            let svgPNG = try Engine.convert(svgFile, to: "png", options: options)[0]
            let decodedSVG = try DocumentEngine.decodeImageIO(svgPNG, options: Options())
            try assert(max(decodedSVG.width, decodedSVG.height) == 256, "SVG → PNG native rasterization")
            options.maxDimension = 0
        }

        // 3. PDF
        let pdfOut = try Engine.convert(input, to: "pdf", options: options)[0]
        try assert(PDFDocument(url: pdfOut)?.pageCount == 1, "image → valid PDF")

        let pdf = PDFDocument()
        pdf.insert(PDFPage(image: NSImage(cgImage: image, size: NSSize(width: 96, height: 64)))!, at: 0)
        pdf.insert(PDFPage(image: NSImage(cgImage: image, size: NSSize(width: 96, height: 64)))!, at: 1)
        let pdfInput = root.appendingPathComponent("pages.pdf")
        pdf.write(to: pdfInput)
        let pages = try Engine.convert(pdfInput, to: "png", options: options)
        try assert(pages.count == 2, "PDF renders every page")

        options.firstPage = 2; options.lastPage = 2
        try assert(try Engine.convert(pdfInput, to: "jpg", options: options).count == 1, "PDF page selection")
        options.lastPage = 3
        try rejects("invalid PDF page range") { _ = try Engine.convert(pdfInput, to: "png", options: options) }
        options.firstPage = 1; options.lastPage = 0

        // 4. Data & Native Excel (XLSX) + YAML + XML + Plist + HTML
        let csv = root.appendingPathComponent("table.csv")
        let rows = [["name", "note"], ["Zoë", "a,b"], ["line", "first\nsecond"], ["quote", "say \"hello\""]]
        try "name,note\r\nZoë,\"a,b\"\r\nline,\"first\nsecond\"\r\nquote,\"say \"\"hello\"\"\"\r\n".write(to: csv, atomically: false, encoding: .utf8)

        let json = try Engine.convert(csv, to: "json", options: options)[0]
        try assert(try JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [[String]] == rows, "CSV → JSON preserves Unicode, commas, newlines, quotes")

        let tsv = try Engine.convert(json, to: "tsv", options: options)[0]
        try assert(try DataEngine.parseDelimited(String(contentsOf: tsv, encoding: .utf8), separator: 0x09) == rows, "JSON → TSV preserves cells")

        let xlsx = try Engine.convert(csv, to: "xlsx", options: options)[0]
        let csvFromXLSX = try Engine.convert(xlsx, to: "csv", options: options)[0]
        try assert(try DataEngine.parseDelimited(String(contentsOf: csvFromXLSX, encoding: .utf8), separator: 0x2C) == rows, "CSV → XLSX → CSV native Excel round-trip")

        let book = root.appendingPathComponent("book")
        try fm.createDirectory(at: book, withIntermediateDirectories: true)
        let multi = root.appendingPathComponent("multiple.xlsx")
        try Engine.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-q",xlsx.path,"-d",book.path], workspace: root, cancellation: Cancellation())
        func insert(_ path: String, before: String, xml: String) throws {
            let file = book.appendingPathComponent(path)
            let text = try String(contentsOf: file, encoding: .utf8)
            try text.replacingOccurrences(of: before, with: xml + before).write(to: file, atomically: false, encoding: .utf8)
        }
        try insert("xl/workbook.xml", before: "</sheets>", xml: #"<sheet name="Sales" sheetId="7" r:id="rId7"/>"#)
        try insert("xl/_rels/workbook.xml.rels", before: "</Relationships>", xml: #"<Relationship Id="rId7" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="/xl/worksheets/sheet7.xml"/>"#)
        try "<worksheet><sheetData><row><c r=\"A1\"><v>789</v></c></row></sheetData></worksheet>".write(to: book.appendingPathComponent("xl/worksheets/sheet7.xml"), atomically: false, encoding: .utf8)
        try Engine.run(URL(fileURLWithPath: "/usr/bin/zip"), ["-qr",multi.path,"."], workspace: root, workingDirectory: book, cancellation: Cancellation())
        try assert(DataEngine.sheetNames(multi) == ["Sheet1", "Sales"], "worksheet selector names")
        let allSheets = try Engine.convert(multi, to: "csv", options: options)
        try assert(allSheets.count == 2 && allSheets[1].lastPathComponent.contains("Sales"), "export worksheets in workbook order")
        var single = options
        single.sheetIndex = 2
        let oneSheet = try Engine.convert(multi, to: "csv", options: single)
        try assert(try oneSheet.count == 1 && String(contentsOf: oneSheet[0], encoding: .utf8).contains("789"), "select worksheet by position")
        single.sheetIndex = 3
        try rejects("missing worksheet") { _ = try Engine.convert(multi, to: "csv", options: single) }

        let yaml = try Engine.convert(csv, to: "yaml", options: options)[0]
        let xml = try Engine.convert(yaml, to: "xml", options: options)[0]
        let plist = try Engine.convert(xml, to: "plist", options: options)[0]
        let htmlTable = try Engine.convert(plist, to: "html", options: options)[0]
        try assert(try String(contentsOf: htmlTable, encoding: .utf8).contains("Zoë"), "CSV → YAML → XML → Plist → HTML table chain")

        try rejects("malformed CSV quotes") { _ = try DataEngine.parseDelimited("\"unclosed", separator: 0x2C) }

        // 5. Documents & Markdown
        let doc = root.appendingPathComponent("document.txt")
        try "Hello Otherform — local conversion.".write(to: doc, atomically: false, encoding: .utf8)
        for target in ["rtf", "docx", "odt", "html"] {
            let converted = try Engine.convert(doc, to: target, options: options)[0]
            let plain = try Engine.convert(converted, to: "txt", options: options)[0]
            try assert(try String(contentsOf: plain, encoding: .utf8).contains("Hello Otherform"), "text → \(target) → text")
        }
        let docPDF = try Engine.convert(doc, to: "pdf", options: options)[0]
        try assert(PDFDocument(url: docPDF)?.string?.contains("Hello Otherform") == true, "document → PDF preserves text")
        let extracted = try Engine.convert(docPDF, to: "txt", options: options)[0]
        try assert(try String(contentsOf: extracted, encoding: .utf8).contains("Hello Otherform"), "PDF text extraction")

        let md = root.appendingPathComponent("notes.md")
        try "# Otherform\n\nFast **local** conversion.\n\n- Item 1\n- Item 2\n".write(to: md, atomically: false, encoding: .utf8)
        let mdHTML = try Engine.convert(md, to: "html", options: options)[0]
        try assert(try String(contentsOf: mdHTML, encoding: .utf8).contains("<strong>local</strong>"), "Markdown → HTML")
        let mdPDF = try Engine.convert(md, to: "pdf", options: options)[0]
        try assert(PDFDocument(url: mdPDF)?.string?.contains("Fast local conversion") == true, "Markdown → PDF")

        var compact = options
        compact.targetSizeKB = 8
        compact.stripMetadata = true
        compact.losslessWebP = true
        try assert(DocumentEngine.estimatedBytes(input, target: "webp", options: compact) != nil, "estimate lossless WebP")
        let lossless = try Engine.convert(input, to: "webp", options: compact)[0]
        try assert(try Data(contentsOf: lossless).count <= 8000, "WebP within KB limit")
        compact.losslessWebP = false
        let photo = try Engine.convert(input, to: "jpg", options: compact)[0]
        try assert(try Data(contentsOf: photo).count <= 8000, "JPEG within KB limit")
        let rgba = root.appendingPathComponent("alpha.png")
        let noise = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let pixels = noise.data!.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(128 * 128) {
            pixels[i*4] = UInt8((i * 37 + i / 5) % 128)
            pixels[i*4+1] = UInt8((i * 23 + i / 17) % 128)
            pixels[i*4+2] = UInt8((i * 11 + i / 47) % 128)
            pixels[i*4+3] = 128
        }
        try DocumentEngine.saveImageIO(noise.makeImage()!, to: rgba, target: "png", options: options)
        compact.targetSizeKB = 1
        compact.allowResize = false
        try rejects("PNG refuses unapproved resizing") { _ = try Engine.convert(rgba, to: "png", options: compact) }
        compact.allowResize = true
        let smallPNG = try Engine.convert(rgba, to: "png", options: compact)[0]
        let restored = try DocumentEngine.decodeImageIO(smallPNG, options: options)
        try assert(try Data(contentsOf: smallPNG).count <= 1000 && restored.width < 128, "PNG size limit")
        try assert([CGImageAlphaInfo.premultipliedFirst, .premultipliedLast, .first, .last].contains(restored.alphaInfo), "PNG keeps alpha")

        let empty = root.appendingPathComponent("empty.txt")
        try Data().write(to: empty)
        let emptyOut = try Engine.convert(empty, to: "txt", options: options)[0]
        try assert(try Data(contentsOf: emptyOut).isEmpty, "legitimate empty text document preserved")

        let bad = root.appendingPathComponent("damaged.png")
        try Data("bad image".utf8).write(to: bad)
        try rejects("damaged image rejected") { _ = try Engine.convert(bad, to: "jpg", options: options) }

        let tiff = root.appendingPathComponent("multipage.tiff")
        let dest = CGImageDestinationCreateWithURL(tiff as CFURL, "public.tiff" as CFString, 2, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        try rejects("multipage image requires explicit first-frame option") { _ = try Engine.convert(tiff, to: "png", options: options) }
        options.firstFrame = true
        _ = try Engine.convert(tiff, to: "png", options: options)
        try assert(true, "explicit first-frame conversion")
        options.firstFrame = false

        // 6. Video, Audio, Waveform, Spectrogram, Poster Frame, Subtitles
        let ffmpeg = Engine.tool("ffmpeg")!
        let video = root.appendingPathComponent("clip.mov")
        try Engine.run(
            ffmpeg,
            ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-f", "lavfi", "-i", "testsrc=size=128x96:rate=15", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000", "-t", "1", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", video.path],
            workspace: root,
            cancellation: Cancellation()
        )

        let tracks = root.appendingPathComponent("tracks.mkv")
        let trackCaption = root.appendingPathComponent("caption.srt")
        try "1\n00:00:00,000 --> 00:00:00,800\nHello\n".write(to: trackCaption, atomically: false, encoding: .utf8)
        try Engine.run(ffmpeg, ["-v","error","-i",video.path,"-i",trackCaption.path,"-map","0:v","-map","0:a","-map","0:a","-map","1:s","-metadata","artist=Test","-metadata:s:a:1","language=fra","-c","copy",tracks.path], workspace: root, cancellation: Cancellation())
        var constrained = options
        constrained.stripMetadata = true
        constrained.targetSizeKB = 200
        let encoded = try Engine.convert(tracks, to: "mp4", options: constrained)[0]
        let report = MediaEngine.probe(encoded, workspace: root, cancellation: Cancellation())
        try assert(report.audioCount == 2 && report.subtitles == ["mov_text"], "multiple audio streams and subtitles preserved")
        try assert(report.languages["a:1"] == "fra", "audio language retained")
        try assert(!report.personalTags, "artist removed")
        try assert(try Data(contentsOf: encoded).count <= 200_000, "verified size cap")
        constrained.targetSizeKB = 1
        let prior = try fm.contentsOfDirectory(atPath: outputs.path).sorted()
        try rejects("impossible cap") { _ = try Engine.convert(video, to: "mp4", options: constrained) }
        try assert(try fm.contentsOfDirectory(atPath: outputs.path).sorted() == prior, "no oversized or partial export")
        try rejects("unsupported subtitle container") { _ = try Engine.convert(tracks, to: "avi", options: options) }

        for target in ["mp4", "hevc", "mkv", "webm", "gif", "mp3", "flac", "wav", "ogg", "png", "jpg"] {
            let media = try Engine.convert(video, to: target, options: options)[0]
            try assert((try media.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0, "video → \(target) non-empty")
            if !["png", "jpg", "webp"].contains(target) {
                try Engine.run(ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-i", media.path, "-f", "null", "-"], workspace: root, cancellation: Cancellation())
                try assert(true, "video → \(target) decodable")
            }
        }

        // FLAC → MP3 & Audio → Waveform PNG + Spectrogram JPG
        let flacFile = outputs.appendingPathComponent("clip.flac")
        let mp3FromFlac = try Engine.convert(flacFile, to: "mp3", options: options)[0]
        try assert((try mp3FromFlac.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0, "FLAC → MP3")

        let wavePNG = try Engine.convert(flacFile, to: "png", options: options)[0]
        let waveImg = try DocumentEngine.decodeImageIO(wavePNG, options: Options())
        try assert(waveImg.width == 1920 && waveImg.height == 640, "Audio → Waveform PNG (1920×640)")

        options.spectrogram = true
        options.maxDimension = 960
        let specJPG = try Engine.convert(flacFile, to: "jpg", options: options)[0]
        let specImg = try DocumentEngine.decodeImageIO(specJPG, options: Options())
        try assert(specImg.width == 960, "Audio → Spectrogram JPG")
        options.spectrogram = false
        options.maxDimension = 0

        let audioVideo = try Engine.convert(flacFile, to: "mp4", options: options)[0]
        try Engine.run(ffmpeg, ["-hide_banner", "-loglevel", "error", "-nostdin", "-i", audioVideo.path, "-f", "null", "-"], workspace: root, cancellation: Cancellation())
        try assert(true, "Audio → Black Square MP4 Video")

        let subtitle = root.appendingPathComponent("captions.srt")
        try "1\n00:00:00,000 --> 00:00:01,000\nHello Otherform\n".write(to: subtitle, atomically: false, encoding: .utf8)
        let vtt = try Engine.convert(subtitle, to: "vtt", options: options)[0]
        try assert(try String(contentsOf: vtt, encoding: .utf8).contains("WEBVTT"), "SRT → WebVTT")
        let subTXT = try Engine.convert(subtitle, to: "txt", options: options)[0]
        try assert(try String(contentsOf: subTXT, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "Hello Otherform", "SRT → TXT transcript")

        let corrupt = root.appendingPathComponent("damaged.mp4")
        try Data("broken video".utf8).write(to: corrupt)
        try rejects("damaged media rejected") { _ = try Engine.convert(corrupt, to: "mp3", options: options) }

        // 7. Cancellation & Atomic Concurrency
        let runningToken = Cancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { runningToken.cancel() }
        let cancelStart = Date()
        try rejects("active subprocess cancellation") {
            try Engine.run(
                ffmpeg,
                ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-f", "lavfi", "-i", "testsrc=size=1920x1080:rate=60", "-t", "120", "-c:v", "libx264", root.appendingPathComponent("cancelled.mp4").path],
                workspace: root,
                cancellation: runningToken
            )
        }
        try assert(Date().timeIntervalSince(cancelStart) < 5, "cancellation stops process promptly")

        let group = DispatchGroup()
        let resultLock = NSLock()
        var concurrentOutputs: [URL] = []
        var concurrentFailures: [String] = []
        let concurrentOptions = options
        for _ in 0..<8 {
            group.enter()
            DispatchQueue.global().async {
                defer { group.leave() }
                do {
                    let outs = try Engine.convert(input, to: "png", options: concurrentOptions)
                    resultLock.lock(); concurrentOutputs += outs; resultLock.unlock()
                } catch {
                    resultLock.lock(); concurrentFailures.append(error.localizedDescription); resultLock.unlock()
                }
            }
        }
        group.wait()
        try assert(concurrentFailures.isEmpty && concurrentOutputs.count == 8 && Set(concurrentOutputs).count == 8, "simultaneous conversions atomically reserve distinct filenames")
        for file in concurrentOutputs {
            try assert(try DocumentEngine.decodeImageIO(file, options: Options()).width == 96, "concurrent output intact")
        }

        let token = Cancellation()
        token.cancel()
        try rejects("cancelled batch never starts") { _ = try Engine.convert(input, to: "png", options: options, cancellation: token) }
        try assert(!(try fm.contentsOfDirectory(atPath: outputs.path)).contains(where: { $0.hasPrefix(".otherform-") }), "temporary conversion files cleaned up")

        print("\(passed) checks passed.")
    }
}
