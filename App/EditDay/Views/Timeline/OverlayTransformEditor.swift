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
            let isText = TextCard.isCard(cutaway), saved = draft ?? context.transform
            // 0 % is the middle of the picture, also for a text card from before, whose box is not in the middle.
            let offset = isText ? TextCard.offset(cutaway, scale: saved.scale, inputs: model.content.inputs) : 0
            let value = saved.moved(by: offset), home = isText ? OverlayTransform(scale: saved.scale) : OverlayTransform()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Position").font(.callout.weight(.semibold))
                    Spacer()
                    Button("Reset") {
                        model.editOverlayTransform(home.moved(by: -offset), id: cutaway.id, context: context, base: model.base)
                    }
                    .controlSize(.small)
                    .disabled(value == home || (!context.keys.isEmpty && context.localTime == nil))
                }
                TransformSliders(value: value, still: still, hasSize: !isText, hasRotation: true, change: { key, newValue in
                    if base == nil { base = model.base; editing = context; model.playback.pause() }
                    var next = draft ?? saved
                    next[keyPath: key] = key == \.x ? newValue - offset : newValue
                    draft = next
                    model.textCards.draft(cutaway.id, transform: next)
                }, end: finish) { place(saved, context) }
                    .disabled(!context.keys.isEmpty && context.localTime == nil)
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

    /// Top, middle or bottom, for upright graphics small enough to have a place.
    @ViewBuilder private func place(_ value: OverlayTransform, _ context: OverlayKeyContext) -> some View {
        if cutaway.placement.side == nil, value.rotation == 0, let box = model.content.editing.cutaways.first(where: { $0.id == cutaway.id })?.placement.box, GraphicFootprint.canPlace(box, value) {
            let edges = GraphicFootprint.edges(model.content.inputs.project.format)
            let now = Place(rawValue: GraphicFootprint.place(box, value, edges: edges)?.rawValue ?? "") ?? .other
            HStack(spacing: 8) {
                Text("Place").font(.caption).frame(width: 64, alignment: .leading)
                SegmentedBar(options: [Place.top, .middle, .bottom], selection: Binding { now } set: { picked in
                    guard picked != now, let place = GraphicPlace(rawValue: picked.rawValue) else { return }
                    model.playback.pause()
                    model.editOverlayTransform(GraphicFootprint.placed(box, value, at: place, edges: edges), id: cutaway.id, context: context, base: model.base)
                }, label: { $0.rawValue.capitalized }, horizontalPadding: 8)
            }
        }
    }

    private enum Place: String, Identifiable {
        case top, middle, bottom, other
        var id: String { rawValue }
    }

    private func finish() {
        defer { draft = nil; base = nil; editing = nil }
        guard let draft, let base, let editing else { return }
        let id = cutaway.id
        model.editOverlayTransform(draft, id: id, context: editing, base: base) { model.textCards.endDraft(id, saved: $0) }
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

private extension OverlayTransform {
    func moved(by dx: Double) -> OverlayTransform {
        var out = self
        // Without this, adding and taking away an offset leaves a last digit.
        if dx != 0 { out.x = ((x + dx) * 1e9).rounded() / 1e9 }
        return out
    }
}
