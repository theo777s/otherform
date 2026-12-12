import AppKit
import ImageIO
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

typealias ViewState<Value> = SwiftUI.State<Value>

// MARK: - Queue Model (Zero Disk I/O in View Body + Async Thumbnails + Size Delta)

struct QueueItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let name: String
    let ext: String
    let family: Family
    let inputBytes: Int64
    let fileSizeText: String
    let icon: NSImage
    var thumbnail: NSImage? = nil
    var state: ItemState = .ready
    var progress: Double = 0.0
    var outputs: [URL] = []
    var outputBytes: Int64 = 0
    var outputExists: Bool = true
    var error: String? = nil

    enum ItemState: String, Equatable {
        case ready = "Ready"
        case converting = "Converting"
        case done = "Done"
        case failed = "Failed"
        case cancelled = "Cancelled"
    }

    init(url: URL) {
        self.id = UUID()
        self.url = url
        self.name = url.lastPathComponent
        self.ext = url.pathExtension.uppercased()
        self.family = Engine.family(url)
        let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        self.inputBytes = bytes
        self.fileSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        self.icon = NSWorkspace.shared.icon(forFile: url.path)
    }

    var sizeDeltaInfo: (text: String, smaller: Bool)? {
        guard state == .done, inputBytes > 0, outputBytes > 0 else { return nil }
        let outText = ByteCountFormatter.string(fromByteCount: outputBytes, countStyle: .file)
        let pct = Int(round(Double(outputBytes - inputBytes) / Double(inputBytes) * 100.0))
        if pct < 0 {
            return ("\(outText) (−\(abs(pct))%)", true)
        } else if pct > 0 {
            return ("\(outText) (+\(pct)%)", false)
        }
        return (outText, false)
    }

    static func == (lhs: QueueItem, rhs: QueueItem) -> Bool {
        lhs.id == rhs.id && lhs.state == rhs.state && lhs.progress == rhs.progress
            && lhs.outputs == rhs.outputs && lhs.outputBytes == rhs.outputBytes
            && lhs.outputExists == rhs.outputExists
            && lhs.error == rhs.error && (lhs.thumbnail != nil) == (rhs.thumbnail != nil)
    }
}

// MARK: - App State & Parallel Conversion Orchestrator

final class Model: ObservableObject {
    static let mergePDFTargetID = "merge-pdf"

    @Published var items: [QueueItem] = [] {
        didSet {
            if oldValue.count != items.count || oldValue.first?.id != items.first?.id { sheetNumber = "" }
        }
    }
    @Published var choices: [Format] = []
    @Published var target = "png"
    @Published var quality = 85.0
    @Published var maxDimension = 0
    @Published var dpi = 144
    @Published var firstPage = 1
    @Published var lastPage = 0
    @Published var firstFrame = false
    @Published var spectrogram = false
    @Published var stripMetadata = false
    @Published var limitText = ""
    @Published var limitUnit = 1000
    @Published var allowResize = false
    @Published var losslessWebP = false
    @Published var sheetNumber = ""
    @Published var completionSound = UserDefaults.standard.bool(forKey: "completionSound") {
        didSet { UserDefaults.standard.set(completionSound, forKey: "completionSound") }
    }
    var activeFiles: [QueueItem] { pending == 0 ? items : items.filter { $0.state != .done } }
    var canLimit: Bool { !activeFiles.isEmpty && activeFiles.allSatisfy { Engine.supportsLimit($0.family, target) } }
    var limitKB: Int {
        guard canLimit, !limitText.isEmpty else { return 0 }
        guard let n = Double(limitText.replacingOccurrences(of: ",", with: ".")), n.isFinite,
              n * Double(limitUnit) >= 1, n * Double(limitUnit) <= 1_000_000_000 else { return -1 }
        return Int((n * Double(limitUnit)).rounded(.down))
    }
    var hasWorkbook: Bool { activeFiles.contains { $0.ext.lowercased() == "xlsx" } }
    var invalidOptions: Bool { limitKB < 0 || (hasWorkbook && !sheetNumber.isEmpty && (Int(sheetNumber) ?? 0) < 1) }
    private let recoveryKey = "unfinishedConversions"
    func recoverInterrupted() {
        guard let paths = UserDefaults.standard.stringArray(forKey: recoveryKey), !paths.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: recoveryKey)
        add(paths.map { URL(fileURLWithPath: $0) })
        message = "Interrupted files restored. Check the options and convert again."
        updateWindowSize(animated: false)
    }
    private func remember(_ urls: [URL]) {
        UserDefaults.standard.set(urls.map { $0.path }, forKey: recoveryKey)
    }
    private func finish(_ ids: [UUID]) {
        UserDefaults.standard.removeObject(forKey: recoveryKey)
        let completedIDs = Set(ids)
        let batch = items.filter { completedIDs.contains($0.id) }
        if completionSound && !batch.isEmpty && batch.allSatisfy({ $0.state == .done }) {
            NSSound(named: "Pop")?.play()
        }
        if batch.contains(where: { $0.state == .failed }) {
            message = "Some files failed. Click the warning for details or retry."
        }
        busy = false
        cancellation = nil
        refreshChoices()
    }
    func resetItem(_ id: UUID) {
        update(id) {
            $0.state = .ready
            $0.error = nil
            $0.progress = 0
            $0.outputs = []
            $0.outputBytes = 0
            $0.outputExists = true
        }
    }
    func reorder(_ source: UUID, to dest: UUID) {
        guard !busy, source != dest, let i = items.firstIndex(where: { $0.id == source }),
              let j = items.firstIndex(where: { $0.id == dest }) else { return }
        let moved = items.remove(at: i)
        items.insert(moved, at: j)
    }
    @Published var outputDirectory: URL? = nil
    @Published var busy = false
    @Published var dropActive = false
    @Published var selectedID: UUID? = nil
    @Published var message = ""
    @Published var availableUpdate: ReleaseUpdate? = nil
    @Published var updatingStatus: String? = nil
    @Published var toolStatus: ToolStatus? = nil
    @Published var toolBannerDismissed = false
    @Published var finderExtensionEnabled = false

    var cancellation: Cancellation?
    weak var window: NSWindow?

    var pending: Int { items.filter { $0.state != .done }.count }
    var finished: Int { items.filter { $0.state == .done }.count }

    var canMergePDF: Bool {
        let active = items.filter { $0.state != .done }
        let source = active.isEmpty ? items : active
        return source.count >= 2 && source.allSatisfy { $0.family == .image || $0.family == .pdf }
    }

    var shouldShowToolBanner: Bool {
        guard let status = toolStatus, !status.allReady, !toolBannerDismissed else { return false }
        return true
    }

    var hasActiveBanner: Bool {
        updatingStatus != nil || availableUpdate != nil || shouldShowToolBanner || !message.isEmpty
    }

    init() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Engine.writableImages
            let status = DependencyManager.inspect()
            let finderOn = Self.checkFinderExtensionEnabled()
            DispatchQueue.main.async {
                self.toolStatus = status
                self.finderExtensionEnabled = finderOn
                self.refreshChoices()
            }
        }
    }

    private static func checkFinderExtensionEnabled() -> Bool {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p.arguments = ["-m", "-i", "dev.otherform.app.finder"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = String(data: data, encoding: .utf8) ?? ""
        return out.split(whereSeparator: \.isNewline).contains { line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        }
    }

    func toggleFinderExtension() {
        let enable = !finderExtensionEnabled
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            p.arguments = ["-e", enable ? "use" : "ignore", "-i", "dev.otherform.app.finder"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run(); p.waitUntilExit() } catch {
                DispatchQueue.main.async { self.message = "Open System Settings to change the Finder extension." }
                return
            }
            let nowEnabled = Self.checkFinderExtensionEnabled()
            DispatchQueue.main.async {
                self.finderExtensionEnabled = nowEnabled
                if enable && !nowEnabled {
                    self.message = "Move Otherform to Applications, then enable Otherform Finder in System Settings."
                } else {
                    self.message = nowEnabled ? "Finder right-click menu enabled." : "Finder right-click menu disabled."
                }
                self.updateWindowSize(animated: true)
            }
        }
    }

    func refreshToolStatus() {
        DispatchQueue.global(qos: .userInitiated).async {
            Engine.clearToolCache()
            let status = DependencyManager.inspect()
            DispatchQueue.main.async {
                self.toolStatus = status
                self.toolBannerDismissed = false
                self.refreshChoices()
            }
        }
    }

    func refreshChoices() {
        let pendingURLs = items.filter { $0.state != .done }.map(\.url)
        let sourceURLs = pendingURLs.isEmpty ? items.map(\.url) : pendingURLs
        var list = sourceURLs.isEmpty ? [] : Engine.commonTargets(sourceURLs)
        if canMergePDF {
            list.append(Format(id: Self.mergePDFTargetID, name: "Merge into a single PDF", family: .pdf))
        }
        choices = list
        if !choices.contains(where: { $0.id == target }) {
            target = choices.first?.id ?? ""
        }
        updateWindowSize(animated: true)
    }

    func updateWindowSize(animated: Bool) {
        guard let window else { return }
        let width: CGFloat = 560
        let bannerH: CGFloat = hasActiveBanner ? 44 : 0
        let targetHeight: CGFloat
        if items.isEmpty {
            targetHeight = 360 + bannerH
        } else {
            let fileTileCount = items.count + 1
            let fileRows = min(2, max(1, Int(ceil(Double(fileTileCount) / 4.0))))
            let fileCanvasH: CGFloat = CGFloat(fileRows) * 116 + CGFloat(max(0, fileRows - 1)) * 10 + 24

            let formatRows = choices.isEmpty ? 0 : Int(ceil(Double(choices.count) / 6.0))
            let formatGridH: CGFloat = formatRows == 0 ? 0 : CGFloat(formatRows) * 34 + CGFloat(max(0, formatRows - 1)) * 6 + 4
            let formatSpacing: CGFloat = formatRows == 0 ? 0 : 10

            targetHeight = 42 + fileCanvasH + bannerH + 10 + formatGridH + formatSpacing + 34 + 14
        }

        let current = window.frame
        if abs(current.height - targetHeight) < 1 && abs(current.width - width) < 1 { return }
        let screen = window.screen?.visibleFrame ?? current
        let newOriginY = max(screen.minY, min(current.maxY, screen.maxY) - targetHeight)
        let newFrame = NSRect(x: current.origin.x, y: newOriginY, width: width, height: targetHeight)
        let shouldAnimate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                window.animator().setFrame(newFrame, display: true)
            }
        } else {
            window.setFrame(newFrame, display: true)
        }
    }

    func add(_ urls: [URL]) {
        if busy {
            message = "Wait for this batch to finish before adding files."
            return
        }
        var added: [QueueItem] = []
        for url in urls where url.isFileURL {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                message = "Folders are not added. Select the files inside them."
                continue
            }
            if let index = items.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                if items[index].state != .ready {
                    let fresh = QueueItem(url: url)
                    items[index] = fresh
                    added.append(fresh)
                }
            } else {
                let item = QueueItem(url: url)
                items.append(item)
                added.append(item)
            }
        }
        if selectedID == nil, let first = added.first {
            selectedID = first.id
        }
        refreshChoices()
        if choices.isEmpty && !items.isEmpty {
            message = "No shared output format. Convert these files separately."
        }
        for item in added where item.family == .image {
            loadThumbnail(for: item.id, url: item.url)
        }
    }

    private func loadThumbnail(for id: UUID, url: URL) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var thumb: NSImage?
            if url.pathExtension.lowercased() == "svg" {
                thumb = NSImage(contentsOf: url)
            } else if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 160
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
            guard let thumb else { return }
            DispatchQueue.main.async {
                self?.update(id) { $0.thumbnail = thumb }
            }
        }
    }

    // MARK: - Clipboard Paste (⌘V: Files, Screenshots/Images, JSON/CSV/Markdown/Text)

    func pasteFromClipboard() {
        if busy {
            message = "Wait for this batch to finish before pasting."
            return
        }
        let pb = NSPasteboard.general

        // 1. Copied file URLs
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            add(urls)
            return
        }

        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Otherform/Clipboard", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("OtherformClipboard", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let stamp = Self.clipboardFormatter.string(from: Date()) + "-" + UUID().uuidString.prefix(6)

        // 2. Copied image or screenshot
        if let pngData = pb.data(forType: .png) {
            let dest = cacheDir.appendingPathComponent("Clipboard-\(stamp).png")
            if (try? pngData.write(to: dest)) != nil {
                add([dest])
                return
            }
        }
        if let tiffData = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]) {
            let dest = cacheDir.appendingPathComponent("Clipboard-\(stamp).png")
            if (try? pngData.write(to: dest)) != nil {
                add([dest])
                return
            }
        }

        // 3. Copied text (auto-detect JSON, CSV, Markdown, or plain TXT)
        if let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let ext: String
            if (text.hasPrefix("{") || text.hasPrefix("[")),
               (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil {
                ext = "json"
            } else if text.contains(",") && text.contains("\n") && !text.hasPrefix("#") {
                ext = "csv"
            } else if text.hasPrefix("# ") || text.contains("\n## ") || text.contains("```") {
                ext = "md"
            } else {
                ext = "txt"
            }
            let dest = cacheDir.appendingPathComponent("Clipboard-\(stamp).\(ext)")
            if (try? text.write(to: dest, atomically: true, encoding: .utf8)) != nil {
                add([dest])
                return
            }
        }

        message = "Nothing convertible found on the clipboard."
    }

    private static let clipboardFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f
    }()

    // MARK: - Quick Look Preview

    var quickLookTargetURL: URL? {
        guard !items.isEmpty else { return nil }
        let item = items.first(where: { $0.id == selectedID }) ?? items.first
        guard let item else { return nil }
        if item.state == .done, item.outputExists, let first = item.outputs.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            return first
        }
        return FileManager.default.fileExists(atPath: item.url.path) ? item.url : nil
    }

    func verifyOutputExistence(for id: UUID? = nil) {
        let fm = FileManager.default
        for idx in items.indices where items[idx].state == .done && !items[idx].outputs.isEmpty {
            if let id, items[idx].id != id { continue }
            let exists = items[idx].outputs.contains { fm.fileExists(atPath: $0.path) }
            if items[idx].outputExists != exists {
                items[idx].outputExists = exists
            }
        }
    }

    func revealOutputs(for id: UUID) {
        verifyOutputExistence(for: id)
        guard let item = items.first(where: { $0.id == id }), item.outputExists else { return }
        let existing = item.outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existing.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(existing)
        }
    }

    func toggleQuickLook(for id: UUID? = nil) {
        if let id { selectedID = id }
        guard quickLookTargetURL != nil else { return }
        if let panel = QLPreviewPanel.shared() {
            if panel.isVisible && id == nil {
                panel.orderOut(nil)
            } else {
                panel.reloadData()
                panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    // MARK: - Queue Management

    func removeItem(_ id: UUID) {
        items.removeAll { $0.id == id }
        if items.isEmpty { limitText = ""; losslessWebP = false; allowResize = false }
        if selectedID == id { selectedID = items.first?.id }
        message = ""
        refreshChoices()
    }

    func clearCompleted() {
        items.removeAll { $0.state == .done }
        if let sel = selectedID, !items.contains(where: { $0.id == sel }) {
            selectedID = items.first?.id
        }
        message = ""
        refreshChoices()
    }

    func clearAll() {
        limitText = ""
        allowResize = false
        losslessWebP = false
        items.removeAll()
        selectedID = nil
        message = ""
        refreshChoices()
    }

    func chooseFiles() {
        if busy {
            message = "Wait for this batch to finish before adding files."
            return
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { self.add(panel.urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }

    func chooseOutput() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { self.outputDirectory = panel.url }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: completion) }
        else { panel.begin(completionHandler: completion) }
    }

    // MARK: - Parallel Batch Conversion & Multi-File PDF Merge

    func start(only id: UUID? = nil) {
        guard !busy, updatingStatus == nil, !target.isEmpty, !invalidOptions, !items.isEmpty else { return }
        if let id {
            guard target != Self.mergePDFTargetID else { return }
            resetItem(id)
        } else if pending == 0 {
            for id in items.map(\.id) { resetItem(id) }
        }

        var options = Options()
        options.quality = Int(quality)
        options.maxDimension = maxDimension
        options.dpi = dpi
        options.firstPage = firstPage
        options.lastPage = lastPage
        options.firstFrame = firstFrame
        options.spectrogram = spectrogram
        options.stripMetadata = stripMetadata
        options.targetSizeKB = limitKB
        options.allowResize = allowResize
        options.losslessWebP = target == "webp" && losslessWebP
        options.sheetIndex = Int(sheetNumber)
        options.outputDirectory = outputDirectory

        if target == Self.mergePDFTargetID {
            startMergePDF(options: options)
            return
        }

        let indices = items.indices.filter { items[$0].state != .done && (id == nil || items[$0].id == id) }
        guard !indices.isEmpty, indices.allSatisfy({ Engine.targets(items[$0].url).contains(where: { $0.id == target }) }) else {
            message = "Choose an output format supported by every pending file."
            return
        }
        busy = true
        message = ""
        let token = Cancellation()
        cancellation = token

        let jobs = indices.map { (items[$0].id, items[$0].url) }
        let jobIDs = Set(jobs.map { $0.0 })
        remember(jobs.map { $0.1 })
        let selectedTarget = target

        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = Engine.parallelism(jobs.map { $0.1 })

        DispatchQueue.global(qos: .userInitiated).async {
            let group = DispatchGroup()
            for (id, url) in jobs {
                group.enter()
                queue.addOperation {
                    defer { group.leave() }
                    if token.isCancelled {
                        DispatchQueue.main.async {
                            self.update(id) { $0.state = .cancelled; $0.error = nil; $0.progress = 0 }
                        }
                        return
                    }
                    DispatchQueue.main.async {
                        self.update(id) { $0.state = .converting; $0.error = nil; $0.progress = 0.02 }
                    }
                    do {
                        let outputs = try Engine.convert(url, to: selectedTarget, options: options, cancellation: token) { progress in
                            DispatchQueue.main.async {
                                self.update(id) { $0.progress = max($0.progress, progress) }
                            }
                        }
                        let totalOut = outputs.reduce(Int64(0)) { sum, outURL in
                            sum + Int64((try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        }
                        DispatchQueue.main.async {
                            self.update(id) {
                                $0.state = .done
                                $0.outputs = outputs
                                $0.outputBytes = totalOut
                                $0.outputExists = true
                                $0.progress = 1.0
                            }
                            self.remember(self.items.filter { item in item.state != .done && jobIDs.contains(item.id) }.map(\.url))
                        }
                    } catch {
                        DispatchQueue.main.async {
                            self.update(id) {
                                $0.state = token.isCancelled ? .cancelled : .failed
                                $0.error = error.localizedDescription
                            }
                        }
                    }
                }
            }
            group.wait()
            DispatchQueue.main.async {
                self.finish(jobs.map { $0.0 })
            }
        }
    }

    private func startMergePDF(options: Options) {
        let indices = items.indices.filter { items[$0].state != .done }
        guard indices.count >= 2 else { return }
        busy = true
        message = ""
        let token = Cancellation()
        cancellation = token

        let ids = indices.map { items[$0].id }
        let urls = indices.map { items[$0].url }
        remember(urls)

        DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.main.async {
                for id in ids {
                    self.update(id) { $0.state = .converting; $0.error = nil; $0.progress = 0.05 }
                }
            }
            do {
                let mergedURL = try Engine.mergeToPDF(urls, options: options, cancellation: token) { progress in
                    DispatchQueue.main.async {
                        for id in ids {
                            self.update(id) { $0.progress = max($0.progress, progress) }
                        }
                    }
                }
                let outBytes = Int64((try? mergedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                DispatchQueue.main.async {
                    for id in ids {
                        self.update(id) {
                            $0.state = .done
                            $0.outputs = [mergedURL]
                            $0.outputBytes = outBytes
                            $0.outputExists = true
                            $0.progress = 1.0
                        }
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    for id in ids {
                        self.update(id) {
                            $0.state = token.isCancelled ? .cancelled : .failed
                            $0.error = error.localizedDescription
                        }
                    }
                }
            }
            DispatchQueue.main.async {
                self.finish(ids)
            }
        }
    }

    func update(_ id: UUID, _ edit: (inout QueueItem) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { edit(&items[i]) }
    }

    // MARK: - App Auto-Updater

    func checkForUpdates(interactive: Bool) {
        if interactive { updatingStatus = "Checking for updates…"; updateWindowSize(animated: true) }
        Updater.checkForUpdates { [weak self] result in
            guard let self else { return }
            self.updatingStatus = nil
            switch result {
            case .success(let update):
                if let update {
                    self.availableUpdate = update
                } else if interactive {
                    self.message = "Otherform \(Updater.currentVersion) is up to date."
                }
            case .failure:
                if interactive {
                    self.message = "Could not reach GitHub Releases. Check your connection and try again."
                }
            }
            self.updateWindowSize(animated: true)
        }
    }

    func installAvailableUpdate() {
        guard !busy, updatingStatus == nil, let update = availableUpdate else { return }
        Updater.downloadAndInstall(update, status: { [weak self] text in
            self?.updatingStatus = text
            self?.updateWindowSize(animated: true)
        }) { [weak self] result in
            guard let self else { return }
            self.updatingStatus = nil
            if case .failure(let error) = result {
                self.availableUpdate = nil
                self.message = "Update failed: \(error.localizedDescription)"
            }
            self.updateWindowSize(animated: true)
        }
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !busy else { return false }
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, _ in
                var url: URL?
                if let data = value as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else if let v = value as? URL { url = v }
                else if let s = value as? String { url = URL(string: s) }
                if let url { DispatchQueue.main.async { self.add([url]) } }
            }
        }
        return true
    }
}
