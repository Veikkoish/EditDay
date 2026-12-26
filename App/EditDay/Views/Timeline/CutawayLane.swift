import AppKit
import EditDayCore
import EditDayPipeline
import ImageIO
import SwiftUI

/// Photo, video and motion cutaways. Drag the body to move, an edge to trim; drop a file on a block to swap it.
struct CutawayLane: View {
    let model: ProjectModel
    let viewport: TimelineViewport
    let lane: Int
    /// Off in snapshots: ImageRenderer draws a placeholder over views with a drop destination.
    var acceptsDrops = true

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.04))
                .contentShape(Rectangle())
                .onTapGesture { model.timeline.select(nil) }
            ForEach(model.timeline.blocks.filter { model.timeline.lane($0.id) == lane }) { block in
                CutawayBlockView(model: model, block: block, viewport: viewport, acceptsDrops: acceptsDrops)
            }
            DragPreview(drag: model.timeline.drag, lane: lane, viewport: viewport)
        }
        // Keeps a lane with a single block from merging with it, which would report the block as wide as the lane.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Track \(TimelineModel.laneName(lane))")
    }
}

struct CutawayBlockView: View {
    let model: ProjectModel
    let block: CutawayBlock
    let viewport: TimelineViewport
    var acceptsDrops: Bool
    @State private var editing = false
    @State private var draft = ""
    @State private var editBase: EditBase?
    @State private var editParams: JSONValue?
    @FocusState private var focused: Bool

    /// The editable text of a text card (`params.values.text`), nil for other cutaways.
    private var cardText: String? {
        guard block.cutaway.kind == .motion, block.cutaway.params?["template"]?.stringValue == "text-card" else { return nil }
        return block.cutaway.params?["values"]?["text"]?.stringValue
    }

    private func commitEdit() {
        defer { editing = false }
        guard let base = editBase, let params = editParams, case .object(var top) = params,
              case .object(var values)? = top["values"], let old = values["text"]?.stringValue else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != old else { return }
        values["text"] = .string(text)
        top["values"] = .object(values)
        model.timeline.setParams(block.id, .object(top), base: base)
    }

    var body: some View {
        let c = block.cutaway
        let x = viewport.x(at: block.range.lowerBound)
        let width = max((block.range.upperBound - block.range.lowerBound) * viewport.pixelsPerSecond, 1)
        // The name stays off a later overlay that hides the end of this one.
        let visible = block.shown.map { min(width, ($0.upperBound - block.range.lowerBound) * viewport.pixelsPerSecond) } ?? width
        let selected = model.timeline.selection.contains(.graphic(c.id))
        let color = Self.color(c.kind.rawValue)
        RoundedRectangle(cornerRadius: 6)
            .fill(color.opacity(block.shown == nil ? 0.15 : 0.42))
            .overlay(alignment: .trailing) { truncated(width: width) }
            .overlay(alignment: .leading) {
                if visible + min(0, x) > 14 {
                    label(width: min(250, visible + min(0, x))).offset(x: max(0, -x))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(selected ? Color.primary : color,
                              style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: block.shown == nil ? [4, 3] : [])))
            .modifier(SwitchedOff(off: c.hidden == true))
            .modifier(TrimHandles(timeline: model.timeline, target: .graphic(c.id), width: width))
            .frame(width: width)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard let text = cardText else { return }
                model.timeline.click(.graphic(c.id))
                draft = text
                editBase = model.base
                editParams = c.params
                editing = true
                focused = true
            }
            .onTapGesture { model.timeline.click(.graphic(c.id)) }
            .overlay(alignment: .leading) {
                if editing {
                    TextField("Text", text: $draft)
                        .textFieldStyle(.plain).font(.system(size: 11, weight: .medium))
                        .focused($focused)
                        .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                        .onSubmit { commitEdit() }
                        .onExitCommand { editing = false }
                        .onChange(of: focused) { was, now in if was && !now && editing { commitEdit() } }
                }
            }
            .gesture(move)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("overlay-\(c.id)")
            .accessibilityLabel("Overlay \(c.title)")
            .accessibilityValue(selected ? "selected" : "not selected")
            .accessibilityAddTraits(.isButton)
            .contextMenu {
                if c.kind != .motion {
                    Button("Swap File…") { model.timeline.chooseSwapFile(c.id) }
                    Button("Find Another…") { model.findAnother(for: c) }
                } else {
                    Button("Render Now") { model.timeline.render(id: c.id) }
                }
                ClipMenu(timeline: model.timeline, target: .graphic(c.id))
            }
            .modifier(FileDrop(enabled: acceptsDrops) { url in
                if c.kind == .motion {
                    model.statusLine = "A motion piece has no file to swap"
                } else {
                    model.timeline.swap(c.id, file: url, base: model.base)
                }
            })
            .help(c.title)
            .overlay(alignment: .topLeading) {
                if selected || model.timeline.showAllKeyframes, let context = model.overlayContext(id: c.id) {
                    let grid = context.editing.grid
                    KeyframeTimelineMarkers(times: context.times, start: block.range.lowerBound,
                        pixelsPerSecond: viewport.pixelsPerSecond, now: model.playback.time, grid: grid, dimmed: !selected, seek: {
                            model.playback.pause()
                            model.timeline.seekFrame(grid.frame(at: $0))
                        },
                        selectedTime: model.timeline.selectedKeyframe.flatMap { $0.kind == .overlay && $0.clipID == c.id ? $0.time : nil },
                        select: { model.timeline.selectedKeyframe = KeyframeRef(kind: .overlay, clipID: c.id, time: $0) },
                        move: { model.moveOverlayKeyframe(id: c.id, at: $0, to: $1) })
                }
            }
            .overlay(alignment: .topLeading) {
                if selected || model.timeline.showAllKeyframes, c.camera?.isEmpty == false {
                    CameraStopMarkers(model: model, block: block, viewport: viewport, selected: selected)
                }
            }
            .offset(x: x)
    }

    private var move: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { model.timeline.dragChanged(.graphic(block.id), edge: nil, translation: $0.translation) }
            .onEnded { _ in model.timeline.dragEnded() }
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
                    .frame(width: 26, height: 25).clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: Self.icon(c.kind.rawValue)).font(.system(size: 10))
            }
            if width > 70 {
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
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

    static func color(_ kind: String) -> Color {
        switch kind {
        case "photo": Lane.photo
        case "video": Lane.video
        case "motion": Lane.motion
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
