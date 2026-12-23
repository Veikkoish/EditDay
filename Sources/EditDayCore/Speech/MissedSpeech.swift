import Foundation

/// Speech recognition that hears the same sentence twice often writes it once and leaves a gap with sound in it. Without
/// those words a retake cannot be found and has no captions. This finds such gaps and decides what to add from a second look.
public enum MissedSpeech {
    /// Shorter gaps are ordinary pauses and slow words.
    static let shortestGap = 1.0
    static let shortestSound = 0.6
    static let margin = 0.1
    /// A repeated word this close to the end of a gap is the next word, heard twice.
    static let seam = 0.3

    /// Parts of the recording to hear again, longest first when there are more than `limit`, in time order.
    public static func gaps(in words: [Word], silences: [ClosedRange<Double>], limit: Int = 12) -> [ClosedRange<Double>] {
        let found = zip(words, words.dropFirst()).compactMap { a, b -> ClosedRange<Double>? in
            guard b.start - a.end > shortestGap else { return nil }
            // What is left of the gap between the silences at its ends.
            var low = a.end, high = b.start
            for s in silences.sorted(by: { $0.lowerBound < $1.lowerBound }) where s.lowerBound <= low + margin && s.upperBound > low {
                low = s.upperBound
            }
            for s in silences.sorted(by: { $0.upperBound > $1.upperBound }) where s.upperBound >= high - margin && s.lowerBound < high {
                high = s.lowerBound
            }
            let quiet = high > low ? Roughcut.coverage(low...high, by: silences.sorted { $0.lowerBound < $1.lowerBound }) : 1
            guard (high - low) * (1 - quiet) >= shortestSound else { return nil }
            return max(a.end, low - margin)...min(b.start, high + margin)
        }
        return found.sorted { $0.upperBound - $0.lowerBound > $1.upperBound - $1.lowerBound }.prefix(limit)
            .sorted { $0.lowerBound < $1.lowerBound }
    }

    /// Adds `heard` (times in the recording) in its gap, when it repeats the words around it. Engines make up words in
    /// noise and music, so anything else is left out. Returns nil when nothing is added.
    public static func adding(_ heard: [Word], in gap: ClosedRange<Double>, to words: [Word]) -> [Word]? {
        var found = heard.filter { gap.contains(($0.start + $0.end) / 2) }.map { word in
            var word = word
            word.start = min(max(word.start, gap.lowerBound), gap.upperBound)
            word.end = min(max(word.end, word.start), gap.upperBound)
            return word
        }
        func tokens(_ words: some Sequence<Word>) -> [String] { words.map { TextNormalizer.normalize($0.text) }.filter { !$0.isEmpty } }
        let said = tokens(found), reach = said.count + 4
        let index = words.firstIndex { $0.start >= gap.upperBound - 1e-6 } ?? words.count
        let around = tokens(words[..<index].suffix(reach)) + tokens(words[index...].prefix(reach))
        guard said.count >= 3, Double(common(said, around)) >= 0.7 * Double(said.count) else { return nil }
        // The second look also hears the start of the word after the gap.
        for count in stride(from: min(3, said.count - 1), to: 0, by: -1) {
            guard let first = found.suffix(count).first, gap.upperBound - first.start < seam * Double(count),
                  tokens(found.suffix(count)) == tokens(words[index...].prefix(count)) else { continue }
            found.removeLast(count)
            break
        }
        return Array(words[..<index]) + found + Array(words[index...])
    }

    /// Length of the longest common subsequence.
    static func common(_ a: [String], _ b: [String]) -> Int {
        var row = Array(repeating: 0, count: b.count + 1)
        for x in a {
            var diagonal = 0
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = x == b[j] ? diagonal + 1 : max(above, row[j])
                diagonal = above
            }
        }
        return row[b.count]
    }
}
