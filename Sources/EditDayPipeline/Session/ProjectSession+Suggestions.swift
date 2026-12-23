import EditDayCore
import Foundation

extension ProjectSession {
    /// Accepts only a current removal preview. Creative suggestions require a manual creative decision.
    @discardableResult
    public func acceptSuggestion(id: String, expected: EditBase, wordsDigest: String) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "suggest-accept", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            guard let suggestion = EditorSuggestions.list(content).first(where: { $0.id == id }) else {
                throw .user("Suggestion is no longer available. Preview suggestions again.")
            }
            let cuts = TimelineBuilder.effectiveCuts(project)
            let updated: [Cut]
            if suggestion.canAccept {
                updated = CutEditor.removeOutputRange(suggestion.start...suggestion.end, cuts: cuts)
            } else { throw .user("This is a creative suggestion. Review it and edit the timeline manually.") }
            guard !updated.isEmpty, updated != cuts else { throw .user("This suggestion would remove the entire timeline or make no change.") }
            let before = project
            project.cuts = updated
            PrecisionPicture.rippleTranscript(&project, from: before)
            return "Accepted \(suggestion.kind.rawValue): \(suggestion.detail)"
        }
    }

    /// Hides a suggestion for good. An edit like any other, so Undo shows it again.
    @discardableResult
    public func dismissSuggestion(id: String, expected: EditBase, wordsDigest: String) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "suggest-dismiss", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            guard let suggestion = EditorSuggestions.list(content).first(where: { $0.id == id }) else {
                throw .user("Suggestion is no longer available. Preview suggestions again.")
            }
            project.dismissedSuggestions = (project.dismissedSuggestions ?? []) + [suggestion.key]
            return "Dismissed \(suggestion.kind.rawValue): \(suggestion.detail)"
        }
    }

    /// Shows every dismissed suggestion again.
    @discardableResult
    public func restoreSuggestions(expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "suggest-restore", expected: expected) { project, _ throws(PipelineError) in
            guard project.dismissedSuggestions?.isEmpty == false else { throw .user("No suggestions were dismissed.") }
            project.dismissedSuggestions = nil
            return "Dismissed suggestions shown again"
        }
    }
}

extension SessionContent {
    /// Whether `other` is the same video, with other suggestions dismissed.
    public func differsOnlyInSuggestions(from other: SessionContent) -> Bool {
        var same = self
        same.inputs.project.dismissedSuggestions = other.inputs.project.dismissedSuggestions
        same.inputs.project.version = other.inputs.project.version
        return self != other && same == other
    }
}
