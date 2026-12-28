import EditDayCore
import Foundation

extension ProjectSession {
    /// Puts a picture that stands still on V1; everything later moves along. Returns the id of the new clip. One undo step.
    @discardableResult
    public func freezeFrame(_ place: FreezeFrame.Place, seconds: Double = FreezeFrame.defaultSeconds,
                            expected: EditBase?) async throws(PipelineError) -> (snapshot: ProjectSnapshot, id: String) {
        let ids = Set(TimelineBuilder.effectiveCuts(snapshot.project).map(\.id))
        let saved = try await edit(command: "freeze", expected: expected) { project, _ throws(PipelineError) in
            do { try FreezeFrame.insert(place, seconds: seconds, into: &project) } catch { throw .user(error.localizedDescription) }
            return "Freeze frame, \(Format.number(seconds, 1)) s"
        }
        return (saved, saved.project.cuts.first { $0.freeze != nil && !ids.contains($0.id) }?.id ?? "")
    }

    /// Sets how long freeze frames last. One undo step.
    @discardableResult
    public func setFreezeLength(ids: [String], seconds: Double, expected: EditBase?) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "freeze-length", expected: expected) { project, _ throws(PipelineError) in
            let stills = project.cuts.filter { ids.contains($0.id) && $0.freeze != nil }
            guard !stills.isEmpty else { throw .user("That clip is not a freeze frame.") }
            let changed: Int
            do { changed = try FreezeFrame.setLength(seconds, ids: Set(ids), project: &project) } catch { throw .user(error.localizedDescription) }
            guard changed > 0 else { throw .user("It lasts that long already.") }
            return "Freeze frame lasts \(Format.number(seconds, 1)) s"
        }
    }
}
