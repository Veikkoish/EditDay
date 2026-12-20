import EditDayCore
import EditDayPipeline
import SwiftUI

/// Speed and basic colour adjustments for the selected main-track clip(s). Sliders are drafted locally and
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
                AdjustControls(model: model, ids: ids, cutID: cutID, value: cut.adjust ?? ColorAdjust())
                    .id("adjust-" + cutID)
                Divider()
                CutoutWholeVideoButton(model: model)
            }
            .padding(12)
        } else if model.content.map.entries.contains(where: { $0.cutID == cutID }) {
            Text("Split the clip (or run a rough cut) to set speed, zoom and colour for a part of it.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(12)
                .accessibilityIdentifier("picture-inspector-needs-cut")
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

struct AdjustControls: View {
    let model: ProjectModel
    let ids: [String]
    let cutID: String
    let value: ColorAdjust
    @State private var draft = ColorAdjust()
    @State private var started: EditBase?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Adjust").font(.caption.weight(.semibold))
                Spacer()
                Button { auto() } label: { Label(working ? "Analyzing…" : "Auto", systemImage: "wand.and.stars") }
                    .disabled(working)
                    .help("Ballpark exposure, contrast, saturation and white balance from the clip's frames")
                Button("Reset") { draft = ColorAdjust(); commit() }.buttonStyle(.link).font(.caption)
                    .disabled(value.isIdentity && draft.isIdentity)
            }
            slider("Exposure", \.exposure, -2...2)
            slider("Contrast", \.contrast, -1...1)
            slider("Saturation", \.saturation, -1...1)
            slider("Temperature", \.temperature, -1...1)
            slider("Tint", \.tint, -1...1)
            slider("Highlights", \.highlights, -1...0)
            slider("Shadows", \.shadows, -1...1)
        }
        .onAppear { draft = value }
        .onChange(of: value) { if started == nil { draft = value } }
    }

    private func slider(_ title: String, _ key: WritableKeyPath<ColorAdjust, Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.caption)
                Spacer()
                Text(String(format: "%+.2f", draft[keyPath: key])).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { draft[keyPath: key] }, set: {
                if started == nil { started = model.base }
                draft[keyPath: key] = $0
            }), in: range) { editing in if !editing { commit() } }
            .accessibilityLabel(title)
        }
        .onTapGesture(count: 2) { draft[keyPath: key] = 0; commit() }
    }

    private func commit() {
        let base = started ?? model.base
        started = nil
        let next = draft
        guard next.clamped != value.clamped else { return }
        Task {
            _ = await model.commit { session throws(PipelineError) in
                try await session.setCutAdjust(ids: ids, adjust: next, expected: base)
            }
        }
    }

    private func auto() {
        working = true
        Task {
            if let result = await model.session.autoAdjustment(cutID: cutID) { draft = result; commit() }
            else { model.errorMessage = "Couldn't read a frame from this clip." }
            working = false
        }
    }
}
