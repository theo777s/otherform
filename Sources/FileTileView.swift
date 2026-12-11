import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - File Grid Tile (Tabler Icons + Live Output Check + Drag-Out + Size Delta + Quick Look)

struct FileTile: View {
    let item: QueueItem
    let selected: Bool
    let busy: Bool
    let onSelect: () -> Void
    let onQuickLook: () -> Void
    let onReveal: () -> Void
    let onVerify: () -> Void
    let remove: () -> Void

    @ViewState<Bool> private var hovered = false
    @ViewState<Bool> private var showingError = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var draggableURL: URL? {
        guard item.state == .done, item.outputExists else { return nil }
        return item.outputs.first
    }

    var body: some View {
        tileContent
            .onTapGesture(count: 2) { onQuickLook() }
            .onTapGesture(count: 1) { onSelect() }
            .ifLet(draggableURL) { view, outputURL in
                view.onDrag {
                    NSItemProvider(contentsOf: outputURL) ?? NSItemProvider(object: outputURL as NSURL)
                }
            }
    }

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
                    .help(
                        item.state == .done
                            ? (item.outputExists ? "Drag out to share, or press Space to Quick Look" : "Item moved or deleted")
                            : item.url.path
                    )

                if item.state == .converting {
                    ProgressView(value: min(1.0, max(0.0, item.progress)))
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                        .frame(height: 6)
                        .padding(.horizontal, 6)
                } else {
                    Text(subtitleText)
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

private extension View {
    @ViewBuilder
    func ifLet<T, Content: View>(_ value: T?, transform: (Self, T) -> Content) -> some View {
        if let value {
            transform(self, value)
        } else {
            self
        }
    }
}
