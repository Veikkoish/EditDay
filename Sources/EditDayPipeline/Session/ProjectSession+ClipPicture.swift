import EditDayCore
import Foundation

extension ProjectSession {
    /// Places, fades, turns and mirrors V1 clips. Only what `change` names changes, on every clip alike. One undo step.
    @discardableResult
    public func setClipPicture(ids: [String], _ change: ClipPictureChange, expected: EditBase?) async throws(PipelineError) -> ProjectSnapshot {
        if let bad = [change.rotation, change.turn, change.tilt].compactMap({ $0 }).first(where: { !$0.isFinite || abs($0) > 360 }) {
            throw .user("rotation is -360…360 degrees, not \(bad)")
        }
        return try await edit(command: "clip-picture", expected: expected) { project, _ throws(PipelineError) in
            var cuts = TimelineBuilder.effectiveCuts(project), changed = 0
            for id in ids {
                guard let i = cuts.firstIndex(where: { $0.id == id }) else { throw .user("No clip \(id) on V1.") }
                let next = change.applied(to: cuts[i])
                guard next != cuts[i] else { continue }
                guard next.transform?.isValid ?? true else { throw .user(PictureLimits.transform) }
                guard next.fades?.isValid ?? true else { throw .user(PictureLimits.fades) }
                cuts[i] = next
                changed += 1
            }
            guard changed > 0 else { throw .user(ids.count == 1 ? "The clip is like that already." : "The clips are like that already.") }
            project.cuts = cuts
            return "Picture of \(counted(changed, "clip")): \(change.summary)"
        }
    }
}

/// What a place and fades can be, for overlays and V1 clips alike.
enum PictureLimits {
    static let transform = "x/y must be -2…2, scale 0.1…4, opacity 0…1"
    static let fades = "fades must be 0…10 seconds"
}

extension ClipPictureChange {
    /// `scale=0.5, fadeIn=1`
    var summary: String {
        let numbers = [("x", x), ("y", y), ("scale", scale), ("opacity", opacity), ("fadeIn", fadeIn), ("fadeOut", fadeOut),
                       ("rotation", rotation), ("turn", turn), ("tilt", tilt)].compactMap { key, value in value.map { "\(key)=\(TimelineItem.number($0))" } }
        let flags = [("flipX", flipX), ("flipY", flipY), ("hidden", hidden)].compactMap { key, value in value.map { "\(key)=\($0 ? "on" : "off")" } }
        return (numbers + flags).joined(separator: ", ")
    }
}
