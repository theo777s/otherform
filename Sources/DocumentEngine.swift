import Foundation
import AppKit
import ImageIO
import PDFKit
import CoreText
import Vision

enum DocumentEngine {
    static func estimatedBytes(_ url: URL, target: String, options: Options) -> Int64? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let longest = max(width, height)
        let desired = options.maxDimension > 0 ? min(options.maxDimension, longest) : longest
        var sample = options
        sample.maxDimension = min(desired, 720)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: dir) }
            let image = try decodeImageIO(url, options: sample)
            let out = dir.appendingPathComponent("sample." + target)
            try saveImage(image, to: out, target: target, options: sample, workspace: dir)
            let ratio = Double(desired) / Double(max(image.width, image.height))
            let value = Double(try out.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) * ratio * ratio
            return Int64(exactly: value.rounded())
        } catch { return nil }
    }

    // MARK: - Image decoding & SVG rasterization

    static func decodeImage(_ input: URL, options: Options, workspace: URL, cancellation: Cancellation) throws -> CGImage {
        let ext = input.pathExtension.lowercased()
        if ext == "svg" {
            return try rasterizeSVG(input, options: options)
        }
        if ext == "webp", CGImageSourceCreateWithURL(input as CFURL, nil) == nil, let dwebp = Engine.tool("dwebp") {
            let intermediate = workspace.appendingPathComponent("decoded.png")
            try Engine.run(dwebp, [input.path, "-o", intermediate.path], workspace: workspace, cancellation: cancellation)
            return try decodeImageIO(intermediate, options: options)
        }
        return try decodeImageIO(input, options: options)
    }

    static func decodeImageIO(_ input: URL, options: Options) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil) else {
            throw OtherformError("macOS cannot decode this image. The file may be damaged or use an unsupported codec.")
        }
        let frames = CGImageSourceGetCount(source)
        if frames > 1 && !options.firstFrame {
            throw OtherformError("This image has \(frames) frames/pages. Enable 'First frame only' to convert only its first frame.")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 4096
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 4096
        let maxSize = options.maxDimension > 0 ? options.maxDimension : max(width, height)
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw OtherformError("Could not decode the image pixels.")
        }
        return image
    }

    static func rasterizeSVG(_ input: URL, options: Options) throws -> CGImage {
        guard let nsImage = NSImage(contentsOf: input) else {
            throw OtherformError("Could not decode this SVG file.")
        }
        let natural = nsImage.size
        let baseW = natural.width > 0 ? natural.width : 512
        let baseH = natural.height > 0 ? natural.height : 512
        let targetMax: Double = options.maxDimension > 0 ? Double(options.maxDimension) : max(1024, max(baseW, baseH) * 2)
        let scale = targetMax / max(baseW, baseH)
        let width = max(1, min(16384, Int(ceil(baseW * scale))))
        let height = max(1, min(16384, Int(ceil(baseH * scale))))

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw OtherformError("Could not allocate canvas for SVG rasterization.")
        }

        let graphicsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        ctx.interpolationQuality = .high
        nsImage.draw(
            in: NSRect(x: 0, y: 0, width: width, height: height),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        guard let rendered = ctx.makeImage() else {
            throw OtherformError("SVG rasterization failed.")
        }
        return rendered
    }

    // MARK: - Image encoding

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    static func saveImage(_ image: CGImage, to url: URL, target: String, options: Options, workspace: URL? = nil, cancellation: Cancellation = Cancellation()) throws {
        if target == "icns", let iconutil = Engine.tool("iconutil"), let workspace {
            try saveICNS(image, to: url, iconutil: iconutil, workspace: workspace, cancellation: cancellation)
            return
        }
        if target == "webp", let cwebp = Engine.tool("cwebp"), let workspace {
            let intermediate = workspace.appendingPathComponent("webp-src-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: intermediate) }
            try saveImageIO(image, to: intermediate, target: "png", options: options)
            try Engine.run(cwebp, (options.losslessWebP ? ["-lossless"] : []) + ["-quiet", "-q", String(options.quality), intermediate.path, "-o", url.path], workspace: workspace, cancellation: cancellation)
            return
        }
        if target == "avif", !Engine.writableImages.contains("avif"), let ffmpeg = Engine.tool("ffmpeg"), let workspace {
            let intermediate = workspace.appendingPathComponent("avif-src-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: intermediate) }
            let flattened = try flattenWhiteIfNeeded(image, forceOpaque: true)
            try saveImageIO(flattened, to: intermediate, target: "png", options: options)
            try Engine.run(
                ffmpeg,
                ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", intermediate.path, "-frames:v", "1", "-c:v", "libsvtav1", "-crf", String(max(12, 63 - options.quality / 2)), "-preset", "8", "-pix_fmt", "yuv420p", url.path],
                workspace: workspace,
                cancellation: cancellation
            )
            return
        }
        try saveImageIO(image, to: url, target: target, options: options)
    }

    private static func flattenWhiteIfNeeded(_ image: CGImage, forceOpaque: Bool) throws -> CGImage {
        if !forceOpaque && !hasAlpha(image) { return image }
        if forceOpaque && !hasAlpha(image) { return image }
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw OtherformError("Could not allocate opaque image buffer.")
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    static func saveImageIO(_ image: CGImage, to url: URL, target: String, options: Options) throws {
        guard let type = Engine.imageTypes[target],
              let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else {
            throw OtherformError("This macOS version cannot write \(target.uppercased()).")
        }
        var final = image
        if target == "ico" {
            let size = [16, 32, 64, 128, 256].first(where: { $0 >= max(image.width, image.height) }) ?? 256
            guard let ctx = CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw OtherformError("Cannot allocate icon canvas.")
            }
            let ratio = min(Double(size) / Double(image.width), Double(size) / Double(image.height))
            let w = Double(image.width) * ratio
            let h = Double(image.height) * ratio
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: (Double(size) - w) / 2, y: (Double(size) - h) / 2, width: w, height: h))
            final = ctx.makeImage() ?? image
        } else if ["jpg", "bmp", "jp2"].contains(target), hasAlpha(image) {
            final = try flattenWhiteIfNeeded(image, forceOpaque: true)
        }
        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: Double(options.quality) / 100.0
        ]
        if options.stripMetadata {
            props[kCGImageMetadataShouldExcludeGPS] = true
            props[kCGImageMetadataShouldExcludeXMP] = true
        }
        CGImageDestinationAddImage(dest, final, props as CFDictionary)
        if !CGImageDestinationFinalize(dest) {
            throw OtherformError("The image encoder could not finish writing the output.")
        }
    }

    private static func saveICNS(_ image: CGImage, to url: URL, iconutil: URL, workspace: URL, cancellation: Cancellation) throws {
        let longest = max(image.width, image.height)
        guard longest >= 16 else {
            throw OtherformError("Image is too small to create a macOS icon.")
        }
        let maxEdge = min(1024, max(256, longest * 2))
        let specs: [(name: String, px: Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024)
        ]
        let iconset = workspace.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: iconset) }

        var written = 0
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        for spec in specs where spec.px <= maxEdge {
            try cancellation.check()
            guard let ctx = CGContext(
                data: nil,
                width: spec.px,
                height: spec.px,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: srgb,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw OtherformError("Cannot allocate icon canvas.")
            }
            let ratio = min(Double(spec.px) / Double(image.width), Double(spec.px) / Double(image.height))
            let w = Double(image.width) * ratio
            let h = Double(image.height) * ratio
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: (Double(spec.px) - w) / 2, y: (Double(spec.px) - h) / 2, width: w, height: h))
            guard let rendered = ctx.makeImage() else { continue }
            let destURL = iconset.appendingPathComponent(spec.name)
            guard let dest = CGImageDestinationCreateWithURL(destURL as CFURL, "public.png" as CFString, 1, nil) else {
                throw OtherformError("Could not create PNG for iconset.")
            }
            CGImageDestinationAddImage(dest, rendered, nil)
            guard CGImageDestinationFinalize(dest) else {
                throw OtherformError("Could not write PNG for iconset.")
            }
            written += 1
        }
        guard written > 0 else {
            throw OtherformError("Could not generate any icon sizes.")
        }
        try Engine.run(iconutil, ["-c", "icns", iconset.path, "-o", url.path], workspace: workspace, cancellation: cancellation)
    }

    static func convertImage(_ input: URL, to target: String, options: Options, workspace: URL, cancellation: Cancellation, output: URL) throws {
        let decoded = try decodeImage(input, options: options, workspace: workspace, cancellation: cancellation)
        if target == "txt" {
            let text = try recognizeText(in: decoded, cancellation: cancellation)
            guard !text.isEmpty else {
                throw OtherformError("No readable text was detected in this image.")
            }
            try text.write(to: output, atomically: false, encoding: .utf8)
            return
        }
        if target == "pdf" {
            var mediaBox = CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height)
            guard let consumer = CGDataConsumer(url: output as CFURL),
                  let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
                throw OtherformError("Cannot create PDF.")
            }
            context.beginPDFPage(nil)
            context.draw(decoded, in: mediaBox)
            context.endPDFPage()
            context.closePDF()
            return
        }
        try saveImage(decoded, to: output, target: target, options: options, workspace: workspace, cancellation: cancellation)

        let limit = options.byteLimit
        guard limit > 0 else { return }
        func fits(_ file: URL) throws -> Bool {
            guard let bytes = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int else { return false }
            // Each retry replaces the file. URL resource values may still describe an earlier attempt.
            return bytes <= limit
        }
        if try fits(output) { return }
        let trial = workspace.appendingPathComponent("trial." + target)
        let original = max(decoded.width, decoded.height)
        if target == "png" {
            guard options.allowResize else {
                throw OtherformError("PNG exceeds the limit. Allow smaller dimensions or increase the limit.")
            }
            // Find the largest size that fits without flattening the alpha channel.
            var low = 1, high = original - 1
            while low <= high {
                try cancellation.check()
                let edge = low + (high - low) / 2
                var attempt = options
                attempt.maxDimension = edge
                let smaller = try decodeImage(input, options: attempt, workspace: workspace, cancellation: cancellation)
                try? FileManager.default.removeItem(at: trial)
                try saveImageIO(smaller, to: trial, target: target, options: attempt)
                if try fits(trial) {
                    try FileManager.default.removeItem(at: output)
                    try FileManager.default.moveItem(at: trial, to: output)
                    low = edge + 1
                } else { high = edge - 1 }
            }
            return
        }
        for scale in options.allowResize ? [1.0, 0.8, 0.6, 0.4, 0.25, 0.125] : [1.0] {
            try cancellation.check()
            var attempt = options
            attempt.maxDimension = max(1, Int(Double(original) * scale))
            let image = scale == 1 ? decoded : try decodeImage(input, options: attempt, workspace: workspace, cancellation: cancellation)
            var low = options.losslessWebP ? options.quality : min(18, options.quality)
            var high = options.quality
            var found = false
            while low <= high {
                try cancellation.check()
                let q = found ? (low + high) / 2 : low
                attempt.quality = q
                try? FileManager.default.removeItem(at: trial)
                try saveImage(image, to: trial, target: target, options: attempt, workspace: workspace, cancellation: cancellation)
                if try fits(trial) {
                    try FileManager.default.removeItem(at: output)
                    try FileManager.default.moveItem(at: trial, to: output)
                    found = true
                    low = q + 1
                } else { high = q - 1 }
            }
            if found { return }
        }
    }

    static func mergeToPDF(
        _ inputs: [URL],
        options: Options,
        workspace: URL,
        cancellation: Cancellation,
        output: URL,
        progress: @escaping (Double) -> Void
    ) throws {
        var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: output as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
            throw OtherformError("Cannot create merged PDF.")
        }
        let total = max(1, inputs.count)
        for (index, url) in inputs.enumerated() {
            try cancellation.check()
            let fam = Engine.family(url)
            if fam == .pdf {
                guard let cgDoc = CGPDFDocument(url as CFURL), cgDoc.isUnlocked, cgDoc.numberOfPages > 0 else {
                    throw OtherformError("Cannot open PDF \(url.lastPathComponent).")
                }
                for p in 1...cgDoc.numberOfPages {
                    try cancellation.check()
                    autoreleasepool {
                        guard let page = cgDoc.page(at: p) else { return }
                        var box = page.getBoxRect(.mediaBox)
                        let info = [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary
                        context.beginPDFPage(info)
                        context.drawPDFPage(page)
                        context.endPDFPage()
                    }
                }
            } else if fam == .image {
                try autoreleasepool {
                    let img = try decodeImage(url, options: options, workspace: workspace, cancellation: cancellation)
                    var box = CGRect(x: 0, y: 0, width: img.width, height: img.height)
                    let info = [kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary
                    context.beginPDFPage(info)
                    context.draw(img, in: box)
                    context.endPDFPage()
                }
            } else {
                throw OtherformError("Only images and PDFs can be merged into a single PDF.")
            }
            progress(Double(index + 1) / Double(total) * 0.95)
        }
        context.closePDF()
    }

    static func mergeToGIF(
        _ inputs: [URL],
        options: Options,
        workspace: URL,
        cancellation: Cancellation,
        output: URL,
        progress: @escaping (Double) -> Void
    ) throws {
        let total = inputs.count
        guard total >= 2 else { throw OtherformError("Select at least two images to create an animated GIF.") }
        var frameOptions = options
        if frameOptions.maxDimension <= 0 { frameOptions.maxDimension = 1280 }

        guard let dest = CGImageDestinationCreateWithURL(output as CFURL, "com.compuserve.gif" as CFString, total, nil) else {
            throw OtherformError("Could not create animated GIF.")
        }
        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: 0.5,
                kCGImagePropertyGIFUnclampedDelayTime: 0.5
            ]
        ]

        var canvasW = 0
        var canvasH = 0
        for (index, url) in inputs.enumerated() {
            try cancellation.check()
            guard Engine.family(url) == .image else {
                throw OtherformError("Only images can be combined into an animated GIF.")
            }
            try autoreleasepool {
                let decoded = try decodeImage(url, options: frameOptions, workspace: workspace, cancellation: cancellation)
                if canvasW == 0 || canvasH == 0 {
                    canvasW = decoded.width
                    canvasH = decoded.height
                }
                let frame: CGImage
                if decoded.width == canvasW && decoded.height == canvasH {
                    frame = decoded
                } else {
                    guard let ctx = CGContext(
                        data: nil,
                        width: canvasW,
                        height: canvasH,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ) else {
                        throw OtherformError("Could not allocate GIF frame canvas.")
                    }
                    let ratio = min(Double(canvasW) / Double(decoded.width), Double(canvasH) / Double(decoded.height))
                    let w = Double(decoded.width) * ratio
                    let h = Double(decoded.height) * ratio
                    ctx.interpolationQuality = .high
                    ctx.draw(decoded, in: CGRect(x: (Double(canvasW) - w) / 2, y: (Double(canvasH) - h) / 2, width: w, height: h))
                    frame = ctx.makeImage() ?? decoded
                }
                CGImageDestinationAddImage(dest, frame, frameProps as CFDictionary)
            }
            progress(Double(index + 1) / Double(total) * 0.95)
        }
        guard CGImageDestinationFinalize(dest) else {
            throw OtherformError("The GIF encoder could not finish writing the output.")
        }
    }

    static func mergeToTIFF(
        _ inputs: [URL],
        options: Options,
        workspace: URL,
        cancellation: Cancellation,
        output: URL,
        progress: @escaping (Double) -> Void
    ) throws -> Int {
        var totalFrames = 0
        for url in inputs {
            let fam = Engine.family(url)
            if fam == .pdf {
                guard let cgDoc = CGPDFDocument(url as CFURL), cgDoc.isUnlocked, cgDoc.numberOfPages > 0 else {
                    throw OtherformError("Cannot open PDF \(url.lastPathComponent).")
                }
                totalFrames += cgDoc.numberOfPages
            } else if fam == .image {
                totalFrames += 1
            } else {
                throw OtherformError("Only images and PDFs can be merged into a multi-page TIFF.")
            }
        }
        guard totalFrames >= 2,
              let dest = CGImageDestinationCreateWithURL(output as CFURL, "public.tiff" as CFString, totalFrames, nil) else {
            throw OtherformError("Cannot create multi-page TIFF.")
        }
        let lzw: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]
        ]
        let pdfProps: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5],
            kCGImagePropertyDPIWidth: options.dpi,
            kCGImagePropertyDPIHeight: options.dpi
        ]
        var written = 0
        for url in inputs {
            try cancellation.check()
            let fam = Engine.family(url)
            if fam == .pdf {
                guard let cgDoc = CGPDFDocument(url as CFURL), cgDoc.isUnlocked, cgDoc.numberOfPages > 0 else {
                    throw OtherformError("Cannot open PDF \(url.lastPathComponent).")
                }
                for p in 1...cgDoc.numberOfPages {
                    try cancellation.check()
                    try autoreleasepool {
                        guard let page = cgDoc.page(at: p) else {
                            throw OtherformError("Could not read PDF page \(p) of \(url.lastPathComponent).")
                        }
                        let rendered = try renderCGPDFPage(page, dpi: options.dpi)
                        CGImageDestinationAddImage(dest, rendered, pdfProps as CFDictionary)
                    }
                    written += 1
                    progress(Double(written) / Double(totalFrames) * 0.95)
                }
            } else {
                try autoreleasepool {
                    let img = try decodeImage(url, options: options, workspace: workspace, cancellation: cancellation)
                    CGImageDestinationAddImage(dest, img, lzw as CFDictionary)
                }
                written += 1
                progress(Double(written) / Double(totalFrames) * 0.95)
            }
        }
        guard CGImageDestinationFinalize(dest) else {
            throw OtherformError("Could not finish writing the multi-page TIFF.")
        }
        return written
    }

    // MARK: - Vision Neural Engine OCR (100% Local, Normalized sRGB, Crash-Proof)

    private static func normalizeForOCR(_ image: CGImage) throws -> CGImage {
        let maxSide = 2560.0
        let w = Double(image.width), h = Double(image.height)
        guard w > 0, h > 0 else { throw OtherformError("Image has invalid dimensions for OCR.") }
        let scale = max(w, h) > maxSide ? maxSide / max(w, h) : 1.0
        let outW = max(1, Int(round(w * scale)))
        let outH = max(1, Int(round(h * scale)))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            throw OtherformError("Could not allocate sRGB image buffer for OCR.")
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let normalized = ctx.makeImage() else {
            throw OtherformError("Failed to prepare image for OCR.")
        }
        return normalized
    }

    static func recognizeText(in image: CGImage, cancellation: Cancellation) throws -> String {
        try cancellation.check()
        return try autoreleasepool {
            let normalized = try normalizeForOCR(image)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(cgImage: normalized, options: [:])
            try handler.perform([request])
            let observations = request.results ?? []
            return observations
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
        }
    }

    // MARK: - PDF (Pure CoreGraphics CGPDFDocument + autoreleasepool + Vision OCR fallback)

    static func convertPDF(_ input: URL, to target: String, options: Options, workspace: URL, cancellation: Cancellation, progress: @escaping (Double) -> Void) throws -> [(URL, String)] {
        guard let cgDoc = CGPDFDocument(input as CFURL), cgDoc.isUnlocked, cgDoc.numberOfPages > 0 else {
            throw OtherformError("Cannot open this PDF; it may be damaged or password protected.")
        }
        let pageCount = cgDoc.numberOfPages

        if ["txt", "md", "html", "rtf"].contains(target) {
            let end = options.lastPage == 0 ? pageCount : min(options.lastPage, pageCount)
            guard options.firstPage > 0, end >= options.firstPage else {
                throw OtherformError("PDF page range must lie within 1–\(pageCount).")
            }
            let pdf = PDFDocument(url: input)
            var pageTexts: [String] = []
            let combinedAttributed = NSMutableAttributedString()
            let totalPages = Double(end - options.firstPage + 1)
            for n in options.firstPage...end {
                try cancellation.check()
                let page = pdf?.page(at: n - 1)
                let extracted = page?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !extracted.isEmpty {
                    pageTexts.append(extracted)
                    if let attr = page?.attributedString,
                       !attr.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if combinedAttributed.length > 0 {
                            combinedAttributed.append(NSAttributedString(string: "\n\n"))
                        }
                        combinedAttributed.append(attr)
                    } else {
                        if combinedAttributed.length > 0 {
                            combinedAttributed.append(NSAttributedString(string: "\n\n"))
                        }
                        combinedAttributed.append(NSAttributedString(string: extracted, attributes: [.font: NSFont.systemFont(ofSize: 12)]))
                    }
                } else {
                    // Per-page Apple Vision OCR fallback so mixed searchable + scanned PDFs keep every page in order.
                    try autoreleasepool {
                        guard let cgPage = cgDoc.page(at: n) else { return }
                        let rendered = try renderCGPDFPage(cgPage, dpi: max(options.dpi, 150))
                        let text = try recognizeText(in: rendered, cancellation: cancellation)
                        if !text.isEmpty {
                            pageTexts.append(text)
                            if combinedAttributed.length > 0 {
                                combinedAttributed.append(NSAttributedString(string: "\n\n"))
                            }
                            combinedAttributed.append(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)]))
                        }
                    }
                }
                progress(Double(n - options.firstPage + 1) / totalPages * 0.95)
            }
            guard !pageTexts.isEmpty else {
                throw OtherformError("No extractable or OCR-readable text was found in this PDF.")
            }
            let out = workspace.appendingPathComponent("converted." + target)
            switch target {
            case "txt":
                try pageTexts.joined(separator: "\n\n").write(to: out, atomically: false, encoding: .utf8)
            case "md":
                let md = pageTexts.joined(separator: "\n\n---\n\n")
                try md.write(to: out, atomically: false, encoding: .utf8)
            case "html":
                let md = pageTexts.joined(separator: "\n\n---\n\n")
                let html = markdownToHTML(md, title: input.deletingPathExtension().lastPathComponent)
                try html.write(to: out, atomically: false, encoding: .utf8)
            case "rtf":
                let range = NSRange(location: 0, length: combinedAttributed.length)
                let data = try combinedAttributed.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
                try data.write(to: out)
            default:
                break
            }
            return [(out, "")]
        }

        let end = options.lastPage == 0 ? pageCount : options.lastPage
        guard options.firstPage > 0, end >= options.firstPage, end <= pageCount else {
            throw OtherformError("PDF page range must lie within 1–\(pageCount).")
        }
        var staged: [(URL, String)] = []
        for n in options.firstPage...end {
            try cancellation.check()
            try autoreleasepool {
                guard let page = cgDoc.page(at: n) else {
                    throw OtherformError("Could not read PDF page \(n).")
                }
                let image = try renderCGPDFPage(page, dpi: options.dpi)
                let p = workspace.appendingPathComponent("page-\(n)." + target)
                try saveImage(image, to: p, target: target, options: options, workspace: workspace, cancellation: cancellation)
                staged.append((p, "-page-\(n)"))
            }
            progress(Double(n - options.firstPage + 1) / Double(end - options.firstPage + 1) * 0.95)
        }
        return staged
    }

    private static func renderCGPDFPage(_ page: CGPDFPage, dpi: Int) throws -> CGImage {
        let box = page.getBoxRect(.mediaBox)
        let angle = page.rotationAngle % 360
        let rotated = (abs(angle) == 90 || abs(angle) == 270)
        let pageW = rotated ? box.height : box.width
        let pageH = rotated ? box.width : box.height
        let scale = Double(dpi) / 72.0
        guard pageW.isFinite, pageH.isFinite, pageW > 0, pageH > 0, pageW * scale <= 32768, pageH * scale <= 32768 else {
            throw OtherformError("Invalid or oversized PDF page. Choose a lower resolution.")
        }
        let width = Int(ceil(pageW * scale))
        let height = Int(ceil(pageH * scale))
        guard width > 0, height > 0, width <= 32768, height <= 32768, Double(width) * Double(height) <= 100_000_000 else {
            throw OtherformError("PDF page is too large at this DPI. Choose a lower DPI.")
        }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw OtherformError("Not enough memory to render the PDF page.")
        }
        let targetRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(targetRect)
        let transform = page.getDrawingTransform(.mediaBox, rect: targetRect, rotate: 0, preserveAspectRatio: true)
        context.concatenate(transform)
        context.drawPDFPage(page)
        guard let image = context.makeImage() else {
            throw OtherformError("PDF rendering failed.")
        }
        return image
    }

    // MARK: - Text, Markdown & Office Documents

    static func convertDocument(_ input: URL, to target: String, workspace: URL, cancellation: Cancellation, output: URL) throws -> [(URL, String)] {
        let ext = input.pathExtension.lowercased()
        if Engine.officeInputs.contains(ext), let office = Engine.tool("soffice") {
            let profile = workspace.appendingPathComponent("office-profile").absoluteString
            try Engine.run(
                office,
                ["-env:UserInstallation=" + profile, "--headless", "--convert-to", target, "--outdir", workspace.path, input.path],
                workspace: workspace,
                cancellation: cancellation
            )
            let result = workspace.appendingPathComponent(input.deletingPathExtension().lastPathComponent + "." + target)
            guard FileManager.default.fileExists(atPath: result.path) else {
                throw OtherformError("LibreOffice did not produce the requested output.")
            }
            return [(result, "")]
        }

        // Handle Markdown input by compiling to clean HTML first
        var effectiveInput = input
        if ext == "md" || ext == "markdown" {
            let mdText = try DataEngine.loadUTF8(input)
            if target == "md" {
                try mdText.write(to: output, atomically: false, encoding: .utf8)
                return [(output, "")]
            }
            let html = markdownToHTML(mdText, title: input.deletingPathExtension().lastPathComponent)
            if target == "html" {
                try html.write(to: output, atomically: false, encoding: .utf8)
                return [(output, "")]
            }
            let tempHTML = workspace.appendingPathComponent("markdown.html")
            try html.write(to: tempHTML, atomically: false, encoding: .utf8)
            effectiveInput = tempHTML
        }

        if target == "md" {
            let plainURL = workspace.appendingPathComponent("plain.txt")
            try Engine.run(
                URL(fileURLWithPath: "/usr/bin/textutil"),
                ["-noload", "-nostore", "-convert", "txt", "-stdout", "--", effectiveInput.path],
                workspace: workspace,
                cancellation: cancellation,
                stdout: plainURL
            )
            try FileManager.default.moveItem(at: plainURL, to: output)
            return [(output, "")]
        }

        let textTarget = target == "pdf" ? "rtf" : target
        let textOutput = target == "pdf" ? workspace.appendingPathComponent("document.rtf") : output
        try Engine.run(
            URL(fileURLWithPath: "/usr/bin/textutil"),
            ["-noload", "-nostore", "-convert", textTarget, "-stdout", "--", effectiveInput.path],
            workspace: workspace,
            cancellation: cancellation,
            stdout: textOutput
        )
        if target == "pdf" {
            try textPDF(textOutput, output: output, cancellation: cancellation)
        }
        return [(output, "")]
    }

    static func textPDF(_ rtf: URL, output: URL, cancellation: Cancellation) throws {
        let attributed = try NSAttributedString(
            data: Data(contentsOf: rtf),
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        )
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: output as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw OtherformError("Cannot create document PDF.")
        }
        defer { context.closePDF() }
        let path = CGPath(rect: CGRect(x: 48, y: 48, width: 516, height: 696), transform: nil)
        var offset = 0
        repeat {
            try cancellation.check()
            context.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
            CTFrameDraw(frame, context)
            let visible = CTFrameGetVisibleStringRange(frame)
            context.endPDFPage()
            if attributed.length > 0 && visible.length == 0 {
                throw OtherformError("Document text could not fit on a PDF page.")
            }
            offset += visible.length
        } while offset < attributed.length
    }

    // MARK: - Lightweight Markdown → HTML

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static let inlineRules: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            ("`([^`]+)`", "<code>$1</code>"),
            ("\\*\\*([^*]+)\\*\\*", "<strong>$1</strong>"),
            ("__([^_]+)__", "<strong>$1</strong>"),
            ("\\*([^*]+)\\*", "<em>$1</em>"),
            ("_([^_]+)_", "<em>$1</em>"),
            ("\\[([^\\]]+)\\]\\(([^)]+)\\)", "<a href=\"$2\">$1</a>")
        ]
        return specs.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
        }
    }()

    private static func inlineMarkdown(_ line: String) -> String {
        var s = escapeHTML(line)
        for (regex, template) in inlineRules {
            let range = NSRange(s.startIndex..., in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: template)
        }
        return s
    }

    static func markdownToHTML(_ markdown: String, title: String) -> String {
        let lines = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var body = ""
        var inCode = false
        var inUL = false
        var inOL = false

        func closeLists() {
            if inUL { body += "</ul>\n"; inUL = false }
            if inOL { body += "</ol>\n"; inOL = false }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                closeLists()
                if inCode { body += "</code></pre>\n"; inCode = false }
                else { body += "<pre><code>"; inCode = true }
                continue
            }
            if inCode {
                body += escapeHTML(line) + "\n"
                continue
            }
            if trimmed.isEmpty {
                closeLists()
                continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                closeLists()
                body += "<hr>\n"
                continue
            }
            if trimmed.hasPrefix("#") {
                closeLists()
                let hashes = trimmed.prefix { $0 == "#" }
                let level = min(6, hashes.count)
                let content = String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                body += "<h\(level)>\(inlineMarkdown(content))</h\(level)>\n"
                continue
            }
            if trimmed.hasPrefix("> ") {
                closeLists()
                body += "<blockquote>\(inlineMarkdown(String(trimmed.dropFirst(2))))</blockquote>\n"
                continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if inOL { body += "</ol>\n"; inOL = false }
                if !inUL { body += "<ul>\n"; inUL = true }
                body += "<li>\(inlineMarkdown(String(trimmed.dropFirst(2))))</li>\n"
                continue
            }
            if let dotIdx = trimmed.firstIndex(of: "."),
               trimmed[..<dotIdx].allSatisfy(\.isNumber),
               !trimmed[..<dotIdx].isEmpty,
               trimmed.index(after: dotIdx) < trimmed.endIndex,
               trimmed[trimmed.index(after: dotIdx)] == " " {
                if inUL { body += "</ul>\n"; inUL = false }
                if !inOL { body += "<ol>\n"; inOL = true }
                let content = String(trimmed[trimmed.index(dotIdx, offsetBy: 2)...])
                body += "<li>\(inlineMarkdown(content))</li>\n"
                continue
            }
            closeLists()
            body += "<p>\(inlineMarkdown(line))</p>\n"
        }
        if inCode { body += "</code></pre>\n" }
        closeLists()

        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>\(escapeHTML(title))</title>
        <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;max-width:720px;margin:32px auto;padding:0 20px;line-height:1.6;color:#111}pre{background:#f4f4f5;padding:12px 16px;border-radius:8px;overflow:auto}code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:0.9em}blockquote{border-left:3px solid #d4d4d8;margin:12px 0;padding-left:14px;color:#52525b}</style>
        </head><body>
        \(body)
        </body></html>
        """
    }
}
