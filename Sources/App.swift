import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Queue Model (Zero Disk I/O in View Body + Async Thumbnails)

struct QueueItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let name: String
    let ext: String
    let family: Family
    let fileSizeText: String
    let icon: NSImage
    var thumbnail: NSImage? = nil
    var state: ItemState = .ready
    var progress: Double = 0.0
    var outputs: [URL] = []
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
        self.fileSizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        self.icon = NSWorkspace.shared.icon(forFile: url.path)
    }

    static func == (lhs: QueueItem, rhs: QueueItem) -> Bool {
        lhs.id == rhs.id && lhs.state == rhs.state && lhs.progress == rhs.progress
            && lhs.outputs == rhs.outputs && lhs.error == rhs.error
            && (lhs.thumbnail != nil) == (rhs.thumbnail != nil)
    }
}

final class Model: ObservableObject {
    @Published var items: [QueueItem] = []
    @Published var choices: [Format] = []
    @Published var target = "png"
    @Published var quality = 85.0
    @Published var maxDimension = 0
    @Published var dpi = 144
    @Published var firstPage = 1
    @Published var lastPage = 0
    @Published var firstFrame = false
    @Published var spectrogram = false
    @Published var outputDirectory: URL? = nil
    @Published var busy = false
    @Published var dropActive = false
    @Published var message = ""
    @Published var availableUpdate: ReleaseUpdate? = nil
    @Published var updatingStatus: String? = nil

    var cancellation: Cancellation?
    weak var window: NSWindow?

    var pending: Int { items.filter { $0.state != .done }.count }
    var finished: Int { items.filter { $0.state == .done }.count }

    init() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Engine.writableImages
            _ = Engine.tool("ffmpeg")
            _ = Engine.tool("cwebp")
            _ = Engine.tool("soffice")
            DispatchQueue.main.async { self.refreshChoices() }
        }
    }

    func refreshChoices() {
        let pendingURLs = items.filter { $0.state != .done }.map(\.url)
        let sourceURLs = pendingURLs.isEmpty ? items.map(\.url) : pendingURLs
        choices = sourceURLs.isEmpty ? [] : Engine.commonTargets(sourceURLs)
        if !choices.contains(where: { $0.id == target }) {
            target = choices.first?.id ?? ""
        }
        updateWindowSize(animated: true)
    }

    func updateWindowSize(animated: Bool) {
        guard let window else { return }
        let width: CGFloat = 560
        let targetHeight: CGFloat
        if items.isEmpty {
            targetHeight = 360 + (message.isEmpty ? 0 : 44)
        } else {
            // File grid shows 1 row (up to 3 files + Add tile) or 2 rows (4+ files, scrolls if >7)
            let fileTileCount = items.count + (busy ? 0 : 1)
            let fileRows = min(2, max(1, Int(ceil(Double(fileTileCount) / 4.0))))
            let fileCanvasH: CGFloat = CGFloat(fileRows) * 112 + CGFloat(max(0, fileRows - 1)) * 10 + 24

            // Format grid shows ALL options cleanly with zero clipping (6 chips per row)
            let formatRows = choices.isEmpty ? 0 : Int(ceil(Double(choices.count) / 6.0))
            let formatGridH: CGFloat = formatRows == 0 ? 0 : CGFloat(formatRows) * 34 + CGFloat(max(0, formatRows - 1)) * 6 + 4
            let formatSpacing: CGFloat = formatRows == 0 ? 0 : 10

            let noticeH: CGFloat = (!message.isEmpty || availableUpdate != nil || updatingStatus != nil) ? 44 : 0
            // Top strip (42) + fileCanvas + notice + top/bottom dock padding (24) + formatGrid + actionRow (34)
            targetHeight = 42 + fileCanvasH + noticeH + 10 + formatGridH + formatSpacing + 34 + 14
        }

        if items.isEmpty {
            let bannerH: CGFloat = (!message.isEmpty || availableUpdate != nil || updatingStatus != nil) ? 44 : 0
            let current = window.frame
            let emptyTarget = 360 + bannerH
            if abs(current.height - emptyTarget) < 1 && abs(current.width - width) < 1 { return }
            let newOriginY = current.origin.y + (current.height - emptyTarget)
            let newFrame = NSRect(x: current.origin.x, y: newOriginY, width: width, height: emptyTarget)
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
            return
        }

        let current = window.frame
        if abs(current.height - targetHeight) < 1 && abs(current.width - width) < 1 { return }
        // Keep the top-left corner anchored as the window smoothly expands/contracts downward
        let newOriginY = current.origin.y + (current.height - targetHeight)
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
        refreshChoices()
        if choices.isEmpty && !items.isEmpty {
            message = "No shared output format. Convert these files separately."
        }
        for item in added where item.family == .image {
            loadThumbnail(for: item.id, url: item.url)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func loadThumbnail(for id: UUID, url: URL) {
        DispatchQueue.global(qos: .utility).async {
            let thumb: NSImage?
            if url.pathExtension.lowercased() == "svg" {
                thumb = NSImage(contentsOf: url)
            } else if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 128
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                } else {
                    thumb = nil
                }
            } else {
                thumb = nil
            }
            guard let thumb else { return }
            DispatchQueue.main.async {
                self.update(id) { $0.thumbnail = thumb }
            }
        }
    }

    func removeItem(_ id: UUID) {
        items.removeAll { $0.id == id }
        refreshChoices()
    }

    func clearCompleted() {
        items.removeAll { $0.state == .done }
        refreshChoices()
    }

    func clearAll() {
        items.removeAll()
        message = ""
        refreshChoices()
    }

    func chooseFiles() {
        guard !busy else {
            message = "Wait for the current conversion to finish."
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

    func start() {
        guard !busy, !target.isEmpty, pending > 0 else { return }
        let indices = items.indices.filter { items[$0].state != .done }
        guard indices.allSatisfy({ Engine.targets(items[$0].url).contains(where: { $0.id == target }) }) else {
            message = "Choose an output format supported by every pending file."
            return
        }
        busy = true
        message = ""
        let token = Cancellation()
        cancellation = token

        var options = Options()
        options.quality = Int(quality)
        options.maxDimension = maxDimension
        options.dpi = dpi
        options.firstPage = firstPage
        options.lastPage = lastPage
        options.firstFrame = firstFrame
        options.spectrogram = spectrogram
        options.outputDirectory = outputDirectory

        let jobs = indices.map { (items[$0].id, items[$0].url) }
        let selectedTarget = target

        DispatchQueue.global(qos: .userInitiated).async {
            for (id, url) in jobs {
                if token.isCancelled { break }
                DispatchQueue.main.async {
                    self.update(id) { $0.state = .converting; $0.error = nil; $0.progress = 0.02 }
                }
                do {
                    let outputs = try Engine.convert(url, to: selectedTarget, options: options, cancellation: token) { progress in
                        DispatchQueue.main.async {
                            self.update(id) { $0.progress = max($0.progress, progress) }
                        }
                    }
                    DispatchQueue.main.async {
                        self.update(id) { $0.state = .done; $0.outputs = outputs; $0.progress = 1.0 }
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
            DispatchQueue.main.async {
                self.busy = false
                self.cancellation = nil
                self.message = ""
                self.refreshChoices()
            }
        }
    }

    func update(_ id: UUID, _ edit: (inout QueueItem) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { edit(&items[i]) }
    }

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
        guard let update = availableUpdate else { return }
        Updater.downloadAndInstall(update, status: { [weak self] text in
            self?.updatingStatus = text
            self?.updateWindowSize(animated: true)
        }) { [weak self] result in
            guard let self else { return }
            self.updatingStatus = nil
            if case .failure(let error) = result {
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

typealias ViewState<Value> = SwiftUI.State<Value>

// MARK: - Translucent Blurred Window Backdrop

struct WindowBlurBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.isEmphasized = true
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Adaptive Liquid Glass Helpers

struct GlassCapsuleModifier: ViewModifier {
    var interactive: Bool = true
    var tint: Color? = nil
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background {
                    Capsule()
                        .fill(tint ?? Color(nsColor: .controlBackgroundColor))
                        .overlay {
                            Capsule().strokeBorder(
                                Color.primary.opacity(contrast == .increased ? 0.45 : 0.18),
                                lineWidth: contrast == .increased ? 1.25 : 0.75
                            )
                        }
                }
        } else if #available(macOS 26, *) {
            content
                .glassEffect(glassVariant, in: .capsule)
                .overlay {
                    if contrast == .increased {
                        Capsule().strokeBorder(Color.primary.opacity(0.4), lineWidth: 1)
                    }
                }
        } else {
            content
                .background {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            if let tint { Capsule().fill(tint.opacity(0.85)) }
                            Capsule().strokeBorder(
                                Color.primary.opacity(contrast == .increased ? 0.4 : 0.12),
                                lineWidth: contrast == .increased ? 1.25 : 0.75
                            )
                        }
                }
        }
    }

    @available(macOS 26, *)
    private var glassVariant: Glass {
        let base: Glass = tint.map { .regular.tint($0) } ?? .regular
        return interactive ? base.interactive() : base
    }
}

struct TactileGlassButtonStyle: ButtonStyle {
    var prominent = false
    var iconOnly = false
    var selected = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Color.white : selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, iconOnly ? 0 : 14)
            .frame(minWidth: iconOnly ? 32 : 0, minHeight: prominent ? 34 : 30)
            .modifier(GlassCapsuleModifier(
                interactive: enabled,
                tint: prominent
                    ? (enabled ? Color.accentColor : Color.secondary.opacity(0.3))
                    : nil
            ))
            .contentShape(Capsule())
            .opacity(enabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? 0.96 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Main View (Zero-Header Canvas + File Icon Grid + Dynamic Format Grid)

struct OtherformView: View {
    @ObservedObject var model: Model
    @ViewState<Bool> private var showingOptions = false
    @Namespace private var glassNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var morphAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0)
    }

    private var targetFamily: Family? {
        Engine.formats.first(where: { $0.id == model.target })?.family
    }

    private var hasOptions: Bool {
        model.items.contains { item in
            item.family == .image
                || (item.family == .video && (targetFamily == .video || targetFamily == .image))
                || (item.family == .pdf && model.target != "txt")
                || (item.family == .audio && (targetFamily == .image || model.target == "pdf"))
        }
    }

    private var activeFamilies: Set<Family> {
        let pending = model.items.filter { $0.state != .done }
        return Set((pending.isEmpty ? model.items : pending).map(\.family))
    }

    private func chipLabel(for format: Format) -> (title: String, tag: String?) {
        switch format.id {
        case "jpg": return ("JPEG", activeFamilies == [.audio] ? (model.spectrogram ? "Spec" : "Wave") : activeFamilies == [.video] ? "Frame" : nil)
        case "png": return ("PNG", activeFamilies == [.audio] ? (model.spectrogram ? "Spec" : "Wave") : activeFamilies == [.video] ? "Frame" : nil)
        case "webp": return ("WebP", activeFamilies == [.audio] ? (model.spectrogram ? "Spec" : "Wave") : activeFamilies == [.video] ? "Frame" : nil)
        case "pdf": return ("PDF", activeFamilies == [.audio] ? (model.spectrogram ? "Spec" : "Wave") : nil)
        case "txt": return ("TXT", activeFamilies == [.image] ? "OCR" : nil)
        case "hevc": return ("HEVC", "H.265")
        case "prores": return ("ProRes", "MOV")
        case "mp4": return ("MP4", activeFamilies == [.audio] ? "Video" : "H.264")
        case "mov": return ("MOV", activeFamilies == [.audio] ? "Video" : nil)
        case "mkv": return ("MKV", activeFamilies == [.audio] ? "Video" : nil)
        case "webm": return ("WebM", activeFamilies == [.audio] ? "Video" : "VP9")
        case "jp2": return ("JP2", nil)
        default: return (format.id.uppercased(), nil)
        }
    }

    var body: some View {
        ZStack {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
            } else {
                WindowBlurBackdrop().ignoresSafeArea()
            }

            VStack(spacing: 0) {
                // Minimal drag-strip aligned with macOS traffic lights (no bulky header)
                HStack {
                    Spacer()
                    overflowMenu
                }
                .padding(.top, 8)
                .padding(.trailing, 12)
                .padding(.bottom, 6)

                // File Grid / Empty Drop Canvas
                fileCanvas
                    .padding(.horizontal, 14)

                if let status = model.updatingStatus {
                    updateStatusBanner(status)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if let update = model.availableUpdate {
                    updateAvailableBanner(update)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if !model.message.isEmpty {
                    inlineNoticeBanner
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                // Dynamic Morphing Format Grid + Action Row (appears smoothly when files are loaded)
                if !model.items.isEmpty {
                    VStack(spacing: 10) {
                        if !model.choices.isEmpty {
                            formatGrid
                        }
                        actionRow
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 14)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    Spacer().frame(height: 14)
                }
            }
            .ignoresSafeArea(edges: .top)
            .animation(morphAnimation, value: model.items.isEmpty)
            .animation(morphAnimation, value: model.choices.map(\.id))
            .animation(morphAnimation, value: model.message.isEmpty)
        }
        .frame(width: 560)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $model.dropActive, perform: model.acceptDrop)
        .onChange(of: model.message.isEmpty) { _, _ in model.updateWindowSize(animated: true) }
        .onChange(of: model.busy) { _, _ in model.updateWindowSize(animated: true) }
    }

    // MARK: - Minimal Top-Right Overflow Menu

    private var overflowMenu: some View {
        Menu {
            Button("Add Files…") { model.chooseFiles() }
                .disabled(model.busy)
            Divider()
            Button("Clear Completed") {
                withAnimation(morphAnimation) { model.clearCompleted() }
            }
            .disabled(model.finished == 0 || model.busy)
            Button("Clear All") {
                withAnimation(morphAnimation) { model.clearAll() }
            }
            .disabled(model.items.isEmpty || model.busy)
            Divider()
            Button("Check for Updates…") { model.checkForUpdates(interactive: true) }
                .disabled(model.busy || model.updatingStatus != nil)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .accessibilityLabel("More actions")
        .help("More actions")
    }

    // MARK: - File Icon Grid / Drop Canvas

    private let fileColumns = [GridItem(.adaptive(minimum: 104, maximum: 126), spacing: 10)]

    private var fileCanvas: some View {
        ZStack {
            if model.items.isEmpty {
                Button { model.chooseFiles() } label: {
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(model.dropActive ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                                .frame(width: 60, height: 60)
                            Image(systemName: model.dropActive ? "arrow.down.doc.fill" : "arrow.down.doc")
                                .font(.system(size: 26, weight: .regular))
                                .symbolEffect(.bounce, value: model.dropActive)
                        }
                        VStack(spacing: 4) {
                            Text(model.dropActive ? "Release to add" : "Drop files to convert")
                                .font(.system(size: 14.5, weight: .semibold))
                            Text("Images, SVG, Video, Audio, PDF, Docs, Excel & Data")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(model.dropActive ? Color.accentColor : Color.primary.opacity(0.88))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
                .accessibilityLabel("Choose files or drop files here")
                .help("Choose files (⌘O)")
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                ScrollView {
                    LazyVGrid(columns: fileColumns, spacing: 10) {
                        ForEach(model.items) { item in
                            FileTile(item: item, busy: model.busy) {
                                withAnimation(morphAnimation) { model.removeItem(item.id) }
                            }
                            .transition(.asymmetric(
                                insertion: .opacity.combined(with: .scale(scale: 0.92)),
                                removal: .opacity.combined(with: .scale(scale: 0.9))
                            ))
                        }

                        if !model.busy {
                            AddMoreTile { model.chooseFiles() }
                        }
                    }
                    .padding(12)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(model.dropActive ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            model.dropActive ? Color.accentColor.opacity(0.8) : Color.primary.opacity(contrast == .increased ? 0.25 : 0.08),
                            style: StrokeStyle(lineWidth: model.dropActive ? 1.75 : 0.75, dash: model.items.isEmpty ? [6, 5] : [])
                        )
                }
        }
        .scaleEffect(model.dropActive && !reduceMotion ? 1.006 : 1.0)
        .animation(morphAnimation, value: model.dropActive)
    }

    // MARK: - Dynamic Morphing Format Chip Grid (Shows All Options, Never Clipped)

    private let chipColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    private var formatGrid: some View {
        LazyVGrid(columns: chipColumns, spacing: 6) {
            ForEach(model.choices) { format in
                let label = chipLabel(for: format)
                FormatChip(
                    title: label.title,
                    tag: label.tag,
                    selected: model.target == format.id,
                    disabled: model.busy
                ) {
                    withAnimation(morphAnimation) { model.target = format.id }
                }
                .help(format.name)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Compact Bottom Action Row

    @ViewBuilder
    private var actionRow: some View {
        let content = HStack(spacing: 10) {
            Menu {
                Button {
                    model.outputDirectory = nil
                } label: {
                    if model.outputDirectory == nil { Label("Same Folder", systemImage: "checkmark") }
                    else { Text("Same Folder") }
                }
                Button("Choose Folder…") { model.chooseOutput() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(model.outputDirectory?.lastPathComponent ?? "Same folder")
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background {
                    Capsule().fill(Color.primary.opacity(0.055))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(model.busy)
            .help(model.outputDirectory?.path ?? "Save beside each original file")

            Spacer(minLength: 8)

            if hasOptions {
                optionsButton
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            primaryActionButton
        }
        .animation(morphAnimation, value: hasOptions)
        .animation(morphAnimation, value: model.busy)

        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 10) { content }
        } else {
            content
        }
    }

    @ViewBuilder
    private var optionsButton: some View {
        let btn = Button {
            withAnimation(morphAnimation) { showingOptions.toggle() }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13.5, weight: .medium))
        }
        .buttonStyle(TactileGlassButtonStyle(iconOnly: true, selected: showingOptions))
        .accessibilityLabel("Conversion options")
        .help("Conversion options")
        .disabled(model.busy)
        .popover(isPresented: $showingOptions, arrowEdge: .top) {
            OptionsView(model: model)
        }

        if #available(macOS 26, *) {
            btn.glassEffectID("options", in: glassNS)
        } else {
            btn
        }
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        if model.busy {
            let stopBtn = Button {
                model.cancellation?.cancel()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill").font(.system(size: 10))
                    Text("Stop")
                }
                .frame(width: 94)
            }
            .buttonStyle(TactileGlassButtonStyle())
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Stop conversion")

            if #available(macOS 26, *) {
                stopBtn.glassEffectID("primary-action", in: glassNS)
            } else {
                stopBtn
            }
        } else {
            let convertBtn = Button {
                withAnimation(morphAnimation) { model.start() }
            } label: {
                Text(model.pending > 1 ? "Convert \(model.pending)" : "Convert")
                    .monospacedDigit()
                    .frame(width: 94)
            }
            .buttonStyle(TactileGlassButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .disabled(model.pending == 0 || model.target.isEmpty)

            if #available(macOS 26, *) {
                convertBtn.glassEffectID("primary-action", in: glassNS)
            } else {
                convertBtn
            }
        }
    }

    // MARK: - Inline Notice & Update Banners

    private func updateStatusBanner(_ status: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(status)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.06))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.10), lineWidth: 0.75)
                }
        }
    }

    private func updateAvailableBanner(_ update: ReleaseUpdate) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
            Text("Otherform \(update.version) is available")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Update") { model.installAvailableUpdate() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button {
                withAnimation(morphAnimation) {
                    model.availableUpdate = nil
                    model.updateWindowSize(animated: true)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss update notice")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.06))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.10), lineWidth: 0.75)
                }
        }
    }

    private var inlineNoticeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text(model.message)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                withAnimation(morphAnimation) { model.message = "" }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss message")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.06))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.35 : 0.10), lineWidth: 0.75)
                }
        }
    }
}

// MARK: - File Grid Tile

struct FileTile: View {
    let item: QueueItem
    let busy: Bool
    let remove: () -> Void
    @ViewState<Bool> private var hovered = false
    @ViewState<Bool> private var showingError = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let thumb = item.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10),
                                    lineWidth: 1
                                )
                        }
                } else {
                    Image(nsImage: item.icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 56, height: 56)
                }

                // Compact status badge on bottom-right of icon
                if item.state == .done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.green)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(2))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .offset(x: 4, y: 4)
                        .transition(.scale.combined(with: .opacity))
                } else if item.state == .failed || item.state == .cancelled {
                    Button { showingError = true } label: {
                        Image(systemName: item.state == .failed ? "exclamationmark.circle.fill" : "stop.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(item.state == .failed ? Color.red : Color.secondary)
                            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(2))
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .offset(x: 4, y: 4)
                    .help(item.state == .failed ? "Show error" : "Cancelled")
                    .popover(isPresented: $showingError) {
                        Text(item.error ?? item.state.rawValue)
                            .font(.system(size: 12))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(16)
                            .frame(width: 300, alignment: .leading)
                    }
                }
            }
            .frame(width: 58, height: 58)
            .padding(.top, 6)

            VStack(spacing: 2) {
                Text(item.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.url.path)

                if item.state == .converting {
                    ProgressView(value: min(1.0, max(0.0, item.progress)))
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                        .frame(height: 6)
                        .padding(.horizontal, 6)
                } else {
                    Text(subtitleText)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(item.state == .failed ? Color.red : Color.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 112)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(hovered ? Color.primary.opacity(0.075) : Color.primary.opacity(0.03))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(hovered ? 0.14 : 0.06), lineWidth: 0.75)
                }
        }
        .overlay(alignment: .topTrailing) {
            // Tightly spaced corner actions (4pt apart)
            HStack(spacing: 2) {
                if !item.outputs.isEmpty {
                    Button { NSWorkspace.shared.activateFileViewerSelecting(item.outputs) } label: {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10.5))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(.ultraThinMaterial))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Show in Finder")
                    .help("Show in Finder")
                }

                if !busy && (hovered || item.state != .ready) {
                    Button(action: remove) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(.ultraThinMaterial))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Remove \(item.name)")
                    .help("Remove file")
                }
            }
            .padding(5)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
        }
        .onHover { hovered = $0 }
    }

    private var subtitleText: String {
        switch item.state {
        case .done:
            if item.outputs.count == 1 {
                return "→ " + item.outputs[0].pathExtension.uppercased()
            }
            return "\(item.outputs.count) files"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .converting: return "\(Int(item.progress * 100))%"
        case .ready: return "\(item.ext) · \(item.fileSizeText)"
        }
    }
}

struct AddMoreTile: View {
    let action: () -> Void
    @ViewState<Bool> private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                Text("Add")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(hovered ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 112)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(hovered ? Color.primary.opacity(0.06) : Color.clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                Color.primary.opacity(hovered ? 0.22 : 0.12),
                                style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                            )
                    }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
        .accessibilityLabel("Add more files")
        .help("Add files (⌘O)")
    }
}

// MARK: - Tactile Format Grid Chip

struct FormatChip: View {
    let title: String
    let tag: String?
    let selected: Bool
    let disabled: Bool
    let action: () -> Void
    @ViewState<Bool> private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                if let tag {
                    Text(tag)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(selected ? Color.accentColor.opacity(0.9) : Color.secondary)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(hovered ? 1 : 0.85))
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        selected
                            ? Color.accentColor.opacity(0.16)
                            : Color.primary.opacity(hovered ? 0.08 : 0.04)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                selected
                                    ? Color.accentColor.opacity(0.75)
                                    : Color.primary.opacity(contrast == .increased ? 0.28 : 0.07),
                                lineWidth: selected ? 1.25 : 0.75
                            )
                    }
            }
        }
        .buttonStyle(ChipPressStyle())
        .disabled(disabled)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
}

private struct ChipPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? 0.96 : 1.0)
            .opacity(enabled ? 1 : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Options Popover

struct OptionsView: View {
    @ObservedObject var model: Model

    private var hasImage: Bool { model.items.contains { $0.family == .image } }
    private var hasVideo: Bool { model.items.contains { $0.family == .video } }
    private var hasAudio: Bool { model.items.contains { $0.family == .audio } }
    private var targetFamily: Family? { Engine.formats.first(where: { $0.id == model.target })?.family }
    private var outputVideo: Bool { targetFamily == .video }
    private var outputImage: Bool { targetFamily == .image || model.target == "pdf" }
    private var hasPDF: Bool { model.items.contains { $0.family == .pdf } && model.target != "txt" }
    private var showQuality: Bool {
        (hasImage && ["jpg", "webp", "avif", "heic", "jp2"].contains(model.target))
            || (hasVideo && outputVideo && model.target != "prores")
            || (hasAudio && ["jpg", "webp", "heic"].contains(model.target))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Options")
                .font(.system(size: 14, weight: .semibold))

            if showQuality {
                VStack(spacing: 6) {
                    HStack {
                        Text("Quality")
                        Spacer()
                        Text("\(Int(model.quality))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.quality, in: 1...100, step: 1)
                        .accessibilityLabel("Quality")
                }
            }

            if hasImage || (hasVideo && (outputVideo || targetFamily == .image)) || (hasAudio && outputImage) {
                HStack {
                    Text("Size")
                    Spacer()
                    Picker("Maximum size", selection: $model.maxDimension) {
                        Text("Original").tag(0)
                        Text("3840 px").tag(3840)
                        Text("1920 px").tag(1920)
                        Text("1280 px").tag(1280)
                        Text("640 px").tag(640)
                    }
                    .labelsHidden()
                    .frame(width: 136)
                }
            }

            if hasImage {
                Toggle("First frame only", isOn: $model.firstFrame)
                    .help("Use the first frame of an animated or multipage image")
            }

            if hasAudio && outputImage {
                Toggle("Spectrogram view", isOn: $model.spectrogram)
                    .help("Render a frequency spectrogram instead of a waveform")
            }

            if hasPDF {
                HStack {
                    Text("Resolution")
                    Spacer()
                    Picker("PDF resolution", selection: $model.dpi) {
                        Text("72 DPI").tag(72)
                        Text("144 DPI").tag(144)
                        Text("300 DPI").tag(300)
                    }
                    .labelsHidden()
                    .frame(width: 136)
                }
                HStack(spacing: 8) {
                    Text("Pages")
                    Spacer()
                    TextField("1", value: $model.firstPage, formatter: Self.numberFormatter)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 48)
                        .accessibilityLabel("First page")
                    Text("–").foregroundStyle(.secondary)
                    TextField(
                        "All",
                        text: Binding(
                            get: { model.lastPage == 0 ? "" : String(model.lastPage) },
                            set: { model.lastPage = Int($0) ?? 0 }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 48)
                    .accessibilityLabel("Last page, blank for all")
                }
            }
        }
        .font(.system(size: 13))
        .padding(18)
        .frame(width: 286)
        .disabled(model.busy)
    }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.allowsFloats = false
        formatter.minimum = 1
        return formatter
    }()
}

// MARK: - App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var window: NSWindow!
    private var appearanceObservation: NSKeyValueObservation?

    private func syncDockIcon() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let name = isDark ? "AppIcon-Dark" : "AppIcon"
        if let url = Bundle.main.url(forResource: name, withExtension: "icns") ?? Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        syncDockIcon()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.syncDockIcon() }
        }
        let menu = NSMenu()

        let appItem = NSMenuItem(); menu.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        appMenu.addItem(withTitle: "About Otherform", action: #selector(about), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        appMenu.addItem(services)
        NSApp.servicesMenu = services.submenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Otherform", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Otherform", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileItem = NSMenuItem(); menu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File"); fileItem.submenu = fileMenu
        fileMenu.addItem(withTitle: "Add Files…", action: #selector(addFiles), keyEquivalent: "o").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Convert", action: #selector(startConversion), keyEquivalent: "\r").target = self
        fileMenu.addItem(withTitle: "Clear Completed", action: #selector(clearCompleted), keyEquivalent: "").target = self
        fileMenu.addItem(withTitle: "Clear All", action: #selector(clearAll), keyEquivalent: "").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let editItem = NSMenuItem(); menu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit"); editItem.submenu = editMenu
        for (title, selector, key) in [
            ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste(_:)), "v"),
            ("Select All", #selector(NSText.selectAll(_:)), "a")
        ] {
            editMenu.addItem(withTitle: title, action: selector, keyEquivalent: key)
        }

        let windowItem = NSMenuItem(); menu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window"); windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = menu

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Otherform"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.contentView = NSHostingView(rootView: OtherformView(model: model))

        model.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        NSApp.activate(ignoringOtherApps: true)

        let args = Array(CommandLine.arguments.dropFirst())
        if !args.isEmpty {
            model.add(args.filter { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) })
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.model.checkForUpdates(interactive: false)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.busy else { return .terminateNow }
        model.cancellation?.cancel()
        let deadline = Date().addingTimeInterval(3.5)
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
            if !self.model.busy || Date() > deadline {
                timer.invalidate()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        model.add(filenames.map { URL(fileURLWithPath: $0) })
        window?.makeKeyAndOrderFront(nil)
        sender.reply(toOpenOrPrint: .success)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.isFileURL { model.add([url]); continue }
            if url.scheme == "otherform", let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let paths = components.queryItems?.filter { $0.name == "file" }.compactMap(\.value) ?? []
                model.add(paths.map { URL(fileURLWithPath: $0) })
                if let target = components.queryItems?.first(where: { $0.name == "target" })?.value,
                   model.choices.contains(where: { $0.id == target }) {
                    model.target = target
                }
            }
        }
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func convertService(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else {
            error.pointee = "No files selected."
            return
        }
        model.add(urls)
        if let target = userData, model.choices.contains(where: { $0.id == target }) {
            model.target = target
        }
        window.makeKeyAndOrderFront(nil)
    }

    @objc func addFiles() { model.chooseFiles() }
    @objc func startConversion() { model.start() }
    @objc func clearCompleted() { if !model.busy { model.clearCompleted() } }
    @objc func clearAll() { if !model.busy { model.clearAll() } }
    @objc func checkForUpdates() { model.checkForUpdates(interactive: true) }
    @objc func about() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Otherform",
            .applicationVersion: "2.0",
            .credits: NSAttributedString(
                string: "100% local, hardware-accelerated file conversion.\nBuilt with Apple VideoToolbox, ImageIO, Vision OCR, PDFKit, FFmpeg & libwebp."
            )
        ])
    }
}

// MARK: - Entry Point & CLI

@main enum OtherformMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--cli" { CLI.run(Array(args.dropFirst())); return }
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
        withExtendedLifetime(delegate) {}
    }
}

enum CLI {
    static func run(_ args: [String]) {
        do {
            if args.isEmpty || args.contains("--help") {
                print("""
                Otherform — 100% local, hardware-accelerated file conversion.
                Usage: Otherform --cli FILE… --to FORMAT [--out-dir DIR]
                       Otherform --cli targets FILE
                       Otherform --cli engines
                Options: --quality 1…100 --max-size PIXELS --dpi 36…600
                         --pages FIRST-LAST --first-frame --spectrogram
                Outputs never overwrite originals or existing files.
                """)
                return
            }
            if args.first == "engines" {
                for name in ["ffmpeg", "ffprobe", "cwebp", "dwebp", "soffice"] {
                    print("\(name): \(Engine.tool(name)?.path ?? "unavailable")")
                }
                print("ImageIO: \(Engine.writableImages.sorted().joined(separator: ", "))")
                return
            }
            if args.first == "targets", args.count == 2 {
                print(Engine.targets(URL(fileURLWithPath: args[1])).map(\.id).joined(separator: " "))
                return
            }

            var options = Options()
            var paths: [String] = []
            var target = ""
            var i = 0
            while i < args.count {
                let arg = args[i]
                if arg == "--first-frame" {
                    options.firstFrame = true
                } else if arg == "--spectrogram" {
                    options.spectrogram = true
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

            var failures = 0
            for path in paths {
                do {
                    for output in try Engine.convert(URL(fileURLWithPath: path), to: target, options: options) {
                        print(output.path)
                    }
                } catch {
                    failures += 1
                    FileHandle.standardError.write(Data("\(path): \(error.localizedDescription)\n".utf8))
                }
            }
            if failures > 0 { exit(1) }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(2)
        }
    }
}
