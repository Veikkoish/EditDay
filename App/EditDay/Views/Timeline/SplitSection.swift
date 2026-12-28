import EditDayCore
import EditDayPipeline
import SwiftUI

/// Which part of the picture an overlay takes: all of it, or one side of a split screen with the speaker on the other. The sizes are
/// drafted locally and saved on release.
struct SplitSection: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still = false
    @State private var draft: (settings: SplitSettings, base: EditBase)?

    private var side: SplitSide? { cutaway.placement.side }
    private var settings: SplitSettings { draft?.settings ?? cutaway.split ?? SplitSettings() }
    /// Side by side is for wide and square videos; an upright one that has it keeps the choice.
    private var sides: [SplitSide] {
        let format = model.content.inputs.project.format
        return SplitSide.allCases.filter { $0.isStacked || format.width >= format.height || $0 == side }
    }

    var body: some View {
        InspectorSection("Layout") {
            HStack(spacing: 8) {
                Text("Shows on").font(.caption).frame(width: 64, alignment: .leading)
                choice
                Spacer()
            }
            if let side {
                InspectorSlider(title: "Its part", value: settings.share, range: SplitSettings.shares,
                                text: settings.share.formatted(.percent.precision(.fractionLength(0))), still: still, labelWidth: 64,
                                change: { change(\.share, ($0 * 100).rounded() / 100) }, end: commit)
                InspectorSlider(title: "Gap", value: settings.gap, range: SplitSettings.gaps,
                                text: settings.gap == 0 ? "None" : settings.gap.formatted(.percent.precision(.fractionLength(1))), still: still, labelWidth: 64,
                                change: { change(\.gap, ($0 * 200).rounded() / 200) }, end: commit)
                Text(side.isStacked ? "The speaker keeps the other part while this shows. Captions sit between the two."
                    : "The speaker keeps the other part while this shows.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if !cutaway.placement.isRendered {
                Text("Made by a newer EditDay. It is not shown here.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(model.timeline.committing)
        .onChange(of: model.timeline.committing) { _, committing in if !committing { draft = nil } }
        .onChange(of: model.base) { draft = nil }
    }

    @ViewBuilder private var choice: some View {
        if still {
            Text(side?.title(share: settings.share) ?? "Whole picture").font(.callout)
        } else {
            Picker("Shows on", selection: Binding(get: { cutaway.placement }, set: { new in
                if new != cutaway.placement { save(new.side, settings, base: model.base) }
            })) {
                Text("Whole picture").tag(CutawayPlacement.full)
                Divider()
                ForEach(sides, id: \.self) { Text($0.title(share: settings.share)).tag($0.placement) }
                if !cutaway.placement.isRendered { Text(cutaway.placement.rawValue).tag(cutaway.placement) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
            .help("Split screen: this in one part of the picture, the speaker in the other")
            .uiTestID("overlay-placement")
        }
    }

    private func change(_ key: WritableKeyPath<SplitSettings, Double>, _ value: Double) {
        if draft == nil { model.playback.pause() }
        var next = settings
        next[keyPath: key] = value
        draft = (next, draft?.base ?? model.base)
    }

    private func commit() {
        guard let done = draft else { return }
        guard done.settings != cutaway.split ?? SplitSettings() else { draft = nil; return }
        save(side, done.settings, base: done.base)
    }

    private func save(_ side: SplitSide?, _ settings: SplitSettings, base: EditBase) {
        let id = cutaway.id
        model.playback.pause()
        // A graphic is laid out for its part, so it is drawn again.
        model.timeline.commit(prepare: cutaway.kind == .motion ? id : nil) { session throws(PipelineError) in
            try await session.setSplit(id: id, side: side, settings: settings, expected: base)
        }
    }
}
