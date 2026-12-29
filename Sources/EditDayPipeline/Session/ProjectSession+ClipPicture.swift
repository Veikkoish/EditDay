import EditDayCore
import Foundation

extension ProjectSession {
    /// Places, fades, turns, mirrors and fits V1 clips. Only what `change` names changes, on every clip alike. One undo step.
    @discardableResult
    public func setClipPicture(ids: [String], _ change: ClipPictureChange, expected: EditBase?) async throws(PipelineError) -> ProjectSnapshot {
        if let bad = [change.rotation, change.turn, change.tilt].compactMap({ $0 }).first(where: { !$0.isFinite || abs($0) > 360 }) {
            throw .user("rotation is -360…360 degrees, not \(bad)")
        }
        guard change.blur.map({ $0 == 0 || ClipBackdrop.range.contains($0) }) ?? true else { throw .user(PictureLimits.blur) }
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

    /// Shows recordings whole, or filling the frame again, with or without a blurred copy around them; nil = every clip on V1.
    /// Clips with the shape of the video show all of themselves already and are left alone. One undo step.
    @discardableResult
    public func fitPictures(_ ids: [String]?, _ fits: Bool, blur: Double? = nil, expected: EditBase?) async throws(PipelineError) -> FittedPictures {
        let inputs = content.inputs, cuts = TimelineBuilder.effectiveCuts(inputs.project)
        for id in ids ?? [] where !cuts.contains(where: { $0.id == id }) { throw .user("No clip \(id) on V1.") }
        let asked = cuts.filter { ids?.contains($0.id) ?? true }
        let same = fits ? asked.filter { $0.crop?.fits != true && FaceFraming.fills($0.source, $0.orientation, inputs, measured: true) == true }.map(\.id) : []
        let change = ClipPictureChange(fits: fits, blur: blur)
        let wanted = asked.filter { !same.contains($0.id) && change.applied(to: $0) != $0 }.map(\.id)
        guard !wanted.isEmpty else {
            throw .user(same.count == asked.count && !same.isEmpty ? "The picture has the shape of the video already, so all of it shows." : "The clips are like that already.")
        }
        return FittedPictures(snapshot: try await setClipPicture(ids: wanted, change, expected: expected), changed: wanted, same: same)
    }
}

/// What became of the clips that were asked for.
public struct FittedPictures: Sendable, Equatable {
    public var snapshot: ProjectSnapshot
    public var changed: [String]
    /// They have the shape of the video.
    public var same: [String]
}

/// What a place and fades can be, for overlays and V1 clips alike.
enum PictureLimits {
    static let transform = "x/y must be -2…2, scale 0.1…4, opacity 0…1, rotation -360…360"
    static let fades = "fades must be 0…10 seconds"
    static let split = "share must be 0.2…0.8, gap 0…0.05"
    static let blur = "blur must be off or 0.1…1"
}

extension ClipPictureChange {
    /// `scale=0.5, fadeIn=1`
    var summary: String {
        let numbers = [("x", x), ("y", y), ("scale", scale), ("opacity", opacity), ("fadeIn", fadeIn), ("fadeOut", fadeOut),
                       ("rotation", rotation), ("turn", turn), ("tilt", tilt), ("blur", blur == 0 ? nil : blur)]
            .compactMap { key, value in value.map { "\(key)=\(TimelineItem.number($0))" } }
        let flags = [("flipX", flipX), ("flipY", flipY), ("hidden", hidden), ("fit", fits), ("blur", blur == 0 ? false : nil)].compactMap { key, value in value.map { "\(key)=\($0 ? "on" : "off")" } }
        return (numbers + flags).joined(separator: ", ")
    }
}
