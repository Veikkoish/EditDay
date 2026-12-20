import EditDayCore
import EditDayPipeline
import SwiftUI

struct OverlayTransformEditor: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still = false
    @State private var draft: OverlayTransform?
    @State private var base: EditBase?
    @State private var editing: OverlayKeyContext?

    var body: some View {
        if let context = model.overlayContext(id: cutaway.id) {
            let value = draft ?? context.transform
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Transform").font(.caption.weight(.semibold))
                    Spacer()
                    Button("Reset") {
                        model.editOverlayTransform(OverlayTransform(), id: cutaway.id, context: context, base: model.base)
                    }
                    .disabled(value.isIdentity || (!context.keys.isEmpty && context.localTime == nil))
                }
                control("Horizontal", \.x, -2...2, value: value, context: context)
                control("Vertical", \.y, -2...2, value: value, context: context)
                control("Scale", \.scale, 0.1...4, value: value, context: context)
                control("Opacity", \.opacity, 0...1, value: value, context: context)
                KeyframeControls(times: context.times, now: model.playback.time, grid: context.editing.grid,
                    canInsert: context.localTime != nil, interpolation: context.index.map { context.keys[$0].interpolation },
                    insertOrRemove: { toggle(context) },
                    seek: { model.timeline.seekFrame(context.editing.grid.frame(at: $0)) },
                    setInterpolation: { value in
                        guard let index = context.index else { return }
                        var keys = context.keys
                        keys[index].interpolation = value
                        model.saveOverlayKeys(keys, id: cutaway.id, base: model.base)
                    }, clear: { model.saveOverlayKeys([], id: cutaway.id, base: model.base) }, hasKeys: context.keys.isEmpty == false)
            }
            .disabled(model.timeline.isLocked(.graphic(cutaway.id)))
        }
    }

    private func control(_ title: String, _ key: WritableKeyPath<OverlayTransform, Double>, _ range: ClosedRange<Double>,
                         value: OverlayTransform, context: OverlayKeyContext) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 64, alignment: .leading)
            if !still {
                Slider(value: Binding(get: { value[keyPath: key] }, set: { newValue in
                    if base == nil { base = model.base; editing = context; model.playback.pause() }
                    var next = draft ?? value
                    next[keyPath: key] = newValue
                    draft = next
                }), in: range) { active in
                    if !active { finish() }
                }
                .accessibilityLabel(title)
                .disabled(!context.keys.isEmpty && context.localTime == nil)
            }
            Text(String(format: "%.2f", value[keyPath: key]))
                .font(.caption.monospacedDigit()).frame(width: 42, alignment: .trailing)
        }
    }

    private func finish() {
        defer { draft = nil; base = nil; editing = nil }
        guard let draft, let base, let editing else { return }
        model.editOverlayTransform(draft, id: cutaway.id, context: editing, base: base)
    }

    private func toggle(_ context: OverlayKeyContext) {
        model.playback.pause()
        if let index = context.index {
            var keys = context.keys
            keys.remove(at: index)
            model.saveOverlayKeys(keys, id: cutaway.id, base: model.base)
        } else {
            model.insertOverlayKeyframe(id: cutaway.id)
        }
    }
}
