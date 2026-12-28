import EditDayCore
import Foundation

/// `eday freeze`: pictures that stand still on V1.
extension AgentEdits {
    public func freeze(_ place: FreezeFrame.Place, seconds: Double) async throws(PipelineError) -> AgentEditResult {
        try await perform { o throws(PipelineError) in
            let (saved, id) = try await o.session.freezeFrame(place, seconds: seconds, expected: o.base)
            let entry = await o.session.content.map.entries.first { $0.cutID == id }
            let when = entry.map { " at \(Format.number($0.outputStart, 2))–\(Format.number($0.outputEnd, 2)) s" } ?? ""
            return (saved, "V1:" + id, "froze the picture as V1:\(id)\(when); later clips moved along")
        }
    }

    public func setFreeze(_ clip: String, seconds: Double) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts([clip]) ?? []
        return try await perform { o throws(PipelineError) in
            (try await o.session.setFreezeLength(ids: ids, seconds: seconds, expected: o.base), clip, "\(clip) stands still for \(Format.number(seconds, 2)) s")
        }
    }

    /// Takes the still away again and closes the gap. The clip it divided stays in two parts, which look the same as one.
    public func removeFreeze(_ clip: String) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts([clip]) ?? []
        return try await perform { o throws(PipelineError) in
            guard let id = ids.first, o.project.cuts.contains(where: { $0.id == id && $0.freeze != nil }) else { throw .user("\(clip) is not a freeze frame") }
            return (try await o.session.applyPrecision(.delete(.picture(id)), base: o.base, ripple: .everything), nil, "removed freeze frame \(clip)")
        }
    }
}
