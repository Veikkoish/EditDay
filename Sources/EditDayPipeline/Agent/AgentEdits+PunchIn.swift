import EditDayCore
import Foundation

/// The punch-ins on V1 and the jump cuts without one. `eday punch list`.
public struct PunchInReport: Codable, Sendable, Equatable {
    public struct Clip: Codable, Sendable, Equatable {
        /// `V1:c3`.
        public var clip: String
        /// Timeline seconds.
        public var time: Double
        /// Nil for a jump cut between two clips that are equally close.
        public var scale: Double?
    }

    public var closer: [Clip]
    public var bareJumpCuts: [Clip]

    init(_ content: SessionContent) {
        closer = content.timeline.segments.compactMap { s in s.punchIn.map { Clip(clip: "V1:" + (s.cutID ?? ""), time: s.outputStart, scale: $0.scale) } }
        bareJumpCuts = content.timeline.jumpCuts.filter(\.isBare).map { Clip(clip: "V1:" + $0.id, time: $0.time) }
    }

    public var humanLines: [String] {
        func list(_ clips: [Clip]) -> String {
            clips.prefix(16).map { "\($0.clip) at \(Format.number($0.time)) s" + ($0.scale.map { " \(Format.number($0))×" } ?? "") }.joined(separator: ", ")
                + (clips.count > 16 ? " and \(clips.count - 16) more" : "")
        }
        return [closer.isEmpty ? "no punch-ins" : "closer: " + list(closer),
                bareJumpCuts.isEmpty ? "no jump cuts between clips that are equally close" : "jump cuts between clips that are equally close: " + list(bareJumpCuts)]
    }
}

extension AgentEdits {
    public func punchIns() async throws(PipelineError) -> PunchInReport { PunchInReport(try await open().content) }

    /// `clips`: `V1:c3`…; empty = every clip on V1.
    public func punchIn(_ clips: [String], _ change: PunchInChange, progress: (@Sendable (Double) -> Void)? = nil) async throws(PipelineError) -> AgentEditResult {
        let ids = try Self.cuts(clips), opened = try await open()
        let made = try await opened.session.punchIn(ids, change, progress: progress)
        let order = await opened.session.content.timeline.segments.compactMap(\.cutID).filter { made.closer[$0] != nil }
        var lines = [change == .off ? "as recorded again: " + (ids.map(Self.named) ?? "all clips")
            : order.count < 7 ? "closer: " + order.map { "V1:\($0) \(Format.number(made.closer[$0] ?? 1))×" }.joined(separator: ", ")
            : "\(counted(order.count, "clip")) closer"]
        lines += made.remarks(Self.named)
        lines[lines.count - 1] += " (v\(made.snapshot.version))"
        return AgentEditResult(version: made.snapshot.version, id: order.count == 1 ? "V1:" + order[0] : nil, lines: lines)
    }
}
