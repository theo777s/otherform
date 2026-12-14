#if !MOTION_PREVIEW
import Cocoa
import FinderSync

@objc(OtherformFinder) final class OtherformFinder: FIFinderSync {
    override init() {
        super.init()
        // Register root "/" so the right-click menu works everywhere without replacing individual volume icons (e.g. Time Machine) in Finder's sidebar.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
              let urls = FIFinderSyncController.default().selectedItemURLs(),
              !urls.isEmpty else { return nil }

        let menu = NSMenu(title: "Otherform")
        let parent = NSMenuItem(title: "Otherform", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Otherform")
        let choose = NSMenuItem(title: "Convert…", action: #selector(convert(_:)), keyEquivalent: "")
        choose.target = self
        choose.representedObject = ""
        submenu.addItem(choose)

        // Finder menu callbacks must be instant: use fast family-based filter without encoder probes.
        let formats = Engine.formats.filter { format in
            urls.allSatisfy { url in
                switch Engine.family(url) {
                case .image:
                    return ["png", "jpg", "webp", "avif", "heic", "tiff", "bmp", "gif", "ico", "icns", "pdf", "txt"].contains(format.id)
                case .video:
                    return format.family == .video || format.family == .audio || ["gif", "png", "jpg", "sheet"].contains(format.id)
                case .audio:
                    return format.family == .audio || ["mp4", "mov", "mkv", "webm", "png", "jpg", "pdf"].contains(format.id)
                case .pdf:
                    return ["png", "jpg", "webp", "tiff", "txt", "md", "html", "rtf"].contains(format.id)
                case .table:
                    return ["csv", "tsv", "json", "yaml", "xml", "plist", "xlsx", "md", "html"].contains(format.id)
                case .subtitle:
                    return format.family == .subtitle || format.id == "txt"
                case .document:
                    return Engine.documentInputs.contains(url.pathExtension.lowercased())
                        && ["txt", "md", "rtf", "html", "docx", "odt", "pdf"].contains(format.id)
                case .unknown:
                    return false
                }
            }
        }

        if !formats.isEmpty { submenu.addItem(.separator()) }
        if urls.count >= 2 && urls.allSatisfy({ let f = Engine.family($0); return f == .image || f == .pdf }) {
            let mergeItem = NSMenuItem(title: "Merge into PDF", action: #selector(convert(_:)), keyEquivalent: "")
            mergeItem.target = self
            mergeItem.tag = -1
            submenu.addItem(mergeItem)
        }
        for format in formats {
            let item = NSMenuItem(title: "To " + format.name, action: #selector(convert(_:)), keyEquivalent: "")
            item.target = self
            item.tag = (Engine.formats.firstIndex(of: format) ?? 0) + 1
            submenu.addItem(item)
        }
        parent.submenu = submenu
        menu.addItem(parent)
        return menu
    }

    @objc func convert(_ sender: NSMenuItem) {
        guard let urls = FIFinderSyncController.default().selectedItemURLs() else { return }
        var components = URLComponents()
        components.scheme = "otherform"
        components.host = "convert"
        components.queryItems = urls.map { URLQueryItem(name: "file", value: $0.path) }

        var isHeadless = false
        if sender.tag == -1 {
            components.queryItems?.append(URLQueryItem(name: "target", value: "merge-pdf"))
            components.queryItems?.append(URLQueryItem(name: "headless", value: "1"))
            isHeadless = true
        } else if sender.tag > 0, sender.tag <= Engine.formats.count {
            components.queryItems?.append(URLQueryItem(name: "target", value: Engine.formats[sender.tag - 1].id))
            components.queryItems?.append(URLQueryItem(name: "headless", value: "1"))
            isHeadless = true
        }

        guard let url = components.url else { return }
        if isHeadless {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = true
            NSWorkspace.shared.open(url, configuration: config, completionHandler: nil)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}

@_silgen_name("NSExtensionMain")
func runExtension(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

@main enum FinderMain {
    static func main() {
        exit(runExtension(CommandLine.argc, CommandLine.unsafeArgv))
    }
}
#endif
