import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - File Grid Tile (Tabler Icons + Live Output Check + Drag-Out + Size Delta + Quick Look)

struct FileTile: View {
    let item: QueueItem
    let model: Model
    let selected: Bool
    let busy: Bool
    let onSelect: () -> Void
    let onQuickLook: () -> Void
    let onReveal: () -> Void
    let onVerify: () -> Void
    let retry: () -> Void
    let remove: () -> Void

    @ViewState<Bool> private var hovered = false
    @ViewState<Bool> private var showingError = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View { tileContent }

    private var tileContent: some View {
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

                // Refined Tabler status badge on bottom-right of thumbnail
                if item.state == .done {
                    if item.outputExists {
                        ZStack {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 18, height: 18)
                                .overlay {
                                    Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)
                                }
                            TablerIcon(glyph: .check, size: 10.5, strokeWidth: 2.7)
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .offset(x: 4, y: 4)
                        .transition(.scale.combined(with: .opacity))
                    } else {
                        ZStack {
                            Circle()
                                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                                .frame(width: 18, height: 18)
                                .overlay {
                                    Circle().strokeBorder(
                                        Color.secondary.opacity(0.65),
                                        style: StrokeStyle(lineWidth: 1.15, dash: [2.2, 2.2])
                                    )
                                }
                            TablerIcon(glyph: .help, size: 10.5, strokeWidth: 2.3)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .offset(x: 4, y: 4)
                        .transition(.scale.combined(with: .opacity))
                    }
                } else if item.state == .failed || item.state == .cancelled {
                    Button { showingError = true } label: {
                        ZStack {
                            Circle()
                                .fill(item.state == .failed ? Color.red : Color.secondary)
                                .frame(width: 18, height: 18)
                                .overlay {
                                    Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)
                                }
                            TablerIcon(glyph: item.state == .failed ? .alertCircle : .circleX, size: 11, strokeWidth: 2.2)
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .offset(x: 4, y: 4)
                    .help(item.state == .failed ? "Show error" : "Cancelled")
                    .popover(isPresented: $showingError) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(item.error ?? item.state.rawValue)
                                .textSelection(.enabled)
                            Button("Retry") { showingError = false; retry() }
                                .disabled(busy)
                        }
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
                    .help(
                        item.state == .done
                            ? (item.outputExists ? "Drag out to share, or press Space to Quick Look" : "Item moved or deleted")
                            : item.url.path
                    )

                if item.state == .converting {
                    ProgressView(value: min(1.0, max(0.0, item.progress)))
                        .progressViewStyle(.linear)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: item.progress)
                        .controlSize(.mini)
                        .frame(height: 6)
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
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 116)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.10) : hovered ? Color.primary.opacity(0.075) : Color.primary.opacity(0.03))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(hovered ? 0.14 : 0.06),
                            lineWidth: selected ? 1.25 : 0.75
                        )
                }
        }
        .overlay {
            TileInteraction(tile: self)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                if !item.outputs.isEmpty && item.outputExists {
                    Button(action: onReveal) {
                        TablerIcon(glyph: .folder, size: 12, strokeWidth: 2.0)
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
                        TablerIcon(glyph: .x, size: 10.5, strokeWidth: 2.3)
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
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: item.state)
        .onHover { isHovering in
            hovered = isHovering
            if isHovering && item.state == .done {
                onVerify()
            }
        }
    }

    private var subtitleText: String {
        switch item.state {
        case .done:
            if !item.outputExists {
                return "Moved or deleted"
            }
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
        case .ready: return "\(item.ext) · \(item.fileSizeText)"
        }
    }

    private var subtitleColor: Color {
        switch item.state {
        case .failed: return .red
        case .done:
            if !item.outputExists { return .orange }
            if let delta = item.sizeDeltaInfo, delta.smaller { return .green }
            return .secondary
        default: return .secondary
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
                TablerIcon(glyph: .plus, size: 20, strokeWidth: 1.9)
                Text("Add")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(hovered ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 116)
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

// Give the same AppKit view ownership of local moves, Finder drags and secondary clicks.
private struct TileInteraction: NSViewRepresentable {
    let tile: FileTile

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        Surface.tiles.add(view)
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.tile = tile
        view.toolTip = tile.model.items.count > 1 ? "Drag to reorder or right-click for actions" : "Right-click for actions"
    }

    final class Surface: NSView, NSDraggingSource {
        static let tiles = NSHashTable<Surface>.weakObjects()
        private weak var destination: Surface?
        private var preview: NSImageView?
        var tile: FileTile!
        private var origin: NSPoint?
        private var actions: [() -> Void] = []
        private var highlighted = false { didSet { needsDisplay = true } }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Keep the error popover button clickable underneath the drag surface.
            let p = convert(point, from: superview)
            if tile?.item.state == .failed || tile?.item.state == .cancelled,
               abs(p.x - bounds.midX - 25) < 14, abs(p.y - 44) < 16 { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
            origin = event.locationInWindow
            tile.onSelect()
            if event.clickCount == 2 { tile.onQuickLook() }
        }

        private func target(at point: NSPoint) -> Surface? {
            Self.tiles.allObjects.first { view in
                view !== self && view.window === window && view.tile?.model === tile.model &&
                view.visibleRect.contains(view.convert(point, from: nil))
            }
        }

        private func endMove() {
            origin = nil
            destination?.highlighted = false
            destination = nil
            preview?.removeFromSuperview()
            preview = nil
        }

        override func mouseUp(with event: NSEvent) {
            defer { endMove() }
            guard origin != nil, preview != nil, let other = target(at: event.locationInWindow) else { return }
            let source = tile.item.id, dest = other.tile.item.id
            withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.2)) {
                tile.model.reorder(source, to: dest)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            let point = event.locationInWindow
            guard let start = origin, !tile.model.busy, let content = window?.contentView,
                  hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            let p = content.convert(point, from: nil)
            let image = tile.item.thumbnail ?? tile.item.icon
            if !content.bounds.contains(p) || tile.model.items.count == 1 {
                endMove()
                guard let url = tile.item.outputs.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return }
                let drag = NSDraggingItem(pasteboardWriter: url as NSURL)
                let local = convert(point, from: nil)
                drag.setDraggingFrame(NSRect(x: local.x - 26, y: local.y - 26, width: 52, height: 52), contents: image)
                beginDraggingSession(with: [drag], event: event, source: self)
                return
            }
            if preview == nil {
                let view = NSImageView(image: image)
                view.alphaValue = 0.78
                view.imageScaling = .scaleProportionallyUpOrDown
                content.addSubview(view)
                preview = view
            }
            preview?.frame = NSRect(x: p.x - 26, y: p.y - 26, width: 52, height: 52)
            let next = target(at: point)
            if destination !== next {
                destination?.highlighted = false
                destination = next
                next?.highlighted = true
            }
            autoscroll(with: event)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        override func draw(_ dirtyRect: NSRect) {
            guard highlighted else { return }
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11)
            path.lineWidth = 2
            path.stroke()
        }

        override func rightMouseDown(with event: NSEvent) {
            origin = nil
            tile.onSelect()
            let menu = NSMenu()
            actions.removeAll()
            func add(_ title: String, _ action: @escaping () -> Void) {
                let item = menu.addItem(withTitle: title, action: #selector(runAction(_:)), keyEquivalent: "")
                item.target = self
                item.tag = actions.count
                actions.append(action)
            }
            add("Quick Look", tile.onQuickLook)
            let model = tile.model, id = tile.item.id
            if tile.item.state == .done && tile.item.outputExists { add("Show in Finder", tile.onReveal) }
            else { let url = tile.item.url; add("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
            if !model.busy {
                if tile.item.state == .done {
                    add("Convert Again") { model.resetItem(id); model.refreshChoices() }
                } else if tile.item.state == .failed || tile.item.state == .cancelled {
                    add("Retry", tile.retry)
                }
                if model.items.count > 1, let index = model.items.firstIndex(where: { $0.id == id }) {
                    menu.addItem(.separator())
                    for (title, next) in [("Move Earlier", index - 1), ("Move Later", index + 1)] where model.items.indices.contains(next) {
                        let destination = model.items[next].id
                        add(title) { model.reorder(id, to: destination) }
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
