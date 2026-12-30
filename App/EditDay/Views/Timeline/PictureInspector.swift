import EditDayCore
import EditDayPipeline
import SwiftUI

/// Background, zoom, position, sound, fades and speed for the selected main-track clip(s). The speed slider is drafted locally and
/// committed once on release, so one drag is one undo step.
struct PictureInspector: View {
    let model: ProjectModel
    let cutID: String
    var still = false
    /// Fixed playhead, for snapshots.
    var now: Double?

    private var ids: [String] {
        let selected = model.timeline.selection.pictureIDs
        return selected.contains(cutID) ? Array(selected) : [cutID]
    }
    private var cut: Cut? { TimelineBuilder.effectiveCuts(model.content.inputs.project).first { $0.id == cutID } }

    var body: some View {
        if let cut, let entry = model.content.map.entries.first(where: { $0.cutID == cutID }) {
            let mix = model.content.inputs.project.audioMix ?? ProjectAudio()
            VStack(alignment: .leading, spacing: 12) {
                if entry.isFrozen {
                    FreezeLengthRow(model: model, ids: ids, seconds: entry.duration, still: still).id("freeze-" + cutID)
                    Divider()
                }
                if let join = model.join(into: cutID), join.isJoin || join.transition != nil {
                    TransitionSection(model: model, ids: ids, join: join, still: still).id("transition-" + cutID)
                    Divider()
                }
                InspectorSection("Background") {
                    BackgroundRow(model: model, range: Self.ms(entry.outputStart)..<Self.ms(entry.outputEnd))
                    BackdropRow(model: model, ids: ids, cut: cut, range: Self.ms(entry.outputStart)..<Self.ms(entry.outputEnd), still: still).id("backdrop-" + cutID)
                }
                Divider()
                if still { Text("Zoom").font(.callout.weight(.semibold)) } else { ZoomKeyframeControls(model: model, cutID: cutID).id("zoom-" + cutID) }
                Divider()
                FramingSection(model: model, ids: ids, cut: cut, still: still).id("framing-" + cutID)
                Divider()
                ClipPositionSection(model: model, ids: ids, cut: cut, still: still).id("position-" + cutID)
                Divider()
                if !entry.isFrozen {
                    sound(cut, mix)
                    Divider()
                }
                ClipPictureFades(model: model, ids: ids, cut: cut, still: still).id("fades-" + cutID)
                Divider()
                if !entry.isFrozen {
                    if still { Text("Speed").font(.callout.weight(.semibold)) } else { SpeedControl(model: model, ids: ids, value: cut.effectiveSpeed).id("speed-" + cutID) }
                    RampSection(model: model, ids: ids, cut: cut, entry: entry, still: still, now: now).id("ramp-" + cutID)
                    Divider()
                }
                ClipColorRow(model: model, target: .cut(cut.id), grade: cut.adjust)
                Divider()
                StabilizeSection(model: model, id: "V1:" + cutID, setting: cut.stabilize, still: still)
                Divider()
                if let marks = cut.highlights, !marks.isEmpty {
                    ClipHighlights(model: model, cutID: cutID, marks: marks, still: still, now: now).id("marks-" + cutID)
                    Divider()
                }
                InspectorFold("Layout") { SectionEditor(model: model) }
                InspectorFold("Timing") {
                    if !entry.isFrozen { FreezeButtons(timeline: model.timeline, cutID: cutID) }
                    EdgeControls(timeline: model.timeline, target: .picture(cutID))
                }
                InspectorFold("Details") {
                    Text("Source \(entry.sourceId)  ·  \(TimeLabel.format(entry.shownRange.lowerBound))\(entry.isFrozen ? "" : " – \(TimeLabel.format(entry.sourceOut))")")
                        .font(.caption.monospacedDigit()).textSelection(.enabled)
                }
            }
        }
    }

    private func sound(_ cut: Cut, _ mix: ProjectAudio) -> some View {
        InspectorSection("Sound") {
            let muted = cut.includeAudio == false
            Button(muted ? "Unmute This Clip" : "Mute This Clip") { model.timeline.toggleSound(ofClip: cutID) }.controlSize(.small)
            Text("Camera volume, all clips").font(.caption).foregroundStyle(.secondary)
            LevelSlider(name: "Camera", level: mix.camera, still: still, base: { model.base }) { level, base in
                model.timeline.changeMix(base: base) { $0.camera = level }
            }
            InspectorLink("Open in Mixer") { model.panels.show(.mixer) }
        }
        .disabled(model.timeline.committing)
    }

    private static func ms(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }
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
                Text("Speed").font(.callout.weight(.semibold))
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
    let target: GradeTarget
    let grade: ColorAdjust?

    var body: some View {
        let own = grade.map(GradeField.description) ?? "", added = model.color.fromVideo(on: [target])
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Color").font(.callout.weight(.semibold))
                Spacer()
                InspectorLink("Open in Colors") {
                    model.color.scope = .clip
                    model.panels.show(.colors)
                }
                .help("Grade this clip (⌘6)")
            }
            if !own.isEmpty || added == nil { Text(own.isEmpty ? "No grade" : own).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            if let added { Text("Whole video: \(added)").font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
    }
}
