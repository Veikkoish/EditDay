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
                    Text("Position").font(.callout.weight(.semibold))
                    Spacer()
                    Button("Reset") {
                        model.editOverlayTransform(OverlayTransform(), id: cutaway.id, context: context, base: model.base)
                    }
                    .controlSize(.small)
                    .disabled(value.isIdentity || (!context.keys.isEmpty && context.localTime == nil))
                }
                control("Size", \.scale, 0.1...4, value: value, context: context)
                control("Opacity", \.opacity, 0...1, value: value, context: context)
                place(value, context)
                control("Horizontal", \.x, -2...2, value: value, context: context)
                control("Vertical", \.y, -2...2, value: value, context: context)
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
        InspectorSlider(title: title, value: value[keyPath: key], range: range, text: value[keyPath: key].formatted(.percent.precision(.fractionLength(0))),
                        still: still, labelWidth: 64, change: { newValue in
            if base == nil { base = model.base; editing = context; model.playback.pause() }
            var next = draft ?? value
            next[keyPath: key] = newValue
            draft = next
        }, end: finish)
        .disabled(!context.keys.isEmpty && context.localTime == nil)
    }

    /// Top, middle or bottom, for graphics small enough to have a place.
    @ViewBuilder private func place(_ value: OverlayTransform, _ context: OverlayKeyContext) -> some View {
        if let box = model.content.timeline.cutaways.first(where: { $0.id == cutaway.id })?.placement.box, GraphicFootprint.canPlace(box, value) {
            let now = Place(rawValue: GraphicFootprint.place(box, value)?.rawValue ?? "") ?? .other
            HStack(spacing: 8) {
                Text("Place").font(.caption).frame(width: 64, alignment: .leading)
                SegmentedBar(options: [Place.top, .middle, .bottom], selection: Binding { now } set: { picked in
                    guard picked != now, let place = GraphicPlace(rawValue: picked.rawValue) else { return }
                    model.playback.pause()
                    model.editOverlayTransform(GraphicFootprint.placed(box, value, at: place), id: cutaway.id, context: context, base: model.base)
                }, label: { $0.rawValue.capitalized }, horizontalPadding: 8)
            }
            .disabled(!context.keys.isEmpty && context.localTime == nil)
        }
    }

    private enum Place: String, Identifiable {
        case top, middle, bottom, other
        var id: String { rawValue }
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
