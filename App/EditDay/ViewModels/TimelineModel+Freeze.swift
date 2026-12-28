import EditDayCore
import EditDayPipeline
import Foundation

/// Pictures that stand still.
extension TimelineModel {
    func isFrozen(_ cutID: String) -> Bool {
        project?.content.map.entries.first { $0.cutID == cutID }?.isFrozen == true
    }

    /// Whether there is a playing picture at the playhead.
    var canFreeze: Bool {
        guard let project, drag == nil else { return false }
        let time = frames.seconds(frames.frame(at: project.playback.time))
        return project.content.map.entries.contains { $0.outputStart <= time + 1e-9 && time < $0.outputEnd - 1e-9 && !$0.isFrozen }
    }

    /// Holds the picture at the playhead, or the last one of a clip, and selects the still.
    func freezeFrame(_ place: FreezeFrame.Place? = nil) {
        guard let project, drag == nil else { return }
        guard !trackState.locked.contains(Self.pictureLane) else {
            project.statusLine = "Unlock the track before editing its clips."
            return
        }
        let place = place ?? .at(project.playback.time), base = project.base
        project.playback.pause()
        project.statusLine = nil
        let before = Set(project.content.map.entries.map(\.cutID))
        Task {
            let ok = await project.commit { session throws(PipelineError) in try await session.freezeFrame(place, expected: base).snapshot }
            guard ok, let still = project.content.map.entries.first(where: { $0.isFrozen && !before.contains($0.cutID) }) else { return }
            select(.picture(still.cutID))
        }
    }

    func setFreezeLength(_ seconds: Double, ids: [String], base: EditBase) {
        guard let project else { return }
        Task { _ = await project.commit { session throws(PipelineError) in try await session.setFreezeLength(ids: ids, seconds: seconds, expected: base) } }
    }
}

/// Speed that changes inside a clip.
extension TimelineModel {
    func setRamp(_ change: SpeedRampChange, ids: [String], base: EditBase? = nil) {
        guard let project else { return }
        let base = base ?? project.base
        project.statusLine = nil
        Task { _ = await project.commit { session throws(PipelineError) in try await session.setSpeedRamp(ids: ids, change, expected: base) } }
    }

    func hasRamp(_ cutID: String) -> Bool { project?.content.map.entries.first { $0.cutID == cutID }?.pace.ramp != nil }
}
