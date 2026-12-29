import EditDayCore
import EditDayPipeline
import SwiftUI

extension ProjectModel {
    /// Places, fades, turns or mirrors V1 clips. One undo step for all of them.
    func setClipPicture(_ ids: [String], _ change: ClipPictureChange, base: EditBase? = nil) {
        let base = base ?? self.base, cuts = TimelineBuilder.effectiveCuts(content.inputs.project)
        guard cuts.contains(where: { ids.contains($0.id) && change.applied(to: $0) != $0 }) else { return }
        playback.pause()
        Task {
            _ = await commit { session throws(PipelineError) in try await session.setClipPicture(ids: ids, change, expected: base) }
        }
    }
}

/// Size, opacity and place, for overlays and V1 clips alike. `middle` sits between them.
struct TransformSliders<Middle: View>: View {
    let value: OverlayTransform
    var still = false
    /// Off for text, which has a size of its own.
    var hasSize = true
    /// Off for V1 clips, which are turned with Angle and Turn and go on filling the frame.
    var hasRotation = false
    let change: (WritableKeyPath<OverlayTransform, Double>, Double) -> Void
    let end: () -> Void
    @ViewBuilder var middle: Middle

    var body: some View {
        if hasSize { slider("Size", \.scale, 0.1...4) }
        slider("Opacity", \.opacity, 0...1)
        middle
        slider("Horizontal", \.x, -2...2)
        slider("Vertical", \.y, -2...2)
        if hasRotation {
            InspectorSlider(title: "Rotation", value: value.rotation, range: -180...180,
                            text: "\(value.rotation.formatted(.number.precision(.fractionLength(0...1))))°", still: still, labelWidth: 64,
                            change: { change(\.rotation, Self.snapped($0)) }, end: end)
                .help("Turns it clockwise. It catches at every 45°.")
        }
    }

    /// Whole degrees, and upright, level and diagonal are easy to hit.
    private static func snapped(_ degrees: Double) -> Double {
        let near = (degrees / 45).rounded() * 45
        return abs(degrees - near) < 3 ? near : degrees.rounded()
    }

    private func slider(_ title: String, _ key: WritableKeyPath<OverlayTransform, Double>, _ range: ClosedRange<Double>) -> some View {
        InspectorSlider(title: title, value: value[keyPath: key], range: range, text: value[keyPath: key].formatted(.percent.precision(.fractionLength(0))),
                        still: still, labelWidth: 64, change: { change(key, $0) }, end: end)
    }
}

/// Where the picture of the selected V1 clip(s) lies on the canvas, and how it is turned and mirrored. Sliders are drafted
/// locally and saved on release; with several clips selected only what was moved changes on the others.
struct ClipPositionSection: View {
    let model: ProjectModel
    /// The selected clips; `cut` is the one shown.
    let ids: [String]
    let cut: Cut
    var still = false
    @State private var draft: ClipPictureChange?
    @State private var started: EditBase?

    private var shown: Cut { draft?.applied(to: cut) ?? cut }

    var body: some View {
        let orientation = shown.orientation
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Position").font(.callout.weight(.semibold))
                Spacer()
                Button("Reset") { model.setClipPicture(ids, .reset) }
                    .controlSize(.small)
                    .disabled(ClipPictureChange.reset.applied(to: cut) == cut)
            }
            TransformSliders(value: shown.transform ?? OverlayTransform(), still: still, change: { key, value in
                switch key {
                case \.scale: edit { $0.scale = value }
                case \.opacity: edit { $0.opacity = value }
                case \.x: edit { $0.x = value }
                default: edit { $0.y = value }
                }
            }, end: finish) { EmptyView() }
            InspectorSlider(title: "Angle", value: orientation.tilt, range: -44...44,
                            text: "\(orientation.tilt.formatted(.number.precision(.fractionLength(0...1))))°", still: still, labelWidth: 64,
                            change: { value in edit { $0.tilt = (value * 2).rounded() / 2 } }, end: finish)
                .help("Levels a crooked picture. It is enlarged just enough to fill the frame.")
            HStack(spacing: 8) {
                Text("Turn").font(.caption).frame(width: 64, alignment: .leading)
                ToolbarButton("rotate.left", help: "Turn left by 90°") { model.setClipPicture(ids, ClipPictureChange(turn: -90)) }
                ToolbarButton("rotate.right", help: "Turn right by 90°") { model.setClipPicture(ids, ClipPictureChange(turn: 90)) }
                ToolbarButton("arrow.left.and.right.righttriangle.left.righttriangle.right", help: "Flip left to right", active: orientation.flipX) {
                    model.setClipPicture(ids, ClipPictureChange(flipX: !cut.orientation.flipX))
                }
                ToolbarButton("arrow.up.and.down.righttriangle.up.righttriangle.down", help: "Flip top to bottom", active: orientation.flipY) {
                    model.setClipPicture(ids, ClipPictureChange(flipY: !cut.orientation.flipY))
                }
                Spacer()
                if orientation.quarter != 0 {
                    Text("\(orientation.quarter.formatted(.number.precision(.fractionLength(0))))°").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(model.timeline.committing || model.timeline.isLocked(.picture(cut.id)))
        .onChange(of: cut) { draft = nil }
        .onChange(of: model.timeline.committing) { _, committing in if !committing { draft = nil } }
    }

    private func edit(_ change: (inout ClipPictureChange) -> Void) {
        if started == nil { started = model.base; model.playback.pause() }
        var next = draft ?? ClipPictureChange()
        change(&next)
        draft = next
    }

    private func finish() {
        defer { started = nil }
        guard let draft, let started, draft.applied(to: cut) != cut else { return draft = nil }
        model.setClipPicture(ids, draft, base: started)
    }
}

/// Fades of the picture, and why one of them does not show.
struct ClipPictureFades: View {
    let model: ProjectModel
    let ids: [String]
    let cut: Cut
    var still = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ClipFadeControls(title: "Fades", value: cut.fades, base: model.base, still: still) { fades, base in
                let old = cut.fades ?? ClipFades()
                model.setClipPicture(ids, ClipPictureChange(fadeIn: fades.fadeIn == old.fadeIn ? nil : fades.fadeIn,
                                                            fadeOut: fades.fadeOut == old.fadeOut ? nil : fades.fadeOut), base: base)
            }
            let under = model.content.timeline.fadesUnderTransitions(cut.id)
            if under.in || under.out {
                Text("The transition shows instead of the fade \(under.in && under.out ? "in and the fade out" : under.in ? "in" : "out").")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(model.timeline.committing || model.timeline.isLocked(.picture(cut.id)))
    }
}
