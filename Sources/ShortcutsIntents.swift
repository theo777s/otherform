import AppIntents
import Foundation
import UniformTypeIdentifiers

enum OtherformTargetFormat: String, AppEnum {
    case png, jpg, webp, avif, heic, tiff, icns, pdf, txt
    case mp4, hevc, mov, gif, sheet
    case mp3, flac, wav, m4a
    case csv, json, xlsx, yaml, md, html, rtf

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Output Format"

    static var caseDisplayRepresentations: [OtherformTargetFormat: DisplayRepresentation] = [
        .png: "PNG",
        .jpg: "JPEG",
        .webp: "WebP",
        .avif: "AVIF",
        .heic: "HEIC",
        .tiff: "TIFF",
        .icns: "macOS Icon (.icns)",
        .pdf: "PDF",
        .txt: "Plain Text (or OCR)",
        .mp4: "MP4 (H.264)",
        .hevc: "MP4 (HEVC)",
        .mov: "MOV",
        .gif: "Animated GIF",
        .sheet: "Contact Sheet (PNG)",
        .mp3: "MP3",
        .flac: "FLAC",
        .wav: "WAV",
        .m4a: "M4A",
        .csv: "CSV",
        .json: "JSON",
        .xlsx: "Excel (.xlsx)",
        .yaml: "YAML",
        .md: "Markdown",
        .html: "HTML",
        .rtf: "Rich Text (RTF)"
    ]
}

struct ConvertFileIntent: AppIntent {
    static var title: LocalizedStringResource = "Convert File"
    static var description = IntentDescription("Convert an image, video, audio, PDF, document, or data file locally with Otherform.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "File")
    var file: IntentFile

    @Parameter(title: "Format", default: .png)
    var format: OtherformTargetFormat

    @Parameter(title: "Quality", default: 85, controlStyle: .stepper, inclusiveRange: (1, 100))
    var quality: Int

    @Parameter(title: "Strip Metadata", default: false)
    var stripMetadata: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Convert \(\.$file) to \(\.$format)") {
            \.$quality
            \.$stripMetadata
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("otherform-shortcut-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let ext = (file.filename as NSString).pathExtension
        let safeName = file.filename.isEmpty ? "input.\(ext.isEmpty ? "bin" : ext)" : file.filename
        let inputURL = tempDir.appendingPathComponent(safeName)
        try file.data.write(to: inputURL)

        var options = Options()
        options.quality = max(1, min(100, quality))
        options.stripMetadata = stripMetadata
        options.outputDirectory = tempDir

        let outputs = try Engine.convert(inputURL, to: format.rawValue, options: options)
        guard let first = outputs.first else {
            throw OtherformError("No output file was created.")
        }
        let resultData = try Data(contentsOf: first)
        let utType = UTType(filenameExtension: first.pathExtension) ?? .data
        let intentFile = IntentFile(data: resultData, filename: first.lastPathComponent, type: utType)
        return .result(value: intentFile)
    }
}

struct OtherformShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ConvertFileIntent(),
            phrases: [
                "Convert a file with \(.applicationName)",
                "Convert file in \(.applicationName)"
            ],
            shortTitle: "Convert File",
            systemImageName: "arrow.triangle.2.circlepath"
        )
    }
}
