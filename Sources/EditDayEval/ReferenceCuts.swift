import EditDayCore
import Foundation

/// Derives ground-truth kept ranges in RAW time from the user's own edit: the edit's words (edit clock) are aligned to
/// the raw transcript by normalized text, and runs of matched words map back to raw time.
public enum ReferenceCuts {
    public static func derive(editWords: [Word], rawWords: [Word], minRun: Int = 3, mergeGap: Double = 0.3)
        -> (kept: [ClosedRange<Double>], unmatched: Int)
    {
        struct Tok { var text: String; var word: Int }
        func tokenize(_ words: [Word]) -> [Tok] {
            words.enumerated().flatMap { i, w in
                TextNormalizer.normalize(w.text).split(separator: " ").map { Tok(text: String($0), word: i) }
            }
        }
        let e = tokenize(editWords), r = tokenize(rawWords)
        let steps = Alignment.align(e.map(\.text), r.map(\.text))

        // Runs of consecutive exact matches (consecutive in both transcripts).
        var runs: [[(edit: Int, raw: Int)]] = []
        var current: [(edit: Int, raw: Int)] = []
        func flush() { if current.count >= minRun { runs.append(current) }; current = [] }
        for s in steps {
            if s.op == .match, let a = s.ref, let b = s.hyp {
                if let last = current.last, last.edit + 1 != a || last.raw + 1 != b { flush() }
                current.append((a, b))
            } else {
                flush()
            }
        }
        flush()

        var ranges: [ClosedRange<Double>] = []
        var matchedEditWords = Set<Int>()
        for run in runs {
            let first = rawWords[r[run[0].raw].word], last = rawWords[r[run[run.count - 1].raw].word]
            if last.end > first.start { ranges.append(first.start...last.end) }
            for m in run { matchedEditWords.insert(e[m.edit].word) }
        }
        var merged: [ClosedRange<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound - last.upperBound < mergeGap {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        let unmatched = editWords.indices.filter { !matchedEditWords.contains($0) }.count
        return (merged, unmatched)
    }
}
