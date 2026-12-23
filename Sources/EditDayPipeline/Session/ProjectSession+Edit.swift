import EditDayCore
import Foundation

/// The project state a gesture started on (`ProjectSnapshot.version` + `digest`). Edits made with it are strict:
/// if the project changed in any way since, they throw `ProjectSession.staleEdit` and write nothing.
public struct EditBase: Sendable, Equatable {
    public var version: Int
    public var digest: String

    public init(version: Int, digest: String) { self.version = version; self.digest = digest }
    public init(_ snapshot: ProjectSnapshot) { self.init(version: snapshot.version, digest: snapshot.digest) }
}

extension ProjectSession {
    public static let staleEdit = PipelineError.user(
        "the project changed while editing (another edit or eday); nothing was changed")
    static let transcriptChanged = PipelineError.user("the transcript changed; nothing was changed, try again")
    static let captionsChanged = PipelineError.user("the captions changed; nothing was changed, try again")

    // MARK: - Manual edits

    /// Removes words `range` (indices into `content.transcript`) from the cut list. Command `cut`.
    @discardableResult
    public func removeWords(_ range: ClosedRange<Int>, wordsDigest: String?, expected: EditBase? = nil) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "cut", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let words = try Self.words(content, range), before = project
            project.cuts = CutEditor.removeWords(range, words: words, cuts: TimelineBuilder.effectiveCuts(project),
                                                 sourceId: content.sourceId)
            PrecisionPicture.rippleTranscript(&project, from: before)
            return "cut words \(range.lowerBound)–\(range.upperBound): \"\(Self.excerpt(words, range))\""
        }
    }

    /// Restores words `range` into the cut list. Command `restore`.
    @discardableResult
    public func restoreWords(_ range: ClosedRange<Int>, wordsDigest: String?, expected: EditBase? = nil) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "restore", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let words = try Self.words(content, range), before = project
            let duration = project.sources.first { $0.id == content.sourceId }?.duration
            project.cuts = CutEditor.restoreWords(range, words: words, cuts: TimelineBuilder.effectiveCuts(project),
                                                  sourceId: content.sourceId, sourceDuration: duration,
                                                  durations: Self.durations(project))
            PrecisionPicture.rippleTranscript(&project, from: before)
            return "restored words \(range.lowerBound)–\(range.upperBound): \"\(Self.excerpt(words, range))\""
        }
    }

    /// Sets the text of grouped card `card` (see `CaptionItem.card`); nil removes the override, "" hides the card.
    /// Command `caption-text`.
    @discardableResult
    public func setCaptionText(
        card: Int, text: String?, wordsDigest: String?, start: Double, end: Double, expected: EditBase? = nil
    ) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "caption-text", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            let cards = content.inputs.detailed.cards
            guard cards.indices.contains(card) else { throw .user("no caption card \(card)") }
            guard abs(cards[card].start - start) < 1e-6, abs(cards[card].end - end) < 1e-6 else {
                throw Self.captionsChanged
            }
            if var text {
                // A caption of only spaces would be an invisible one that is still there.
                if text.allSatisfy(\.isWhitespace) { text = "" }
                project.captions.overrides = CaptionOverrides.setting(text, card: card, in: project.captions.overrides,
                                                                      cards: cards) ?? project.captions.overrides
                return text.isEmpty ? "caption \(card): hidden" : "caption \(card): \"\(text)\""
            }
            project.captions.overrides = CaptionOverrides.clearing(card: card, in: project.captions.overrides, cards: cards)
            return "caption \(card): reset"
        }
    }

    /// Sets the text of transcript word `index` (D4). Text is trimmed; it must be one non-empty line. Unchanged text
    /// returns the current snapshot without a new version. Records a time-anchored correction in
    /// `transcript.corrections` (command `word-text`), then `ManualTextSync` rewrites that word's `.text` in
    /// `words.json` before this returns. Word timings never change.
    @discardableResult
    public func setWordText(_ index: Int, text: String, wordsDigest: String?,
                            expected: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else {
            throw .user("word text must be one non-empty line")
        }
        if let words = content.inputs.words?.words, words.indices.contains(index), words[index].text == trimmed,
           content.wordsDigest == wordsDigest, EditBase(snapshot) == expected {
            return snapshot
        }
        return try await edit(command: "word-text", expected: expected) { project, content throws(PipelineError) in
            guard content.wordsDigest == wordsDigest else { throw Self.transcriptChanged }
            guard let t = content.inputs.words else { throw .user("no transcript; run eday transcribe") }
            guard t.words.indices.contains(index) else {
                throw .user("word \(index) is outside 0–\(t.words.count - 1)")
            }
            let old = t.words[index].text
            var transcript = project.transcript ?? Transcript(engine: t.engine, file: TranscriptFiles.wordsFile)
            transcript.corrections = ManualCorrections.upsert(transcript.corrections, word: index, text: trimmed, in: t)
            project.transcript = transcript
            let cards = content.inputs.detailed.cards
            for i in project.captions.overrides.indices {
                let override = project.captions.overrides[i]
                guard let card = CaptionOverrides.cardIndex(of: override, in: cards),
                      let first = cards[card].firstWord, let last = cards[card].lastWord,
                      first <= index, index <= last else { continue }
                let tokens = override.text.ranges(of: /[^\s]+/)
                let matches = tokens.filter { String(override.text[$0]).caseInsensitiveCompare(old) == .orderedSame }
                let offset = index - first
                let repeatedInSource = t.words.indices.contains(first) && t.words.indices.contains(last)
                    && t.words[first...last].contains(where: {
                        $0.start != t.words[index].start && $0.text.caseInsensitiveCompare(old) == .orderedSame
                    })
                let range = tokens.count == last - first + 1 && matches.contains(tokens[offset])
                    ? tokens[offset] : (matches.count == 1 && !repeatedInSource ? matches.first : nil)
                if let range { project.captions.overrides[i].text.replaceSubrange(range, with: trimmed) }
            }
            return "word \(index): \"\(old)\" → \"\(trimmed)\""
        }
    }

    static func durations(_ project: Project) -> [String: Double] {
        Dictionary(project.sources.map { ($0.id, $0.duration) }, uniquingKeysWith: { a, _ in a })
    }

    static func words(_ content: SessionContent, _ range: ClosedRange<Int>) throws(PipelineError) -> [Word] {
        guard let words = content.inputs.words?.words else { throw .user("no transcript; run eday transcribe") }
        guard range.lowerBound >= 0, range.upperBound < words.count else {
            throw .user("word range \(range.lowerBound)–\(range.upperBound) is outside 0–\(words.count - 1)")
        }
        return words
    }

    static func excerpt(_ words: [Word], _ range: ClosedRange<Int>) -> String {
        let text = words[range].map(\.text).joined(separator: " ")
        return text.count > 60 ? String(text.prefix(57)) + "..." : text
    }

    // MARK: - The edit primitive

    /// Applies `body` to the current snapshot and saves it as one version (`command`).
    /// - `expected` nil: saved with a digest check; on a conflict (eday wrote meanwhile) the session reloads and
    ///   re-applies `body` once on the new state (rebase). `body` checks what the UI saw against `content`.
    /// - `expected` set (strict, D3): after a refresh, the snapshot's version **and** digest must equal it, else
    ///   `staleEdit`; a conflicting save also throws `staleEdit`. Never rebased.
    /// When the edit changed `transcript.corrections`, `words.json` is reconciled before this returns.
    func edit(
        command: String, expected: EditBase? = nil,
        _ body: @escaping (inout Project, SessionContent) throws(PipelineError) -> String
    ) async throws(PipelineError) -> ProjectSnapshot {
        try await exclusive { () throws(PipelineError) -> ProjectSnapshot in
            if let expected {
                await refreshLocked()
                guard EditBase(snapshot) == expected else { throw Self.staleEdit }
                guard case .saved(let saved) = try await saveLocked(command: command, body) else {
                    throw Self.staleEdit
                }
                return saved
            }
            for _ in 0..<2 {
                if case .saved(let saved) = try await saveLocked(command: command, body) { return saved }
            }
            throw .store(.conflict(expected: snapshot.version, found: snapshot.version))
        }
    }

    private enum Attempt { case saved(ProjectSnapshot), conflict }

    /// One attempt: `body` on the current snapshot, saved against its version + digest, then reconcile + refresh.
    /// A conflicting save (someone wrote meanwhile) refreshes and returns `.conflict`. Caller holds the exclusive slot.
    private func saveLocked(
        command: String, _ body: (inout Project, SessionContent) throws(PipelineError) -> String
    ) async throws(PipelineError) -> Attempt {
        let base = snapshot
        var project = base.project
        let summary = try body(&project, content)
        if project.cuts != base.project.cuts {
            project.timelineCleared = project.cuts.isEmpty ? true : nil
        }
        let store = ProjectStore(directory: directory), edited = project, dir = directory
        let saved: ProjectSnapshot
        do throws(StoreError) {
            saved = try await io.run { () throws(StoreError) in
                try store.save(edited, expectedVersion: base.version, expectedDigest: base.digest,
                               command: command, summary: summary)
            }
        } catch {
            switch error {
            case .conflict, .modifiedExternally:
                await refreshLocked()
                return .conflict
            default: throw .store(error)
            }
        }
        if saved.project.transcript?.corrections != base.project.transcript?.corrections {
            // Best effort: on failure `refreshLocked` retries until it succeeds (project.json is the truth).
            _ = try? await io.run { () throws(PipelineError) in
                try ManualTextSync.reconcile(projectDir: dir)
            }
        }
        await refreshLocked()
        return .saved(saved)
    }
}

extension ProjectSession {
    @discardableResult
    public func setManualCaptionText(id: String, text: String, base: EditBase) async throws(PipelineError) -> ProjectSnapshot {
        try await edit(command: "caption-text", expected: base) { project, _ throws(PipelineError) in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw .user("Enter caption text or delete the caption.")
            }
            guard project.captions.setManualText(text, id: id) else { throw Self.captionsChanged }
            return "caption \(id): \"\(text)\""
        }
    }
}
