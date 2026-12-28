import EditDayCore
import EditDayPipeline
import SwiftUI

/// Crop of a photo or video cutaway: 9:16, or the shape of its part of a split screen. Drag the frame to move it; the slider sets its size. Commits on release.
struct CropEditor: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still: Bool
    @State private var image: CGImage?
    @State private var draft: NormalizedRect?
    /// State the running gesture started on.
    @State private var base: EditBase?
    @State private var dragOrigin: NormalizedRect?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Crop").font(.system(size: 11, weight: .semibold))
            if let image {
                let aspect = Double(image.width) / Double(image.height)
                let size = fit(aspect: aspect)
                let shown = current(aspect: aspect)
                ZStack(alignment: .topLeading) {
                    Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
                    if let r = shown {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .overlay(Rectangle().strokeBorder(Color.yellow, lineWidth: 1.5))
                            .frame(width: r.width * size.width, height: r.height * size.height)
                            .contentShape(Rectangle())
                            .gesture(move(in: size, aspect: aspect))
                            .offset(x: r.x * size.width, y: r.y * size.height)
                    }
                }
                if !still {
                    let maxWidth = Self.maxWidth(aspect: aspect, frame: frame)
                    Slider(value: Binding(get: { current(aspect: aspect)?.width ?? maxWidth },
                                          set: { resize(to: $0, aspect: aspect) }),
                           in: Self.minWidth(aspect: aspect, frame: frame)...maxWidth) {
                        Text("Size").font(.system(size: 11))
                    } onEditingChanged: { editing in
                        if editing { base = model.base } else { commit() }
                    }
                }
                if stored != nil {
                    Button("Reset crop") { write(nil, base: model.base) }.font(.system(size: 11))
                }
            } else {
                Text("No preview of this file.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .disabled(model.timeline.committing)
        .task(id: cutaway.asset) { image = await OverlayPicture.load(cutaway, in: model.directory) }
        .onChange(of: model.base) { draft = nil }
    }

    /// What shows: a crop of another shape than the frame, made before a split or in one, fills it from its middle.
    private func current(aspect: Double) -> NormalizedRect? {
        if let draft { return draft }
        guard var r = stored, r.width > 0, r.height > 0 else { return stored }
        let shape = r.width * aspect / r.height
        guard abs(shape / frame - 1) > 0.01 else { return r }
        let w = shape > frame ? r.width * frame / shape : r.width, h = shape > frame ? r.height : r.height * shape / frame
        r.x += (r.width - w) / 2; r.y += (r.height - h) / 2
        r.width = w; r.height = h
        return r
    }

    /// Width / height of what the crop fills.
    private var frame: Double {
        let canvas = model.content.inputs.project.format
        guard let split = SplitLayout(cutaway, format: canvas) else { return 9.0 / 16 }
        return split.overlay.width * Double(canvas.width) / (split.overlay.height * Double(canvas.height))
    }

    private var stored: NormalizedRect? {
        guard let c = cutaway.params?["crop"], let x = c["x"]?.doubleValue, let y = c["y"]?.doubleValue,
              let w = c["w"]?.doubleValue, let h = c["h"]?.doubleValue else { return nil }
        return NormalizedRect(x: x, y: y, width: w, height: h)
    }

    private func fit(aspect: Double) -> CGSize {
        let maxW = 230.0, maxH = 220.0
        return aspect > maxW / maxH ? CGSize(width: maxW, height: maxW / aspect) : CGSize(width: maxH * aspect, height: maxH)
    }

    /// Widest normalized crop of the frame's shape that fits an asset of `aspect` (width / height).
    static func maxWidth(aspect: Double, frame: Double) -> Double { min(1, frame / aspect) }

    static func minWidth(aspect: Double, frame: Double) -> Double {
        min(maxWidth(aspect: aspect, frame: frame), max(0.15, 0.05 * frame / aspect))
    }

    private func move(in size: CGSize, aspect: Double) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                guard let start = dragOrigin ?? current(aspect: aspect) else { return }
                if dragOrigin == nil {
                    dragOrigin = start
                    base = model.base
                }
                var r = start
                r.x = min(max(0, start.x + value.translation.width / size.width), 1 - r.width)
                r.y = min(max(0, start.y + value.translation.height / size.height), 1 - r.height)
                draft = r
            }
            .onEnded { _ in
                dragOrigin = nil
                commit()
            }
    }

    private func resize(to width: Double, aspect: Double) {
        let old = current(aspect: aspect)
        let height = min(1, width * aspect / frame)
        let cx = old.map { $0.x + $0.width / 2 } ?? 0.5, cy = old.map { $0.y + $0.height / 2 } ?? 0.5
        draft = NormalizedRect(x: min(max(0, cx - width / 2), 1 - width), y: min(max(0, cy - height / 2), 1 - height),
                               width: width, height: height)
    }

    private func commit() {
        defer { base = nil }
        guard let draft, draft != stored, let base else { return }
        write(draft, base: base)
    }

    private func write(_ rect: NormalizedRect?, base: EditBase) {
        var params = cutaway.params?.objectValue ?? [:]
        func round4(_ v: Double) -> JSONValue { .number((v * 10_000).rounded(.down) / 10_000) }
        params["crop"] = rect.map { .object(["x": round4($0.x), "y": round4($0.y), "w": round4($0.width), "h": round4($0.height)]) }
        draft = nil
        model.timeline.setParams(cutaway.id, .object(params), base: base)
    }
}
