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
            let changed = ClipSpeedEditing.setSpeed(value, ids: Set(ids), project: &project)
            guard changed > 0 else {
                throw .user(project.cuts.contains { ids.contains($0.id) && $0.freeze != nil } ? "A freeze frame has no speed. Set how long it lasts." : "No matching clip.")
            }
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
