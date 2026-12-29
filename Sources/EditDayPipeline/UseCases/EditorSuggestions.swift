import EditDayCore
import Foundation

public struct EditorSuggestion: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case filler, pause, emphasis, broll, hook
    }

    /// Names it in the current state of the project. A pause has no words of its own, so its id changes with earlier cuts.
    public var id: String
    /// Names it for good, by its place in the footage, e.g. `filler:a@12.340`.
    public var key: String
    public var kind: Kind
    public var title: String
    public var detail: String
    /// Seconds on the edited output timeline.
    public var start: Double
    public var end: Double
    /// Inclusive indices in words.json, when the suggestion targets words.
    public var wordIndices: [Int]?

    /// Only these can be accepted: they remove their time from the video. The others are for the user to decide.
    public var canAccept: Bool { kind == .filler || kind == .pause }
}

/// Read-only, deterministic suggestions. These never mutate the project.
public enum EditorSuggestions {
    public struct Preview: Codable, Sendable, Equatable {
        public var version: Int
        public var digest: String
        public var wordsDigest: String?
        /// The first ones; more show up once these are handled.
        public var suggestions: [EditorSuggestion]
        public var more: Int
    }
    /// How many a preview lists, so that its reader is not flooded.
    static let previewed = 30

    public static func preview(projectDir: URL) throws(PipelineError) -> Preview {
        let snapshot = try wrapStore { () throws(StoreError) in try ProjectStore(directory: projectDir).loadSnapshot() }
        let content = try SessionContent.load(project: snapshot.project, projectDir: projectDir)
        let all = list(content)
        return Preview(version: snapshot.version, digest: snapshot.digest, wordsDigest: content.wordsDigest,
                       suggestions: Array(all.prefix(previewed)), more: max(0, all.count - previewed))
    }
    public static func load(projectDir: URL) throws(PipelineError) -> [EditorSuggestion] {
        try preview(projectDir: projectDir).suggestions
    }

    /// Everything there is to suggest now, in the order it plays, without what the user dismissed.
    public static func list(_ content: SessionContent) -> [EditorSuggestion] {
        let dismissed = Set(content.inputs.project.dismissedSuggestions ?? [])
        return candidates(content: content).filter { !dismissed.contains($0.key) }
    }

    static func candidates(content: SessionContent) -> [EditorSuggestion] {
        let words = content.inputs.words?.words ?? []
        /// The middle of every word, per recording.
        let spoken = Dictionary(grouping: words) { $0.source ?? content.sourceId }.mapValues { $0.map { ($0.start + $0.end) / 2 } }
        let language = content.inputs.words?.spoken ?? .english
        return candidates(words: content.transcript, language: language, source: { words.indices.contains($0) ? words[$0].source ?? content.sourceId : content.sourceId }).filter { suggestion in
            guard suggestion.kind == .pause else { return true }
            // Never call inserted footage or a join between source ranges a spoken pause.
            guard let entry = content.map.entries.first(where: { $0.outputStart <= suggestion.start && $0.outputEnd >= suggestion.end }),
                  let said = spoken[entry.sourceId] else { return false }
            // Where footage plays twice, a word belongs to its first place only; in the others it looks like silence.
            let from = entry.source(atOutput: suggestion.start), to = entry.source(atOutput: suggestion.end)
            return !said.contains { $0 > min(from, to) && $0 < max(from, to) }
        }
    }

    /// `source`: the recording a word (by index) was said in.
    static func candidates(words: [TranscriptWord], language: SpeechLanguage = .english, source: (Int) -> String = { _ in "" }) -> [EditorSuggestion] {
        let kept = words.filter {
            $0.kept && $0.outputStart != nil && $0.outputEnd != nil
        }.sorted {
            let a = $0.outputStart ?? 0, b = $1.outputStart ?? 0
            return a == b ? $0.index < $1.index : a < b
        }
        var result: [EditorSuggestion] = []
        func add(_ kind: EditorSuggestion.Kind, _ title: String, _ detail: String,
                 _ start: Double, _ end: Double, _ indices: [Int]?, at word: TranscriptWord, _ footage: Double) {
            guard start.isFinite, end.isFinite, end > start else { return }
            let name = indices?.map(String.init).joined(separator: "-") ?? "\(start)-\(end)"
            result.append(EditorSuggestion(id: kind.rawValue + "-" + name,
                                           key: "\(kind.rawValue):\(source(word.index))@" + String(format: "%.3f", footage), kind: kind, title: title, detail: detail, start: start, end: end, wordIndices: indices))
        }
        // Accepting one cuts it, so only sounds that are no word in this language. The other lists are English words.
        let fillers = language.fillers
        let emphasis: Set<String> = language.isEnglish ? ["important", "critical", "essential", "never", "always"] : []
        let visual: Set<String> = language.isEnglish ? ["example", "building", "website", "screen", "showing"] : []
        for (i, word) in kept.enumerated() {
            guard let start = word.outputStart, let end = word.outputEnd else { continue }
            let token = word.text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            if fillers.contains(token) {
                add(.filler, "Review filler", word.text, start, end, [word.index], at: word, word.sourceStart)
            }
            if emphasis.contains(token) {
                add(.emphasis, "Consider emphasis", word.text, start, end, [word.index], at: word, word.sourceStart)
            }
            if i == 0 {
                let opening = Array(kept.prefix(8))
                if let last = opening.last, let openingEnd = last.outputEnd {
                    add(.hook, "Review opening", TextPieces.join(opening.map(\.text)),
                        start, openingEnd, opening.map(\.index), at: word, word.sourceStart)
                }
            }
            if visual.contains(token) {
                add(.broll, "Consider B-roll", word.text, start, end, [word.index], at: word, word.sourceStart)
            }
            if i > 0, let previousEnd = kept[i - 1].outputEnd, start - previousEnd >= 0.8 {
                add(.pause, "Shorten pause", "Keep 0.12 s of breathing room on each side", previousEnd + 0.12, start - 0.12, nil,
                    at: kept[i - 1], kept[i - 1].sourceEnd)
            }
        }
        return result.sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }
}
