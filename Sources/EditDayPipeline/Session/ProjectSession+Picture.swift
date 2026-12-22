import EditDayCore
import Foundation

extension ProjectSession {
    /// Sets the playback speed of main-track clips (0.5–20×). 1 clears the field.
    @discardableResult
    public func setCutSpeed(ids: [String], speed: Double, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard speed.isFinite, PlaybackSpeed.range.contains(speed) else {
            throw .user("Speed must be between 0.5× and 20×.")
        }
        let value = PlaybackSpeed.snapped(speed)
        return try await edit(command: "cut-speed", expected: expected) { project, _ throws(PipelineError) in
            var changed = 0
            for i in project.cuts.indices where ids.contains(project.cuts[i].id) {
                project.cuts[i].speed = value == 1 ? nil : value
                changed += 1
            }
            guard changed > 0 else { throw .user("No matching clip.") }
            return "Speed \(PlaybackSpeed.label(value)) on \(changed) clip(s)"
        }
    }
}

extension ProjectSession {
    /// Replace the zoom keys for one picture clip. An empty list restores the unzoomed picture.
    @discardableResult
    public func setZoomKeyframes(cutID: String, keys: [ZoomKeyframe], expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard keys.allSatisfy(\.isValid) else { throw .user("Invalid zoom keyframe.") }
        let ordered = ZoomKeyframe.ordered(keys)
        return try await edit(command: "zoom-keyframes", expected: expected) { project, _ throws(PipelineError) in
            var cuts = TimelineBuilder.effectiveCuts(project)
            guard let i = cuts.firstIndex(where: { $0.id == cutID }) else { throw .user("Clip no longer available.") }
            cuts[i].zoomKeyframes = ordered.isEmpty ? nil : ordered
            project.cuts = cuts
            return "Updated zoom keyframes"
        }
    }
}
