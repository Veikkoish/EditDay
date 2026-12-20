import EditDayCore
import EditDayPipeline
import SwiftUI

/// The border follows a drag locally; releasing applies one strict, undoable transform.
struct OverlayTransformHandles: View {
    let model: ProjectModel
    let cutaway: Cutaway
    let box: NormalizedRect
    @State private var draft = OverlayTransform()
    @State private var start: OverlayTransform?
    @State private var base: EditBase?
    @State private var editing: OverlayKeyContext?

    private var current: OverlayTransform { model.overlayContext(id: cutaway.id)?.transform ?? OverlayTransform() }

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
                .position(x: (box.x + box.width / 2 + draft.x) * size.width,
                          y: (box.y + box.height / 2 + draft.y) * size.height)
                .gesture(moveGesture(size: size))
                .help("Drag to move this overlay. Drag its lower-right handle to resize.")
        }
        .coordinateSpace(name: "overlayTransformCanvas")
        .disabled(model.timeline.isLocked(.graphic(cutaway.id)) ||
                  (model.overlayContext(id: cutaway.id).map { !$0.keys.isEmpty && $0.localTime == nil } ?? true))
        .onAppear { draft = current }
        .onChange(of: current) { if start == nil { draft = current } }
    }
    private func begin() -> OverlayTransform {
        if let start { return start }
        let original = current
        start = original; base = model.base; editing = model.overlayContext(id: cutaway.id)
        model.playback.pause()
        if model.timeline.selected != .graphic(cutaway.id) { model.timeline.selected = .graphic(cutaway.id) }
        return original
    }
    private func moveGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("overlayTransformCanvas"))
            .onChanged { value in
                let original = begin()
                draft = original
                draft.x = min(2, max(-2, original.x + value.translation.width / max(1, size.width)))
                draft.y = min(2, max(-2, original.y + value.translation.height / max(1, size.height)))
            }
            .onEnded { _ in commit() }
    }
    private func scaleGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("overlayTransformCanvas"))
            .onChanged { value in
                let original = begin()
                let delta = (value.translation.width / max(1, box.width * size.width)
                             + value.translation.height / max(1, box.height * size.height))
                draft = original
                draft.scale = min(4, max(0.1, original.scale + delta))
            }
            .onEnded { _ in commit() }
    }
    private func commit() {
        guard let base, let start, let editing else { self.start = nil; self.base = nil; return }
        let transform = draft
        self.start = nil; self.base = nil; self.editing = nil
        draft = start
        guard transform != start else { return }
        model.editOverlayTransform(transform, id: cutaway.id, context: editing, base: base)
    }
}
