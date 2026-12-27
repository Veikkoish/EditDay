import EditDayCore
import EditDayPipeline
import SwiftUI

extension ProjectModel {
    /// The join before a V1 clip.
    func join(into cutID: String) -> ClipJoin? { content.timeline.joins.first { $0.id == cutID } }

    /// Changes the transitions into `ids`, nil = every join. One undo step.
    func setTransition(into ids: [String]?, _ change: TransitionChange, base: EditBase? = nil) {
        let base = base ?? self.base
        Task {
            _ = await commit { session throws(PipelineError) in try await session.setTransitions(into: ids, change, expected: base) }
        }
    }

    func removeTransition(into ids: [String]?) {
        let base = self.base
        Task {
            _ = await commit { session throws(PipelineError) in try await session.removeTransitions(into: ids, expected: base) }
        }
    }
}

/// How the clip before turns into the selected one. The length is drafted locally and saved on release.
struct TransitionSection: View {
    let model: ProjectModel
    /// The selected clips; the first one is shown.
    let ids: [String]
    let join: ClipJoin
    var still = false
    @State private var draft: (seconds: Double, base: EditBase)?
    @State private var picked: Color?
    @State private var pending: Task<Void, Never>?

    /// The selected clips that something comes before.
    private var targets: [String] { model.content.timeline.joins.filter { ids.contains($0.id) && $0.isJoin }.map(\.id) }
    private var marked: [String] { model.content.timeline.joins.filter { ids.contains($0.id) && $0.transition != nil }.map(\.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Transition").font(.callout.weight(.semibold))
                Spacer()
                kinds
            }
            .help("How the clip before turns into this one")
            if let transition = join.transition {
                if join.isJoin, transition.kind.isKnown { settings(transition) }
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 8) {
                    if join.isJoin, transition.kind.isKnown {
                        Button("Apply to All Joins") {
                            model.setTransition(into: nil, TransitionChange(kind: transition.kind, seconds: transition.seconds,
                                color: transition.kind.hasColor ? transition.color ?? ClipTransition.defaultColor : nil,
                                direction: transition.kind.hasDirection ? transition.way : nil))
                        }
                    }
                    Button("Remove All") { model.removeTransition(into: nil) }.help("Plain cuts everywhere")
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
        }
        .disabled(model.timeline.committing)
        .onChange(of: model.timeline.committing) { _, committing in if !committing { draft = nil } }
        .onChange(of: model.base) { draft = nil }
        .onDisappear { pending?.cancel() }
    }

    @ViewBuilder private var kinds: some View {
        let current = join.transition?.kind
        if still {
            Text(current?.title ?? "None").font(.callout)
        } else {
            Picker("Transition", selection: Binding(get: { current }, set: { pick($0) })) {
                Text("None").tag(TransitionKind?.none)
                Divider()
                ForEach(TransitionKind.known, id: \.self) { Text($0.title).tag(TransitionKind?.some($0)) }
                if let current, !current.isKnown { Text(current.title).tag(TransitionKind?.some(current)) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
    }

    @ViewBuilder private func settings(_ transition: ClipTransition) -> some View {
        let seconds = draft?.seconds ?? transition.seconds
        InspectorSlider(title: "Length", value: seconds, range: ClipTransition.range,
                        text: "\(seconds.formatted(.number.precision(.fractionLength(1...2)))) s", still: still,
                        change: { draft = (($0 * 20).rounded() / 20, draft?.base ?? model.base) }, end: commitLength)
        if transition.kind.hasColor {
            HStack(spacing: 8) {
                Text("Color").font(.caption).frame(width: 48, alignment: .leading)
                if still {
                    RoundedRectangle(cornerRadius: 4).fill(Self.color(transition)).frame(width: 32, height: 16)
                } else {
                    ColorPicker("Color", selection: Binding(get: { picked ?? Self.color(transition) }, set: { pick($0) }), supportsOpacity: false)
                        .labelsHidden().controlSize(.small)
                }
                Spacer()
            }
        }
        if transition.kind.hasDirection {
            HStack(spacing: 8) {
                Text("Moves").font(.caption).frame(width: 48, alignment: .leading)
                ForEach(TransitionDirection.allCases, id: \.self) { way in
                    ToolbarButton("arrow.\(way.rawValue)", help: "Moves \(way.rawValue)", active: transition.way == way) {
                        if transition.way != way { model.setTransition(into: marked, TransitionChange(direction: way)) }
                    }
                }
                Spacer()
            }
        }
    }

    private var note: String? {
        guard let transition = join.transition else { return nil }
        switch join.plain {
        case .first: return "Not shown: nothing comes before this clip."
        case .gap: return "Not shown: there is a gap before this clip."
        case .unknownKind: return "Made by a newer EditDay. It shows as a plain cut here."
        case .tooShort: return "Not shown: the clips are too short."
        case .hidden: return "Not shown: both clips are hidden."
        case nil:
            guard join.seconds < transition.seconds - 0.005 else { return nil }
            return "\(join.seconds.formatted(.number.precision(.fractionLength(1...2)))) s fits between these clips."
        }
    }

    private func pick(_ kind: TransitionKind?) {
        guard kind != join.transition?.kind else { return }
        if let kind { model.setTransition(into: targets, TransitionChange(kind: kind)) } else { model.removeTransition(into: marked) }
    }

    private func commitLength() {
        guard let done = draft else { return }
        guard abs(done.seconds - (join.transition?.seconds ?? 0)) > 1e-9 else { draft = nil; return }
        model.setTransition(into: marked, TransitionChange(seconds: done.seconds), base: done.base)
    }

    /// The system picker reports every step and never says when it is done, so the edit waits for a short rest.
    private func pick(_ color: Color) {
        picked = color
        pending?.cancel()
        let ids = marked
        pending = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            model.setTransition(into: ids, TransitionChange(color: MotionColorField.hex(color)))
            picked = nil
        }
    }

    private static func color(_ transition: ClipTransition) -> Color {
        let rgb = transition.rgb
        return Color(.sRGB, red: Double(rgb.0), green: Double(rgb.1), blue: Double(rgb.2))
    }
}

/// The transitions on V1: how long each lasts, and a mark at the join. A click selects the clip it leads into, whose
/// inspector begins with the transition. It is low, so more than half of the clips' trim handles stays free above it.
struct TransitionMarks: View {
    let model: ProjectModel
    let viewport: TimelineViewport

    private struct Mark: Identifiable { let join: ClipJoin, x: CGFloat, badge: Bool; var id: String { join.id } }

    private var marks: [Mark] {
        var last = -CGFloat.infinity
        return model.content.timeline.joins.filter { $0.transition != nil }.map { join in
            let x = viewport.x(at: join.time), badge = x - last >= 18
            if badge { last = x }
            return Mark(join: join, x: x, badge: badge)
        }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(marks) { mark in
                let width = max(2, mark.join.seconds * viewport.pixelsPerSecond)
                if mark.join.isDrawn {
                    Rectangle().fill(Color.primary.opacity(0.28)).frame(width: width, height: 3).offset(x: mark.x - width / 2)
                        .allowsHitTesting(false)
                }
                if mark.badge { badge(mark.join).offset(x: mark.x - 8, y: -1) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func badge(_ join: ClipJoin) -> some View {
        let target = PrecisionTarget.picture(join.id), selected = model.timeline.selection.contains(target)
        let name = join.transition?.kind.title ?? ""
        return Button {
            model.timeline.click(target)
            model.timeline.seekFrame(model.timeline.frames.frame(at: join.time))
        } label: {
            Image(systemName: "square.righthalf.filled").font(.system(size: 8, weight: .medium))
                .foregroundStyle(selected ? Surface.accent : Color.primary)
                .frame(width: 16, height: 12)
                .background(Surface.raised, in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(selected ? Surface.accent : Color.primary.opacity(0.35), lineWidth: 1))
                .opacity(join.isDrawn ? 1 : 0.5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(join.isDrawn ? name : "\(name), not shown")
        .contextMenu {
            ForEach(TransitionKind.known, id: \.self) { kind in
                Button(kind.title) { model.setTransition(into: [join.id], TransitionChange(kind: kind)) }.disabled(kind == join.transition?.kind || !join.isJoin)
            }
            Divider()
            Button("Remove Transition", role: .destructive) { model.removeTransition(into: [join.id]) }
        }
        .accessibilityLabel("Transition \(name)")
        .accessibilityIdentifier("transition-\(join.id)")
    }
}
