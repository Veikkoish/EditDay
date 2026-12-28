import EditDayCore
import Foundation

/// `eday ramp`: speed that changes inside V1 clips.
extension AgentEdits {
    public func ramp(_ clips: [String], _ preset: SpeedRampPreset?) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts(clips) ?? []
        return try await perform { o throws(PipelineError) in
            let saved = try await o.session.setSpeedRamp(ids: ids, preset.map { .preset($0) } ?? .off, expected: o.base)
            return (saved, clips.first, Self.said(await o.session.content, ids) ?? "")
        }
    }

    /// `points`: timeline seconds as they are now, and how many times the clip's speed it plays there.
    public func ramp(_ clip: String, points: [(time: Double, speed: Double)]) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts([clip]) ?? []
        return try await perform { o throws(PipelineError) in
            guard let entry = o.content.map.entries.first(where: { $0.cutID == ids.first }) else { throw .user("No clip \(clip) on V1 (see eday timeline)") }
            for point in points where !(point.time >= entry.outputStart - 0.04 && point.time <= entry.outputEnd + 0.04) {
                throw .user("\(Format.number(point.time, 2)) s is outside the clip (\(Format.number(entry.outputStart, 2))–\(Format.number(entry.outputEnd, 2)))")
            }
            let ramp = SpeedRamp(points.map { .init(time: entry.cutTime(atOutput: $0.time), speed: $0.speed) })
            let saved = try await o.session.setSpeedRamp(ids: ids, .points(ramp), expected: o.base)
            return (saved, clip, Self.said(await o.session.content, ids) ?? "")
        }
    }

    private static func said(_ content: SessionContent, _ ids: [String]) -> String? {
        content.map.entries.filter { ids.contains($0.cutID) }.map { entry in
            let text = entry.pace.ramp.map { "speed \(Self.rampText($0, entry))" } ?? "plays at one speed"
            return "V1:\(entry.cutID) \(text), \(Format.number(entry.outputStart, 2))–\(Format.number(entry.outputEnd, 2)) s"
        }.joined(separator: "; ") + "; later clips moved along"
    }

    /// Where on the timeline each point is now.
    static func rampText(_ ramp: SpeedRamp, _ entry: TimelineMap.Entry) -> String {
        ramp.points.map {
            "\(TimelineItem.number(($0.speed * entry.pace.speed * 100).rounded() / 100))× at \(Format.number(entry.output(atSource: $0.time, unclamped: true), 2))"
        }.joined(separator: ", ")
    }
}
