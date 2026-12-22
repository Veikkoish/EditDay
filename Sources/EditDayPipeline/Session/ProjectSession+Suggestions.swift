import EditDayCore
import Foundation

extension ProjectSession {
    /// Accepts only a current removal preview. Creative suggestions require a manual creative decision.
    @discardableResult
    public func acceptSuggestion(id: String, expected: EditBase, wordsDigest: String) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "suggest-accept", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            guard let suggestion = EditorSuggestions.candidates(content: content).first(where: { $0.id == id }) else {
                throw .user("Suggestion is no longer available. Preview suggestions again.")
            }
            let cuts = TimelineBuilder.effectiveCuts(project)
            let updated: [Cut]
            if suggestion.kind == .filler || suggestion.kind == .pause {
                updated = CutEditor.removeOutputRange(suggestion.start...suggestion.end, cuts: cuts)
            } else { throw .user("This is a creative suggestion. Review it and edit the timeline manually.") }
            guard !updated.isEmpty, updated != cuts else { throw .user("This suggestion would remove the entire timeline or make no change.") }
            let before = project
            project.cuts = updated
            PrecisionPicture.rippleTranscript(&project, from: before)
            return "Accepted \(suggestion.kind.rawValue): \(suggestion.detail)"
        }
    }
}
