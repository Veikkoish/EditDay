import EditDayCore
import EditDayPipeline
import SwiftUI

/// Speed that changes inside the selected clip: a preset to start from, and its points. Each slider saves once, on release.
struct RampSection: View {
    let model: ProjectModel
    let ids: [String]
    let cut: Cut
    let entry: TimelineMap.Entry
    var still = false
    /// Fixed playhead, for snapshots.
    var now: Double?
    @State private var draft: (index: Int, speed: Double, base: EditBase)?

    private var stored: SpeedRamp? { cut.ramp.flatMap { $0.isValid ? $0 : nil } }
    private var ramp: SpeedRamp? { draft.flatMap { d in stored.map { $0.setting(d.speed, at: $0.points[min(d.index, $0.points.count - 1)].time) } } ?? stored }
    private var preset: SpeedRampPreset? { SpeedRampPreset.allCases.first { $0.ramp(from: cut.in, to: cut.out) == stored } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Speed Ramp").font(.callout.weight(.semibold))
                Spacer()
                choice
            }
            .help("Speed that changes inside the clip")
            if let ramp, stored != nil {
                graph(ramp)
                ForEach(ramp.points.indices, id: \.self) { row($0, ramp) }
                if ids.count == 1 {
                    Button("Add Point at Playhead") { addPoint(ramp) }.controlSize(.small).disabled(playhead == nil || ramp.points.count >= SpeedRamp.maxPoints)
                }
            }
        }
        .disabled(model.timeline.committing)
        .onChange(of: model.base) { draft = nil }
    }

    @ViewBuilder private var choice: some View {
        let title = stored == nil ? "None" : preset?.title ?? "Custom"
        if still { Text(title).font(.callout) } else {
            Menu(title) {
                Button("None") { model.timeline.setRamp(.off, ids: ids) }.disabled(stored == nil)
                Divider()
                ForEach(SpeedRampPreset.allCases, id: \.self) { preset in Button(preset.title) { model.timeline.setRamp(.preset(preset), ids: ids) } }
            }
            .controlSize(.small).fixedSize().accessibilityLabel("Speed ramp")
        }
    }

    private var playhead: Double? {
        let time = now ?? model.playback.time
        return time >= entry.outputStart - 1e-9 && time <= entry.outputEnd + 1e-9 ? time : nil
    }

    private func graph(_ ramp: SpeedRamp) -> some View {
        GeometryReader { geo in
            RampCurve(ramp: ramp, entry: entry).stroke(Surface.accent, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            if let playhead, entry.duration > 0 {
                Rectangle().fill(.red).frame(width: 1).offset(x: geo.size.width * (playhead - entry.outputStart) / entry.duration)
            }
        }
        .frame(height: 40)
        .background(Surface.raised, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .center) { Rectangle().fill(Surface.line).frame(height: 1).allowsHitTesting(false) }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement().accessibilityLabel("Speed over the clip")
        .accessibilityValue(ramp.points.map { PlaybackSpeed.text($0.speed) }.joined(separator: ", "))
    }

    private func row(_ index: Int, _ ramp: SpeedRamp) -> some View {
        let point = ramp.points[index], at = entry.output(atSource: point.time, unclamped: true)
        return HStack(spacing: 6) {
            InspectorSlider(title: TimeLabel.format(max(0, at)), value: log2(point.speed), range: log2(SpeedRamp.speeds.lowerBound)...log2(SpeedRamp.speeds.upperBound),
                            text: PlaybackSpeed.text(point.speed), still: still, change: { value in
                draft = (index, max(SpeedRamp.speeds.lowerBound, (exp2(value) * 20).rounded() / 20), draft?.base ?? model.base)
            }, end: {
                guard let draft, let stored, stored.points.indices.contains(draft.index) else { return }
                let next = stored.setting(draft.speed, at: stored.points[draft.index].time)
                if next == stored { self.draft = nil } else { model.timeline.setRamp(.points(next), ids: [cut.id], base: draft.base) }
            })
            .help("Speed at \(TimeLabel.format(max(0, at))), times the clip's own")
            Button { model.timeline.setRamp(stored?.removing(index).map { .points($0) } ?? .off, ids: [cut.id]) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this point").accessibilityLabel("Remove point")
        }
        .disabled(ids.count > 1)
    }

    private func addPoint(_ ramp: SpeedRamp) {
        guard let playhead else { return }
        let time = entry.cutTime(atOutput: playhead)
        model.timeline.setRamp(.points(ramp.setting((ramp.speed(at: time) * 20).rounded() / 20, at: time)), ids: [cut.id])
    }
}

/// The speed over a clip's time on the timeline; the middle of the height is the clip's own speed.
struct RampCurve: Shape {
    let ramp: SpeedRamp
    let entry: TimelineMap.Entry

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard entry.duration > 0, rect.width > 0 else { return path }
        // Doublings up or down that fit: what the ramp needs, at least one.
        let reach = max(1, ramp.points.map { abs(log2($0.speed)) }.max() ?? 1)
        let count = max(2, min(200, Int(rect.width / 2)))
        for i in 0...count {
            let part = Double(i) / Double(count)
            let up = log2(ramp.speed(at: entry.cutTime(atOutput: entry.outputStart + part * entry.duration))) / reach
            let point = CGPoint(x: rect.minX + rect.width * part, y: rect.midY - rect.height * 0.45 * min(1, max(-1, up)))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// The ramp drawn over a clip on the timeline.
struct ClipRampLine: View {
    let entry: TimelineMap.Entry

    var body: some View {
        if let ramp = entry.pace.ramp {
            RampCurve(ramp: ramp, entry: entry).stroke(Color.primary, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                .shadow(color: Color(nsColor: .textBackgroundColor), radius: 1).frame(maxHeight: 10).padding(.bottom, 1)
                .frame(maxHeight: .infinity, alignment: .bottom).allowsHitTesting(false)
        }
    }
}

extension PlaybackSpeed {
    /// A multiplier below the range of whole clips too.
    static func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) + "×" }
}
