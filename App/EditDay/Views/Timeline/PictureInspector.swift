import EditDayCore
import EditDayPipeline
import SwiftUI

/// Speed, zoom and cutout for the selected main-track clip(s). The speed slider is drafted locally and
/// committed once on release, so one drag is one undo step.
struct PictureInspector: View {
    let model: ProjectModel
    let cutID: String

    private var ids: [String] {
        let selected = model.timeline.selection.pictureIDs
        return selected.contains(cutID) ? Array(selected) : [cutID]
    }
    private var cut: Cut? { model.content.inputs.project.cuts.first { $0.id == cutID } }

    var body: some View {
        if let cut, let entry = model.content.map.entries.first(where: { $0.cutID == cutID }) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Source \(entry.sourceId)  ·  \(TimeLabel.format(entry.sourceIn)) – \(TimeLabel.format(entry.sourceOut))")
                    .font(.caption.monospacedDigit())
                SpeedControl(model: model, ids: ids, value: cut.effectiveSpeed)
                    .id("speed-" + cutID)
                Divider()
                ZoomKeyframeControls(model: model, cutID: cutID).id("zoom-" + cutID)
                Divider()
                ClipColorRow(model: model, grade: cut.adjust)
                Divider()
                CutoutWholeVideoButton(model: model)
            }
            .padding(12)
        } else if model.content.map.entries.contains(where: { $0.cutID == cutID }) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Split the clip (or run a rough cut) to set speed and zoom for a part of it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("picture-inspector-needs-cut")
                Divider()
                ClipColorRow(model: model, grade: nil)
            }
            .padding(12)
        }
    }
}

struct SpeedControl: View {
    let model: ProjectModel
    let ids: [String]
    let value: Double
    @State private var index = 0
    @State private var started: EditBase?

    /// 0.5–2× in 0.05 steps, then 2.1–20× in 0.1 steps.
    static let steps: [Double] = {
        var out: [Double] = []
        for i in 10...40 { out.append(Double(i) / 20) }      // 0.5 ... 2.0
        for i in 21...200 { out.append(Double(i) / 10) }     // 2.1 ... 20
        return out
    }()
    static func index(of speed: Double) -> Int {
        steps.indices.min { abs(steps[$0] - speed) < abs(steps[$1] - speed) } ?? 10
    }
    private var draftSpeed: Double { Self.steps[min(max(index, 0), Self.steps.count - 1)] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Speed").font(.caption.weight(.semibold))
                Spacer()
                Text(PlaybackSpeed.label(draftSpeed)).font(.system(size: 12, weight: .medium).monospacedDigit())
                if value != 1 || draftSpeed != 1 {
                    Button("Reset") { index = Self.index(of: 1); commit(1) }.buttonStyle(.link).font(.caption)
                }
            }
            Slider(value: Binding(get: { Double(index) }, set: {
                if started == nil { started = model.base }
                index = Int($0.rounded())
            }), in: 0...Double(Self.steps.count - 1), step: 1) { editing in
                if !editing { commit(draftSpeed) }
            }
            .accessibilityLabel("Clip speed")
        }
        .onAppear { index = Self.index(of: value) }
        .onChange(of: value) { if started == nil { index = Self.index(of: value) } }
    }

    private func commit(_ speed: Double) {
        let base = started ?? model.base
        started = nil
        guard abs(speed - value) > 1e-9 else { return }
        Task {
            _ = await model.commit { session throws(PipelineError) in
                try await session.setCutSpeed(ids: ids, speed: speed, expected: base)
            }
        }
    }
}

/// What is set on the clip, and the way to the Colors panel where it is changed.
struct ClipColorRow: View {
    let model: ProjectModel
    let grade: ColorAdjust?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Color").font(.caption.weight(.semibold))
                Spacer()
                Button("Open Colors") {
                    model.color.scope = .clip
                    model.panels.show(.colors)
                }
                .help("Grade this clip (⌘6)")
            }
            Text(grade.map(GradeField.description).flatMap { $0.isEmpty ? nil : $0 } ?? "No grade").font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}
