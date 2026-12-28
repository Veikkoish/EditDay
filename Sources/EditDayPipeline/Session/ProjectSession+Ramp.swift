import EditDayCore
import Foundation

/// What to do with the speed inside clips.
public enum SpeedRampChange: Sendable, Equatable {
    case preset(SpeedRampPreset)
    /// Points in source seconds, for one clip.
    case points(SpeedRamp)
    case off
}

extension ProjectSession {
    /// Lets the speed of V1 clips change inside them. What comes later moves along. One undo step.
    @discardableResult
    public func setSpeedRamp(ids: [String], _ change: SpeedRampChange, expected: EditBase?) async throws(PipelineError) -> ProjectSnapshot {
        if case .points(let ramp) = change {
            guard ids.count == 1 else { throw .user("Set the points of one clip at a time.") }
            guard ramp.isValid else {
                throw .user("A speed ramp has 1–\(SpeedRamp.maxPoints) points at different times, each \(SpeedRamp.speeds.lowerBound)–\(Int(SpeedRamp.speeds.upperBound)) times the clip's speed.")
            }
        }
        return try await edit(command: "speed-ramp", expected: expected) { project, _ throws(PipelineError) in
            let clips = TimelineBuilder.effectiveCuts(project).filter { ids.contains($0.id) }
            guard !clips.isEmpty else { throw .user("No matching clip.") }
            guard clips.contains(where: { $0.freeze == nil }) else { throw .user("A freeze frame has no speed. Set how long it lasts.") }
            var fits = clips.filter { $0.freeze == nil }
            if case .preset(let preset) = change {
                fits = fits.filter { preset.ramp(from: $0.in, to: $0.out) != nil }
                guard !fits.isEmpty else { throw .user("The clip is too short to change speed in.") }
            }
            let before = project
            let changed = ClipSpeedEditing.setRamp(ids: Set(fits.map(\.id)), project: &project) { cut in
                switch change {
                case .preset(let preset): preset.ramp(from: cut.in, to: cut.out)
                case .points(let ramp): ramp
                case .off: nil
                }
            }
            guard project != before else { throw .user(change == .off ? "There is no speed ramp." : "The speed is like that already.") }
            return change == .off ? "Removed the speed ramp of \(counted(changed, "clip"))" : "Speed ramp on \(counted(changed, "clip"))"
        }
    }
}
