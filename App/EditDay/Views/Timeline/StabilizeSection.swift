import EditDayCore
import EditDayPipeline
import SwiftUI

/// Steadies the selected video(s): on or off, how strongly, or held still; what it crops, and the picture without it.
struct StabilizeSection: View {
    let model: ProjectModel
    /// `V1:<cut>` or an overlay.
    let id: String
    let setting: Stabilization?
    var still = false

    private var stabilizer: StabilizeModel { model.stabilizer }
    private var strength: Double { stabilizer.draft?.strength ?? setting?.strength ?? Stabilization().strength }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Stabilize").font(.caption.weight(.semibold))
                Spacer()
                if setting != nil {
                    ToolbarButton(stabilizer.comparing ? "eye.slash" : "eye", help: "Compare with the picture as recorded",
                                  enabled: !stabilizer.busy, active: stabilizer.comparing) { stabilizer.comparing.toggle() }
                }
                toggle("Stabilize", isOn: setting != nil) { on in
                    stabilizer.comparing = false
                    stabilizer.apply([on ? .strength(Stabilization().strength) : .off], to: stabilizer.targets(id))
                }
            }
            if stabilizer.busy { measuring }
            if setting != nil { settings }
        }
        .disabled(model.timeline.committing || model.timeline.isLocked(target))
        .task(id: id) { if !still { stabilizer.inspect(id) } }
        .onDisappear { if !still, stabilizer.inspecting(id) { stabilizer.inspect(nil) } }
    }

    private var target: PrecisionTarget { id.hasPrefix("V1:") ? .picture(String(id.dropFirst(3))) : .graphic(id) }

    @ViewBuilder private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorSlider(title: "Strength", value: strength, range: 0...1, text: "\(Int((strength * 100).rounded())) %", still: still,
                            change: { stabilizer.drag($0, on: stabilizer.targets(id)) }, end: { stabilizer.drop() })
            HStack(spacing: 8) {
                Text("Hold camera still").font(.caption)
                Spacer()
                toggle("Hold camera still", isOn: setting?.hold != nil) { on in
                    stabilizer.apply([on ? .hold(holdTime) : .smooth], to: stabilizer.targets(id))
                }
            }
            .help("Keeps the view as it is at the playhead, like on a tripod")
        }
        .disabled(stabilizer.busy)
        Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if stabilizer.problem != nil, stabilizer.info?.cropped == nil, !stabilizer.busy {
            Button("Measure Now") { stabilizer.measure() }.buttonStyle(.bordered).controlSize(.small)
        }
    }

    private var measuring: some View {
        HStack(spacing: 8) {
            Text("Measuring \(stabilizer.progress?.percent ?? "")").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if still { Spacer() } else { ProgressView(value: stabilizer.progress?.fraction ?? 0) }
            Button("Cancel") { stabilizer.cancel() }.buttonStyle(.bordered).controlSize(.small)
        }
    }

    private var summary: String {
        if stabilizer.comparing { return "Showing the picture as recorded." }
        guard let info = stabilizer.info, let cropped = info.cropped else { return stabilizer.problem ?? "The clip shows as recorded until it is measured." }
        let crop = "Crops \((cropped * 100).formatted(.number.precision(.fractionLength(1)))) % of the picture."
        return info.wasSteady ? crop + " This recording is steady already, so there is little to gain." : crop
    }

    /// Where the view is taken from: the playhead when it is on this clip; with several clips the middle of each.
    private var holdTime: Double? {
        guard stabilizer.targets(id).count == 1, let range = model.timeline.range(of: target) else { return nil }
        return range.contains(model.playback.time) ? model.playback.time : nil
    }

    @ViewBuilder private func toggle(_ name: String, isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        if still {
            // AppKit's switch does not draw in snapshots.
            Capsule().fill(isOn ? Surface.accent : Color.secondary.opacity(0.4)).frame(width: 26, height: 15)
                .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(.white).padding(2) }
        } else {
            Toggle(name, isOn: Binding(get: { isOn }, set: { set($0) })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                .disabled(stabilizer.busy).accessibilityLabel(name)
        }
    }
}
