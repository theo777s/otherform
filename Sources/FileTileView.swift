import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// Concentric geometry and shared accent tokens for the queue canvas and tiles.
enum QueueGeometry {
    static let inset: CGFloat = 12
    static let tileRadius: CGFloat = 12
    static let tile = RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
    /// Concentric with the macOS window corner at 14 pt outer margin — never rounder than the window itself.
    static let canvasRadius: CGFloat = 14
    static let thumbnail: CGFloat = 80
    static let tileHeight: CGFloat = 138
    static let gridSpacing: CGFloat = 10
    static let gridColumns: Int = 4
    static let rowHeight: CGFloat = 24
    static let listHeader: CGFloat = 26
    /// Unified macOS selection blue shared by format pills, Convert button, tile names and list rows (6.00:1 white, 4.85:1 secondary).
    static let selection = Color(red: 0.015, green: 0.36, blue: 0.84)

    /// Deterministic slot rect inside the icon grid's document view (top-left origin).
    static func iconSlotFrame(index: Int, containerWidth: CGFloat) -> CGRect {
        let cols = gridColumns
        let spacing = gridSpacing
        let inner = max(1, containerWidth - 2 * inset)
        let tileW = (inner - CGFloat(cols - 1) * spacing) / CGFloat(cols)
        let col = index % cols
        let row = index / cols
        return CGRect(
            x: inset + CGFloat(col) * (tileW + spacing),
            y: inset + CGFloat(row) * (tileHeight + spacing),
            width: tileW,
            height: tileHeight
        )
    }

    /// Deterministic row rect inside the list view's document view (top-left origin).
    static func listRowFrame(index: Int, containerWidth: CGFloat) -> CGRect {
        CGRect(
            x: inset,
            y: CGFloat(index) * rowHeight,
            width: max(1, containerWidth - 2 * inset),
            height: rowHeight
        )
    }
}

// MARK: - Deterministic Non-Lazy Grid Layout (Smooth Velocity-Preserving Spring Reflow)

struct QueueGridLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 532
        let count = max(1, subviews.count)
        let rows = Int(ceil(Double(count) / Double(QueueGeometry.gridColumns)))
        let height = 2 * QueueGeometry.inset
            + CGFloat(rows) * QueueGeometry.tileHeight
            + CGFloat(max(0, rows - 1)) * QueueGeometry.gridSpacing
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, subview) in subviews.enumerated() {
            let slot = QueueGeometry.iconSlotFrame(index: index, containerWidth: bounds.width)
            subview.place(
                at: CGPoint(x: bounds.minX + slot.minX, y: bounds.minY + slot.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: slot.width, height: slot.height)
            )
        }
    }
}

// MARK: - Flipped AppKit Coordinate Bridge for fileCanvas

struct CanvasReferenceBridge: NSViewRepresentable {
    let model: Model

    final class FlippedReferenceView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> FlippedReferenceView {
        let view = FlippedReferenceView()
        model.canvasReferenceView = view
        return view
    }

    func updateNSView(_ nsView: FlippedReferenceView, context: Context) {
        model.canvasReferenceView = nsView
    }
}

// MARK: - File Grid Tile (Tabler Icons + Live Output Check + Drag-Out + Size Delta + Quick Look)

struct FileTile: View {
    let item: QueueItem
    let model: Model
    let selected: Bool
    let busy: Bool
    /// List view: one tight Finder-style row instead of a tile.
    var row = false
    /// When rendered inside the floating drag overlay above the canvas.
    var isFloatingPreview = false
    let onSelect: () -> Void
    let onQuickLook: () -> Void
    let onReveal: () -> Void
    let onVerify: () -> Void
    let retry: () -> Void
    let remove: () -> Void

    @State fileprivate var hovered = false
    @State fileprivate var showingError = false
    @State private var glintStart: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private static let hasMetalLibrary = Bundle.main.url(forResource: "default", withExtension: "metallib") != nil

    private var isDraggedPlaceholder: Bool {
        !isFloatingPreview && model.dragID == item.id && model.reorderStyle == .live
    }

    private var isSystemDragPlaceholder: Bool {
        !isFloatingPreview && model.dragID == item.id && model.reorderStyle == .system
    }

    var fittedThumbnailSize: CGSize {
        let box = QueueGeometry.thumbnail
        guard let thumb = item.thumbnail, thumb.size.width > 0, thumb.size.height > 0 else {
            return CGSize(width: 64, height: 64)
        }
        let fit = min(box / thumb.size.width, box / thumb.size.height)
        return CGSize(width: thumb.size.width * fit, height: thumb.size.height * fit)
    }

    @ViewBuilder
    var body: some View {
        Group {
            if row { rowContent } else { tileContent }
        }
        .overlay(alignment: row ? .trailing : .topLeading) {
            if !busy && !isFloatingPreview && !isDraggedPlaceholder && !item.history.batches.isEmpty {
                Menu {
                    Button("Original · " + item.name) { model.selectVersion(0, for: item.id) }
                    Divider()
                    ForEach(item.history.batches.indices.reversed(), id: \.self) { index in
                        let batch = item.history.batches[index]
                        Button(batch.files.count == 1 ? batch.files[0].lastPathComponent : "\(batch.files.count) files · " + batch.files[0].lastPathComponent) {
                            model.selectVersion(index + 1, for: item.id)
                        }
                    }
                } label: {
                    Text("\(item.history.selection + 1)/\(item.history.batches.count + 1)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 5).frame(height: 17)
                        .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                        .overlay(Capsule().strokeBorder(.primary.opacity(0.16), lineWidth: 0.75))
                        .frame(minHeight: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.trailing, row ? 36 : 0)
                .padding(.leading, row ? 0 : 3)
                .accessibilityLabel("Versions of " + item.name)
                .accessibilityValue(item.displayURL.lastPathComponent)
                .accessibilityHint("Choose the preferred source in Settings.")
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0), value: item.displayURL)
    }

    /// Opens the error popover; the drag surface calls it for clicks on the badge.
    func showError() { showingError = true }

    /// Centre of the status badge in the tile, measured from the top-left, so the drag surface can pass clicks to it.
    func badgeCentre(in size: CGSize) -> CGPoint {
        let box = QueueGeometry.thumbnail
        let top: CGFloat = 8
        let fitted = fittedThumbnailSize
        if item.thumbnail != nil {
            return CGPoint(x: size.width / 2 + fitted.width / 2 - 4, y: top + (box - fitted.height) / 2 + fitted.height - 4)
        }
        return CGPoint(x: size.width / 2 + box / 2 - 12, y: top + box - 8)
    }

    private var displayTitle: String {
        item.isPendingLink ? item.name : item.displayURL.lastPathComponent
    }

    private var displayTooltip: String {
        item.isPendingLink ? (item.sourceURL?.absoluteString ?? item.name) : item.displayURL.path
    }

    private var tileContent: some View {
        let fitted = fittedThumbnailSize

        return ZStack {
            VStack(spacing: 7) {
                thumbnailArtwork
                    .id(item.displayURL)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.94)))
                    .background {
                        ForEach((1..<3).reversed(), id: \.self) { depth in
                            if depth <= item.history.selection {
                                let index = item.history.selection - depth
                                Image(nsImage: item.preview(for: index) ?? item.originalThumbnail ?? item.icon)
                                    .resizable().scaledToFit()
                                    .frame(width: fitted.width, height: fitted.height)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .scaleEffect(1 - CGFloat(depth) * 0.06)
                                    .offset(x: -CGFloat(depth) * 6, y: -CGFloat(depth) * 4)
                                    .blur(radius: reduceMotion || reduceTransparency || contrast == .increased ? 0 : CGFloat(depth) * 0.65)
                                    .opacity(depth == 1 ? 0.65 : 0.35)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .frame(width: QueueGeometry.thumbnail, height: QueueGeometry.thumbnail)
                    .scaleEffect(!isFloatingPreview && hovered && !busy && !reduceMotion ? 1.035 : 1)
                    .offset(y: !isFloatingPreview && hovered && !busy && !reduceMotion ? -1.5 : 0)
                    .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.08), value: hovered)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: item.thumbnail != nil)
                    .padding(.top, 8)

                VStack(spacing: 2) {
                    // Finder marks the selected name, not the artwork: no card or plate behind the file.
                    Text(displayTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background {
                            Capsule(style: .continuous)
                                .fill(QueueGeometry.selection)
                                .opacity(selected ? 1 : 0)
                        }

                    // Constant 14pt slot prevents vertical layout shift between ready, converting, and done.
                    Group {
                        if item.state == .converting {
                            GeometryReader { geo in
                                let clamped = min(1.0, max(0.04, item.progress))
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.12))
                                    Capsule()
                                        .fill(QueueGeometry.selection)
                                        .frame(width: max(4, geo.size.width * clamped))
                                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: clamped)
                                }
                                .frame(height: 4)
                                .frame(maxHeight: .infinity, alignment: .center)
                            }
                            .padding(.horizontal, 6)
                        } else {
                            Text(subtitleText)
                                .contentTransition(reduceMotion ? .identity : .numericText())
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(subtitleColor)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(height: 14)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            }
            .frame(maxWidth: .infinity)
            .frame(height: QueueGeometry.tileHeight)
            .clearHoldJiggle(progress: isFloatingPreview ? 0 : model.clearHoldProgress, seed: item.id.hashValue, reduceMotion: reduceMotion)
            .opacity(isDraggedPlaceholder ? 0 : (isSystemDragPlaceholder ? 0.28 : 1))
            .transaction { if isDraggedPlaceholder { $0.animation = nil } }

            if !isFloatingPreview {
                TileInteraction(tile: self)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: QueueGeometry.tileHeight)
        .contentShape(QueueGeometry.tile)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        // Keep the controls clear of the version menu, regardless of the artwork's aspect ratio.
        .overlay(alignment: .topTrailing) {
            if !busy && !isFloatingPreview && !isDraggedPlaceholder {
                HStack(spacing: 8) {
                    if !item.outputs.isEmpty {
                        tileAction(.folderFilled, label: "Show in Finder", action: onReveal)
                    }
                    tileAction(.x, label: "Remove from list", action: remove)
                }
                .padding(.trailing, 2)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: item.state)
        .onChange(of: item.history.selection) { if item.state != .done || item.history.selection != item.history.batches.count { glintStart = nil } }
        .onChange(of: item.state) { old, new in
            if old == .converting && new == .done && !reduceMotion && Self.hasMetalLibrary {
                glintStart = CACurrentMediaTime()
            }
        }
        .task(id: glintStart) {
            guard glintStart != nil else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            if !Task.isCancelled { glintStart = nil }
        }
        .onHover { isHovering in
            guard !isFloatingPreview else { return }
            hovered = isHovering
            if isHovering && !item.history.batches.isEmpty {
                onVerify()
            }
        }
    }

    private func tileAction(_ glyph: TablerGlyph, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            TablerIcon(glyph: glyph, size: glyph == .x ? 16 : 17, strokeWidth: 3.5)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var thumbnailArtwork: some View {
        let base = Group {
            if let thumb = item.thumbnail {
                // Fit, as Finder does: a portrait photo stays portrait, a PDF shows its page.
                Image(nsImage: thumb)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(scheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.1), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.16), radius: 2.5, y: 1)
                    .overlay(alignment: .bottomTrailing) { statusBadge.offset(x: 6, y: 6) }
                    .transition(.opacity)
            } else if item.isPendingLink {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.05))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        }
                    if item.isLoadingMetadata {
                        ProgressView().controlSize(.small)
                    } else {
                        TablerIcon(glyph: .arrowDownCircle, size: 22, strokeWidth: 1.75)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 68, height: 68)
                .overlay(alignment: .bottomTrailing) { statusBadge.offset(x: 4, y: 4) }
            } else {
                Image(nsImage: item.icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) { statusBadge.offset(x: -2, y: 2) }
            }
        }
        .frame(maxWidth: QueueGeometry.thumbnail, maxHeight: QueueGeometry.thumbnail)

        if let start = glintStart, !reduceMotion, Self.hasMetalLibrary, !isFloatingPreview {
            TimelineView(.animation) { _ in
                let progress = min(1.0, max(0.0, (CACurrentMediaTime() - start) / 0.38))
                base
                    .compositingGroup()
                    .colorEffect(
                        ShaderLibrary.bundle(.main).completionGlint(.float2(80, 80), .float(progress)),
                        isEnabled: progress > 0 && progress < 1
                    )
            }
        } else {
            base
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if item.state == .done {
            if !item.outputs.isEmpty && (!hovered || busy) {
                TablerIcon(glyph: .check, size: 17, strokeWidth: 3.4)
                    .foregroundStyle(Color.green)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.22), radius: 2, y: 1)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.82).combined(with: .opacity))
                    .accessibilityLabel("Converted")
            }
        } else if item.state == .failed || item.state == .cancelled {
            Button { showingError = true } label: {
                ZStack {
                    Circle().fill(item.state == .failed ? Color.red : Color.secondary).frame(width: 20, height: 20)
                        .overlay { Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5) }
                    TablerIcon(glyph: item.state == .failed ? .alertCircle : .circleX, size: 12, strokeWidth: 2.2)
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.state == .failed ? "Show error" : "Cancelled")
            .popover(isPresented: $showingError) {
                ErrorPopover(message: item.error ?? item.state.rawValue, busy: busy) {
                    showingError = false; retry()
                }
            }
        }
    }

    var errorBinding: Binding<Bool> { $showingError }

    var subtitleText: String {
        switch item.state {
        case .done:
            if item.outputs.isEmpty { return "Original" }
            if let delta = item.sizeDeltaInfo {
                return delta.text
            }
            if item.outputs.count == 1 {
                return "→ " + item.outputs[0].pathExtension.uppercased()
            }
            return "\(item.outputs.count) files"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .converting: return "\(Int(item.progress * 100))%"
        case .ready:
            if item.isPendingLink {
                return item.isLoadingMetadata ? "Fetching info…" : "\(item.linkHost ?? "Link") · Link"
            }
            return "\(item.ext) · \(item.fileSizeText)"
        }
    }

    var subtitleColor: Color {
        switch item.state {
        case .failed: return .red
        case .done:
            if let delta = item.sizeDeltaInfo, delta.smaller { return .green }
            return .secondary
        default: return .secondary
        }
    }
}

// MARK: - List Row (Finder list view: tight, columned, informative)

enum ListColumns {
    static let icon: CGFloat = 18
    static let kind: CGFloat = 118
    static let size: CGFloat = 60
    static let result: CGFloat = 104
    static let trailing: CGFloat = 26
    static let gap: CGFloat = 12
    static let inset: CGFloat = 8
}

extension FileTile {
    /// Finder's Kind column: "MPEG-4 movie", "PNG image".
    var kindText: String {
        if item.isPendingLink { return item.linkHost ?? "Web link" }
        return UTType(filenameExtension: item.displayURL.pathExtension.lowercased())?.localizedDescription ?? item.ext
    }

    var rowContent: some View {
        let ink = selected ? Color.white : Color.primary
        let quiet = selected ? Color.white.opacity(0.86) : Color.secondary
        return ZStack {
            HStack(spacing: 0) {
                HStack(spacing: 7) {
                    rowIcon
                    Text(displayTitle)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(kindText)
                    .foregroundStyle(quiet)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: ListColumns.kind, alignment: .leading)
                    .padding(.leading, ListColumns.gap)
                Text(item.displaySize)
                    .foregroundStyle(quiet)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(width: ListColumns.size, alignment: .trailing)
                resultCell(quiet: quiet)
                    .padding(.trailing, item.history.batches.isEmpty || busy ? 0 : 38)
                    .frame(width: ListColumns.result, alignment: .leading)
                    .padding(.leading, ListColumns.gap)
                Color.clear.frame(width: ListColumns.trailing)
            }
            .font(.system(size: 12))
            .padding(.horizontal, ListColumns.inset)
            .frame(height: QueueGeometry.rowHeight)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(QueueGeometry.selection)
                } else if isFloatingPreview {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.regularMaterial)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                        }
                }
            }
            .clearHoldJiggle(progress: isFloatingPreview ? 0 : model.clearHoldProgress, seed: item.id.hashValue, reduceMotion: reduceMotion)
            .opacity(isDraggedPlaceholder ? 0 : (isSystemDragPlaceholder ? 0.28 : 1))
            .transaction { if isDraggedPlaceholder { $0.animation = nil } }

            if !isFloatingPreview {
                TileInteraction(tile: self)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: QueueGeometry.rowHeight)
        .contentShape(Rectangle())
        .overlay(alignment: .trailing) {
            if !isFloatingPreview && !isDraggedPlaceholder {
                HStack(spacing: 2) {
                    if item.state == .failed || item.state == .cancelled {
                        Button { showError() } label: {
                            TablerIcon(glyph: .alertCircle, size: 13, strokeWidth: 2)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected ? Color.white : (item.state == .failed ? Color.red : Color.secondary))
                        .accessibilityLabel("Show error")
                    } else if !busy && hovered {
                        Button(action: remove) {
                            TablerIcon(glyph: .x, size: 15, strokeWidth: 3.5)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(quiet)
                        .accessibilityLabel("Remove \(item.name)")
                        .transition(.opacity)
                    }
                }
                .padding(.trailing, 4)
            }
        }
        .rowPopover(isPresented: errorBinding, message: item.error ?? item.state.rawValue, busy: busy, retry: retry)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover {
            guard !isFloatingPreview else { return }
            hovered = $0
            if $0 && !item.history.batches.isEmpty { onVerify() }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }

    @ViewBuilder
    private var rowIcon: some View {
        Group {
            if let thumb = item.thumbnail {
                Image(nsImage: thumb)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
            } else if item.isPendingLink {
                TablerIcon(glyph: .arrowDownCircle, size: 13, strokeWidth: 1.85)
                    .foregroundStyle(selected ? Color.white : Color.secondary)
            } else {
                Image(nsImage: item.icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: ListColumns.icon, height: ListColumns.icon)
    }

    @ViewBuilder
    private func resultCell(quiet: Color) -> some View {
        switch item.state {
        case .converting:
            HStack(spacing: 6) {
                GeometryReader { geo in
                    let clamped = min(1.0, max(0.04, item.progress))
                    ZStack(alignment: .leading) {
                        Capsule().fill((selected ? Color.white : Color.primary).opacity(0.16))
                        Capsule().fill(selected ? Color.white : QueueGeometry.selection)
                            .frame(width: max(4, geo.size.width * clamped))
                    }
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                }
                Text("\(Int(item.progress * 100))%")
                    .monospacedDigit()
                    .foregroundStyle(quiet)
                    .frame(width: 32, alignment: .trailing)
            }
        case .ready:
            Text(item.isPendingLink ? (item.isLoadingMetadata ? "Fetching…" : "Link") : "Ready").foregroundStyle(quiet)
        default:
            Text(item.state == .done ? item.percentageChange ?? subtitleText : subtitleText)
                .monospacedDigit()
                .foregroundStyle(selected ? Color.white : subtitleColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

private extension View {
    func rowPopover(isPresented: Binding<Bool>, message: String, busy: Bool, retry: @escaping () -> Void) -> some View {
        popover(isPresented: isPresented, arrowEdge: .trailing) {
            ErrorPopover(message: message, busy: busy) { isPresented.wrappedValue = false; retry() }
        }
    }
}

struct ErrorPopover: View {
    let message: String
    let busy: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message).textSelection(.enabled)
            Button("Retry", action: retry).disabled(busy)
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }
}

struct AddMoreTile: View {
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(hovered && !disabled ? 0.055 : 0.022))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    Color.primary.opacity(hovered && !disabled ? 0.24 : 0.12),
                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                )
                        }
                    TablerIcon(glyph: .plus, size: 19, strokeWidth: 1.85)
                }
                .frame(width: QueueGeometry.thumbnail, height: QueueGeometry.thumbnail)
                .padding(.top, 8)

                VStack(spacing: 2) {
                    Text("Add")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.vertical, 1.5)
                    Color.clear.frame(height: 14)
                }
                .padding(.bottom, 6)
            }
            .foregroundStyle(hovered && !disabled ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: QueueGeometry.tileHeight)
            .contentShape(QueueGeometry.tile)
        }
        .buttonStyle(TilePressStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.34 : 1.0)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: disabled)
        .accessibilityLabel("Add more files")
    }
}

struct AddFilesRow: View {
    var disabled = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                TablerIcon(glyph: .plus, size: 12, strokeWidth: 2)
                    .frame(width: ListColumns.icon, height: ListColumns.icon)
                Text("Add Files…")
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .foregroundStyle(hovered && !disabled ? Color.primary : Color.secondary)
            .padding(.horizontal, ListColumns.inset)
            .frame(height: QueueGeometry.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .onHover { hovered = $0 }
    }
}

private struct TilePressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && enabled && !reduceMotion ? 0.96 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

// MARK: - iOS SpringBoard-Smooth 1:1 Floating Reordering + Auto-Scroll + Finder Drag-Out

private struct TileInteraction: NSViewRepresentable {
    let tile: FileTile

    func makeNSView(context: Context) -> Surface {
        Surface()
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.tile = tile
        view.toolTip = nil
        if let scroll = view.enclosingScrollView {
            tile.model.queueScrollView = scroll
        }
    }

    final class Surface: NSView, NSDraggingSource {
        var tile: FileTile!
        private var originWindow: NSPoint?
        private var actions: [() -> Void] = []

        // 1:1 floating live reorder state (in flipped fileCanvas coordinates).
        private var moving = false
        private var grabPointInCanvas: CGPoint = .zero
        private var initialFrameInCanvas: CGRect = .zero
        private var lastSwapPair: (UUID, UUID)?
        private var lastSwapTime: CFTimeInterval = 0
        private var autoScrollTimer: Timer?
        private var lastDragWindowPoint: NSPoint = .zero

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

        private func rubberBand(_ value: CGFloat, min minVal: CGFloat, max maxVal: CGFloat, limit: CGFloat = 18) -> CGFloat {
            if value < minVal {
                let excess = minVal - value
                return minVal - limit * (1 - exp(-excess / limit))
            }
            if value > maxVal {
                let excess = value - maxVal
                return maxVal + limit * (1 - exp(-excess / limit))
            }
            return value
        }

        private func documentPoint(fromCanvas point: CGPoint, canvas: NSView, scroll: NSScrollView) -> (point: CGPoint, width: CGFloat)? {
            guard let doc = scroll.documentView else { return nil }
            let raw = doc.convert(point, from: canvas)
            let y = doc.isFlipped ? raw.y : doc.bounds.height - raw.y
            return (CGPoint(x: raw.x, y: y), doc.bounds.width)
        }

        private func canvasFrame(forSlotIndex index: Int, canvas: NSView, scroll: NSScrollView) -> CGRect? {
            guard let doc = scroll.documentView else { return nil }
            let docRect = tile.row
                ? QueueGeometry.listRowFrame(index: index, containerWidth: doc.bounds.width)
                : QueueGeometry.iconSlotFrame(index: index, containerWidth: doc.bounds.width)
            let nativeDocRect: NSRect
            if doc.isFlipped {
                nativeDocRect = docRect
            } else {
                nativeDocRect = NSRect(x: docRect.minX, y: doc.bounds.height - docRect.maxY,
                                       width: docRect.width, height: docRect.height)
            }
            return canvas.convert(nativeDocRect, from: doc)
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
            if !tile.row, tile.item.state == .failed || tile.item.state == .cancelled {
                let p = convert(event.locationInWindow, from: nil)
                let top = CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
                let badge = tile.badgeCentre(in: bounds.size)
                if hypot(top.x - badge.x, top.y - badge.y) < 15 { tile.onSelect(); tile.showError(); return }
            }
            originWindow = event.locationInWindow
            lastDragWindowPoint = event.locationInWindow
            tile.onSelect()
            if event.clickCount == 2 && !tile.item.isPendingLink { tile.onQuickLook() }
        }

        private func pickUp(startWindowPoint: NSPoint) {
            let model = tile.model
            guard let canvas = model.canvasReferenceView else { return }
            if let scroll = enclosingScrollView { model.queueScrollView = scroll }
            grabPointInCanvas = canvas.convert(startWindowPoint, from: nil)
            initialFrameInCanvas = canvas.convert(bounds, from: self)
            moving = true
            lastSwapPair = nil
            model.dragToken &+= 1

            var tx = Transaction()
            tx.animation = nil
            withTransaction(tx) {
                model.dragSettling = false
                model.dragFrameInCanvas = initialFrameInCanvas
                model.dragID = tile.item.id
            }
            startAutoScrollTimer()
        }

        private func stopAutoScrollTimer() {
            autoScrollTimer?.invalidate()
            autoScrollTimer = nil
        }

        private func startAutoScrollTimer() {
            stopAutoScrollTimer()
            autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.stepAutoScroll()
            }
        }

        private func stepAutoScroll() {
            guard moving, let model = tile?.model,
                  let canvas = model.canvasReferenceView,
                  let scroll = model.queueScrollView ?? enclosingScrollView,
                  let doc = scroll.documentView else { return }
            let clip = scroll.contentView
            let maxScrollY = max(0, doc.bounds.height - clip.bounds.height)
            guard maxScrollY > 1 else { return }

            let clipInCanvas = canvas.convert(clip.bounds, from: clip)
            let midY = model.dragFrameInCanvas.midY
            let margin: CGFloat = 28
            var delta: CGFloat = 0
            if midY < clipInCanvas.minY + margin {
                let ratio = min(1, max(0, (clipInCanvas.minY + margin - midY) / margin))
                delta = -ratio * 6.5
            } else if midY > clipInCanvas.maxY - margin {
                let ratio = min(1, max(0, (midY - (clipInCanvas.maxY - margin)) / margin))
                delta = ratio * 6.5
            }
            guard abs(delta) > 0.1 else { return }
            var origin = clip.bounds.origin
            let nextY = min(maxScrollY, max(0, origin.y + delta))
            guard abs(nextY - origin.y) > 0.1 else { return }
            origin.y = nextY
            clip.setBoundsOrigin(origin)
            scroll.reflectScrolledClipView(clip)
            reflowFromCurrentFrame()
        }

        private func endMove(animated: Bool) {
            originWindow = nil
            stopAutoScrollTimer()
            guard moving else { return }
            moving = false
            let model = tile.model
            let token = model.dragToken

            guard animated, !reduceMotion,
                  let canvas = model.canvasReferenceView,
                  let scroll = model.queueScrollView ?? enclosingScrollView,
                  let currentIndex = model.items.firstIndex(where: { $0.id == tile.item.id }),
                  let landedFrame = canvasFrame(forSlotIndex: currentIndex, canvas: canvas, scroll: scroll) else {
                var tx = Transaction()
                tx.animation = nil
                withTransaction(tx) {
                    model.dragSettling = false
                    model.dragID = nil
                }
                return
            }

            withAnimation(.spring(duration: 0.22, bounce: 0.0)) {
                model.dragSettling = true
                model.dragFrameInCanvas = landedFrame
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.23) { [weak model] in
                guard let model, model.dragToken == token else { return }
                var tx = Transaction()
                tx.animation = nil
                withTransaction(tx) {
                    model.dragSettling = false
                    model.dragID = nil
                }
            }
        }

        override func mouseUp(with event: NSEvent) {
            endMove(animated: true)
        }

        override func mouseDragged(with event: NSEvent) {
            let point = event.locationInWindow
            lastDragWindowPoint = point
            guard let start = originWindow, !tile.model.busy, let content = window?.contentView,
                  hypot(point.x - start.x, point.y - start.y) >= 3 else { return }

            if tile.model.reorderStyle == .system {
                beginSystemDrag(event)
                return
            }

            let contentPoint = content.convert(point, from: nil)
            let hasHistory = !tile.item.history.batches.isEmpty

            // Single converted file: drag straight out to Finder.
            if hasHistory && tile.model.items.count == 1 {
                guard let url = tile.model.resolvedActionURLs(for: tile.item.id).first else {
                    endMove(animated: false)
                    return
                }
                endMove(animated: false)
                startFinderDrag(url: url, event: event, point: point)
                return
            }

            // Multi-file converted drag-out: only resolve and hand off to Finder once pulled clearly past the window edge.
            if hasHistory && !content.bounds.insetBy(dx: -26, dy: -26).contains(contentPoint) {
                guard let url = tile.model.resolvedActionURLs(for: tile.item.id).first else {
                    endMove(animated: false)
                    return
                }
                endMove(animated: false)
                startFinderDrag(url: url, event: event, point: point)
                return
            }

            if !moving { pickUp(startWindowPoint: start) }
            guard moving, let canvas = tile.model.canvasReferenceView else { return }

            let nowInCanvas = canvas.convert(point, from: nil)
            let dx = nowInCanvas.x - grabPointInCanvas.x
            let dy = nowInCanvas.y - grabPointInCanvas.y

            let nextFrame: CGRect
            if tile.model.items.count == 1 {
                // Single unconverted file: gentle elastic rubber-band tug so it feels alive, never drops.
                let ex = rubberBand(initialFrameInCanvas.minX + dx, min: initialFrameInCanvas.minX, max: initialFrameInCanvas.minX, limit: 14)
                let ey = rubberBand(initialFrameInCanvas.minY + dy, min: initialFrameInCanvas.minY, max: initialFrameInCanvas.minY, limit: 14)
                nextFrame = CGRect(x: ex, y: ey, width: initialFrameInCanvas.width, height: initialFrameInCanvas.height)
            } else {
                let raw = initialFrameInCanvas.offsetBy(dx: dx, dy: dy)
                let bounds = canvas.bounds.insetBy(dx: 4, dy: 4)
                let minX = bounds.minX
                let maxX = max(minX, bounds.maxX - raw.width)
                let minY = bounds.minY
                let maxY = max(minY, bounds.maxY - raw.height)
                nextFrame = CGRect(
                    x: rubberBand(raw.minX, min: minX, max: maxX, limit: 18),
                    y: rubberBand(raw.minY, min: minY, max: maxY, limit: 18),
                    width: raw.width,
                    height: raw.height
                )
            }

            var tx = Transaction()
            tx.animation = nil
            withTransaction(tx) {
                tile.model.dragFrameInCanvas = nextFrame
            }

            if tile.model.items.count > 1 {
                reflowFromCurrentFrame()
            }
        }

        private func startFinderDrag(url: URL, event: NSEvent, point: NSPoint) {
            originWindow = nil
            let image = tile.item.thumbnail ?? tile.item.icon
            let drag = NSDraggingItem(pasteboardWriter: url as NSURL)
            let local = convert(point, from: nil)
            drag.setDraggingFrame(NSRect(x: local.x - 26, y: local.y - 26, width: 52, height: 52), contents: image)
            beginDraggingSession(with: [drag], event: event, source: self)
        }

        /// Smooth SpringBoard-style reflow driven by the carried tile's visual center against deterministic slots.
        private func reflowFromCurrentFrame() {
            let model = tile.model
            guard let canvas = model.canvasReferenceView,
                  let scroll = model.queueScrollView ?? enclosingScrollView else { return }
            let centerInCanvas = CGPoint(x: model.dragFrameInCanvas.midX, y: model.dragFrameInCanvas.midY)
            guard let (docPoint, docWidth) = documentPoint(fromCanvas: centerInCanvas, canvas: canvas, scroll: scroll) else { return }

            let id = tile.item.id
            guard let current = model.items.firstIndex(where: { $0.id == id }) else { return }

            var targetIndex: Int?
            if tile.row {
                for i in 0..<model.items.count {
                    let rect = QueueGeometry.listRowFrame(index: i, containerWidth: docWidth)
                    if rect.insetBy(dx: 0, dy: 4).contains(docPoint) {
                        targetIndex = i
                        break
                    }
                }
            } else {
                for i in 0..<model.items.count {
                    let rect = QueueGeometry.iconSlotFrame(index: i, containerWidth: docWidth)
                    if rect.insetBy(dx: rect.width * 0.18, dy: rect.height * 0.20).contains(docPoint) {
                        targetIndex = i
                        break
                    }
                }
            }

            guard let target = targetIndex, target != current else { return }
            let targetID = model.items[target].id
            let now = CACurrentMediaTime()
            if let last = lastSwapPair,
               ((last.0 == id && last.1 == targetID) || (last.0 == targetID && last.1 == id)),
               now - lastSwapTime < 0.045 {
                return
            }
            lastSwapPair = (id, targetID)
            lastSwapTime = now

            withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.0)) {
                model.reorder(id, to: targetID)
            }
        }

        // MARK: Native drag variant (optional preview toggle under ⚙ → Reorder Style)
        private var systemDragging = false

        private func beginSystemDrag(_ event: NSEvent) {
            guard !systemDragging else { return }
            guard let file = tile.model.resolvedActionURLs(for: tile.item.id).first else { return }
            let image = snapshot() ?? (tile.item.thumbnail ?? tile.item.icon)
            if tile.model.items.count > 1 {
                tile.model.dragID = tile.item.id
                moving = true
            }
            systemDragging = true
            let item = NSDraggingItem(pasteboardWriter: file as NSURL)
            item.setDraggingFrame(bounds, contents: image)
            let session = beginDraggingSession(with: [item], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        private func snapshot() -> NSImage? {
            guard let content = window?.contentView else { return nil }
            let rect = content.convert(convert(bounds, to: nil), from: nil)
            guard let rep = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            content.cacheDisplay(in: rect, to: rep)
            let image = NSImage(size: rect.size)
            image.addRepresentation(rep)
            return image
        }

        func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
            guard systemDragging, moving, let window,
                  let canvas = tile.model.canvasReferenceView,
                  let scroll = tile.model.queueScrollView ?? enclosingScrollView else { return }
            let winPt = window.convertPoint(fromScreen: screenPoint)
            let canvasPt = canvas.convert(winPt, from: nil)
            guard let (docPoint, docWidth) = documentPoint(fromCanvas: canvasPt, canvas: canvas, scroll: scroll) else { return }
            let id = tile.item.id
            guard let current = tile.model.items.firstIndex(where: { $0.id == id }) else { return }
            for i in 0..<tile.model.items.count where i != current {
                let rect = tile.row
                    ? QueueGeometry.listRowFrame(index: i, containerWidth: docWidth).insetBy(dx: 0, dy: 4)
                    : QueueGeometry.iconSlotFrame(index: i, containerWidth: docWidth).insetBy(dx: 16, dy: 20)
                if rect.contains(docPoint) {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.0)) {
                        tile.model.reorder(id, to: tile.model.items[i].id)
                    }
                    break
                }
            }
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            guard systemDragging else { return }
            systemDragging = false
            moving = false
            tile.model.dragID = nil
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : (systemDragging ? .move : [])
        }

        private var horizontalTravel: CGFloat = 0
        private var stepped = false
        private var lastScrollTime: CFTimeInterval = 0

        override func scrollWheel(with event: NSEvent) {
            guard !tile.model.busy, !tile.item.history.batches.isEmpty,
                  abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else {
                super.scrollWheel(with: event)
                return
            }
            guard event.momentumPhase.isEmpty else { return }
            let now = CACurrentMediaTime()
            if event.phase.contains(.began) || (event.phase.isEmpty && now - lastScrollTime > 0.35) {
                horizontalTravel = 0
                stepped = false
            }
            lastScrollTime = now
            horizontalTravel += event.scrollingDeltaX
            guard !stepped, !event.hasPreciseScrollingDeltas || abs(horizontalTravel) > 24 else { return }
            stepped = true
            let next = tile.item.history.selection + (horizontalTravel > 0 ? -1 : 1)
            tile.model.selectVersion(next, for: tile.item.id)
        }

        override func rightMouseDown(with event: NSEvent) {
            originWindow = nil
            tile.onSelect()
            let menu = NSMenu()
            actions.removeAll()
            func add(_ title: String, _ action: @escaping () -> Void) {
                let item = menu.addItem(withTitle: title, action: #selector(runAction(_:)), keyEquivalent: "")
                item.target = self
                item.tag = actions.count
                actions.append(action)
            }
            let model = tile.model, id = tile.item.id
            if tile.item.isPendingLink {
                if let sourceURL = tile.item.sourceURL {
                    add("Open Link in Browser") { NSWorkspace.shared.open(sourceURL) }
                }
                if tile.item.state == .failed || tile.item.state == .cancelled, tile.item.error != nil {
                    let tile = self.tile!
                    add("Show Error") { tile.showError() }
                }
                if !model.busy {
                    if tile.item.state == .failed || tile.item.state == .cancelled {
                        add("Retry", tile.retry)
                    }
                    if model.items.count > 1, let index = model.items.firstIndex(where: { $0.id == id }) {
                        menu.addItem(.separator())
                        for (title, next) in [("Move Earlier", index - 1), ("Move Later", index + 1)] where model.items.indices.contains(next) {
                            let destination = model.items[next].id
                            add(title) {
                                withAnimation(self.reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.0)) {
                                    model.reorder(id, to: destination)
                                }
                            }
                        }
                    }
                    menu.addItem(.separator())
                    add("Remove", tile.remove)
                }
                NSMenu.popUpContextMenu(menu, with: event, for: self)
                actions.removeAll()
                return
            }
            add("Quick Look", tile.onQuickLook)
            if tile.item.state == .failed || tile.item.state == .cancelled, tile.item.error != nil {
                let tile = self.tile!
                add("Show Error") { tile.showError() }
            }
            if !tile.item.outputs.isEmpty { add("Show in Finder", tile.onReveal) }
            else { let url = tile.item.url; add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
            if !model.busy {
                if tile.item.state == .done {
                    if !Model.isMergeTarget(model.target) && !model.inputs(for: tile.item, target: model.target).isEmpty {
                        add("Convert Again") { model.start(only: id) }
                    } else {
                        add("Choose Format for Original") { model.resetItem(id); model.refreshChoices() }
                    }
                } else if tile.item.state == .failed || tile.item.state == .cancelled {
                    add("Retry", tile.retry)
                }
                if model.items.count > 1, let index = model.items.firstIndex(where: { $0.id == id }) {
                    menu.addItem(.separator())
                    for (title, next) in [("Move Earlier", index - 1), ("Move Later", index + 1)] where model.items.indices.contains(next) {
                        let destination = model.items[next].id
                        add(title) {
                            withAnimation(self.reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.0)) {
                                model.reorder(id, to: destination)
                            }
                        }
                    }
                }
                menu.addItem(.separator())
                add("Remove", tile.remove)
            }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            actions.removeAll()
        }

        @objc private func runAction(_ sender: NSMenuItem) { actions[sender.tag]() }
    }
}
