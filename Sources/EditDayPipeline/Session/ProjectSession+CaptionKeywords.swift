import EditDayCore
import Foundation

/// Marking words of captions, one history version per change (command `caption-keywords`). A change that changes nothing saves nothing.
extension ProjectSession {
    /// Marks or unmarks words of the caption `id` (`RenderTimeline.Caption.id`); `places` index `SessionContent.captionWords`, nil = all.
    @discardableResult
    public func setKeywords(_ on: Bool, caption id: String, places: Set<Int>? = nil, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        guard EditBase(snapshot) == expected else { throw Self.staleEdit }
        guard let caption = content.timeline.captions.first(where: { $0.id == id }) else { throw Self.captionsChanged }
        let shown = CaptionWords.timed(caption), wanted = places ?? Set(shown.indices)
        guard wanted.allSatisfy(shown.indices.contains) else { throw Self.captionsChanged }
        guard wanted.contains(where: { shown[$0].isKeyword != on }) else { return snapshot }
        let what = wanted.sorted().map { shown[$0].text }.joined(separator: " ").prefix(60)
        return try await edit(command: "caption-keywords", expected: expected) { project, content throws(PipelineError) in
            guard CaptionKeywords.set(on, places: wanted, of: caption, words: content.inputs.words, in: &project) else {
                throw .user("\"\(what)\" cannot be marked: no transcript word goes with it.")
            }
            return on ? "keyword \"\(what)\"" : "not a keyword: \"\(what)\""
        }
    }

    /// Marks or unmarks transcript words by index.
    @discardableResult
    public func setKeywords(_ on: Bool, words ids: [Int], wordsDigest: String?, expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let ids = Set(ids).sorted()
        guard let first = ids.first, let last = ids.last else { return snapshot }
        var changed = snapshot.project
        guard let transcript = content.inputs.words else { throw .user("no transcript; run eday transcribe") }
        _ = try Self.words(content, first...last)
        CaptionKeywords.set(on, words: ids, in: transcript, project: &changed)
        if changed == snapshot.project, EditBase(snapshot) == expected { return snapshot }
        return try await edit(command: "caption-keywords", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest, let transcript = content.inputs.words else { throw Self.transcriptChanged }
            CaptionKeywords.set(on, words: ids, in: transcript, project: &project)
            let what = ids.map { transcript.words[$0].text }.joined(separator: " ").prefix(60)
            return on ? "keyword \"\(what)\"" : "not a keyword: \"\(what)\""
        }
    }

    @discardableResult
    public func clearKeywords(expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "caption-keywords", expected: expected) { project, _ throws(PipelineError) in
            CaptionKeywords.clear(&project)
            return "no keywords"
        }
    }
}

extension SessionContent {
    /// The words of `timeline.captions[index]` as shown, to mark them one by one.
    public func captionWords(_ index: Int) -> [CaptionWord] {
        timeline.captions.indices.contains(index) ? CaptionWords.timed(timeline.captions[index]) : []
    }
}
