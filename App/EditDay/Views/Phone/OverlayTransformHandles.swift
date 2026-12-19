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
    @State private var saving = false

    private var current: OverlayTransform { cutaway.transform.flatMap { $0.isValid ? $0 : nil } ?? OverlayTransform() }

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
        .disabled(saving || model.timeline.isLocked(.graphic(cutaway.id)))
        .onAppear { draft = current }
        .onChange(of: cutaway.transform) { if start == nil { draft = current } }
    }
    private func begin() -> OverlayTransform {
        if let start { return start }
        let original = current
        start = original; base = model.base
        model.playback.pause()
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
        guard let base, let start else { return }
        let transform = draft, id = cutaway.id
        self.start = nil; self.base = nil
        guard transform != start else { return }
        saving = true
        Task {
            let ok = await model.commit { session throws(PipelineError) in
                try await session.setOverlayTransform(id: id, transform: transform, expected: base)
            }
            saving = false
            if !ok { draft = model.content.inputs.project.cutaways.first { $0.id == id }?.transform ?? OverlayTransform() }
        }
    }
}
