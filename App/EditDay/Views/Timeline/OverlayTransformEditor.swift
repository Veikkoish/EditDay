import EditDayCore
import EditDayPipeline
import SwiftUI

struct OverlayTransformEditor: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still = false
    @State private var draft = OverlayTransform()
    @State private var base: EditBase?
    @State private var dragging = false
    @State private var saving = false

    private var current: OverlayTransform { cutaway.transform.flatMap { $0.isValid ? $0 : nil } ?? OverlayTransform() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Transform").font(.caption.weight(.semibold))
                Spacer()
                Button("Reset") { draft = OverlayTransform(); commit(base: model.base) }
                    .disabled(draft.isIdentity)
            }
            control("Horizontal", \.x, -2...2, suffix: "×")
            control("Vertical", \.y, -2...2, suffix: "×")
            control("Scale", \.scale, 0.1...4, suffix: "×")
            control("Opacity", \.opacity, 0...1, suffix: "")
        }
        .disabled(saving || model.timeline.isLocked(.graphic(cutaway.id)))
        .onAppear { draft = current }
        .onChange(of: cutaway.transform) { if !dragging { draft = current } }
    }

    private func control(_ title: String, _ key: WritableKeyPath<OverlayTransform, Double>, _ range: ClosedRange<Double>, suffix: String) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 64, alignment: .leading)
            if !still {
                Slider(value: Binding(get: { draft[keyPath: key] }, set: { draft[keyPath: key] = $0 }), in: range) { active in
                    dragging = active
                    if active { base = model.base }
                    else { commit(base: base ?? model.base); base = nil }
                }
                .accessibilityLabel(title)
            }
            Text(String(format: "%.2f", draft[keyPath: key]) + suffix)
                .font(.caption.monospacedDigit()).frame(width: 42, alignment: .trailing)
        }
    }
    private func commit(base: EditBase) {
        guard !saving, draft != (current) else { return }
        let transform = draft, id = cutaway.id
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
