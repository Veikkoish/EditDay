import EditDayCore
import EditDayPipeline
import SwiftUI

/// How an overlay comes in and goes out, besides fading (`ClipFadeControls` above it). Each end is its own edit.
struct OverlayAnimationSection: View {
    let model: ProjectModel
    let cutaway: Cutaway
    var still = false

    var body: some View {
        InspectorSection("Animation") {
            ForEach(OverlayEnd.allCases, id: \.self) { end in
                OverlayAnimationRow(model: model, cutaway: cutaway, end: end, still: still)
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .disabled(model.timeline.committing)
    }

    private var note: String? {
        if OverlayEnd.allCases.contains(where: { cutaway[animation: $0]?.kind.isKnown == false }) {
            return "Made by a newer EditDay. It is not drawn here."
        }
        guard let shown = model.content.timeline.cutaways.first(where: { $0.id == cutaway.id }) else { return nil }
        let motion = shown.motionInOut, fits = motion.seconds(duration: shown.duration)
        guard fits.in + fits.out < (motion.animateIn?.seconds ?? 0) + (motion.animateOut?.seconds ?? 0) - 0.005 else { return nil }
        return "Shortened to fit: \(text(fits.in + fits.out)) in all."
    }

    private func text(_ seconds: Double) -> String { "\(seconds.formatted(.number.precision(.fractionLength(1...2)))) s" }
}

/// One end: the kind, and for a kind its length and the way it moves. The length is drafted locally and saved on release.
private struct OverlayAnimationRow: View {
    let model: ProjectModel
    let cutaway: Cutaway
    let end: OverlayEnd
    var still: Bool
    @State private var draft: (seconds: Double, base: EditBase)?

    private var animation: OverlayAnimation? { cutaway[animation: end] }
    private var name: String { end == .in ? "In" : "Out" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(name).font(.caption).frame(width: 64, alignment: .leading)
                kinds
                Spacer()
                if let animation, animation.kind.hasDirection {
                    HStack(spacing: 0) {
                        ForEach(TransitionDirection.allCases, id: \.self) { way in
                            ToolbarButton("arrow.\(way.rawValue)", help: "Moves \(way.rawValue)", active: animation.way(end) == way) {
                                if animation.way(end) != way { save(OverlayAnimationChange(direction: way)) }
                            }
                        }
                    }
                }
            }
            if let animation, animation.kind.isKnown {
                let seconds = draft?.seconds ?? animation.seconds
                InspectorSlider(title: "Length", value: seconds, range: animation.kind.range,
                                text: "\(seconds.formatted(.number.precision(.fractionLength(1...2)))) s", still: still, labelWidth: 64,
                                change: { draft = (($0 * 20).rounded() / 20, draft?.base ?? model.base) }, end: commitLength)
            }
        }
        .onChange(of: model.timeline.committing) { _, committing in if !committing { draft = nil } }
        .onChange(of: model.base) { draft = nil }
    }

    @ViewBuilder private var kinds: some View {
        let current = animation?.kind, isSoft = TextCard.hasSoftEnd(cutaway, end)
        if still {
            Text(current?.title ?? (isSoft ? "Soft" : "None")).font(.callout)
        } else {
            // A text card from before has a soft fade of its own, which is kept until something else is chosen.
            Picker(name, selection: Binding(get: { current?.rawValue ?? (isSoft ? "soft" : "") }, set: { picked in
                guard picked != current?.rawValue ?? (isSoft ? "soft" : "") else { return }
                save(picked.isEmpty ? nil : OverlayAnimationChange(kind: OverlayAnimationKind(rawValue: picked)))
            })) {
                Text("None").tag("")
                if isSoft { Text("Soft").tag("soft") }
                Divider()
                ForEach(OverlayAnimationKind.known.filter { TextCard.allows($0, end, on: cutaway) || $0 == current }, id: \.self) { Text($0.title).tag($0.rawValue) }
                if let current, !current.isKnown { Text(current.title).tag(current.rawValue) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
            .help(end == .in ? "How it comes in" : "How it goes out")
        }
    }

    private func commitLength() {
        guard let done = draft else { return }
        guard abs(done.seconds - (animation?.seconds ?? 0)) > 1e-9 else { draft = nil; return }
        save(OverlayAnimationChange(seconds: done.seconds), base: done.base)
    }

    private func save(_ change: OverlayAnimationChange?, base: EditBase? = nil) {
        let base = base ?? model.base, id = cutaway.id, end = end
        // A text card is drawn without its own fade where it is animated.
        model.timeline.commit(prepare: cutaway.kind == .motion ? id : nil) { session throws(PipelineError) in
            try await session.setOverlayAnimation(id: id, end, change, expected: base)
        }
    }
}
