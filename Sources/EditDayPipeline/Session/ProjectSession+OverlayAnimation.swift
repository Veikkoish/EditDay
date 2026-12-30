import EditDayCore
import Foundation

extension ProjectSession {
    /// Changes how an overlay comes in or goes out; nil = no animation there. One undo step.
    @discardableResult
    public func setOverlayAnimation(id: String, _ end: OverlayEnd, _ change: OverlayAnimationChange?,
                                    expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try change?.check()
        return try await edit(command: "overlay-animation", expected: expected) { project, _ throws(PipelineError) in
            let index = try Self.cutawayIndex(id, in: project), old = project.cutaways[index][animation: end]
            let next = change.map { $0.applied(to: old) }
            // None is none, also for a text card from before, which has a soft fade of its own.
            let hardens = next == nil && old == nil && TextCard.hasSoftEnd(project.cutaways[index], end)
            try OverlayAnimationChange.check(next, end, on: project.cutaways[index])
            guard next != old || hardens else { throw .user("The animation is like that already.") }
            if next == nil { TextCard.setPlain(&project.cutaways[index], end) }
            project.cutaways[index][animation: end] = next
            return "Overlay \(id): \(end.rawValue) \(next?.summary(end) ?? "without animation")"
        }
    }
}

extension OverlayAnimationChange {
    static let kinds = OverlayAnimationKind.known.map(\.rawValue).joined(separator: ", ")

    func check() throws(PipelineError) {
        if let kind, !kind.isKnown { throw .user("No animation \"\(kind)\". Use: \(Self.kinds)") }
        if let seconds, !OverlayAnimationKind.type.range.contains(seconds) { throw .user("An animation lasts 0.1–2 s, and typing up to 8 s.") }
    }

    /// What `cutaway` would get at `end`: whether it can have that.
    static func check(_ next: OverlayAnimation?, _ end: OverlayEnd, on cutaway: Cutaway) throws(PipelineError) {
        guard let next, next.kind.isKnown else { return }
        guard TextCard.allows(next.kind, end, on: cutaway) else { throw .user("Only text can be typed, and only as it comes in.") }
        guard next.kind.range.contains(next.seconds) else {
            throw .user("\(next.kind.title) lasts 0.1–\(Format.number(next.kind.range.upperBound)) s.")
        }
    }

    /// `slide up 0.4`, in any order, each part optional but the kind when there is none yet. As `OverlayAnimation.summary` prints it.
    init(words: String, key: String, old: OverlayAnimation?) throws(PipelineError) {
        self.init()
        let usage = "\(key) is none or a kind (\(Self.kinds)), then a direction for slide and seconds, e.g. \"slide up 0.4\""
        for word in words.lowercased().split(whereSeparator: { " ,:".contains($0) }).map(String.init) where word != "s" {
            if let number = Double(word.hasSuffix("s") ? String(word.dropLast()) : word), seconds == nil { seconds = number }
            else if let way = TransitionDirection(rawValue: word), direction == nil { direction = way }
            else if case let known = OverlayAnimationKind(rawValue: word), known.isKnown, kind == nil { kind = known }
            else if word == "fade" { throw .user("a fade is \(key == "animateIn" ? "fadeIn" : "fadeOut")=0.3; it goes together with \(key)") }
            else { throw .user(usage) }
        }
        guard self != Self(), kind != nil || old != nil else { throw .user(usage) }
        try check()
        if direction != nil, (kind ?? old?.kind)?.hasDirection == false { throw .user("only slide has a direction") }
    }
}

extension OverlayAnimation {
    /// `slide up 0.4 s`, `pop 0.3 s`.
    public func summary(_ end: OverlayEnd) -> String {
        "\(kind)" + (kind.hasDirection ? " \(way(end).rawValue)" : "") + " \(Format.number(seconds)) s"
    }
}
