import EditDayCore
import EditDayMedia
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

    /// Sets (or with an identity value clears) the picture adjustments of main-track clips.
    @discardableResult
    public func setCutAdjust(ids: [String], adjust: ColorAdjust, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let value = adjust.clamped
        return try await edit(command: "cut-adjust", expected: expected) { project, _ throws(PipelineError) in
            var changed = 0
            for i in project.cuts.indices where ids.contains(project.cuts[i].id) {
                project.cuts[i].adjust = value.isIdentity ? nil : value
                changed += 1
            }
            guard changed > 0 else { throw .user("No matching clip.") }
            return "Picture adjustments on \(changed) clip(s)"
        }
    }

    /// Ballpark auto adjustment for a clip, from three frames across its kept range. Nil if no frame decodes.
    public func autoAdjustment(cutID: String) async -> ColorAdjust? {
        let inputs = content.inputs
        guard let cut = inputs.project.cuts.first(where: { $0.id == cutID }), cut.out > cut.in,
              let url = inputs.sources[cut.source] else { return nil }
        let span = cut.out - cut.in
        let times = [0.2, 0.5, 0.8].map { cut.in + span * $0 }
        guard let s = await FrameStats.sample(url: url, times: times) else { return nil }
        return ColorAdjust.auto(meanRed: s.red, meanGreen: s.green, meanBlue: s.blue, lumaSpread: s.lumaSpread)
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
