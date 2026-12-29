import EditDayCore
import Foundation

public struct TranscriptSentence: Codable, Sendable, Equatable {
    public var firstIndex: Int
    public var lastIndex: Int
    public var start: Double
    public var end: Double
    public var text: String
}

public struct IndexedWord: Codable, Sendable, Equatable {
    public var index: Int
    public var text: String
    public var start: Double
    public var end: Double
}

public struct TranscriptViewSummary: Codable, Sendable, Equatable {
    public var totalWords: Int
    public var from: Int
    public var to: Int
    public var sentences: [TranscriptSentence]
    /// Sentences in the range that are not listed in `lines` (cap).
    public var more: Int
    public var nextFrom: Int?
    /// Words in the range (for `--json`).
    public var words: [IndexedWord]

    public static let lineCap = 30

    public var humanLines: [String] {
        if sentences.isEmpty { return ["no words in range (transcript has \(totalWords) words)"] }
        let shown = more > 0 ? Self.lineCap - 1 : sentences.count
        var lines = sentences.prefix(shown).map { "[\($0.firstIndex)] \(Format.timestamp($0.start)) \($0.text)" }
        if more > 0, let nextFrom { lines.append("… \(more) more sentences, use --from \(nextFrom)") }
        return lines
    }
}

public struct TranscriptView: Sendable {
    public init() {}

    /// `from`/`to` are inclusive word indices; sentences that overlap the range are listed whole.
    public func run(from: Int? = nil, to: Int? = nil, projectDir: URL) throws(PipelineError) -> TranscriptViewSummary {
        let t = try TranscriptFiles.read(WordTranscript.self, projectDir.appendingPathComponent(TranscriptFiles.wordsFile))
        let count = t.words.count
        let lo = max(from ?? 0, 0)
        let hi = min(to ?? (count - 1), count - 1)
        var sentences: [TranscriptSentence] = []
        var first = 0
        let punctuated = !["th", "lo", "km", "my", "bo"].contains(t.spoken.base)
        for (i, w) in t.words.enumerated() {
            let last = i == count - 1
            // Thai writes no full stops; a line for every pause instead of one for everything.
            let pauses = !last && !punctuated && t.words[i + 1].start - w.end > Self.pause
            if Self.endsSentence(w.text) || last || pauses {
                if i >= lo, first <= hi {
                    let text = TextPieces.join(t.words[first...i].map(\.text))
                    sentences.append(.init(firstIndex: first, lastIndex: i, start: t.words[first].start, end: w.end, text: text))
                }
                first = i + 1
            }
        }
        let cap = TranscriptViewSummary.lineCap
        let more = sentences.count > cap ? sentences.count - (cap - 1) : 0
        let nextFrom = more > 0 ? sentences[cap - 1].firstIndex : nil
        let inRange = lo <= hi ? (lo...hi).map { IndexedWord(index: $0, text: t.words[$0].text, start: t.words[$0].start, end: t.words[$0].end) } : []
        return TranscriptViewSummary(
            totalWords: count, from: lo, to: hi, sentences: sentences, more: more, nextFrom: nextFrom, words: inRange)
    }

    static let pause = 0.35

    static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"')]”’ 」』）»"))
        guard let c = trimmed.last else { return false }
        return TextPieces.sentenceEnders.contains(c)
    }
}
