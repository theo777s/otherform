import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
        model.hasWorkbook || model.activeFiles.contains { item in
            item.family == .image
                || item.family == .video
                || item.family == .audio
                || (item.family == .pdf && model.target != "txt")
        }
    }

    private var activeFamilies: Set<Family> {
        let pending = model.items.filter { $0.state != .done }
        return Set((pending.isEmpty ? model.items : pending).map(\.family))
    }

    private func chipLabel(for format: Format) -> (title: String, tag: String?) {
        switch format.id {
        case Model.mergePDFTargetID: return ("Merge", "PDF")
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
                HStack {
                    Spacer()
                    overflowMenu
                }
                .padding(.top, 9)
                .padding(.trailing, 9)
                .padding(.bottom, 6)

                fileCanvas
                    .padding(.horizontal, 14)

                if let status = model.updatingStatus {
                    statusBanner(status)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if let update = model.availableUpdate {
                    updateAvailableBanner(update)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if model.shouldShowToolBanner, let tools = model.toolStatus {
                    missingToolsBanner(tools)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if !model.message.isEmpty {
                    inlineNoticeBanner
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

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
            .animation(morphAnimation, value: model.hasActiveBanner)
        }
        .frame(width: 560)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $model.dropActive, perform: model.acceptDrop)
        .onChange(of: model.hasActiveBanner) { _, _ in model.updateWindowSize(animated: true) }
        .onChange(of: model.busy) { _, _ in model.updateWindowSize(animated: true) }
    }

    // MARK: - Minimal Top-Right Overflow Menu

    private var overflowMenu: some View {
        Menu {
            Button("Add Files…") { model.chooseFiles() }
                .disabled(model.busy)
            Button("Paste from Clipboard") { model.pasteFromClipboard() }
                .disabled(model.busy)
            if !model.items.isEmpty {
                Button("Quick Look Selected") { model.toggleQuickLook() }
            }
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
            Button(model.finderExtensionEnabled ? "Disable Finder Right-Click" : "Enable Finder Right-Click") {
                model.toggleFinderExtension()
            }
            Toggle("Completion Sound", isOn: $model.completionSound)
            Button("Check for App Updates…") { model.checkForUpdates(interactive: true) }
                .disabled(model.busy || model.updatingStatus != nil)
        } label: {
            TablerIcon(glyph: .settings, size: 16.5, strokeWidth: 1.75)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 24, height: 24)
        .accessibilityLabel("Settings and actions")
        .help("Settings and actions")
    }

    // MARK: - File Icon Grid / Drop Canvas

    private let fileColumns = [GridItem(.adaptive(minimum: 104, maximum: 126), spacing: 10)]

    private var fileCanvas: some View {
        ZStack {
            if model.items.isEmpty {
                Button { model.chooseFiles() } label: {
                    VStack(spacing: 14) {
                        WordBoxMark(width: 112)
                            .foregroundStyle(model.dropActive ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.24))
                            .scaleEffect(model.dropActive && !reduceMotion ? 1.04 : 1.0)
                            .animation(morphAnimation, value: model.dropActive)
                        VStack(spacing: 4) {
                            Text(model.dropActive ? "Release to add" : "Drop files or paste (⌘V)")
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
                .accessibilityLabel("Choose files, drop files, or press Command V to paste")
                .help("Choose files (⌘O) or paste from clipboard (⌘V)")
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVGrid(columns: fileColumns, spacing: 10) {
                            ForEach(model.items) { item in
                                FileTile(
                                    item: item,
                                    model: model,
                                    selected: model.selectedID == item.id,
                                    busy: model.busy,
                                    onSelect: { model.selectedID = item.id },
                                    onQuickLook: { model.toggleQuickLook(for: item.id) },
                                    onReveal: { model.revealOutputs(for: item.id) },
                                    onVerify: { model.verifyOutputExistence(for: item.id) },
                                    retry: { model.start(only: model.target == Model.mergePDFTargetID ? nil : item.id) }
                                ) {
                                    withAnimation(morphAnimation) { model.removeItem(item.id) }
                                }
                                .id(item.id)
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
                    .onChange(of: model.selectedID) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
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

    // MARK: - Dynamic Morphing Format Chip Grid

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
                Button("Desktop") { model.outputDirectory = URL.desktopDirectory }
                Button("Downloads") { model.outputDirectory = URL.downloadsDirectory }
                Divider()
                Button("Choose Folder…") { model.chooseOutput() }
            } label: {
                HStack(spacing: 6) {
                    TablerIcon(glyph: .folder, size: 13.5, strokeWidth: 1.85)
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
            TablerIcon(glyph: .adjustmentsHorizontal, size: 15, strokeWidth: 1.85)
        }
        .buttonStyle(TactileGlassButtonStyle(iconOnly: true, selected: showingOptions || model.stripMetadata || model.limitKB > 0))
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
                    TablerIcon(glyph: .playerStop, size: 12, strokeWidth: 2.1)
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
            let labelText: String = {
                if model.pending == 0 { return "Convert Again" }
                if model.target == Model.mergePDFTargetID { return "Merge" }
                return model.pending > 1 ? "Convert \(model.pending)" : "Convert"
            }()
            let convertBtn = Button {
                withAnimation(morphAnimation) { model.start() }
            } label: {
                Text(labelText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(width: model.pending == 0 ? 110 : 94)
            }
            .buttonStyle(TactileGlassButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .disabled(model.invalidOptions || model.target.isEmpty || model.updatingStatus != nil)

            if #available(macOS 26, *) {
                convertBtn.glassEffectID("primary-action", in: glassNS)
            } else {
                convertBtn
            }
        }
    }

    // MARK: - Inline Banners

    private func bannerChrome<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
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

    private func statusBanner(_ status: String) -> some View {
        bannerChrome {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.vertical, 2)
        }
    }

    private func missingToolsBanner(_ tools: ToolStatus) -> some View {
        bannerChrome {
            HStack(spacing: 8) {
                TablerIcon(glyph: .tool, size: 14, strokeWidth: 1.9)
                    .foregroundStyle(Color.accentColor)
                Text("Missing \(tools.missingNames.joined(separator: " & ")). Reinstall Otherform.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Recheck") { model.refreshToolStatus() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button {
                    withAnimation(morphAnimation) { model.toolBannerDismissed = true }
                } label: {
                    TablerIcon(glyph: .x, size: 12, strokeWidth: 2.2)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss media tools prompt")
            }
        }
    }

    private func updateAvailableBanner(_ update: ReleaseUpdate) -> some View {
        bannerChrome {
            HStack(spacing: 8) {
                TablerIcon(glyph: .arrowDownCircle, size: 14.5, strokeWidth: 1.9)
                    .foregroundStyle(Color.accentColor)
                Text("Otherform \(update.version) is available")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(Updater.trustedKey == nil ? "View Release" : "Update") { model.installAvailableUpdate() }
                    .disabled(model.busy)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button {
                    withAnimation(morphAnimation) {
                        model.availableUpdate = nil
                        model.updateWindowSize(animated: true)
                    }
                } label: {
                    TablerIcon(glyph: .x, size: 12, strokeWidth: 2.2)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss update notice")
            }
        }
    }

    private var inlineNoticeBanner: some View {
        bannerChrome {
            HStack(spacing: 8) {
                TablerIcon(glyph: .infoCircle, size: 14.5, strokeWidth: 1.9)
                    .foregroundStyle(.secondary)
                Text(model.message)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button {
                    withAnimation(morphAnimation) { model.message = "" }
                } label: {
                    TablerIcon(glyph: .x, size: 12, strokeWidth: 2.2)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss message")
            }
        }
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

// MARK: - Options Popover (Quality, Max Size, Target File Size Cap, Strip EXIF/Metadata)

struct OptionsView: View {
    @ObservedObject var model: Model

    private var hasImage: Bool { model.activeFiles.contains { $0.family == .image } }
    private var hasVideo: Bool { model.activeFiles.contains { $0.family == .video } }
    private var hasAudio: Bool { model.activeFiles.contains { $0.family == .audio } }
    private var targetFamily: Family? { Engine.formats.first(where: { $0.id == model.target })?.family }
    private var outputVideo: Bool { targetFamily == .video }
    private var outputImage: Bool { targetFamily == .image || model.target == "pdf" }
    private var hasPDF: Bool { model.activeFiles.contains { $0.family == .pdf } && model.target != "txt" && model.target != Model.mergePDFTargetID }

    private var showQuality: Bool {
        (hasImage && ["jpg", "webp", "avif", "heic", "jp2"].contains(model.target))
            || (hasVideo && outputVideo && model.target != "prores")
            || (hasAudio && ["jpg", "webp", "heic"].contains(model.target))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var sheets: [String] = []
    @ViewState private var estimate: String?
    private var estimateKey: String {
        "\(model.activeFiles.first?.id.uuidString ?? "")-\(model.target)-\(model.quality)-\(model.maxDimension)-\(model.limitKB)-\(model.losslessWebP)"
    }

    private var compression: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Fit under")
                Spacer()
                TextField("Auto", text: $model.limitText)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 68)
                    .accessibilityLabel("Maximum file size, blank for automatic")
                Picker("Unit", selection: $model.limitUnit) {
                    Text("KB").tag(1)
                    Text("MB").tag(1000)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 86)
            }
            if model.limitText.isEmpty {
                HStack(spacing: 12) {
                    Spacer()
                    ForEach([8,25,50], id: \.self) { n in
                        Button("\(n) MB") { model.limitUnit = 1000; model.limitText = String(n) }
                            .buttonStyle(.link).font(.caption)
                    }
                }
            }
            if model.limitKB < 0 {
                Text("Enter at least 1 KB or clear the field.").foregroundStyle(.red).font(.caption)
            } else if model.limitKB > 0 {
                Toggle("Allow smaller dimensions", isOn: $model.allowResize)
                    .controlSize(.small)
                if model.target == "png" {
                    Text(model.allowResize ? "PNG keeps transparency and only shrinks if needed." : "PNG is lossless. Allow smaller dimensions if the file exceeds the limit.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.target == "webp" {
                Toggle("Lossless WebP", isOn: $model.losslessWebP).controlSize(.small)
            }
            if let first = model.activeFiles.first, model.activeFiles.count == 1 {
                Divider()
                HStack {
                    Text("Original  " + first.fileSizeText)
                    Spacer()
                    Text(estimate ?? (model.limitKB > 0 ? "Limit: " + model.limitText + (model.limitUnit == 1 ? " KB" : " MB") : ""))
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: estimate)
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .task(id: estimateKey) {
            estimate = nil
            guard model.activeFiles.count == 1, let first = model.activeFiles.first else { return }
            if first.family == .video && model.limitKB > 0 {
                let bytes = Int64(model.limitKB) * 920
                estimate = "Budget  " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                return
            }
            guard first.family == .image,
                  ["png","jpg","heic","avif","webp"].contains(model.target), model.limitKB >= 0 else { return }
            let url = first.url, format = model.target
            var settings = Options()
            settings.quality = Int(model.quality)
            settings.maxDimension = model.maxDimension
            settings.losslessWebP = model.losslessWebP
            let snapshot = settings
            do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
            let bytes = await Task.detached(priority: .utility) {
                DocumentEngine.estimatedBytes(url, target: format, options: snapshot)
            }.value
            if !Task.isCancelled, let bytes {
                estimate = "≈ " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + (model.limitKB > 0 ? " before limit" : "")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.hasWorkbook ? "Export" : "Options")
                .font(.system(size: 14, weight: .semibold))

            if model.hasWorkbook {
                HStack {
                    Text("Worksheet")
                    Spacer()
                    if !sheets.isEmpty {
                        Picker("Worksheet", selection: $model.sheetNumber) {
                            Text("All sheets").tag("")
                            ForEach(sheets.indices, id: \.self) { index in
                                Text(sheets[index]).tag(String(index + 1))
                            }
                        }.labelsHidden().frame(width: 150)
                    } else {
                        TextField("All sheets", text: $model.sheetNumber)
                            .textFieldStyle(.roundedBorder).frame(width: 104)
                            .accessibilityLabel("Sheet number, blank for all sheets")
                    }
                }
                .task(id: model.activeFiles.first?.id) {
                    sheets = []
                    guard model.activeFiles.count == 1, let url = model.activeFiles.first?.url else { return }
                    let names = await Task.detached(priority: .utility) { DataEngine.sheetNames(url) }.value
                    if !Task.isCancelled { sheets = names }
                }
                Text(sheets.isEmpty ? "Enter a sheet number or export all sheets." : "Each sheet is saved as a separate file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if showQuality && !(model.target == "webp" && model.losslessWebP) && !(hasVideo && model.limitKB > 0) {
                VStack(spacing: 6) {
                    HStack {
                        Text(model.limitKB > 0 ? "Max quality" : "Quality")
                        Spacer()
                        Text("\(Int(model.quality))%")
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.quality, in: 1...100, step: 1)
                        .accessibilityLabel("Quality")
                }
            }

            if model.canLimit { compression }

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

            if hasImage || hasVideo || hasAudio || hasPDF {
                Toggle("Strip metadata (EXIF & GPS)", isOn: $model.stripMetadata)
                    .help("Remove camera EXIF, GPS location, and container tags from output files")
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
        .frame(width: 312)
        .disabled(model.busy)
    }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.allowsFloats = false
        formatter.minimum = 1
        return formatter
    }()
}
