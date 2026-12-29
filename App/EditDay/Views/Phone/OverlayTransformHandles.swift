import EditDayCore
import EditDayPipeline
import SwiftUI

/// Moves and resizes the selected overlay on the picture.
struct OverlayTransformHandles: View {
    let model: ProjectModel
    let cutaway: Cutaway
    let box: NormalizedRect
    let pivot: OverlayPivot
    @State private var editing: OverlayKeyContext?

    var body: some View {
        TransformHandles(model: model, box: box, pivot: pivot, current: model.overlayContext(id: cutaway.id)?.transform ?? OverlayTransform(),
                         help: "Drag to move this overlay. Drag its lower-right handle to resize.", begin: {
            editing = model.overlayContext(id: cutaway.id)
            if model.timeline.selected != .graphic(cutaway.id) { model.timeline.selected = .graphic(cutaway.id) }
        }, commit: { transform, base in
            if let editing { model.editOverlayTransform(transform, id: cutaway.id, context: editing, base: base) }
            editing = nil
        })
        .disabled(model.timeline.isLocked(.graphic(cutaway.id)) ||
                  (model.overlayContext(id: cutaway.id).map { !$0.keys.isEmpty && $0.localTime == nil } ?? true))
    }
}

/// The same for a V1 clip that does not just fill the canvas.
struct ClipTransformHandles: View {
    let model: ProjectModel
    let cut: Cut

    var body: some View {
        TransformHandles(model: model, box: .full, current: cut.transform ?? OverlayTransform(),
                         help: "Drag to move this clip. Drag its lower-right handle to resize.") { transform, base in
            model.setClipPicture([cut.id], ClipPictureChange(x: transform.x, y: transform.y, scale: transform.scale), base: base)
        }
        .disabled(model.timeline.isLocked(.picture(cut.id)))
    }
}

/// The border follows a drag locally; releasing applies one strict, undoable transform.
private struct TransformHandles: View {
    let model: ProjectModel
    let box: NormalizedRect
    var pivot = OverlayPivot()
    let current: OverlayTransform
    let help: String
    var begin: () -> Void = {}
    let commit: (OverlayTransform, EditBase) -> Void
    @State private var draft = OverlayTransform()
    @State private var start: OverlayTransform?
    @State private var base: EditBase?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Rectangle().stroke(Color.mint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 2]))
                .background(Color.mint.opacity(0.025))
                .contentShape(Rectangle())
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(.mint).frame(width: 12, height: 12)
                        .contentShape(Rectangle().inset(by: -6))
                        .highPriorityGesture(scaleGesture(size: size))
                }
                .frame(width: max(4, box.width * size.width * draft.scale), height: max(4, box.height * size.height * draft.scale))
                .rotationEffect(.degrees(draft.rotation), anchor: UnitPoint(x: pivot.x, y: pivot.y))
                .position(x: (box.x + box.width / 2 + draft.x) * size.width,
                          y: (box.y + box.height / 2 + draft.y) * size.height)
                .gesture(moveGesture(size: size))
                .help(help)
        }
        .coordinateSpace(name: "overlayTransformCanvas")
        .onAppear { draft = current }
        .onChange(of: current) { if start == nil { draft = current } }
    }
    private func started() -> OverlayTransform {
        if let start { return start }
        start = current; base = model.base
        model.playback.pause()
        begin()
        return current
    }
    private func moveGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("overlayTransformCanvas"))
            .onChanged { value in
                let original = started()
                draft = original
                draft.x = min(2, max(-2, original.x + value.translation.width / max(1, size.width)))
                draft.y = min(2, max(-2, original.y + value.translation.height / max(1, size.height)))
            }
            .onEnded { _ in finish() }
    }
    private func scaleGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("overlayTransformCanvas"))
            .onChanged { value in
                let original = started()
                let moved = value.translation.turned(by: -original.rotation)
                let delta = (moved.width / max(1, box.width * size.width)
                             + moved.height / max(1, box.height * size.height))
                draft = original
                draft.scale = min(4, max(0.1, original.scale + delta))
            }
            .onEnded { _ in finish() }
    }
    private func finish() {
        defer { start = nil; base = nil }
        guard let base, let start else { return }
        let transform = draft
        draft = start
        if transform != start { commit(transform, base) }
    }
}

extension CGSize {
    /// Clockwise on the screen. With the overlay's own angle, negated, a drag is told along the overlay's sides.
    func turned(by degrees: Double) -> CGSize {
        let turned = CGPoint(x: width, y: height).applying(CGAffineTransform(rotationAngle: degrees * .pi / 180))
        return CGSize(width: turned.x, height: turned.y)
    }
}
