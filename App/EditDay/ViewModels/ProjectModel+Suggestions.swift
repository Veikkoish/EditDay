import AppKit
import EditDayCore
import EditDayPipeline
import Foundation

/// The Review tab: what `eday suggest` finds, one click at a time.
extension ProjectModel {
    /// Shows the place on the timeline and in the preview.
    func visit(_ suggestion: EditorSuggestion) {
        playback.pause()
        playback.seek(to: suggestion.start)
        timeline.follow(suggestion.start)
    }

    /// Plays the place as it would be after accepting.
    func preview(_ suggestion: EditorSuggestion) {
        guard suggestion.canAccept else { return }
        timeline.follow(suggestion.start)
        playback.preview(without: suggestion.start...suggestion.end)
    }

    func accept(_ suggestion: EditorSuggestion) {
        guard suggestion.canAccept else { return }
        answer(suggestion) { session, base, digest throws(PipelineError) in
            try await session.acceptSuggestion(id: suggestion.id, expected: base, wordsDigest: digest)
        }
    }

    func dismiss(_ suggestion: EditorSuggestion) {
        answer(suggestion) { session, base, digest throws(PipelineError) in
            try await session.dismissSuggestion(id: suggestion.id, expected: base, wordsDigest: digest)
        }
    }

    func restoreSuggestions() {
        let base = base
        change { session throws(PipelineError) in try await session.restoreSuggestions(expected: base) }
    }

    var dismissedSuggestions: Int { content.inputs.project.dismissedSuggestions?.count ?? 0 }

    private func answer(
        _ suggestion: EditorSuggestion,
        _ edit: @escaping @Sendable (ProjectSession, EditBase, String) async throws(PipelineError) -> ProjectSnapshot
    ) {
        // The list is made from `content`, so the edit is checked against the state that belongs to it.
        guard let digest = content.wordsDigest else { return }
        let base = base
        change { session throws(PipelineError) in try await edit(session, base, digest) }
    }

    /// One at a time. When a row goes, the next one moves under the pointer: the second click of a double-click is not for it.
    private func change(_ edit: @escaping @Sendable (ProjectSession) async throws(PipelineError) -> ProjectSnapshot) {
        guard !answeringSuggestion, NSApp.currentEvent.map({ $0.type != .leftMouseUp || $0.clickCount < 2 }) ?? true else { return }
        answeringSuggestion = true
        Task {
            _ = await commit(edit)
            answeringSuggestion = false
        }
    }
}
