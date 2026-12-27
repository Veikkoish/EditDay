import EditDayCore
import EditDayPipeline
import SwiftUI

/// Which part of the picture the selected clip(s) show: the speaker's face kept in the frame, and a little closer.
/// The closeness is drafted locally and saved on release.
struct FramingSection: View {
    let model: ProjectModel
    /// The selected clips; `cut` is the one shown.
    let ids: [String]
    let cut: Cut
    var still = false
    @State private var draft: Double?

    private var framing: FramingModel { model.framing }
    private var follows: Bool { cut.crop?.followsFace == true }
    private var ownZoom: Bool { cut.zoomKeyframes?.isEmpty == false }
    private var asked: [String] { [cut.id] + ids.filter { $0 != cut.id }.sorted() }
    private var fills: Bool { framing.info == .fills }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Framing").font(.callout.weight(.semibold))
                Spacer()
                allClips
            }
            row("Keep face in frame", isOn: follows, enabled: follows || !fills) { framing.follow($0, asked) }
                .help("For a recording with another shape than the video: the frame goes with the speaker, slowly")
            if let summary { note(summary) }
            row("Punch in", isOn: cut.punchIn != nil, enabled: cut.punchIn != nil || !ownZoom) { framing.punch($0 ? .set(nil) : .off, asked) }
                .help("Shows the clip a little closer, so that a jump cut to it looks meant")
            if let punch = cut.punchIn, !ownZoom {
                let scale = draft ?? punch.scale
                InspectorSlider(title: "Closer", value: scale, range: PunchIn.range, text: "\(scale.formatted(.number.precision(.fractionLength(2))))×",
                                still: still, change: { draft = ($0 * 100).rounded() / 100 }, end: commit)
                    .disabled(framing.busy)
            }
            if ownZoom { note(cut.punchIn == nil ? "The clip has a zoom of its own." : "Not shown: the clip has a zoom of its own.") }
            if framing.busy, still || (framing.progress?.fraction ?? 0) > 0 { looking }
            ForEach(framing.remarks, id: \.self) { note($0.prefix(1).uppercased() + $0.dropFirst() + ".") }
            if framing.problem != nil, follows, !framing.busy {
                Button("Look Now") { framing.measure() }.buttonStyle(.bordered).controlSize(.small)
            }
        }
        .disabled(model.timeline.committing || model.timeline.isLocked(.picture(cut.id)))
        .task(id: cut.id) { if !still { framing.inspect(cut.id) } }
        .onChange(of: model.content) { if !still { framing.refresh() } }
        .onChange(of: framing.busy) { _, busy in if !busy { draft = nil } }
        .onDisappear { if !still, framing.inspecting(cut.id) { framing.inspect(nil) } }
    }

    private var summary: String? {
        guard follows else { return fills ? "The picture has the shape of the video, so all of it shows." : nil }
        switch framing.info {
        case .follows(let moves): return moves == 0 ? "The frame stands still in this clip."
            : moves == 1 ? "The frame moves once in this clip." : "The frame moves \(moves) times in this clip."
        case .nobody: return "No face was found, so the middle shows."
        case .fills: return "The picture has the shape of the video, so all of it shows."
        case .notMeasured: return framing.problem ?? "The middle shows until the face is found."
        case .middle, nil: return nil
        }
    }

    @ViewBuilder private var allClips: some View {
        if still {
            Text("All Clips").font(.callout)
        } else {
            Menu("All Clips") {
                Button("Keep Face in Frame") { framing.follow(true, nil) }
                Button("Show the Middle") { framing.follow(false, nil) }
                    .disabled(!model.content.timeline.segments.contains { $0.followsFace == true })
                Divider()
                Button("Punch In on Jump Cuts") { framing.punch(.alternate(cut.punchIn?.scale), nil) }
                    .disabled(model.content.timeline.jumpCuts.isEmpty)
                Button("Remove Punch-Ins") { framing.punch(.off, nil) }
                    .disabled(!TimelineBuilder.effectiveCuts(model.content.inputs.project).contains { $0.punchIn != nil })
            }
            .controlSize(.small).fixedSize().disabled(framing.busy)
        }
    }

    private var looking: some View {
        HStack(spacing: 8) {
            Text("Finding faces \(framing.progress?.percent ?? "")").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if still { Spacer() } else { ProgressView(value: framing.progress?.fraction ?? 0) }
            Button("Cancel") { framing.cancel() }.buttonStyle(.bordered).controlSize(.small)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func commit() {
        guard let scale = draft else { return }
        guard abs(scale - (cut.punchIn?.scale ?? 0)) > 1e-9 else { draft = nil; return }
        // Only those that are closer already: a stronger punch-in is not a new one for the rest.
        let closer = Set(model.content.timeline.segments.filter { $0.punchIn != nil }.compactMap(\.cutID))
        framing.punch(.set(scale), asked.filter(closer.contains))
    }

    private func row(_ name: String, isOn: Bool, enabled: Bool, set: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(name).font(.caption)
            Spacer()
            if still {
                // AppKit's switch does not draw in snapshots.
                Capsule().fill(isOn ? Surface.accent : Color.secondary.opacity(0.4)).frame(width: 26, height: 15)
                    .overlay(alignment: isOn ? .trailing : .leading) { Circle().fill(.white).padding(2) }
                    .opacity(enabled ? 1 : 0.4)
            } else {
                Toggle(name, isOn: Binding(get: { isOn }, set: { set($0) })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .disabled(framing.busy || !enabled).accessibilityLabel(name)
            }
        }
    }
}
