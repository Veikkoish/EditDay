import EditDayCore
import EditDayPipeline
import SwiftUI

struct ZoomKeyframeControls: View {
    let model: ProjectModel
    let cutID: String
    @State private var draft: Double?
    @State private var editBase: EditBase?

    var body: some View {
        if let context = model.zoomContext(cutID: cutID) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Zoom").font(.callout.weight(.semibold))
                    Spacer()
                    Text(String(format: "%.2f×", draft ?? context.scale)).font(.caption.monospacedDigit())
                }
                HStack(spacing: 10) {
                    Slider(value: Binding(get: { draft ?? context.scale }, set: {
                        if editBase == nil { editBase = model.base; model.playback.pause() }
                        draft = $0
                    }), in: ZoomKeyframe.scaleRange) { active in
                        if !active { finish(draft, context: context) }
                    }
                    .accessibilityLabel("Clip zoom")
                    .disabled(context.sourceTime == nil)
                    KeyframeControls(times: context.visible.map(context.outputTime), now: model.playback.time,
                        grid: context.grid, canInsert: context.sourceTime != nil,
                        interpolation: context.index.map { context.keys[$0].interpolation },
                        insertOrRemove: { toggle(context) },
                        seek: { model.timeline.seekFrame(context.grid.frame(at: $0)) },
                        setInterpolation: { value in
                            guard let index = context.index else { return }
                            var keys = context.keys
                            keys[index].interpolation = value
                            model.saveZoomKeys(keys, cutID: cutID, base: model.base)
                        }, clear: { model.saveZoomKeys([], cutID: cutID, base: model.base) },
                        hasKeys: !context.keys.isEmpty, inline: true)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .onChange(of: cutID) { draft = nil; editBase = nil }
        }
    }

    private func finish(_ value: Double?, context: ZoomKeyContext) {
        defer { draft = nil; editBase = nil }
        guard let value, let time = context.sourceTime else { return }
        let keys = ZoomKeyframeEditing.setting(value, at: time, keys: context.keys,
                                               speed: context.entry.pace.rate(at: context.sourceTime ?? context.entry.sourceIn), grid: context.grid)
        model.saveZoomKeys(keys, cutID: cutID, base: editBase ?? model.base)
    }

    private func toggle(_ context: ZoomKeyContext) {
        model.playback.pause()
        if let index = context.index {
            var keys = context.keys
            keys.remove(at: index)
            model.saveZoomKeys(keys, cutID: cutID, base: model.base)
        } else {
            model.insertZoomKeyframe(cutID: cutID)
        }
    }

}
