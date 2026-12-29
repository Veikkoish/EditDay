import EditDayCore
import Foundation

/// Zoom keys of V1 clips: the ones the app sets, about the middle of the picture.
extension AgentEdits {
    /// `keys`: `[{time, scale, interpolation}]` in timeline seconds; an empty list removes the zoom.
    func zoom(_ clip: String, keys list: [JSONValue]) async throws(PipelineError) -> AgentEditResult {
        let cutID = try Self.cuts([clip])?.first ?? ""
        return try await perform { o throws(PipelineError) in
            guard let entry = o.content.map.entries.first(where: { $0.cutID == cutID }) else { throw .user("No clip \(clip) on V1 (see eday timeline)") }
            var out: [ZoomKeyframe] = []
            for item in list {
                let f = try Self.fields(item, ["time", "scale", "interpolation"])
                let time = try Self.time(f["time"]), range = ZoomKeyframe.scaleRange
                guard time >= entry.outputStart - 0.04, time <= entry.outputEnd + 0.04 else {
                    throw .user("\(Format.number(time, 2)) s is outside the clip (\(Format.number(entry.outputStart, 2))–\(Format.number(entry.outputEnd, 2)))")
                }
                let scale = try Self.number(f, "scale") ?? 1
                guard range.contains(scale) else { throw .user("A V1 clip zooms from 1 to 4") }
                let inside = min(max(time, entry.outputStart), entry.outputEnd)
                out.append(ZoomKeyframe(sourceTime: entry.cutTime(atOutput: inside), scale: scale, interpolation: try Self.interpolation(f)))
            }
            let saved = try await o.session.setZoomKeyframes(cutID: cutID, keys: out, expected: o.base)
            return (saved, clip, out.isEmpty ? "cleared the zoom on \(clip)" : "\(counted(out.count, "zoom key")) on \(clip)")
        }
    }

    /// Where on the timeline each key is now, e.g. `1× at 0, 1.14× at 3.5`.
    static func zoomText(_ keys: [ZoomKeyframe], _ entry: TimelineMap.Entry) -> String {
        ZoomKeyframe.ordered(keys).map {
            "\(TimelineItem.number($0.scale))× at \(Format.number(entry.output(atSource: $0.sourceTime, unclamped: true), 2))"
                + ($0.interpolation == .smooth ? "" : " \($0.interpolation.rawValue)")
        }.joined(separator: ", ")
    }
}
