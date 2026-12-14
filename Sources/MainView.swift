import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Translucent Blurred Window Backdrop

struct WindowBlurBackdrop: NSViewRepresentable {
    var scheme: ColorScheme

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: NSVisualEffectView) {
        // `.hudWindow` forces AppKit's dark vibrancy even in Light Mode; use `.popover` in Light Mode
        // so behind-window blur stays bright and AppKit/Liquid Glass controls keep crisp dark ink.
        view.material = scheme == .dark ? .hudWindow : .popover
        view.isEmphasized = scheme == .dark
    }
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
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let restingInk: Color = scheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.86)
        configuration.label
            .font(.system(size: 13, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Color.white : selected ? QueueGeometry.selection : restingInk)
            .padding(.horizontal, iconOnly ? 0 : 14)
            .frame(minWidth: iconOnly ? 34 : 0, minHeight: 34)
            .modifier(GlassCapsuleModifier(
                interactive: enabled,
                tint: prominent
                    ? (enabled ? QueueGeometry.selection : Color.secondary.opacity(0.3))
                    : nil
            ))
            .contentShape(Capsule())
            .opacity(enabled ? 1.0 : 0.45)
            .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? 0.96 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

// MARK: - Main View (Zero-Header Canvas + File Icon Grid + Dynamic Format Grid)

struct OtherformView: View {
    @Bindable var model: Model
    @State private var showingOptions = false
    @State private var gearHovered = false
    @State private var folderHovered = false
    @State private var primaryHovered = false
    @Namespace private var glassNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private var morphAnimation: Animation {
        reduceMotion ? .linear(duration: 0) : .timingCurve(0.22, 0.85, 0.28, 1, duration: 0.24)
    }

    private var targetFamily: Family? {
        Engine.formatByID[model.target]?.family
    }

    private var hasOptions: Bool {
        if model.hasPendingLinks { return true }
        return model.hasWorkbook || model.activeFiles.contains { item in
            item.family == .image
                || item.family == .video
                || item.family == .audio
                || (item.family == .pdf && model.target != "txt")
        }
    }

    private func chipLabel(for format: Format) -> (title: String, tag: String?) {
        let activeFamilies = model.familiesByTarget[format.id] ?? []
        switch format.id {
        case Model.mergePDFTargetID: return ("Merge", "PDF")
        case Model.mergeTIFFTargetID: return ("Merge", "TIFF")
        case Model.mergeGIFTargetID: return ("Anim", "GIF")
        case "sheet": return ("Sheet", "PNG")
        case "icns": return ("ICNS", nil)
        case "jpg": return ("JPEG", activeFamilies == [.audio] ? (model.spectrogram ? "Spec" : "Wave") : activeFamilies == [.video] ? "Frame" : nil)
        case "png": return ("PNG", activeFamilies == [.audio] ? (model.spectrogram ? "Spec" : "Wave") : activeFamilies == [.video] ? "Frame" : nil)
        case "webp": return ("WebP", activeFamilies == [.audio] ? (model.spectrogram ? "Spec" : "Wave") : activeFamilies == [.video] ? "Frame" : nil)
        case "pdf", "tiff": return (format.id.uppercased(), activeFamilies == [.audio] ? (model.spectrogram ? "Spec" : "Wave") : activeFamilies == [.video] ? "Frame" : nil)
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
                WindowBlurBackdrop(scheme: scheme).ignoresSafeArea()
            }

            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    overflowMenu
                }
                .padding(.top, 8)
                .padding(.trailing, 14)
                .padding(.bottom, 6)

                fileCanvas
                    .padding(.horizontal, 14)

                if let status = model.updatingStatus {
                    statusBanner(status)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                } else if let update = model.availableUpdate {
                    updateAvailableBanner(update)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                } else if let toolUpdate = model.availableToolUpdate {
                    toolUpdateBanner(toolUpdate)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                } else if model.shouldShowToolBanner, let tools = model.toolStatus {
                    missingToolsBanner(tools)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                } else if !model.message.isEmpty {
                    inlineNoticeBanner
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                }

                if !model.items.isEmpty {
                    actionRow
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                } else {
                    Spacer().frame(height: 12)
                }
            }
            // Loaded: the content hugs files, honeycomb formats and actions, and the window matches it cleanly.
            .fixedSize(horizontal: false, vertical: !model.items.isEmpty)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                model.contentDidLayout(height: height)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .animation(morphAnimation, value: model.items.count)
            .animation(morphAnimation, value: model.choices.map(\.id))
            .animation(morphAnimation, value: model.hasActiveBanner)
        }
        .ignoresSafeArea(edges: .top)
        .frame(width: 560)
        .onDrop(of: [UTType.fileURL.identifier, UTType.url.identifier], isTargeted: $model.dropActive, perform: model.acceptDrop)
        .onChange(of: model.hasActiveBanner) { _, _ in model.updateWindowSize(animated: true) }
    }

    // MARK: - Minimal Top-Right Overflow Menu

    private var overflowMenu: some View {
        Menu {
            // Finder's own wording; ⌘1 / ⌘2 live in the menu bar's View menu.
            Toggle("as Icons", isOn: viewBinding(.icons))
            Toggle("as List", isOn: viewBinding(.list))
            Divider()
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
            Button("Clear All (Hold ⎋)") {
                withAnimation(morphAnimation) { model.clearAll() }
            }
            .disabled(model.items.isEmpty || model.busy)
            Divider()
            Button(model.finderExtensionEnabled ? "Disable Finder Right-Click" : "Enable Finder Right-Click") {
                model.toggleFinderExtension()
            }
            Menu("Convert Again") {
                Picker("Preferred Source", selection: $model.repeatSource) {
                    Text("Prefer Originals").tag(Model.RepeatSource.original)
                    Text("Prefer Latest Conversions").tag(Model.RepeatSource.latest)
                }
                .pickerStyle(.inline)
            }
            .disabled(model.busy)
            Toggle("Completion Sound", isOn: $model.completionSound)
            #if MOTION_PREVIEW
            Divider()
            Picker("Reorder Style", selection: $model.reorderStyle) {
                Text("Live tile").tag(Model.ReorderStyle.live)
                Text("Native drag").tag(Model.ReorderStyle.system)
            }
            #endif
            Button("Check for App Updates…") { model.checkForUpdates(interactive: true) }
                .disabled(model.busy || model.updatingStatus != nil)
            Button("Check for Tool Updates…") { model.checkForToolUpdates(interactive: true) }
                .disabled(model.busy || model.updatingStatus != nil)
        } label: {
            TablerIcon(glyph: .settings, size: 16, strokeWidth: 1.75)
                .foregroundStyle(gearHovered ? .primary : .secondary)
                .frame(width: 26, height: 26)
                .background {
                    Circle().fill(Color.primary.opacity(gearHovered ? 0.08 : 0))
                }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26, height: 26)
        .onHover { gearHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: gearHovered)
        .accessibilityLabel("Settings and actions")
    }

    private func viewBinding(_ mode: Model.ViewMode) -> Binding<Bool> {
        Binding(get: { model.viewMode == mode }, set: { _ in
            withAnimation(morphAnimation) { model.viewMode = mode }
        })
    }

    // MARK: - File Icon Grid / Drop Canvas

    private var fileCanvas: some View {
        ZStack {
            if model.items.isEmpty {
                Button { model.chooseFiles() } label: {
                    VStack(spacing: 14) {
                        WordBoxMark(width: 112)
                            .background {
                                if !reduceMotion && !reduceTransparency && contrast != .increased {
                                    LogoPulse(dropActive: model.dropActive)
                                        .frame(width: 560, height: 440)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                            .foregroundStyle(model.dropActive ? QueueGeometry.selection.opacity(0.88) : Color.primary.opacity(0.24))
                            .scaleEffect(model.dropActive && !reduceMotion ? 1.04 : 1.0)
                            .animation(morphAnimation, value: model.dropActive)
                        VStack(spacing: 4) {
                            Text(model.dropActive ? "Release to add" : "Drop files or paste links (⌘V)")
                                .font(.system(size: 14.5, weight: .semibold))
                            Text("Images, SVG, Video, Audio, PDF, Docs, Excel & Data")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(model.dropActive ? QueueGeometry.selection : Color.primary.opacity(0.88))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
                .accessibilityLabel("Choose files, drop files, or press Command V to paste")
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                let items = model.items
                let selectedID = model.selectedID
                let busy = model.busy
                // Files and formats share one recessed concentric canvas with a quiet hairline shelf divider.
                VStack(spacing: 0) {
                    Group {
                        if model.viewMode == .icons { iconGrid(items, selectedID: selectedID, busy: busy) }
                        else { fileList(items, selectedID: selectedID, busy: busy) }
                    }
                    .transition(.opacity)
                    .frame(height: model.fileViewportHeight)

                    if !model.choices.isEmpty && !model.hasPendingLinks {
                        Rectangle()
                            .fill(scheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.06))
                            .frame(height: 1)
                            .padding(.horizontal, QueueGeometry.inset)
                        formatGrid
                            .padding(.horizontal, QueueGeometry.inset)
                            .padding(.top, 10)
                            .padding(.bottom, QueueGeometry.inset)
                    }
                }
                .transition(.opacity)
            }
        }
        // Empty: the canvas fills the window. Loaded: it hugs files + formats and the window follows.
        .frame(maxWidth: .infinity, maxHeight: model.items.isEmpty ? .infinity : nil)
        .fixedSize(horizontal: false, vertical: !model.items.isEmpty)
        .background {
            CanvasReferenceBridge(model: model)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: QueueGeometry.canvasRadius, style: .continuous)
            let wellFill: Color = model.dropActive
                ? QueueGeometry.selection.opacity(scheme == .dark ? 0.12 : 0.075)
                : (scheme == .dark ? Color.black.opacity(0.20) : Color.black.opacity(0.038))
            let borderColor: Color = model.dropActive
                ? QueueGeometry.selection.opacity(0.78)
                : (contrast == .increased
                    ? Color.primary.opacity(0.34)
                    : (scheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.075)))
            let borderWidth: CGFloat = model.dropActive ? 1.5 : (contrast == .increased ? 1.25 : 1.0)
            shape.fill(wellFill)
                .overlay {
                    shape.strokeBorder(borderColor, lineWidth: borderWidth)
                }
        }
        .overlay(alignment: .topLeading) {
            floatingDraggedOverlay
        }
        .overlay {
            ClearPoofOverlay(burst: model.poofBurst, scheme: scheme, reduceMotion: reduceMotion) {
                model.poofBurst = nil
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .scaleEffect(model.dropActive && !reduceMotion ? 1.006 : 1.0)
        .animation(morphAnimation, value: model.dropActive)
    }

    @ViewBuilder
    private var floatingDraggedOverlay: some View {
        if model.reorderStyle == .live,
           let dragID = model.dragID,
           let item = model.items.first(where: { $0.id == dragID }),
           model.dragFrameInCanvas.width > 0 {
            let isList = model.viewMode == .list
            let liftScale: CGFloat = (!reduceMotion && !model.dragSettling) ? (isList ? 1.015 : 1.055) : 1.0
            FileTile(
                item: item,
                model: model,
                selected: model.selectedID == item.id,
                busy: model.busy,
                row: isList,
                isFloatingPreview: true,
                onSelect: {},
                onQuickLook: {},
                onReveal: {},
                onVerify: {},
                retry: {},
                remove: {}
            )
            .frame(width: model.dragFrameInCanvas.width, height: model.dragFrameInCanvas.height)
            .scaleEffect(liftScale)
            .shadow(
                color: .black.opacity(model.dragSettling ? 0 : (scheme == .dark ? 0.34 : 0.20)),
                radius: model.dragSettling ? 0 : (isList ? 8 : 14),
                y: model.dragSettling ? 0 : (isList ? 3 : 6)
            )
            .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.0), value: model.dragSettling)
            .position(x: model.dragFrameInCanvas.midX, y: model.dragFrameInCanvas.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func tile(_ item: QueueItem, selectedID: UUID?, busy: Bool, row: Bool) -> some View {
        FileTile(
            item: item,
            model: model,
            selected: selectedID == item.id,
            busy: busy,
            row: row,
            onSelect: { model.selectedID = item.id },
            onQuickLook: { model.toggleQuickLook(for: item.id) },
            onReveal: { model.revealOutputs(for: item.id) },
            onVerify: { model.verifyOutputExistence(for: item.id) },
            retry: { model.start(only: Model.isMergeTarget(model.target) ? nil : item.id) }
        ) {
            withAnimation(morphAnimation) { model.removeItem(item.id) }
        }
        .id(item.id)
    }

    private func iconGrid(_ items: [QueueItem], selectedID: UUID?, busy: Bool) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                QueueGridLayout {
                    ForEach(items) { item in
                        tile(item, selectedID: selectedID, busy: busy, row: false)
                            .transition(.asymmetric(
                                insertion: reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)).combined(with: .offset(y: 5)),
                                removal: reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96))
                            ))
                    }
                    AddMoreTile(disabled: busy) { model.chooseFiles() }
                }
            }
            // Scrolled tiles disappear under the canvas's own concentric edge.
            .clipShape(RoundedRectangle(cornerRadius: QueueGeometry.canvasRadius, style: .continuous))
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: model.selectedID) { _, id in
                if let id { reader.scrollTo(id) }
            }
        }
    }

    /// Finder list view: a quiet header, then one 24 pt row per file with Kind, Size and Result columns.
    private func fileList(_ items: [QueueItem], selectedID: UUID?, busy: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, ListColumns.icon + 7)
                Text("Kind").frame(width: ListColumns.kind, alignment: .leading).padding(.leading, ListColumns.gap)
                Text("Size").frame(width: ListColumns.size, alignment: .trailing)
                Text("Result").frame(width: ListColumns.result, alignment: .leading).padding(.leading, ListColumns.gap)
                Color.clear.frame(width: ListColumns.trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, ListColumns.inset)
            .frame(height: QueueGeometry.listHeader - 4)
            .padding(.horizontal, QueueGeometry.inset)
            .padding(.top, 4)
            .accessibilityHidden(true)

            ScrollViewReader { reader in
                ScrollView {
                    ZStack(alignment: .top) {
                        // Stationary alternating row stripes so dragged rows never flash light/dark during reorder.
                        VStack(spacing: 0) {
                            ForEach(0..<items.count, id: \.self) { rowIndex in
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.primary.opacity(rowIndex.isMultiple(of: 2) ? 0 : 0.035))
                                    .frame(height: QueueGeometry.rowHeight)
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                        VStack(spacing: 0) {
                            ForEach(items) { item in
                                tile(item, selectedID: selectedID, busy: busy, row: true)
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
                            }
                            AddFilesRow(disabled: busy) { model.chooseFiles() }
                        }
                    }
                    .padding(.horizontal, QueueGeometry.inset)
                    .padding(.bottom, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.selectedID) { _, id in
                    if let id { reader.scrollTo(id) }
                }
            }
        }
    }

    // MARK: - Dynamic Morphing Format Capsule Shelf

    private var formatGrid: some View {
        FormatSelectorGrid(
            choices: model.choices,
            selectedID: model.target,
            disabled: model.busy,
            labelFor: chipLabel(for:),
            onSelect: { id in withAnimation(morphAnimation) { model.target = id } }
        )
    }

    // MARK: - Compact Bottom Action Row

    @ViewBuilder
    private var actionRow: some View {
        let content = HStack(spacing: 10) {
            destinationButton

            Spacer(minLength: 8)

            if model.completionCount > 0 && !model.busy {
                let verb = model.completionIsDownload ? "downloaded" : "saved"
                Text(model.completionCount == 1 ? "1 file \(verb)" : "\(model.completionCount) files \(verb)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
                    .task(id: model.completionID) {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { model.completionCount = 0 }
                    }
            }

            if hasOptions {
                optionsButton
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }

            primaryActionButton
        }
        .animation(morphAnimation, value: hasOptions)

        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 10) { content }
        } else {
            content
        }
    }

    @ViewBuilder
    private var destinationButton: some View {
        let control = OutputDestinationButton(model: model, hovered: $folderHovered)
        if #available(macOS 26, *) {
            control.glassEffectID("destination", in: glassNS)
        } else {
            control
        }
    }

    @ViewBuilder
    private var optionsButton: some View {
        let btn = Button {
            withAnimation(morphAnimation) { showingOptions.toggle() }
        } label: {
            TablerIcon(glyph: .adjustmentsHorizontal, size: 15, strokeWidth: 1.85)
        }
        .buttonStyle(TactileGlassButtonStyle(
            iconOnly: true,
            selected: showingOptions || model.stripMetadata || (model.hasPendingLinks ? model.downloadQuality != .best : model.limitKB > 0)
        ))
        .accessibilityLabel(model.hasPendingLinks ? "Download options" : "Conversion options")
        .disabled(model.busy)
        .popover(isPresented: $showingOptions, arrowEdge: .top) {
            OptionsView(model: model)
        }
        .onChange(of: showingOptions) { _, open in
            model.isOptionsPopoverOpen = open
        }

        if #available(macOS 26, *) {
            btn.glassEffectID("options", in: glassNS)
        } else {
            btn
        }
    }

    // Keep the same control and hit region through fast start/finish transitions.
    // Replacing the button with a matched glass sibling can leave the old hit target active.
    private var primaryActionButton: some View {
        let label: String = {
            if model.busy { return "Stop" }
            if model.autoStartAfterLoad { return model.hasPendingLinks ? "Download…" : "Starting…" }
            if model.hasPendingLinks {
                if model.hasLocalFiles && primaryHovered { return "Download items first" }
                return model.pendingLinkCount > 1 ? "Download \(model.pendingLinkCount)" : "Download"
            }
            if model.hasConversions { return "Convert Again" }
            if model.target == Model.mergePDFTargetID || model.target == Model.mergeTIFFTargetID { return "Merge" }
            if model.target == Model.mergeGIFTargetID { return "Create GIF" }
            return model.items.count > 1 ? "Convert \(model.items.count)" : "Convert"
        }()
        return Button {
            if model.busy {
                model.cancellation?.cancel()
            } else {
                model.triggerPrimaryAction()
            }
        } label: {
            HStack(spacing: 6) {
                if model.busy {
                    TablerIcon(glyph: .playerStop, size: 12, strokeWidth: 2.1)
                }
                Text(label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(reduceMotion ? .identity : .interpolate)
            }
            .frame(minWidth: 112)
        }
        .buttonStyle(TactileGlassButtonStyle(prominent: !model.busy))
        .keyboardShortcut(model.busy ? .cancelAction : .defaultAction)
        .accessibilityLabel(model.busy ? (model.hasPendingLinks ? "Stop download" : "Stop conversion") : label)
        .disabled(!model.busy && (model.updatingStatus != nil || (!model.hasPendingLinks && (model.invalidOptions || model.target.isEmpty))))
        .onHover { primaryHovered = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: label)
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

    private func toolUpdateBanner(_ update: ToolUpdate) -> some View {
        bannerChrome {
            HStack(spacing: 8) {
                TablerIcon(glyph: .arrowDownCircle, size: 14.5, strokeWidth: 1.9)
                    .foregroundStyle(Color.accentColor)
                Text(update.summaryText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Update") { model.installAvailableToolUpdate() }
                    .disabled(model.busy)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button {
                    withAnimation(morphAnimation) {
                        model.availableToolUpdate = nil
                        model.updateWindowSize(animated: true)
                    }
                } label: {
                    TablerIcon(glyph: .x, size: 12, strokeWidth: 2.2)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss tool update notice")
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

// MARK: - Output Destination Capsule (High-Contrast SwiftUI Button + Anchored Native NSMenu)

private struct OutputDestinationButton: View {
    @Bindable var model: Model
    @Binding var hovered: Bool
    @State private var anchorView: NSView?
    @State private var menuRunner = DestinationMenuRunner()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isCustom: Bool { model.outputDirectory != nil }
    private var labelTitle: String {
        if let dir = model.outputDirectory { return dir.lastPathComponent }
        return model.hasPendingLinks ? "Downloads" : "Same folder"
    }

    var body: some View {
        let primaryInk: Color = scheme == .dark ? Color.white.opacity(0.94) : Color.black.opacity(0.86)
        let secondaryInk: Color = scheme == .dark ? Color.white.opacity(hovered ? 0.82 : 0.64) : Color.black.opacity(hovered ? 0.72 : 0.56)
        let chevronInk: Color = scheme == .dark ? Color.white.opacity(hovered ? 0.70 : 0.48) : Color.black.opacity(hovered ? 0.60 : 0.42)

        Button {
            showMenu()
        } label: {
            HStack(spacing: 6) {
                TablerIcon(glyph: .folder, size: 14, strokeWidth: 1.9)
                    .foregroundStyle(isCustom ? QueueGeometry.selection : secondaryInk)
                Text(labelTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                TablerIcon(glyph: .selector, size: 12, strokeWidth: 1.95)
                    .foregroundStyle(chevronInk)
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(height: 34)
            .frame(maxWidth: 186)
            .modifier(GlassCapsuleModifier(interactive: !model.busy))
            .contentShape(Capsule())
        }
        .buttonStyle(ChipPressStyle())
        .fixedSize(horizontal: true, vertical: false)
        .disabled(model.busy)
        .background {
            MenuAnchorBridge(anchorView: $anchorView)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityLabel("Output folder: \(labelTitle)")
    }

    private func showMenu() {
        guard let anchor = anchorView else { return }
        let menu = NSMenu()
        menuRunner.actions.removeAll()
        var activeItem: NSMenuItem?

        func add(_ title: String, checked: Bool = false, action: @escaping () -> Void) {
            let item = menu.addItem(withTitle: title, action: #selector(DestinationMenuRunner.run(_:)), keyEquivalent: "")
            item.target = menuRunner
            item.tag = menuRunner.actions.count
            if checked {
                item.state = .on
                activeItem = item
            }
            menuRunner.actions.append(action)
        }

        let currentPath = model.outputDirectory?.standardizedFileURL.path
        let desktopPath = URL.desktopDirectory.standardizedFileURL.path
        let downloadsPath = URL.downloadsDirectory.standardizedFileURL.path

        add("Same Folder", checked: currentPath == nil) { model.outputDirectory = nil }
        add("Desktop", checked: currentPath == desktopPath) { model.outputDirectory = URL.desktopDirectory }
        add("Downloads", checked: currentPath == downloadsPath) { model.outputDirectory = URL.downloadsDirectory }
        menu.addItem(.separator())
        add("Choose Folder…") { model.chooseOutput() }
        if let dir = model.outputDirectory {
            menu.addItem(.separator())
            add("Show \"\(dir.lastPathComponent)\" in Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir.path)
            }
        }

        menu.popUp(positioning: activeItem, at: NSPoint(x: 0, y: anchor.bounds.height + 6), in: anchor)
    }
}

private final class DestinationMenuRunner: NSObject {
    var actions: [() -> Void] = []
    @objc func run(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }
}

private struct MenuAnchorBridge: NSViewRepresentable {
    @Binding var anchorView: NSView?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { anchorView = view }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if anchorView !== nsView {
            DispatchQueue.main.async { anchorView = nsView }
        }
    }
}

// MARK: - Honeycomb Equal-Width Capsule Layout (Hexagonal Half-Pitch Row Stagger)

private struct HoneycombCapsuleLayout: Layout {
    static let maxColumns = 6
    static let pillHeight: CGFloat = 33
    static let hSpacing: CGFloat = 7.5
    static let vSpacing: CGFloat = 7
    static let maxPillWidth: CGFloat = 84

    static func rowCounts(for count: Int) -> [Int] {
        guard count > 0 else { return [] }
        if count <= maxColumns { return [count] }
        let rows = Int(ceil(Double(count) / Double(maxColumns)))
        let base = count / rows
        let rem = count % rows
        var best: [Int] = Array(repeating: base, count: rows)
        var bestScore = Int.min
        let limit = 1 << rows
        for mask in 0..<limit where mask.nonzeroBitCount == rem {
            var arr = [Int]()
            arr.reserveCapacity(rows)
            for i in 0..<rows {
                arr.append(base + ((mask >> i) & 1))
            }
            var alternations = 0
            for i in 0..<(rows - 1) where arr[i] != arr[i + 1] {
                alternations += 1
            }
            var symmetry = 0
            for i in 0..<rows where arr[i] == arr[rows - 1 - i] {
                symmetry += 1
            }
            let topBias = arr[0] - arr[rows - 1]
            let score = alternations * 100 + symmetry * 10 + topBias
            if score > bestScore {
                bestScore = score
                best = arr
            }
        }
        return best
    }

    private struct Geometry {
        let rows: [Int]
        let shifts: [CGFloat]
        let pillWidth: CGFloat
        let midUnit: CGFloat
    }

    private func computeGeometry(maxWidth: CGFloat, count: Int) -> Geometry {
        let rows = Self.rowCounts(for: count)
        guard !rows.isEmpty else {
            return Geometry(rows: [], shifts: [], pillWidth: Self.maxPillWidth, midUnit: 0)
        }
        var shifts = Array(repeating: CGFloat(0), count: rows.count)
        for r in 1..<rows.count {
            if rows[r] != rows[r - 1] {
                // Counts differ by 1: natural centering already staggers centers by exact 0.5 pitch.
                shifts[r] = shifts[r - 1]
            } else {
                // Equal row counts: flip half-pitch shift so adjacent rows always interlock like hexagons.
                shifts[r] = abs(shifts[r - 1]) < 0.001 ? 0.5 : 0.0
            }
        }
        var minU = CGFloat.greatestFiniteMagnitude
        var maxU = -CGFloat.greatestFiniteMagnitude
        for r in 0..<rows.count {
            let start = -CGFloat(rows[r] - 1) / 2.0 + shifts[r]
            let end = start + CGFloat(rows[r] - 1)
            minU = min(minU, start)
            maxU = max(maxU, end)
        }
        let span = max(0, maxU - minU)
        let fitted = (maxWidth - span * Self.hSpacing) / (span + 1.0)
        let pillWidth = max(56, min(Self.maxPillWidth, floor(fitted * 2) / 2))
        return Geometry(rows: rows, shifts: shifts, pillWidth: pillWidth, midUnit: (minU + maxU) / 2.0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 508
        let rows = Self.rowCounts(for: subviews.count)
        let totalHeight = CGFloat(rows.count) * Self.pillHeight + CGFloat(max(0, rows.count - 1)) * Self.vSpacing
        return CGSize(width: maxWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let geo = computeGeometry(maxWidth: bounds.width, count: subviews.count)
        let pitch = geo.pillWidth + Self.hSpacing
        var subviewIndex = 0
        for r in 0..<geo.rows.count {
            let count = geo.rows[r]
            let startUnit = -CGFloat(count - 1) / 2.0 + geo.shifts[r]
            let topY = bounds.minY + CGFloat(r) * (Self.pillHeight + Self.vSpacing)
            for j in 0..<count {
                guard subviewIndex < subviews.count else { return }
                let centerX = bounds.midX + (startUnit + CGFloat(j) - geo.midUnit) * pitch
                subviews[subviewIndex].place(
                    at: CGPoint(x: centerX - geo.pillWidth / 2.0, y: topY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: geo.pillWidth, height: Self.pillHeight)
                )
                subviewIndex += 1
            }
        }
    }
}

// MARK: - Format Selector (120 Hz Metal Particle Flight + Complete Under-Fill + Native Liquid Glass Tinting)

private struct FormatAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct FormatSelectorGrid: View {
    let choices: [Format]
    let selectedID: String
    let disabled: Bool
    let labelFor: (Format) -> (title: String, tag: String?)
    let onSelect: (String) -> Void

    @State private var pillRects: [String: CGRect] = [:]
    @State private var lastSelectedID: String = ""
    @State private var introPending = true
    @State private var flightToken = 0
    @State private var flightRequest: FormatFlightRequest? = nil
    /// Button currently receiving the 120 Hz Metal fill underneath clear glass.
    @State private var fillingID: String? = nil
    /// Button whose white label has lit up in sync with the arriving fluid front.
    @State private var litID: String? = nil
    /// Button holding the settled native Liquid Glass `.tint(QueueGeometry.selection)`.
    @State private var tintedID: String? = nil
    @State private var transitionTask: Task<Void, Never>? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var glass: Bool {
        if #available(macOS 26, *) { return !reduceTransparency }
        return false
    }

    private var animated: Bool {
        !reduceMotion && !reduceTransparency && contrast != .increased
    }

    var body: some View {
        let shelf = HoneycombCapsuleLayout {
            ForEach(choices) { format in
                let label = labelFor(format)
                FormatChip(
                    formatID: format.id,
                    title: label.title,
                    tag: label.tag,
                    selected: selectedID == format.id,
                    lit: litID == format.id,
                    filling: fillingID == format.id,
                    tinted: tintedID == format.id,
                    disabled: disabled,
                    glass: glass
                ) {
                    onSelect(format.id)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }

        Group {
            if #available(macOS 26, *), glass {
                GlassEffectContainer(spacing: 4) { shelf }
            } else {
                shelf
            }
        }
        .backgroundPreferenceValue(FormatAnchors.self) { anchors in
            GeometryReader { proxy in
                let resolved = anchors.mapValues { proxy[$0] }
                FormatFlowMetalView(request: flightRequest, animated: animated)
                    .padding(-FormatFlowMetrics.padding)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onAppear {
                        pillRects = resolved
                        triggerIntroIfReady(rects: resolved)
                    }
                    .onChange(of: resolved) { _, newRects in
                        pillRects = newRects
                        if introPending {
                            triggerIntroIfReady(rects: newRects)
                        }
                    }
            }
        }
        .onChange(of: selectedID) { old, new in
            guard old != new else { return }
            lastSelectedID = old
            startFlight(from: old, to: new)
        }
        .onChange(of: choices.map(\.id)) { _, _ in
            settleSelection()
        }
        .onChange(of: animated) { _, enabled in
            if !enabled { settleSelection() }
        }
        .onDisappear { settleSelection() }
    }

    private func settleSelection() {
        transitionTask?.cancel()
        transitionTask = nil
        flightRequest = nil
        fillingID = nil
        litID = selectedID
        tintedID = selectedID
        lastSelectedID = selectedID
        introPending = false
    }

    private func triggerIntroIfReady(rects: [String: CGRect]) {
        guard introPending, let targetRect = rects[selectedID], targetRect.width > 1 else { return }
        introPending = false
        lastSelectedID = selectedID
        guard animated else {
            litID = selectedID
            tintedID = selectedID
            return
        }
        let duration = FormatFlowMetrics.duration(from: nil, to: targetRect)
        flightToken &+= 1
        fillingID = selectedID
        litID = nil
        tintedID = nil
        flightRequest = FormatFlightRequest(token: flightToken, sourceRect: nil, targetRect: targetRect, duration: duration, isIntro: true)
        scheduleHandoff(for: selectedID, duration: duration)
    }

    private func startFlight(from oldID: String, to newID: String) {
        transitionTask?.cancel()
        guard animated, let targetRect = pillRects[newID], targetRect.width > 1 else {
            settleSelection()
            return
        }
        let sourceRect = pillRects[oldID]
        let duration = FormatFlowMetrics.duration(from: sourceRect, to: targetRect)
        flightToken &+= 1
        // Release source tint & label immediately as the 640 GPU particles erupt from it.
        withAnimation(.easeOut(duration: 0.11)) {
            litID = nil
            tintedID = nil
        }
        fillingID = newID
        flightRequest = FormatFlightRequest(token: flightToken, sourceRect: sourceRect, targetRect: targetRect, duration: duration, isIntro: false)
        scheduleHandoff(for: newID, duration: duration)
    }

    private func scheduleHandoff(for id: String, duration: Double) {
        transitionTask?.cancel()
        transitionTask = Task { @MainActor in
            // Illuminate white typography right as the fluid wave sweeps underneath the label (~36% into flight).
            let lightDelay = duration * 0.36
            try? await Task.sleep(for: .seconds(lightDelay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.13)) {
                litID = id
            }

            // Engage native Liquid Glass `.tint(QueueGeometry.selection)` as the Metal under-fill reaches 100%.
            let tintDelay = max(0.01, duration * 0.78 - lightDelay)
            try? await Task.sleep(for: .seconds(tintDelay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                tintedID = id
                fillingID = nil
            }
        }
    }
}

struct FormatChip: View {
    let formatID: String
    let title: String
    let tag: String?
    let selected: Bool
    /// White typography lit in sync with arrival.
    let lit: Bool
    /// Receiving 120 Hz Metal under-fill through clear glass.
    let filling: Bool
    /// Settled native Liquid Glass `.tint(QueueGeometry.selection)`.
    let tinted: Bool
    let disabled: Bool
    var glass = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: lit ? .semibold : .medium))
                    .lineLimit(1)
                if let tag {
                    Text(tag)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(lit ? Color.white.opacity(0.90) : Color.secondary)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(lit ? Color.white : Color.primary.opacity(hovered ? 1.0 : 0.92))
            .minimumScaleFactor(0.88)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: HoneycombCapsuleLayout.pillHeight, maxHeight: HoneycombCapsuleLayout.pillHeight)
            .background {
                let shape = Capsule(style: .continuous)
                if !glass {
                    shape.fill(selected ? QueueGeometry.selection : Color.primary.opacity(hovered ? 0.085 : 0.045))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
                }
                if contrast == .increased {
                    shape.strokeBorder(selected ? QueueGeometry.selection : Color.secondary, lineWidth: 1)
                }
            }
            .modifier(ChipGlass(enabled: glass, filling: filling, tinted: tinted, interactive: !disabled))
            .contentShape(Capsule(style: .continuous))
        }
        .accessibilityLabel(Text([title, tag].compactMap { $0 }.joined(separator: " ")))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .anchorPreference(key: FormatAnchors.self, value: .bounds) { [formatID: $0] }
        .buttonStyle(ChipPressStyle())
        .disabled(disabled)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
}

/// Native Liquid Glass tinting for the settled selected button, clear lens while Metal particles fill underneath,
/// and regular interactive glass for unselected buttons.
private struct ChipGlass: ViewModifier {
    let enabled: Bool
    let filling: Bool
    let tinted: Bool
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *), enabled {
            content.glassEffect(variant, in: Capsule(style: .continuous))
        } else {
            content
        }
    }

    @available(macOS 26, *)
    private var variant: Glass {
        let base: Glass
        if tinted {
            base = .regular.tint(QueueGeometry.selection)
        } else if filling {
            base = .clear
        } else {
            base = .regular
        }
        return interactive ? base.interactive() : base
    }
}

private struct ChipPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? 0.96 : 1.0)
            .opacity(enabled ? 1 : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

// MARK: - Options Popover (Quality, Max Size, Target File Size Cap, Strip EXIF/Metadata)

struct OptionsView: View {
    @Bindable var model: Model

    private var hasImage: Bool { model.activeFiles.contains { $0.family == .image } }
    private var hasVideo: Bool { model.activeFiles.contains { $0.family == .video } }
    private var hasAudio: Bool { model.activeFiles.contains { $0.family == .audio } }
    private var targetFamily: Family? { Engine.formatByID[model.target]?.family }
    private var outputVideo: Bool { targetFamily == .video }
    private var outputImage: Bool { targetFamily == .image || model.target == "pdf" }
    private var hasPDF: Bool { model.activeFiles.contains { $0.family == .pdf } && model.target != "txt" && model.target != Model.mergePDFTargetID }

    private var showQuality: Bool {
        (hasImage && ["jpg", "webp", "avif", "heic", "jp2"].contains(model.target))
            || (hasVideo && outputVideo && model.target != "prores")
            || (hasAudio && ["jpg", "webp", "heic"].contains(model.target))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheets: [String] = []
    @State private var estimate: String?
    private var estimateKey: String {
        "\(model.activeFiles.first?.url.path ?? "")-\(model.target)-\(model.quality)-\(model.maxDimension)-\(model.limitKB)-\(model.losslessWebP)"
    }

    private func option(_ title: String, _ setting: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            Toggle(title, isOn: setting).labelsHidden()
        }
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
                    ForEach([8, 25, 50], id: \.self) { n in
                        Button("\(n) MB") { model.limitUnit = 1000; model.limitText = String(n) }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                    }
                }
            }
            if model.limitKB < 0 {
                Text("Enter at least 1 KB or clear the field.").foregroundStyle(.red).font(.caption)
            } else if model.limitKB > 0 {
                option("Allow smaller dimensions", $model.allowResize)
                    .controlSize(.small)
                if model.target == "png" {
                    Text(model.allowResize ? "PNG keeps transparency and only shrinks if needed." : "PNG is lossless. Allow smaller dimensions if the file exceeds the limit.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.target == "webp" {
                option("Lossless WebP", $model.losslessWebP).controlSize(.small)
            }
            if let first = model.activeFiles.first, model.activeFiles.count == 1 {
                Divider()
                HStack {
                    Text("Input  " + first.fileSizeText)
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
                  ["png", "jpg", "heic", "avif", "webp"].contains(model.target), model.limitKB >= 0 else { return }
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
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                if model.hasPendingLinks {
                HStack {
                    Text("Download")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("WEB MEDIA")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("Quality")
                    Spacer()
                    Picker("Download quality", selection: $model.downloadQuality) {
                        ForEach(DownloadQuality.allCases) { quality in
                            Text(quality.label).tag(quality)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 146)
                }

                option("Strip metadata", $model.stripMetadata)

                Text("Saves to \(model.outputDirectory?.lastPathComponent ?? "Downloads") in a QuickTime-playable format.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
            HStack {
                Text(model.hasWorkbook ? "Export" : "Options")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(
                    model.target == Model.mergePDFTargetID ? "PDF" :
                    model.target == Model.mergeTIFFTargetID ? "TIFF" :
                    model.target == Model.mergeGIFTargetID ? "Animated GIF" :
                    model.target == "sheet" ? "Contact Sheet" :
                    model.target.uppercased()
                )
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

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
                .task(id: model.activeFiles.first?.url) {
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
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: Int(model.quality))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $model.quality, in: 1...100, step: 1)
                        .accessibilityLabel("Quality")
                }
            }

            if model.canLimit {
                compression
                    .padding(12)
                    .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 14))
                    .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: model.limitKB > 0)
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

            if hasImage || hasVideo || hasAudio || hasPDF {
                option("Strip metadata (EXIF & GPS)", $model.stripMetadata)
            }

            if hasImage {
                option("First frame only", $model.firstFrame)
            }

            if hasAudio && outputImage {
                option("Spectrogram view", $model.spectrogram)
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
                if !Model.isMergeTarget(model.target) {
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
            }
            }
            .padding(18)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13))
        .toggleStyle(.switch)
        .controlSize(.small)
        .frame(width: 326)
        .frame(maxHeight: min(520, max(240, (model.window?.screen?.visibleFrame.height ?? 720) - 140)))
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: model.losslessWebP)
        .disabled(model.busy)
    }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.allowsFloats = false
        formatter.minimum = 1
        return formatter
    }()
}
