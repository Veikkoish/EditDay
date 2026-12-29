import EditDayCore
import EditDayGraphics
import Foundation

public struct CaptionsSummary: Codable, Sendable, Equatable {
    public var cards: Int
    /// Cards with 1, 2, 3, 4+ words.
    public var histogram: [Int]
    public var meanWords: Double
    public var longest: String?
    public var longestSeconds: Double
    public var first: [CaptionCard]
    public var file: String

    public var humanLines: [String] {
        var lines = [
            "\(cards) caption cards, \(Format.number(meanWords, 2)) words/card  (1/2/3/4+ words: \(histogram.map(String.init).joined(separator: "/")))",
        ]
        if let longest { lines.append("longest: \"\(longest)\" (\(Format.number(longestSeconds, 2)) s)") }
        for c in first {
            lines.append("  \(Format.timestamp(c.start)) [\(c.firstWord ?? 0)] \(c.text)")
        }
        lines.append("wrote \(file)")
        return lines
    }
}

/// Derived only: not a project mutation.
public struct GenerateCaptions: Sendable {
    public init() {}

    public func run(lowercase: Bool = false, projectDir: URL) throws(PipelineError) -> CaptionsSummary {
        let store = ProjectStore(directory: projectDir)
        // Held until the cards are written, so they always match the words on disk.
        let held = try wrapStore { () throws(StoreError) in try store.acquireExclusive() }
        defer { held.release() }
        let words = try TranscriptFiles.read(
            WordTranscript.self, projectDir.appendingPathComponent(TranscriptFiles.wordsFile))
        let project = try wrapStore { () throws(StoreError) in try store.load() }
        var style: CaptionStyle
        do { style = try StyleLoader.load(name: project.style).caption } catch { throw .graphics(error) }
        style.lowercase = style.lowercase || lowercase
        let cards = CaptionGrouper.group(words.words, options: CaptionOptions(style: style, language: words.spoken))
        try TranscriptFiles.write(cards, to: projectDir.appendingPathComponent(TranscriptFiles.captionsFile))
        var hist = [0, 0, 0, 0]
        var total = 0
        for c in cards {
            let n = Self.wordCount(c)
            total += n
            hist[min(max(n, 1), 4) - 1] += 1
        }
        let longest = cards.max { ($0.end - $0.start) < ($1.end - $1.start) }
        return CaptionsSummary(
            cards: cards.count, histogram: hist, meanWords: cards.isEmpty ? 0 : Double(total) / Double(cards.count),
            longest: longest?.text, longestSeconds: longest.map { $0.end - $0.start } ?? 0, first: Array(cards.prefix(5)),
            file: TranscriptFiles.captionsFile)
    }

    static func wordCount(_ c: CaptionCard) -> Int {
        if let a = c.firstWord, let b = c.lastWord, b >= a { return b - a + 1 }
        return TextPieces.split(c.text).count
    }
}
