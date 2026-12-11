import AppKit
import SwiftUI

// Official Tabler Icons (MIT License) — https://github.com/tabler/tabler-icons
enum TablerGlyph: String, CaseIterable {
    case adjustmentsHorizontal = "adjustments-horizontal"
    case alertCircle = "alert-circle"
    case arrowDownCircle = "arrow-down-circle"
    case check = "check"
    case circleCheck = "circle-check"
    case circleX = "circle-x"
    case fileDownload = "file-download"
    case folder = "folder"
    case help = "help"
    case infoCircle = "info-circle"
    case playerStop = "player-stop"
    case plus = "plus"
    case settings = "settings"
    case tool = "tool"
    case x = "x"
}

enum TablerIconCache {
    private static var cache: [String: NSImage] = [:]
    private static let lock = NSLock()

    static func image(for glyph: TablerGlyph, size: CGFloat = 14, strokeWidth: CGFloat = 2.0) -> NSImage {
        let key = "\(glyph.rawValue)-\(Int(round(size * 10)))-\(strokeWidth)"
        lock.lock()
        if let cached = cache[key] { lock.unlock(); return cached }
        lock.unlock()

        var svg = rawSVGs[glyph] ?? ""
        if strokeWidth != 2.0 {
            svg = svg.replacingOccurrences(of: "stroke-width=\"2\"", with: "stroke-width=\"\(strokeWidth)\"")
        }
        let img = NSImage(data: Data(svg.utf8)) ?? NSImage()
        img.size = NSSize(width: size, height: size)
        img.isTemplate = true

        lock.lock()
        cache[key] = img
        lock.unlock()
        return img
    }

    private static let rawSVGs: [TablerGlyph: String] = [
        .adjustmentsHorizontal: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M12 6a2 2 0 1 0 4 0a2 2 0 1 0 -4 0\" />   <path d=\"M4 6l8 0\" />   <path d=\"M16 6l4 0\" />   <path d=\"M6 12a2 2 0 1 0 4 0a2 2 0 1 0 -4 0\" />   <path d=\"M4 12l2 0\" />   <path d=\"M10 12l10 0\" />   <path d=\"M15 18a2 2 0 1 0 4 0a2 2 0 1 0 -4 0\" />   <path d=\"M4 18l11 0\" />   <path d=\"M19 18l1 0\" /> </svg>",
        .alertCircle: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0\" />   <path d=\"M12 8v4\" />   <path d=\"M12 16h.01\" /> </svg>",
        .arrowDownCircle: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M12 7v14\" />   <path d=\"M9 18l3 3l3 -3\" />   <path d=\"M12 7a2 2 0 1 0 0 -4a2 2 0 0 0 0 4\" /> </svg>",
        .check: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M5 12l5 5l10 -10\" /> </svg>",
        .circleCheck: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" />   <path d=\"M9 12l2 2l4 -4\" /> </svg>",
        .circleX: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" />   <path d=\"M10 10l4 4m0 -4l-4 4\" /> </svg>",
        .fileDownload: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M14 3v4a1 1 0 0 0 1 1h4\" />   <path d=\"M17 21h-10a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2h7l5 5v11a2 2 0 0 1 -2 2\" />   <path d=\"M12 17v-6\" />   <path d=\"M9.5 14.5l2.5 2.5l2.5 -2.5\" /> </svg>",
        .folder: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M5 4h4l3 3h7a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-11a2 2 0 0 1 2 -2\" /> </svg>",
        .help: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0\" />   <path d=\"M12 17l0 .01\" />   <path d=\"M12 13.5a1.5 1.5 0 0 1 1 -1.5a2.6 2.6 0 1 0 -3 -4\" /> </svg>",
        .infoCircle: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0\" />   <path d=\"M12 9h.01\" />   <path d=\"M11 12h1v4h1\" /> </svg>",
        .playerStop: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M5 7a2 2 0 0 1 2 -2h10a2 2 0 0 1 2 2v10a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2l0 -10\" /> </svg>",
        .plus: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M12 5l0 14\" />   <path d=\"M5 12l14 0\" /> </svg>",
        .settings: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M10.325 4.317c.426 -1.756 2.924 -1.756 3.35 0a1.724 1.724 0 0 0 2.573 1.066c1.543 -.94 3.31 .826 2.37 2.37a1.724 1.724 0 0 0 1.065 2.572c1.756 .426 1.756 2.924 0 3.35a1.724 1.724 0 0 0 -1.066 2.573c.94 1.543 -.826 3.31 -2.37 2.37a1.724 1.724 0 0 0 -2.572 1.065c-.426 1.756 -2.924 1.756 -3.35 0a1.724 1.724 0 0 0 -2.573 -1.066c-1.543 .94 -3.31 -.826 -2.37 -2.37a1.724 1.724 0 0 0 -1.065 -2.572c-1.756 -.426 -1.756 -2.924 0 -3.35a1.724 1.724 0 0 0 1.066 -2.573c-.94 -1.543 .826 -3.31 2.37 -2.37c1 .608 2.296 .07 2.572 -1.065\" />   <path d=\"M9 12a3 3 0 1 0 6 0a3 3 0 0 0 -6 0\" /> </svg>",
        .tool: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M7 10h3v-3l-3.5 -3.5a6 6 0 0 1 8 8l6 6a2 2 0 0 1 -3 3l-6 -6a6 6 0 0 1 -8 -8l3.5 3.5\" /> </svg>",
        .x: "<svg   xmlns=\"http://www.w3.org/2000/svg\"   width=\"24\"   height=\"24\"   viewBox=\"0 0 24 24\"   fill=\"none\"   stroke=\"#000000\"   stroke-width=\"2\"   stroke-linecap=\"round\"   stroke-linejoin=\"round\" >   <path d=\"M18 6l-12 12\" />   <path d=\"M6 6l12 12\" /> </svg>",
    ]
}

struct TablerIcon: View {
    let glyph: TablerGlyph
    var size: CGFloat = 14
    var strokeWidth: CGFloat = 1.9

    var body: some View {
        Image(nsImage: TablerIconCache.image(for: glyph, size: size, strokeWidth: strokeWidth))
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}

struct WordBoxMark: View {
    var width: CGFloat = 112

    private static let templateImage: NSImage? = {
        guard let url = Bundle.main.url(forResource: "otherform-word-box", withExtension: "svg"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.isTemplate = true
        return img
    }()

    var body: some View {
        if let img = Self.templateImage {
            Image(nsImage: img)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(172.0 / 113.0, contentMode: .fit)
                .frame(width: width)
        }
    }
}
