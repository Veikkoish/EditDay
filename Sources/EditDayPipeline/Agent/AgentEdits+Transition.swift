import EditDayCore
import Foundation

/// The joins on V1 and what is drawn there. `eday transition list`.
public struct TransitionReport: Codable, Sendable, Equatable {
    public struct Join: Codable, Sendable, Equatable {
        /// The clip it leads into, as `V1:c3`.
        public var clip: String
        /// Timeline seconds.
        public var time: Double
        /// Nil for a plain cut.
        public var transition: ClipTransition?
        /// Length as drawn; 0 for a plain cut.
        public var seconds: Double
        /// Why a transition is not drawn, or why there can be none.
        public var note: String?
    }

    public var joins: [Join]

    init(_ content: SessionContent) {
        joins = content.timeline.joins.filter { $0.isJoin || $0.transition != nil }.map {
            Join(clip: "V1:" + $0.id, time: $0.time, transition: $0.transition, seconds: $0.seconds, note: $0.note)
        }
    }

    public var humanLines: [String] {
        guard !joins.isEmpty else { return ["no joins: V1 has no two clips that touch"] }
        let drawn = joins.filter { $0.transition != nil }, plain = joins.filter { $0.transition == nil }
        var lines = drawn.prefix(24).map { join in
            "into \(join.clip) at \(Format.number(join.time)) s: \(join.transition?.summary ?? "")\(join.note.map { " (\($0))" } ?? "")"
        }
        if drawn.count > 24 { lines.append("and \(drawn.count - 24) more") }
        let first = plain.prefix(12).map { "\($0.clip) at \(Format.number($0.time)) s" }.joined(separator: ", ")
        lines.append(plain.isEmpty ? "no plain cuts" : "plain cuts: \(first)\(plain.count > 12 ? " and \(plain.count - 12) more" : "")")
        return lines
    }
}

extension ClipJoin {
    /// In words, when what is drawn is not what is set.
    public var note: String? {
        guard let transition else { return nil }
        switch plain {
        case .first: return "not drawn: nothing comes before the clip"
        case .gap: return "not drawn: there is a gap before the clip"
        case .unknownKind: return "drawn as a plain cut: made by a newer EditDay"
        case .tooShort: return "drawn as a plain cut: the clips are too short"
        case .hidden: return "not drawn: both clips are hidden"
        case nil: return seconds < transition.seconds - 0.005 ? "\(Format.number(seconds)) s fits" : nil
        }
    }
}

extension ClipTransition {
    /// `dissolve 0.5 s`, `slide 0.5 s up`.
    public var summary: String {
        "\(kind) \(Format.number(seconds)) s" + (kind.hasColor ? " \(color ?? Self.defaultColor)" : kind.hasDirection ? " \(way.rawValue)" : "")
    }
}

extension AgentEdits {
    public func transitions() async throws(PipelineError) -> TransitionReport { TransitionReport(try await open().content) }

    /// `clips`: ids of the clips the transitions lead into (`V1:c3`); empty = every join.
    public func setTransitions(_ clips: [String], _ change: TransitionChange) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts(clips)
        return try await perform { o throws(PipelineError) in
            let old = o.content.timeline.joins.filter { ids?.contains($0.id) ?? $0.isJoin }
            for join in old {
                let kind = change.applied(to: join.transition).kind
                if change.direction != nil, !kind.hasDirection { throw .user("Only slide and whip have a direction.") }
                if change.color != nil, !kind.hasColor { throw .user("Only dip has a color.") }
            }
            let saved = try await o.session.setTransitions(into: ids, change, expected: o.base)
            let joins = await o.session.content.timeline.joins.filter { ids?.contains($0.id) ?? $0.isJoin }
            let lines = joins.map { "\($0.transition?.summary ?? "plain cut") into V1:\($0.id) at \(Format.number($0.time)) s" + ($0.note.map { " (\($0))" } ?? "") }
            let notes = joins.compactMap(\.note).count
            let line = lines.count < 4 ? lines.joined(separator: "; ")
                : "transitions on \(counted(lines.count, "join"))" + (notes > 0 ? "; \(notes) shorter than asked or not drawn, see eday transition list" : "")
            return (saved, joins.count == 1 ? "V1:" + joins[0].id : nil, line)
        }
    }

    public func removeTransitions(_ clips: [String]) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts(clips)
        return try await perform { o throws(PipelineError) in
            (try await o.session.removeTransitions(into: ids, expected: o.base), nil,
             ids == nil ? "removed all transitions" : "plain cut into \(clips.joined(separator: ", "))")
        }
    }

    private static func cuts(_ clips: [String]) throws(PipelineError) -> [String]? {
        if clips.isEmpty { return nil }
        var ids: [String] = []
        for clip in clips {
            guard clip.hasPrefix("V1:") else { throw .user("Name clips on V1 as V1:c3 (see eday transition list), not \"\(clip)\"") }
            ids.append(String(clip.dropFirst(3)))
        }
        return ids
    }
}
