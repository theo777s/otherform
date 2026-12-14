import AppKit
import ImageIO
import Observation
import QuickLookUI
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Queue Model (Zero Disk I/O in View Body + Async Thumbnails + Size Delta)

struct QueueItem: Identifiable, Equatable {
    let id: UUID
    var url: URL
    var name: String
    var ext: String
    var family: Family
    var inputBytes: Int64
    var fileSizeText: String
    var icon: NSImage
    var sourceURL: URL? = nil
    var isPendingLink: Bool { sourceURL != nil }
    var isLoadingMetadata = false
    var linkHost: String? = nil
    var originalThumbnail: NSImage?
    var previews: [UUID: NSImage] = [:]
    var history = OutputHistory()
    var displayURL: URL { outputs.first ?? url }
    var thumbnail: NSImage? { preview(for: history.selection) ?? originalThumbnail }
    var outputs: [URL] { history.current?.files ?? [] }
    var outputBytes: Int64 { history.current?.bytes ?? 0 }

    func preview(for index: Int) -> NSImage? {
        if index == 0 { return originalThumbnail }
        guard (1...history.batches.count).contains(index) else { return nil }
        return previews[history.batches[index - 1].id]
    }

    mutating func setPreview(_ image: NSImage, for batchID: UUID?) {
        guard let batchID else {
            originalThumbnail = image
            return
        }
        guard history.batches.contains(where: { $0.id == batchID }) else { return }
        previews[batchID] = image
        if previews.count > 4 {
            let keep: Set<UUID>
            if history.selection > 0 {
                keep = Set((max(1, history.selection - 2)...history.selection).compactMap { index -> UUID? in
                    guard (1...history.batches.count).contains(index) else { return nil }
                    return history.batches[index - 1].id
                })
            } else {
                keep = Set(history.batches.suffix(3).map(\.id))
            }
            for key in Array(previews.keys) where !keep.contains(key) && key != batchID {
                previews.removeValue(forKey: key)
                if previews.count <= 4 { break }
            }
        }
    }
    var state: ItemState = .ready
    var progress: Double = 0.0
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

    init(linkURL: URL) {
        self.id = UUID()
        self.url = linkURL
        self.sourceURL = linkURL
        let cleanedHost = (linkURL.host ?? "link").replacingOccurrences(of: "www.", with: "")
        self.linkHost = cleanedHost
        self.name = cleanedHost
        self.ext = "LINK"
        self.family = .video
        self.inputBytes = 0
        self.fileSizeText = ""
        self.icon = NSWorkspace.shared.icon(for: .url)
        self.isLoadingMetadata = true
    }

    mutating func transitionToLocalFile(_ fileURL: URL) {
        self.sourceURL = nil
        self.isLoadingMetadata = false
        self.linkHost = nil
        self.url = fileURL
        self.name = fileURL.lastPathComponent
        self.ext = fileURL.pathExtension.uppercased()
        self.family = Engine.family(fileURL)
        let bytes = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        self.inputBytes = bytes
        self.fileSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        self.icon = NSWorkspace.shared.icon(forFile: fileURL.path)
        self.state = .ready
        self.progress = 0
        self.error = nil
    }

    var displaySize: String {
        if isPendingLink { return "—" }
        return outputs.isEmpty ? fileSizeText : ByteCountFormatter.string(fromByteCount: outputBytes, countStyle: .file)
    }

    var percentageChange: String? {
        guard inputBytes > 0, !outputs.isEmpty else { return nil }
        let percent = Int(round(Double(outputBytes - inputBytes) / Double(inputBytes) * 100))
        if percent < 0 { return "−\(abs(percent))%" }
        return percent > 0 ? "+\(percent)%" : "0%"
    }

    var sizeDeltaInfo: (text: String, smaller: Bool)? {
        guard state == .done, inputBytes > 0, outputBytes > 0 else { return nil }
        guard let change = percentageChange, change != "0%" else { return (displaySize, false) }
        return ("\(displaySize) (\(change))", outputBytes < inputBytes)
    }

    static func == (lhs: QueueItem, rhs: QueueItem) -> Bool {
        lhs.id == rhs.id && lhs.url == rhs.url && lhs.name == rhs.name && lhs.ext == rhs.ext
            && lhs.sourceURL == rhs.sourceURL && lhs.isLoadingMetadata == rhs.isLoadingMetadata
            && lhs.state == rhs.state && lhs.progress == rhs.progress
            && lhs.history == rhs.history
            && lhs.error == rhs.error && lhs.thumbnail === rhs.thumbnail
            && lhs.preview(for: max(0, lhs.history.selection - 1)) === rhs.preview(for: max(0, rhs.history.selection - 1))
            && lhs.preview(for: max(0, lhs.history.selection - 2)) === rhs.preview(for: max(0, rhs.history.selection - 2))
    }
}

// MARK: - App State & Parallel Conversion Orchestrator

@Observable
final class Model {
    static let mergePDFTargetID = "merge-pdf"
    static let mergeGIFTargetID = "merge-gif"
    static let mergeTIFFTargetID = "merge-tiff"

    static func isMergeTarget(_ id: String) -> Bool {
        id == mergePDFTargetID || id == mergeGIFTargetID || id == mergeTIFFTargetID
    }

    var items: [QueueItem] = [] {
        didSet {
            if oldValue.count != items.count || oldValue.first?.id != items.first?.id { sheetNumber = ""; completionCount = 0 }
        }
    }
    var choices: [Format] = []
    var target = "png"
    var quality = 85.0
    var maxDimension = 0
    var dpi = 144
    var firstPage = 1
    var lastPage = 0
    var firstFrame = false
    var spectrogram = false
    var stripMetadata = false
    var limitText = ""
    var limitUnit = 1000
    var allowResize = false
    var losslessWebP = false
    var sheetNumber = ""
    var completionSound = UserDefaults.standard.bool(forKey: "completionSound") {
        didSet { UserDefaults.standard.set(completionSound, forKey: "completionSound") }
    }
    var downloadQuality: DownloadQuality = DownloadQuality(rawValue: UserDefaults.standard.string(forKey: "downloadQuality") ?? "") ?? .best {
        didSet {
            guard downloadQuality != oldValue else { return }
            UserDefaults.standard.set(downloadQuality.rawValue, forKey: "downloadQuality")
        }
    }
    enum RepeatSource: String { case original, latest }
    var repeatSource = RepeatSource(rawValue: UserDefaults.standard.string(forKey: "repeatSource") ?? "") ?? .original {
        didSet {
            guard repeatSource != oldValue else { return }
            UserDefaults.standard.set(repeatSource.rawValue, forKey: "repeatSource")
            sheetNumber = ""
            refreshChoices()
        }
    }

    struct Input {
        let url: URL
        let bytes: Int64
        var family: Family { Engine.family(url) }
        var fileSizeText: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    }

    private(set) var familiesByTarget: [String: Set<Family>] = [:]
    private var targetsByExtension: [String: Set<String>] = [:]
    var hasConversions: Bool { items.contains { !$0.history.batches.isEmpty } }
    var hasPendingLinks: Bool { items.contains(where: \.isPendingLink) }
    var pendingLinkCount: Int { items.filter(\.isPendingLink).count }
    var hasLocalFiles: Bool { items.contains { !$0.isPendingLink } }
    var completionCount = 0
    var completionID = 0
    var completionIsDownload = false

    private func candidates(_ item: QueueItem) -> [Input] {
        let source = Input(url: item.url, bytes: item.inputBytes)
        guard let batch = item.history.batches.last, batch.reusable, let url = batch.files.first else { return [source] }
        let latest = Input(url: url, bytes: batch.bytes)
        return repeatSource == .latest ? [latest, source] : [source, latest]
    }

    func inputs(for item: QueueItem, target: String) -> [Input] {
        candidates(item).filter { input in
            if target == Self.mergePDFTargetID || target == Self.mergeTIFFTargetID {
                return input.family == .image || input.family == .pdf
            }
            if target == Self.mergeGIFTargetID {
                return input.family == .image
            }
            return targetsByExtension[input.url.pathExtension.lowercased()]?.contains(target) == true
        }
    }

    func activeInputs(for target: String) -> [Input] {
        items.compactMap { inputs(for: $0, target: target).first }
    }

    var activeFiles: [Input] { activeInputs(for: target) }
    var conversionHelp: String {
        let sources = activeFiles
        if sources.count == 1, let source = sources.first { return "Convert from " + source.url.lastPathComponent }
        return repeatSource == .latest ? "Prefer latest conversions, then originals" : "Prefer originals, then latest conversions"
    }
    var canLimit: Bool { !activeFiles.isEmpty && activeFiles.allSatisfy { Engine.supportsLimit($0.family, target) } }
    var limitKB: Int {
        guard canLimit, !limitText.isEmpty else { return 0 }
        guard let n = Double(limitText.replacingOccurrences(of: ",", with: ".")), n.isFinite,
              n * Double(limitUnit) >= 1, n * Double(limitUnit) <= 1_000_000_000 else { return -1 }
        return Int((n * Double(limitUnit)).rounded(.down))
    }
    var hasWorkbook: Bool { activeFiles.contains { $0.url.pathExtension.lowercased() == "xlsx" } }
    var invalidOptions: Bool { limitKB < 0 || (hasWorkbook && !sheetNumber.isEmpty && (Int(sheetNumber) ?? 0) < 1) }
    @ObservationIgnored private let recoveryKey = "unfinishedConversions"
    @ObservationIgnored private let thumbnailQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "local.otherform.thumbnails"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = 4
        return q
    }()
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
        if !batch.isEmpty && batch.allSatisfy({ $0.state == .done }) {
            completionIsDownload = false
            completionCount = Set(batch.flatMap(\.outputs)).count
            completionID += 1
            if completionSound { NSSound(named: "Pop")?.play() }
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
            $0.history.select(0)
        }
    }
    func reorder(_ source: UUID, to dest: UUID) {
        guard !busy, source != dest, let i = items.firstIndex(where: { $0.id == source }),
              let j = items.firstIndex(where: { $0.id == dest }) else { return }
        let moved = items.remove(at: i)
        items.insert(moved, at: j)
    }
    var outputDirectory: URL? = nil
    var busy = false
    var dropActive = false
    var selectedID: UUID? = nil
    var autoStartAfterLoad = false
    var pendingPasteCount = 0
    var isOptionsPopoverOpen = false
    var clearHoldProgress: Double = 0
    private var addedBatches: [[UUID]] = []
    @ObservationIgnored private var pasteGeneration = 0
    var canUndoAddition: Bool { !busy && !items.isEmpty }

    var poofBurst: ClearPoofBurst? = nil
    // Tile being moved by hand and its offset from its grid slot.
    enum ReorderStyle: String, CaseIterable { case live, system }
    /// Finder-style presentation of the queue: large thumbnails, or a tight list with columns.
    enum ViewMode: String, CaseIterable { case icons, list }
    var viewMode: ViewMode = ViewMode(rawValue: UserDefaults.standard.string(forKey: "viewMode") ?? "") ?? .icons {
        didSet {
            guard viewMode != oldValue else { return }
            UserDefaults.standard.set(viewMode.rawValue, forKey: "viewMode")
            updateWindowSize(animated: true)
        }
    }
    /// How a file tile is moved: `live` carries the tile itself; `system` uses a native drag image.
    var reorderStyle: ReorderStyle = ReorderStyle(rawValue: UserDefaults.standard.string(forKey: "reorderStyle") ?? "") ?? .live {
        didSet { UserDefaults.standard.set(reorderStyle.rawValue, forKey: "reorderStyle") }
    }
    var dragID: UUID? = nil
    var dragFrameInCanvas: CGRect = .zero
    var dragSettling: Bool = false
    @ObservationIgnored var dragToken: Int = 0
    @ObservationIgnored weak var canvasReferenceView: NSView?
    @ObservationIgnored weak var queueScrollView: NSScrollView?
    var message = ""
    var availableUpdate: ReleaseUpdate? = nil
    var availableToolUpdate: ToolUpdate? = nil
    var updatingStatus: String? = nil
    var toolStatus: ToolStatus? = nil
    var toolBannerDismissed = false
    var finderExtensionEnabled = false

    @ObservationIgnored var cancellation: Cancellation?
    @ObservationIgnored private var metadataCancellations: [UUID: Cancellation] = [:]
    @ObservationIgnored private var checkingToolUpdates = false
    @ObservationIgnored private var checkingAppUpdates = false
    // Files can arrive before the window exists (launch, Services, Finder), so
    // size it the moment it is attached; otherwise the canvas absorbs the error.
    @ObservationIgnored weak var window: NSWindow? {
        didSet { if window !== oldValue { updateWindowSize(animated: false) } }
    }

    var finished: Int { items.filter { $0.state == .done }.count }

    var shouldShowToolBanner: Bool {
        guard let status = toolStatus, !status.allReady, !toolBannerDismissed else { return false }
        return true
    }

    var hasActiveBanner: Bool {
        updatingStatus != nil || availableUpdate != nil || availableToolUpdate != nil || shouldShowToolBanner || !message.isEmpty
    }

    init() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Engine.writableImages
            _ = Engine.tool("soffice")
            _ = Engine.tool("iconutil")
            let status = DependencyManager.inspect()
            let finderOn = Self.checkFinderExtensionEnabled()
            DispatchQueue.main.async {
                self.toolStatus = status
                self.finderExtensionEnabled = finderOn
                self.refreshChoices()
            }
        }
        #if MOTION_PREVIEW
        // OTHERFORM_PREVIEW_FILES=a:b preloads the queue so a preview can be
        // inspected without dragging files in by hand.
        if let list = ProcessInfo.processInfo.environment["OTHERFORM_PREVIEW_FILES"] {
            let urls = list.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
            // OTHERFORM_PREVIEW_DELAY=seconds waits first, so the empty-to-loaded change can be watched.
            let delay = Double(ProcessInfo.processInfo.environment["OTHERFORM_PREVIEW_DELAY"] ?? "") ?? 0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.add(urls) }
        }
        #endif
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
        #if MOTION_PREVIEW
        message = "This action is unavailable in the preview."
        #else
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
        #endif
    }

    func refreshToolStatus() {
        DispatchQueue.global(qos: .userInitiated).async {
            Engine.clearToolCache()
            DependencyManager.clearVersionCache()
            let status = DependencyManager.inspect()
            DispatchQueue.main.async {
                self.toolStatus = status
                self.toolBannerDismissed = false
                self.refreshChoices()
            }
        }
    }

    func refreshChoices() {
        // Cache capabilities once per extension. No filesystem access in the view body.
        let active = items.filter { !$0.isPendingLink }
        var cache: [String: Set<String>] = [:]
        for item in active {
            for input in candidates(item) {
                let ext = input.url.pathExtension.lowercased()
                if cache[ext] == nil { cache[ext] = Set(Engine.targets(input.url).map(\.id)) }
            }
        }
        targetsByExtension = cache
        var common = Set(Engine.formats.map(\.id))
        var families: [String: Set<Family>] = [:]
        var seen = Set<[String]>()
        for item in active {
            let extensions = candidates(item).map { $0.url.pathExtension.lowercased() }
            guard seen.insert(extensions).inserted else { continue }
            var available = Set<String>()
            for input in candidates(item) {
                let ids = cache[input.url.pathExtension.lowercased()] ?? []
                let family = input.family
                for id in ids.subtracting(available) { families[id, default: []].insert(family) }
                available.formUnion(ids)
            }
            common.formIntersection(available)
        }
        familiesByTarget = families
        var list = (active.isEmpty || hasPendingLinks) ? [] : Engine.formats.filter { common.contains($0.id) }
        if !hasPendingLinks && active.count >= 2 && active.allSatisfy({ !inputs(for: $0, target: Self.mergePDFTargetID).isEmpty }) {
            list.append(Format(id: Self.mergePDFTargetID, name: "Merge into a single PDF", family: .pdf))
            list.append(Format(id: Self.mergeTIFFTargetID, name: "Merge into a multi-page TIFF", family: .image))
        }
        if !hasPendingLinks && active.count >= 2 && active.allSatisfy({ !inputs(for: $0, target: Self.mergeGIFTargetID).isEmpty }) {
            list.append(Format(id: Self.mergeGIFTargetID, name: "Combine into an animated GIF", family: .image))
        }
        let choicesChanged = choices.map(\.id) != list.map(\.id) || items.isEmpty
        choices = list
        if !choices.contains(where: { $0.id == target }) {
            target = choices.first?.id ?? ""
        }
        if choicesChanged {
            measuredContentHeight = 0
        }
        updateWindowSize(animated: true)
    }

    func handleScreenChange() {
        measuredContentHeight = 0
        updateWindowSize(animated: false)
    }

    func updateWindowSize(animated: Bool) {
        guard let window else { return }
        let width: CGFloat = 560
        let bannerH: CGFloat = hasActiveBanner ? 44 : 0
        let targetHeight: CGFloat
        if items.isEmpty {
            targetHeight = 360 + bannerH
        } else {
            // Loaded content sizes itself (files, honeycomb format rows, actions); once measured it wins over
            // this exact formula, and retargeting keeps in-flight animations from leaving a chin.
            targetHeight = measuredContentHeight > 0 ? measuredContentHeight : 40 + fileCanvasHeight + bannerH + 10 + 34 + 12
        }

        let current = window.frame
        let screen = window.screen?.visibleFrame ?? current
        let maxHeight = max(320, screen.height - 24)
        let clampedHeight = min(targetHeight, maxHeight)
        let newOriginX = max(screen.minX, min(current.origin.x, screen.maxX - width))
        let newOriginY = max(screen.minY, min(current.maxY, screen.maxY) - clampedHeight)
        let newFrame = NSRect(x: newOriginX, y: newOriginY, width: width, height: clampedHeight)

        if resizing
            && abs(activeTargetHeight - clampedHeight) < 0.5
            && abs(current.width - width) < 1
            && abs(current.origin.x - newOriginX) < 1 {
            return
        }
        if !resizing
            && abs(current.height - clampedHeight) < 0.5
            && abs(current.width - width) < 1
            && abs(current.origin.x - newOriginX) < 1
            && abs(current.origin.y - newOriginY) < 1 {
            return
        }

        let shouldAnimate = (animated || resizing) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        resizeGeneration &+= 1
        let gen = resizeGeneration
        activeTargetHeight = clampedHeight

        if shouldAnimate {
            resizing = true
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = animated ? 0.24 : 0.16
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.85, 0.28, 1)
                window.animator().setFrame(newFrame, display: true)
            } completionHandler: { [weak self] in
                guard let self, self.resizeGeneration == gen else { return }
                self.resizing = false
                let expected = self.items.isEmpty ? (360 + (self.hasActiveBanner ? 44 : 0)) : (self.measuredContentHeight > 0 ? self.measuredContentHeight : self.activeTargetHeight)
                if abs(window.frame.height - min(expected, maxHeight)) >= 1 {
                    self.updateWindowSize(animated: false)
                }
            }
        } else {
            resizing = false
            window.setFrame(newFrame, display: true)
        }
    }

    /// Icons: one or two rows of tiles with the 12 pt inset on every side.
    /// List: header plus up to eight rows (and the Add row), then it scrolls.
    /// Bounds viewport height first on short displays so the entire format chip grid stays visible.
    func fileViewportHeight(forVisibleHeight visibleH: CGFloat?) -> CGFloat {
        let natural: CGFloat
        switch viewMode {
        case .icons:
            let rows = min(2, max(1, Int(ceil(Double(items.count + 1) / 4.0))))
            natural = CGFloat(rows) * QueueGeometry.tileHeight + CGFloat(rows - 1) * 10 + 2 * QueueGeometry.inset
        case .list:
            let rows = min(8, items.count + 1)
            natural = QueueGeometry.listHeader + CGFloat(rows) * QueueGeometry.rowHeight + QueueGeometry.inset + 6
        }
        guard let visibleH, visibleH > 0 else { return natural }
        let chipRows = (choices.isEmpty || hasPendingLinks) ? 0 : Int(ceil(Double(choices.count) / 6.0))
        let formatsH: CGFloat = chipRows == 0 ? 0 : 1 + 10 + CGFloat(chipRows) * 33 + CGFloat(chipRows - 1) * 7 + QueueGeometry.inset
        let chromeH: CGFloat = 40 + (hasActiveBanner ? 44 : 0) + 10 + 34 + 12 + 24
        let available = max(76, visibleH - chromeH - formatsH)
        return min(natural, available)
    }

    var fileViewportHeight: CGFloat {
        fileViewportHeight(forVisibleHeight: window?.screen?.visibleFrame.height)
    }

    /// The whole canvas: file rows, divider, then every honeycomb format row (matches HoneycombCapsuleLayout exactly).
    var fileCanvasHeight: CGFloat {
        let rows = choices.isEmpty ? 0 : Int(ceil(Double(choices.count) / 6.0))
        let formats: CGFloat = rows == 0 ? 0 : 1 + 10 + CGFloat(rows) * 33 + CGFloat(rows - 1) * 7 + QueueGeometry.inset
        return fileViewportHeight + formats
    }

    @ObservationIgnored private var resizing = false
    @ObservationIgnored private var resizeGeneration = 0
    @ObservationIgnored private var activeTargetHeight: CGFloat = 0
    @ObservationIgnored private var measuredContentHeight: CGFloat = 0

    /// The loaded window content reports its natural height and the window follows it.
    func contentDidLayout(height: CGFloat) {
        guard !items.isEmpty else { measuredContentHeight = 0; return }
        guard abs(height - measuredContentHeight) >= 0.5 else { return }
        let jump = abs(height - measuredContentHeight)
        measuredContentHeight = height
        updateWindowSize(animated: jump > 6 || resizing)
    }

    func add(_ urls: [URL]) {
        if busy {
            message = "Wait for this batch to finish before adding files."
            return
        }
        let previousCount = items.count
        var added: [QueueItem] = []
        for url in urls where url.isFileURL {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                message = "Folders are not added. Select the files inside them."
                continue
            }
            if let index = items.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                if items[index].state != .ready {
                    let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    items[index].inputBytes = bytes
                    items[index].fileSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                    resetItem(items[index].id)
                    added.append(items[index])
                }
            } else {
                let item = QueueItem(url: url)
                items.append(item)
                added.append(item)
            }
        }
        recordAddition(items.dropFirst(previousCount).map(\.id))
        if selectedID == nil, let first = added.first {
            selectedID = first.id
        }
        refreshChoices()
        if choices.isEmpty && !items.isEmpty && !hasPendingLinks {
            message = "No shared output format. Convert these files separately."
        }
        // Every kind gets a real preview, as in Finder: video frames, PDF pages, documents, audio artwork.
        for item in added {
            loadThumbnail(for: item.id, url: item.url, batchID: nil)
        }
    }

    private func loadThumbnail(for id: UUID, url: URL, batchID: UUID?) {
        // Quick Look renders what Finder shows; 96 pt at 2x covers the 80 pt tile and the list icon.
        let scale = window?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96),
                                                   scale: scale, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            if let image = rep?.nsImage {
                DispatchQueue.main.async { self?.update(id) { $0.setPreview(image, for: batchID) } }
            } else {
                self?.loadImageThumbnail(for: id, url: url, batchID: batchID)
            }
        }
    }

    /// Fallback for images Quick Look declines (and SVG on older systems).
    private func loadImageThumbnail(for id: UUID, url: URL, batchID: UUID?) {
        thumbnailQueue.addOperation { [weak self] in
            var thumb: NSImage?
            if url.pathExtension.lowercased() == "svg" {
                thumb = NSImage(contentsOf: url)
            } else if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 192,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
            guard let thumb else { return }
            DispatchQueue.main.async {
                self?.update(id) { $0.setPreview(thumb, for: batchID) }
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
        let stamp = Self.clipboardFormatter.string(from: Date()) + "-" + UUID().uuidString.prefix(6)

        // 2. Copied image or screenshot (read pasteboard on main, encode/write off main)
        if let pngData = pb.data(forType: .png) {
            pendingPasteCount += 1
            let gen = pasteGeneration
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                let dest = cacheDir.appendingPathComponent("Clipboard-\(stamp).png")
                let wrote = (try? pngData.write(to: dest)) != nil
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingPasteCount = max(0, self.pendingPasteCount - 1)
                    if self.pasteGeneration != gen {
                        if wrote { try? FileManager.default.removeItem(at: dest) }
                        return
                    }
                    if wrote { self.add([dest]) }
                    self.maybeRunAutoStart()
                }
            }
            return
        }
        if let tiffData = pb.data(forType: .tiff) {
            pendingPasteCount += 1
            let gen = pasteGeneration
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let rep = NSBitmapImageRep(data: tiffData),
                      let pngData = rep.representation(using: .png, properties: [:]) else {
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.pendingPasteCount = max(0, self.pendingPasteCount - 1)
                        guard self.pasteGeneration == gen else { return }
                        self.message = "Could not read image from the clipboard."
                        self.maybeRunAutoStart()
                    }
                    return
                }
                try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                let dest = cacheDir.appendingPathComponent("Clipboard-\(stamp).png")
                let wrote = (try? pngData.write(to: dest)) != nil
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingPasteCount = max(0, self.pendingPasteCount - 1)
                    if self.pasteGeneration != gen {
                        if wrote { try? FileManager.default.removeItem(at: dest) }
                        return
                    }
                    if wrote { self.add([dest]) }
                    self.maybeRunAutoStart()
                }
            }
            return
        }

        // 3. Copied web link (X/Twitter, YouTube, Instagram, TikTok, Vimeo, direct media)
        if let text = pb.string(forType: .string), let webURL = LinkDownloader.extractWebURL(from: text) {
            addLink(webURL)
            return
        }

        // 4. Copied text (auto-detect JSON, CSV, Markdown, or plain TXT off main)
        if let rawText = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawText.isEmpty {
            pendingPasteCount += 1
            let gen = pasteGeneration
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let ext: String
                if (rawText.hasPrefix("{") || rawText.hasPrefix("[")),
                   (try? JSONSerialization.jsonObject(with: Data(rawText.utf8))) != nil {
                    ext = "json"
                } else if rawText.contains(",") && rawText.contains("\n") && !rawText.hasPrefix("#") {
                    ext = "csv"
                } else if rawText.hasPrefix("# ") || rawText.contains("\n## ") || rawText.contains("```") {
                    ext = "md"
                } else {
                    ext = "txt"
                }
                try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                let dest = cacheDir.appendingPathComponent("Clipboard-\(stamp).\(ext)")
                let wrote = (try? rawText.write(to: dest, atomically: true, encoding: .utf8)) != nil
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingPasteCount = max(0, self.pendingPasteCount - 1)
                    if self.pasteGeneration != gen {
                        if wrote { try? FileManager.default.removeItem(at: dest) }
                        return
                    }
                    if wrote { self.add([dest]) }
                    self.maybeRunAutoStart()
                }
            }
            return
        }

        message = "Nothing convertible found on the clipboard."
    }

    private static let clipboardFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f
    }()

    // MARK: - Quick Look Preview

    /// Consistently resolves the surviving file URL(s) for the currently viewed version across
    /// Quick Look, Reveal in Finder, and drag-out. If the viewed export was deleted, walks surviving
    /// versions before falling back to the original and triggers a background history refresh.
    func resolvedActionURLs(for id: UUID) -> [URL] {
        guard let item = items.first(where: { $0.id == id }), !item.isPendingLink else { return [] }
        let fm = FileManager.default
        if item.history.selection > 0 {
            let current = item.outputs.filter { fm.fileExists(atPath: $0.path) }
            if !current.isEmpty { return current }
            verifyOutputExistence(for: id)
            // Match OutputHistory.checked(): fall back to the newest surviving version.
            for idx in stride(from: item.history.batches.count, through: 1, by: -1) where idx != item.history.selection {
                let surviving = item.history.batches[idx - 1].files.filter { fm.fileExists(atPath: $0.path) }
                if !surviving.isEmpty { return surviving }
            }
        }
        return fm.fileExists(atPath: item.url.path) ? [item.url] : []
    }

    var quickLookTargetURL: URL? {
        guard !items.isEmpty else { return nil }
        let item = items.first(where: { $0.id == selectedID }) ?? items.first
        guard let item else { return nil }
        return resolvedActionURLs(for: item.id).first
    }

    func selectVersion(_ index: Int, for id: UUID) {
        guard !busy, let item = items.first(where: { $0.id == id }),
              (0...item.history.batches.count).contains(index) else { return }
        selectedID = id
        update(id) { $0.history.select(index) }
        refreshPreview(id)
        verifyOutputExistence(for: id)
    }

    private func refreshPreview(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        // Populate the visible stack window (current version + up to 2 receding layers).
        let sel = item.history.selection
        if sel > 0 {
            for index in stride(from: sel, through: max(1, sel - 2), by: -1) {
                let batch = item.history.batches[index - 1]
                if item.previews[batch.id] == nil, let url = batch.files.first {
                    loadThumbnail(for: id, url: url, batchID: batch.id)
                }
            }
        }
        if selectedID == id, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.reloadData()
        }
    }

    private func completed(_ id: UUID, files: [URL], bytes: Int64, merged: Bool = false) {
        update(id) {
            $0.history.record(files, bytes: bytes, merged: merged)
            let validIDs = Set($0.history.batches.map(\.id))
            $0.previews = $0.previews.filter { validIDs.contains($0.key) }
            $0.state = .done
            $0.progress = 1
        }
        refreshPreview(id)
    }

    func verifyOutputExistence(for id: UUID? = nil) {
        let snapshots = items.compactMap { item -> (UUID, OutputHistory)? in
            guard !item.history.batches.isEmpty, id == nil || item.id == id else { return nil }
            return (item.id, item.history)
        }
        guard !snapshots.isEmpty else { return }
        thumbnailQueue.addOperation { [weak self] in
            let changes = snapshots.compactMap { key, previous -> (UUID, OutputHistory, OutputHistory)? in
                let checked = previous.checked()
                return checked == previous ? nil : (key, previous, checked)
            }
            guard !changes.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                var needsRefresh = false
                for (key, previous, checked) in changes {
                    guard let i = self.items.firstIndex(where: { $0.id == key }),
                          self.items[i].history == previous else { continue }
                    needsRefresh = true
                    self.items[i].history = checked
                    self.items[i].previews = self.items[i].previews.filter { entry in
                        checked.batches.contains { $0.id == entry.key }
                    }
                    if checked.batches.isEmpty && self.items[i].state == .done {
                        self.resetItem(key)
                    }
                    self.refreshPreview(key)
                }
                if needsRefresh && !self.busy { self.refreshChoices() }
            }
        }
    }

    func revealOutputs(for id: UUID) {
        let urls = resolvedActionURLs(for: id)
        if !urls.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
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

    private func recordAddition(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        addedBatches.append(ids)
    }

    private func pruneAdditions() {
        let live = Set(items.map(\.id))
        addedBatches = addedBatches.map { $0.filter(live.contains) }.filter { !$0.isEmpty }
    }

    private func tileOrigins(for ids: Set<UUID>) -> [CGPoint] {
        let canvas = canvasReferenceView
        let doc = queueScrollView?.documentView
        let width = doc?.bounds.width ?? canvas?.bounds.width ?? 532
        let top = viewMode == .list ? QueueGeometry.listHeader : 0
        let bottom = fileViewportHeight
        return items.indices.compactMap { index in
            guard ids.contains(items[index].id) else { return nil }
            var frame = viewMode == .list
                ? QueueGeometry.listRowFrame(index: index, containerWidth: width)
                : QueueGeometry.iconSlotFrame(index: index, containerWidth: width)
            if let canvas, let doc, canvas.window === doc.window, canvas.window != nil {
                if !doc.isFlipped { frame.origin.y = doc.bounds.height - frame.maxY }
                frame = canvas.convert(frame, from: doc)
            } else {
                frame.origin.y += top - (queueScrollView?.contentView.bounds.minY ?? 0)
            }
            guard frame.maxY > top, frame.minY < bottom else { return nil }
            let clampedY = min(max(frame.midY, top + 12), max(top + 12, bottom - 12))
            return CGPoint(x: frame.midX, y: clampedY)
        }
    }

    func undoLastAdded() {
        guard !busy, !items.isEmpty else { return }
        pasteGeneration &+= 1
        autoStartAfterLoad = false
        var targetIDs: Set<UUID>?
        while let batch = addedBatches.popLast() {
            let ids = Set(batch)
            if items.contains(where: { ids.contains($0.id) }) {
                targetIDs = ids
                break
            }
        }
        if targetIDs == nil, let last = items.last {
            targetIDs = [last.id]
        }
        guard let ids = targetIDs else { return }
        poofBurst = ClearPoofBurst(origins: tileOrigins(for: ids))
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        for id in ids { metadataCancellations.removeValue(forKey: id)?.cancel() }
        items.removeAll { ids.contains($0.id) }
        pruneAdditions()
        if let selectedID, ids.contains(selectedID) { self.selectedID = items.first?.id }
        if items.isEmpty {
            limitText = ""
            losslessWebP = false
            allowResize = false
        }
        message = ""
        refreshChoices()
    }

    func removeItem(_ id: UUID) {
        metadataCancellations.removeValue(forKey: id)?.cancel()
        items.removeAll { $0.id == id }
        pruneAdditions()
        if items.isEmpty {
            limitText = ""
            losslessWebP = false
            allowResize = false
            autoStartAfterLoad = false
        }
        if selectedID == id { selectedID = items.first?.id }
        message = ""
        refreshChoices()
        if !items.isEmpty { maybeRunAutoStart() }
    }

    func clearCompleted() {
        items.removeAll { $0.state == .done }
        pruneAdditions()
        if let sel = selectedID, !items.contains(where: { $0.id == sel }) {
            selectedID = items.first?.id
        }
        message = ""
        refreshChoices()
    }

    func clearAll() {
        pasteGeneration &+= 1
        for token in metadataCancellations.values { token.cancel() }
        metadataCancellations.removeAll()
        addedBatches.removeAll()
        autoStartAfterLoad = false
        limitText = ""
        allowResize = false
        losslessWebP = false
        items.removeAll()
        selectedID = nil
        message = ""
        refreshChoices()
    }

    func triggerPrimaryAction() {
        guard !busy, updatingStatus == nil else { return }
        if pendingPasteCount > 0 || items.contains(where: \.isLoadingMetadata) {
            autoStartAfterLoad = true
            return
        }
        guard !items.isEmpty else { return }
        start()
    }

    func maybeRunAutoStart() {
        guard autoStartAfterLoad, !busy, pendingPasteCount == 0,
              !items.contains(where: \.isLoadingMetadata) else { return }
        autoStartAfterLoad = false
        guard !items.isEmpty else { return }
        start()
    }

    func triggerPoofClearAll() {
        let origins = tileOrigins(for: Set(items.map(\.id)))
        poofBurst = ClearPoofBurst(origins: origins)
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        clearHoldProgress = 0
        autoStartAfterLoad = false
        clearAll()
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
        guard !busy, updatingStatus == nil, !items.isEmpty else { return }
        if let id, let item = items.first(where: { $0.id == id }), item.isPendingLink {
            startDownloads(only: id)
            return
        }
        if hasPendingLinks {
            startDownloads(only: nil)
            return
        }
        guard !target.isEmpty, !invalidOptions else { return }
        if id != nil && Self.isMergeTarget(target) { return }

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

        if Self.isMergeTarget(target) {
            startMerge(target: target, options: options)
            return
        }

        // Only the per-file menu scopes a conversion. The primary action always runs the whole list.
        let indices = items.indices.filter { id == nil || items[$0].id == id }
        let jobs = indices.map { (items[$0].id, items[$0].url, inputs(for: items[$0], target: target).map(\.url)) }
        guard !jobs.isEmpty, jobs.allSatisfy({ !$0.2.isEmpty }) else {
            message = "Choose an output format supported by every file in the list."
            return
        }
        completionCount = 0
        for index in indices { items[index].state = .ready }
        busy = true
        message = ""
        let token = Cancellation()
        cancellation = token

        let jobIDs = Set(jobs.map { $0.0 })
        remember(indices.map { items[$0].url })
        let selectedTarget = target

        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated

        DispatchQueue.global(qos: .userInitiated).async {
            queue.maxConcurrentOperationCount = Engine.parallelism(jobs.flatMap { $0.2 })
            let group = DispatchGroup()
            for (id, originalURL, sources) in jobs {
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
                        let url = try Self.readableInput(sources)
                        var itemOptions = options
                        itemOptions.namingSource = originalURL
                        let outputs = try Engine.convert(url, to: selectedTarget, options: itemOptions, cancellation: token) { progress in
                            DispatchQueue.main.async {
                                self.update(id) { $0.progress = max($0.progress, progress) }
                            }
                        }
                        let totalOut = outputs.reduce(Int64(0)) { sum, outURL in
                            sum + Int64((try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        }
                        DispatchQueue.main.async {
                            self.completed(id, files: outputs, bytes: totalOut)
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

    private static func readableInput(_ sources: [URL]) throws -> URL {
        guard let url = sources.first(where: { FileManager.default.isReadableFile(atPath: $0.path) }) else {
            throw OtherformError("No compatible source is available. Restore the original or its latest conversion.")
        }
        return url
    }

    private func startMerge(target mergeTarget: String, options: Options) {
        let indices = items.indices
        guard indices.count >= 2 else { return }
        completionCount = 0
        for index in indices { items[index].state = .ready }
        busy = true
        message = ""
        let token = Cancellation()
        cancellation = token

        let ids = indices.map { items[$0].id }
        let sources = indices.map { inputs(for: items[$0], target: mergeTarget).map(\.url) }
        let originalFirst = items[indices[0]].url
        remember(indices.map { items[$0].url })

        DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.main.async {
                for id in ids {
                    self.update(id) { $0.state = .converting; $0.error = nil; $0.progress = 0.05 }
                }
            }
            do {
                let urls = try sources.map(Self.readableInput)
                var mergeOptions = options
                mergeOptions.namingSource = originalFirst
                let progressHandler: (Double) -> Void = { progress in
                    DispatchQueue.main.async {
                        for id in ids {
                            self.update(id) { $0.progress = max($0.progress, progress) }
                        }
                    }
                }
                let mergedURL: URL
                switch mergeTarget {
                case Self.mergeGIFTargetID:
                    mergedURL = try Engine.mergeToGIF(urls, options: mergeOptions, cancellation: token, progress: progressHandler)
                case Self.mergeTIFFTargetID:
                    mergedURL = try Engine.mergeToTIFF(urls, options: mergeOptions, cancellation: token, progress: progressHandler)
                default:
                    mergedURL = try Engine.mergeToPDF(urls, options: mergeOptions, cancellation: token, progress: progressHandler)
                }
                let outBytes = Int64((try? mergedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                DispatchQueue.main.async {
                    for id in ids {
                        self.completed(id, files: [mergedURL], bytes: outBytes, merged: true)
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

    // MARK: - Queue-Native Web Link Download (yt-dlp + Bundled FFmpeg)

    func addLink(_ url: URL) {
        if busy {
            message = "Wait for this batch to finish before adding links."
            return
        }
        let normalized = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        if items.contains(where: { $0.sourceURL?.absoluteString == normalized }) {
            return
        }
        let item = QueueItem(linkURL: url)
        items.append(item)
        recordAddition([item.id])
        if selectedID == nil { selectedID = item.id }
        message = ""
        refreshChoices()
        fetchLinkMetadata(for: item.id, url: url)
    }

    private func fetchLinkMetadata(for id: UUID, url: URL) {
        let token = Cancellation()
        metadataCancellations[id] = token
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<LinkMetadata, Error>
            do {
                result = .success(try LinkDownloader.fetchMetadata(url, cancellation: token))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if self.metadataCancellations[id] === token {
                    self.metadataCancellations.removeValue(forKey: id)
                }
                switch result {
                case .failure(let error):
                    self.update(id) {
                        guard $0.isPendingLink else { return }
                        $0.isLoadingMetadata = false
                        if !token.isCancelled {
                            $0.error = error.localizedDescription
                        }
                    }
                    self.maybeRunAutoStart()
                case .success(let meta):
                    self.update(id) {
                        guard $0.isPendingLink else { return }
                        if !meta.title.isEmpty { $0.name = meta.title }
                        if !meta.host.isEmpty { $0.linkHost = meta.host }
                        if let ext = meta.ext, !ext.isEmpty { $0.ext = ext.uppercased() }
                        $0.error = nil
                        $0.isLoadingMetadata = false
                    }
                    self.maybeRunAutoStart()
                    if let thumbURL = meta.thumbnailURL {
                        URLSession.shared.dataTask(with: thumbURL) { data, _, _ in
                            guard let data, let image = NSImage(data: data) else { return }
                            DispatchQueue.main.async {
                                self.update(id) {
                                    guard $0.isPendingLink || $0.originalThumbnail == nil else { return }
                                    $0.originalThumbnail = image
                                }
                            }
                        }.resume()
                    }
                }
            }
        }
    }

    func completeLinkDownload(for id: UUID, files: [URL]) {
        guard let index = items.firstIndex(where: { $0.id == id }), let first = files.first else { return }
        items[index].transitionToLocalFile(first)
        loadThumbnail(for: id, url: first, batchID: nil)
        let extras = Array(files.dropFirst())
        if !extras.isEmpty {
            let newItems = extras.map { QueueItem(url: $0) }
            items.insert(contentsOf: newItems, at: index + 1)
            for extra in newItems {
                loadThumbnail(for: extra.id, url: extra.url, batchID: nil)
            }
        }
    }

    private func startDownloads(only id: UUID?) {
        let jobs = items.compactMap { item -> (UUID, URL)? in
            guard let source = item.sourceURL, id == nil || item.id == id else { return nil }
            return (item.id, source)
        }
        guard !jobs.isEmpty else { return }

        for (itemID, _) in jobs {
            metadataCancellations.removeValue(forKey: itemID)?.cancel()
            update(itemID) { $0.state = .ready; $0.error = nil; $0.progress = 0 }
        }

        let destDir = outputDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let quality = downloadQuality
        let strip = stripMetadata
        let token = Cancellation()
        cancellation = token
        completionCount = 0
        completionIsDownload = false
        busy = true
        message = ""

        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2

        DispatchQueue.global(qos: .userInitiated).async {
            let group = DispatchGroup()
            let lock = NSLock()
            var downloadedFiles = 0
            var anyFailed = false

            for (itemID, sourceURL) in jobs {
                group.enter()
                queue.addOperation {
                    defer { group.leave() }
                    if token.isCancelled {
                        DispatchQueue.main.async {
                            self.update(itemID) { $0.state = .cancelled; $0.error = nil; $0.progress = 0 }
                        }
                        return
                    }
                    DispatchQueue.main.async {
                        self.update(itemID) { $0.state = .converting; $0.error = nil; $0.progress = 0.02 }
                    }
                    do {
                        let files = try LinkDownloader.download(
                            sourceURL,
                            to: destDir,
                            quality: quality,
                            stripMetadata: strip,
                            cancellation: token
                        ) { fraction in
                            DispatchQueue.main.async {
                                guard self.cancellation === token else { return }
                                if let fraction {
                                    self.update(itemID) { $0.progress = max($0.progress, fraction) }
                                }
                            }
                        }
                        lock.lock(); downloadedFiles += files.count; lock.unlock()
                        DispatchQueue.main.async {
                            self.completeLinkDownload(for: itemID, files: files)
                        }
                    } catch {
                        lock.lock(); if !token.isCancelled { anyFailed = true }; lock.unlock()
                        DispatchQueue.main.async {
                            self.update(itemID) {
                                $0.state = token.isCancelled ? .cancelled : .failed
                                $0.error = error.localizedDescription
                                $0.progress = 0
                            }
                        }
                    }
                }
            }
            group.wait()
            DispatchQueue.main.async {
                lock.lock()
                let total = downloadedFiles
                let failed = anyFailed
                lock.unlock()
                if total > 0 && !failed && !token.isCancelled {
                    self.completionIsDownload = true
                    self.completionCount = total
                    self.completionID += 1
                    if self.completionSound { NSSound(named: "Pop")?.play() }
                } else if failed {
                    self.message = "Some downloads failed. Click the warning for details or retry."
                }
                self.busy = false
                self.cancellation = nil
                self.refreshChoices()
            }
        }
    }

    func checkForToolUpdates(interactive: Bool) {
        #if MOTION_PREVIEW
        if interactive { message = "This action is unavailable in the preview." }
        #else
        if interactive {
            guard !busy, updatingStatus == nil else { return }
            message = ""
            updatingStatus = "Checking for tool updates…"
            updateWindowSize(animated: true)
        } else {
            guard !checkingToolUpdates else { return }
            if let last = UserDefaults.standard.object(forKey: "lastToolUpdateCheck") as? Date,
               Date().timeIntervalSince(last) < 86_400 {
                return
            }
        }
        checkingToolUpdates = true
        DependencyManager.checkForAllToolUpdates { [weak self] result in
            guard let self else { return }
            self.checkingToolUpdates = false
            if interactive { self.updatingStatus = nil }
            switch result {
            case .success(let update):
                UserDefaults.standard.set(Date(), forKey: "lastToolUpdateCheck")
                if let update {
                    self.availableToolUpdate = update
                } else if interactive {
                    self.message = "All tools (FFmpeg, WebP, yt-dlp) are up to date."
                }
            case .failure:
                if interactive {
                    self.message = "Could not check tool updates. Check your connection and try again."
                }
            }
            self.updateWindowSize(animated: true)
        }
        #endif
    }

    func installAvailableToolUpdate() {
        guard let update = availableToolUpdate else { return }
        availableToolUpdate = nil
        let bundled = update.bundledNames
        if update.hasYTDLP {
            updateYTDLP(interactive: true, bundledNote: bundled.isEmpty ? nil : "\(bundled.joined(separator: " & ")) update with the next Otherform release.")
        } else if !bundled.isEmpty {
            if availableUpdate != nil {
                installAvailableUpdate()
            } else {
                checkForUpdates(interactive: true)
            }
        }
    }

    func updateYTDLP(interactive: Bool, bundledNote: String? = nil) {
        guard !busy, updatingStatus == nil else { return }
        if interactive {
            updatingStatus = "Checking yt-dlp…"
            updateWindowSize(animated: true)
        }
        DependencyManager.updateYTDLP(status: { [weak self] text in
            if interactive {
                self?.updatingStatus = text
                self?.updateWindowSize(animated: true)
            }
        }) { [weak self] result in
            guard let self else { return }
            self.updatingStatus = nil
            switch result {
            case .success(.updated(let version)):
                self.refreshToolStatus()
                if interactive {
                    self.message = bundledNote.map { "Updated yt-dlp to \(version). \($0)" } ?? "Updated yt-dlp to \(version)."
                }
            case .success(.alreadyLatest(let version)):
                if interactive {
                    self.message = bundledNote.map { "yt-dlp \(version) is up to date. \($0)" } ?? "yt-dlp \(version) is up to date."
                }
            case .failure(let error):
                if interactive { self.message = error.localizedDescription }
            }
            self.updateWindowSize(animated: true)
        }
    }

    // MARK: - App Auto-Updater

    func checkForUpdates(interactive: Bool) {
        #if MOTION_PREVIEW
        if interactive { message = "This action is unavailable in the preview." }
        #else
        if interactive {
            guard !busy, updatingStatus == nil else { return }
            message = ""
            updatingStatus = "Checking for updates…"
            updateWindowSize(animated: true)
        } else {
            guard !checkingAppUpdates else { return }
            if let last = UserDefaults.standard.object(forKey: "lastAppUpdateCheck") as? Date,
               Date().timeIntervalSince(last) < 86_400 {
                return
            }
        }
        checkingAppUpdates = true
        Updater.checkForUpdates { [weak self] result in
            guard let self else { return }
            self.checkingAppUpdates = false
            if interactive { self.updatingStatus = nil }
            switch result {
            case .success(let update):
                UserDefaults.standard.set(Date(), forKey: "lastAppUpdateCheck")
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
        #endif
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
        // A tile dropped back on its own window is a finished reorder, not a new file.
        if dragID != nil { return true }
        guard !busy else { return false }
        let group = DispatchGroup()
        var files = [URL?](repeating: nil, count: providers.count)
        for (index, provider) in providers.enumerated() {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, _ in
                    var url: URL?
                    if let data = value as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                    else if let v = value as? URL { url = v }
                    else if let s = value as? String { url = URL(string: s) }
                    let result = url
                    DispatchQueue.main.async {
                        files[index] = result
                        group.leave()
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { value, _ in
                    var url: URL?
                    if let data = value as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                    else if let v = value as? URL { url = v }
                    else if let s = value as? String { url = LinkDownloader.extractWebURL(from: s) }
                    if let url, let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") {
                        DispatchQueue.main.async { self.addLink(url) }
                    }
                }
            }
        }
        group.notify(queue: .main) {
            let urls = files.compactMap { $0 }
            if !urls.isEmpty { self.add(urls) }
        }
        return true
    }
}
