import EditDayCore
import EditDayPipeline
import SwiftUI

/// The text of a card on the picture: drag it to move it, a side to make its box wider or narrower, the corner to change its size. The
/// outline is that of the text itself.
struct TextBoxHandles: View {
    let model: ProjectModel
    let cutaway: Cutaway
    /// The card's part of the canvas.
    let page: NormalizedRect
    let pivot: OverlayPivot

    private enum Grip: Equatable { case move, side(TextBoxResize.Side), corner }
    private struct Drag {
        let grip: Grip
        let text: NormalizedRect
        let context: OverlayKeyContext
        let base: EditBase
        var transform: OverlayTransform
        var params: JSONValue?
        var resize: TextBoxResize?
        /// How the resize moves the card, in canvas fractions.
        var shift = CGSize.zero
    }

    @State private var drag: Drag?

    private static let space = "textBoxCanvas"

    var body: some View {
        GeometryReader { geo in
            if let text = model.textCards.outlines[cutaway.id], let context = model.overlayContext(id: cutaway.id) {
                let transform = drag?.transform ?? context.transform, r = shown(text, transform), size = geo.size
                let middle = pivot.point(in: page, transform)
                let frame = CGRect(x: r.x * size.width, y: r.y * size.height, width: max(8, r.width * size.width), height: max(8, r.height * size.height))
                Rectangle().stroke(Surface.accent, lineWidth: 1)
                    .contentShape(Rectangle().inset(by: -4))
                    .gesture(gesture(.move, text, context, size))
                    .overlay(alignment: .leading) { side(.left, text, context, size, height: frame.height) }
                    .overlay(alignment: .trailing) { side(.right, text, context, size, height: frame.height) }
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(Surface.accent).frame(width: 8, height: 8).offset(x: 4, y: 4)
                            .contentShape(Rectangle().inset(by: -8))
                            .highPriorityGesture(gesture(.corner, text, context, size))
                            .help("Drag to change the text size")
                    }
                    .frame(width: frame.width, height: frame.height)
                    .rotationEffect(.degrees(transform.rotation),
                                    anchor: UnitPoint(x: (middle.x * size.width - frame.minX) / frame.width,
                                                      y: (middle.y * size.height - frame.minY) / frame.height))
                    .position(x: frame.midX, y: frame.midY)
                    .help("Drag to move the text. Drag a side to change its width.")
                    .accessibilityElement(children: .contain).accessibilityIdentifier("text-box")
            }
        }
        .coordinateSpace(name: Self.space)
        .task(id: cutaway) { model.textCards.refresh(cutaway.id) }
        .onDisappear { if drag != nil { model.textCards.endDraft(cutaway.id, saved: false) } }
        .disabled(model.timeline.committing || model.timeline.isLocked(.graphic(cutaway.id)) ||
                  (model.overlayContext(id: cutaway.id).map { !$0.keys.isEmpty && $0.localTime == nil } ?? true))
    }

    private func side(_ side: TextBoxResize.Side, _ text: NormalizedRect, _ context: OverlayKeyContext, _ size: CGSize, height: Double) -> some View {
        Capsule().fill(Surface.accent).frame(width: 4, height: min(24, max(8, height * 0.6)))
            .offset(x: side == .left ? -2 : 2)
            .contentShape(Rectangle().inset(by: -8))
            .highPriorityGesture(gesture(.side(side), text, context, size))
            .help("Drag to change the width. The text wraps and keeps its size.")
            .accessibilityLabel(side == .left ? "Left side" : "Right side")
    }

    /// The outline on the canvas; while a side is dragged, as wide as the box will be.
    private func shown(_ text: NormalizedRect, _ transform: OverlayTransform) -> NormalizedRect {
        var text = text
        if let resize = drag?.resize {
            text.x = TextCard.box(cutaway, inputs: model.content.inputs).center - resize.width / 200
            text.width = resize.width / 100
        }
        return GraphicFootprint.rect(text, of: page, transform)
    }

    private func gesture(_ grip: Grip, _ text: NormalizedRect, _ context: OverlayKeyContext, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if drag == nil {
                    model.playback.pause()
                    if model.timeline.selected != .graphic(cutaway.id) { model.timeline.selected = .graphic(cutaway.id) }
                    drag = Drag(grip: grip, text: text, context: context, base: model.base, transform: context.transform)
                }
                change(value, size)
            }
            .onEnded { _ in finish() }
    }

    private func change(_ value: DragGesture.Value, _ size: CGSize) {
        guard var now = drag else { return }
        let dx = value.translation.width / max(1, size.width), dy = value.translation.height / max(1, size.height)
        let start = now.context.transform, along = value.translation.turned(by: -start.rotation)
        switch now.grip {
        case .move:
            now.transform.x = min(2, max(-2, start.x + dx))
            now.transform.y = min(2, max(-2, start.y + dy))
        case .side(let side):
            let resize = TextBoxResize(text: now.text, box: TextCard.box(cutaway, inputs: model.content.inputs), side: side, dx: along.width / max(1, size.width),
                                       scale: start.scale, part: page.width)
            now.resize = resize
            let moved = CGSize(width: resize.x * size.width, height: 0).turned(by: start.rotation)
            now.shift = CGSize(width: moved.width / max(1, size.width), height: moved.height / max(1, size.height))
            now.transform.x = start.x + now.shift.width
            now.transform.y = start.y + now.shift.height
            now.params = TextCard.setting(cutaway.params, "width", .number(resize.width))
        case .corner:
            let r = GraphicFootprint.rect(now.text, of: page, start)
            let half = CGSize(width: r.width / 2 * size.width, height: r.height / 2 * size.height)
            let factor = hypot(max(0, half.width + along.width), max(0, half.height + along.height)) / max(1, hypot(half.width, half.height))
            now.params = TextCard.setting(cutaway.params, "size", .number(TextCard.size(shown: TextCard.shownSize(cutaway) * factor, cutaway)))
        }
        drag = now
        model.textCards.draft(cutaway.id, params: now.params, transform: now.grip == .corner ? nil : now.transform)
    }

    private func finish() {
        guard let done = drag else { return }
        drag = nil
        let id = cutaway.id, finished: (Bool) -> Void = { model.textCards.endDraft(id, saved: $0) }
        switch done.grip {
        case .move:
            guard done.transform != done.context.transform else { return finished(false) }
            model.editOverlayTransform(done.transform, id: id, context: done.context, base: done.base, finished: finished)
        case .side:
            guard let params = done.params, done.resize != nil else { return finished(false) }
            model.timeline.commit(prepare: id, finished: finished) { s throws(PipelineError) in
                try await s.setTextBox(id: id, params: params, movedBy: done.shift.width, done.shift.height, expected: done.base)
            }
        case .corner:
            guard let params = done.params, params != cutaway.params else { return finished(false) }
            model.timeline.setParams(id, params, base: done.base, finished: finished)
        }
    }
}
