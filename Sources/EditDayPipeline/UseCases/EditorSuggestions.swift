import EditDayCore
import Foundation

public struct EditorSuggestion: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case filler, pause, emphasis, broll, hook
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var detail: String
    /// Seconds on the edited output timeline.
    public var start: Double
    public var end: Double
    /// Inclusive indices in words.json, when the suggestion targets words.
    public var wordIndices: [Int]?
}

/// Read-only, deterministic suggestions. These never mutate the project.
public enum EditorSuggestions {
    public struct Preview: Codable, Sendable, Equatable {
        public var version: Int
        public var digest: String
        public var wordsDigest: String?
        public var suggestions: [EditorSuggestion]
    }
    public static func preview(projectDir: URL) throws(PipelineError) -> Preview {
        let snapshot = try wrapStore { () throws(StoreError) in try ProjectStore(directory: projectDir).loadSnapshot() }
        let content = try SessionContent.load(project: snapshot.project, projectDir: projectDir)
        return Preview(version: snapshot.version, digest: snapshot.digest, wordsDigest: content.wordsDigest,
                       suggestions: candidates(content: content))
    }
    public static func load(projectDir: URL) throws(PipelineError) -> [EditorSuggestion] {
        try preview(projectDir: projectDir).suggestions
    }

    static func candidates(content: SessionContent) -> [EditorSuggestion] {
        candidates(words: content.transcript).filter { suggestion in
            guard suggestion.kind == .pause else { return true }
            // Never call inserted footage or a join between source ranges a spoken pause.
            let spoken = Set((content.inputs.words?.words ?? []).map { $0.source ?? content.sourceId })
            return content.map.entries.contains {
                spoken.contains($0.sourceId) && $0.outputStart <= suggestion.start && $0.outputEnd >= suggestion.end
            }
        }
    }

    static func candidates(words: [TranscriptWord]) -> [EditorSuggestion] {
        let kept = words.filter {
            $0.kept && $0.outputStart != nil && $0.outputEnd != nil
        }.sorted {
            let a = $0.outputStart ?? 0, b = $1.outputStart ?? 0
            return a == b ? $0.index < $1.index : a < b
        }
        var result: [EditorSuggestion] = []
        func add(_ kind: EditorSuggestion.Kind, _ title: String, _ detail: String,
                 _ start: Double, _ end: Double, _ indices: [Int]?) {
            guard start.isFinite, end.isFinite, end > start else { return }
            let key = indices?.map(String.init).joined(separator: "-") ?? "\(start)-\(end)"
            result.append(EditorSuggestion(id: kind.rawValue + "-" + key, kind: kind, title: title,
                                           detail: detail, start: start, end: end, wordIndices: indices))
        }
        let fillers: Set<String> = ["um", "uh", "erm", "hmm"]
        let emphasis: Set<String> = ["important", "critical", "essential", "never", "always"]
        for (i, word) in kept.enumerated() {
            guard let start = word.outputStart, let end = word.outputEnd else { continue }
            let token = word.text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            if fillers.contains(token) {
                add(.filler, "Review filler", word.text, start, end, [word.index])
            }
            if emphasis.contains(token) {
                add(.emphasis, "Consider emphasis", word.text, start, end, [word.index])
            }
            if i == 0 {
                let opening = Array(kept.prefix(8))
                if let last = opening.last, let openingEnd = last.outputEnd {
                    add(.hook, "Review opening", opening.map(\.text).joined(separator: " "),
                        start, openingEnd, opening.map(\.index))
                }
            }
            if ["example", "building", "website", "screen", "showing"].contains(token) {
                add(.broll, "Consider B-roll", word.text, start, end, [word.index])
            }
            if i > 0, let previousEnd = kept[i - 1].outputEnd, start - previousEnd >= 0.8 {
                add(.pause, "Shorten pause", "Keep 0.12 s of breathing room on each side", previousEnd + 0.12, start - 0.12, nil)
            }
        }
        return Array(result.sorted {
            $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }.prefix(30))
    }
}
