import AppKit
import EditDayCore
import EditDayPipeline
import ImageIO
import SwiftUI

/// Photo, video and motion cutaways. Drag the body to move, an edge to trim; drop a file on a block to swap it.
struct CutawayLane: View {
    let model: ProjectModel
    let viewport: TimelineViewport
    /// Off in snapshots: ImageRenderer draws a placeholder over views with a drop destination.
    var acceptsDrops = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.04))
                .contentShape(Rectangle())
                .onTapGesture { model.timeline.select(nil) }
            ForEach(model.timeline.blocks) { block in
                CutawayBlockView(model: model, block: block, viewport: viewport, acceptsDrops: acceptsDrops)
            }
            ghost
        }
    }

    @ViewBuilder private var ghost: some View {
        if let drag = model.timeline.drag, case .cutaway = drag.target, let p = drag.proposal {
            let x = viewport.x(at: p.output.lowerBound), end = viewport.x(at: p.output.upperBound)
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(p.clamped ? Color.orange : .white, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                .frame(width: max(end - x, 2))
                .offset(x: x)
                .allowsHitTesting(false)
        }
    }
}

struct CutawayBlockView: View {
    let model: ProjectModel
    let block: CutawayBlock
    let viewport: TimelineViewport
    var acceptsDrops: Bool

    var body: some View {
        let c = block.cutaway
        let x = viewport.x(at: block.range.lowerBound)
        let width = max((block.range.upperBound - block.range.lowerBound) * viewport.pixelsPerSecond, 6)
        let selected = model.timeline.selected == .cutaway(c.id)
        let handle = min(7, width / 3)
        let color = Self.color(c.kind.rawValue)
        RoundedRectangle(cornerRadius: 6)
            .fill(color.opacity(block.shown == nil ? 0.15 : 0.42))
            .overlay(alignment: .trailing) { truncated(width: width) }
            .overlay(alignment: .leading) { label(width: width) }
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(selected ? Color.white : color,
                              style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: block.shown == nil ? [4, 3] : [])))
            .overlay(alignment: .leading) { edge(.start, width: handle) }
            .overlay(alignment: .trailing) { edge(.end, width: handle) }
            .frame(width: width)
            .contentShape(Rectangle())
            .onTapGesture { model.timeline.select(.cutaway(c.id)) }
            .gesture(drag(.body))
            .contextMenu {
                if c.kind != .motion {
                    Button("Swap File…") { model.timeline.chooseSwapFile(c.id) }
                } else {
                    Button("Render Now") { model.timeline.render(id: c.id) }
                }
                Button("Delete") { model.timeline.deleteCutaway(c.id) }
            }
            .modifier(FileDrop(enabled: acceptsDrops) { url in
                if c.kind == .motion {
                    model.statusLine = "A motion piece has no file to swap"
                } else {
                    model.timeline.swap(c.id, file: url, base: model.base)
                }
            })
            .help(c.asset ?? c.id)
            .offset(x: x)
    }

    private func drag(_ handle: CutawayDrag.Handle) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { model.timeline.dragChanged(.cutaway(id: block.id, handle: handle), translation: $0.translation.width) }
            .onEnded { _ in model.timeline.dragEnded() }
    }

    private func edge(_ handle: CutawayDrag.Handle, width: Double) -> some View {
        Color.white.opacity(0.25)
            .frame(width: width)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(drag(handle))
    }

    /// Hatching over the part a later cutaway hides.
    @ViewBuilder private func truncated(width: Double) -> some View {
        if let shown = block.shown, shown.upperBound < block.range.upperBound - 0.01 {
            let hidden = min(width, (block.range.upperBound - shown.upperBound) * viewport.pixelsPerSecond)
            Canvas { context, size in
                var path = Path()
                for offset in stride(from: -size.height, to: size.width, by: 7) {
                    path.move(to: CGPoint(x: offset, y: size.height))
                    path.addLine(to: CGPoint(x: offset + size.height, y: 0))
                }
                context.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: 2)
            }
            .frame(width: hidden)
            .clipped()
            .allowsHitTesting(false)
        }
    }

    private func label(width: Double) -> some View {
        let c = block.cutaway
        let status = model.timeline.motionStatus[c.id]
        return HStack(spacing: 5) {
            if c.kind.rawValue == "photo", width > 50, let asset = c.asset,
               let image = Thumbnails.image(model.directory.appendingPathComponent(asset)) {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 26, height: 34).clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: Self.icon(c.kind.rawValue)).font(.system(size: 10))
            }
            if width > 70 {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.title(c)).font(.system(size: 10, weight: .medium)).lineLimit(1)
                    if let badge = badge(status) {
                        Text(badge).font(.system(size: 8, weight: .semibold))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.orange.opacity(0.75), in: Capsule())
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(width: width, alignment: .leading)
        .clipped()
        .allowsHitTesting(false)
    }

    private func badge(_ status: MotionStatus?) -> String? {
        guard block.cutaway.kind == .motion else { return block.shown == nil ? "not shown" : nil }
        if model.timeline.rendering.contains(block.id) { return "rendering…" }
        if status?.stale == true { return "stale" }
        return block.shown == nil ? "not shown" : nil
    }

    static func title(_ c: Cutaway) -> String {
        if c.kind == .motion {
            return c.params?["template"]?.stringValue ?? c.params?["html"]?.stringValue ?? c.id
        }
        return c.asset.map { URL(fileURLWithPath: $0).lastPathComponent } ?? c.id
    }

    static func color(_ kind: String) -> Color {
        switch kind {
        case "photo": .teal
        case "video": .indigo
        case "motion": .purple
        default: .gray
        }
    }

    static func icon(_ kind: String) -> String {
        switch kind {
        case "photo": "photo"
        case "video": "film"
        case "motion": "sparkles"
        default: "square.dashed"
        }
    }
}

private struct FileDrop: ViewModifier {
    let enabled: Bool
    let onDrop: (URL) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: \.isFileURL) else { return false }
                onDrop(url)
                return true
            }
        } else {
            content
        }
    }
}

/// Small cached previews of photo assets.
@MainActor
enum Thumbnails {
    private static var cache: [String: CGImage] = [:]

    static func image(_ url: URL, maxSize: Int = 96) -> CGImage? {
        let key = "\(maxSize):\(url.path)"
        if let hit = cache[key] { return hit }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxSize]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if cache.count > 256 { cache.removeAll() }
        cache[key] = image
        return image
    }
}
