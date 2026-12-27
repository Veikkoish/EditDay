import EditDayCore
import Foundation

extension ProjectSession {
    /// Adds or changes the transitions into clips; nil = at every join of V1. One undo step.
    @discardableResult
    public func setTransitions(into ids: [String]?, _ change: TransitionChange, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        if let kind = change.kind, !kind.isKnown {
            throw .user("No transition \"\(kind)\". Use: " + TransitionKind.known.map(\.rawValue).joined(separator: ", "))
        }
        if let seconds = change.seconds, !ClipTransition.range.contains(seconds) { throw .user("A transition lasts 0.1–2 s.") }
        if let color = change.color, !ClipTransition.isColor(color) { throw .user("Give the color as #RRGGBB.") }
        return try await edit(command: "transition", expected: expected) { project, _ throws(PipelineError) in
            let joins = project.clipJoins
            for id in ids ?? [] {
                guard let join = joins.first(where: { $0.id == id }) else { throw .user("No clip \(id) on V1.") }
                if join.plain == .first { throw .user("Nothing comes before clip \(id), so there is no join for a transition.") }
                if join.plain == .gap { throw .user("There is a gap before clip \(id). A transition needs two clips that touch.") }
            }
            guard joins.contains(where: \.isJoin) else { throw .user("There are no two clips on V1 that touch.") }
            let changed = project.changeTransitions(into: ids.map(Set.init)) { change.applied(to: $0) }
            guard changed > 0 else { throw .user("The transitions are like that already.") }
            return "Transition on \(counted(changed, "join"))"
        }
    }

    /// Back to plain cuts; nil = everywhere.
    @discardableResult
    public func removeTransitions(into ids: [String]?, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "transition-remove", expected: expected) { project, _ throws(PipelineError) in
            let changed = project.changeTransitions(into: ids.map(Set.init)) { _ in nil }
            guard changed > 0 else { throw .user(ids == nil ? "There are no transitions." : "There is no transition there.") }
            return "Removed \(counted(changed, "transition"))"
        }
    }
}
