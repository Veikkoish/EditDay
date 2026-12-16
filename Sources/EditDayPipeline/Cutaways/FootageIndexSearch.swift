import EditDayVision
import Foundation

/// IDF-weighted token search over an index. A sample's score is the weighted share of query tokens found in its
/// OCR words (full weight) or its file name (60 %). Neighbouring matching samples merge into one hit.
public struct FootageSearcher: Sendable {
    let index: FootageIndexFile
    private let nameTokens: [Set<String>]
    private let idf: [String: Double]

    static let nameWeight = 0.6
    static let maxGap = 2.0

    public init(index: FootageIndexFile) {
        self.index = index
        let names = index.entries.map {
            Set(FrameText.tokens(URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent))
        }
        nameTokens = names
        // Document frequency over files, so a word on every frame of one recording stays distinctive.
        var df: [String: Int] = [:]
        for (i, entry) in index.entries.enumerated() {
            var seen = names[i]
            for s in entry.samples { seen.formUnion(s.words) }
            for w in seen { df[w, default: 0] += 1 }
        }
        let n = Double(index.entries.count)
        idf = df.mapValues { log(1 + n / Double($0)) }
    }

    public func search(_ query: String, limit: Int) -> [BrollHit] {
        let tokens = FrameText.tokens(query, maxWords: 64)
        guard !tokens.isEmpty, limit > 0 else { return [] }
        let unseen = log(1 + Double(max(1, index.entries.count)))
        let weights = tokens.map { idf[$0] ?? unseen }
        let total = weights.reduce(0, +)
        guard total > 0 else { return [] }
        var hits: [BrollHit] = []
        for (i, entry) in index.entries.enumerated() {
            let name = nameTokens[i]
            var open: BrollHit?
            var lastT = -Double.infinity
            for s in entry.samples {
                let words = Set(s.words)
                var sum = 0.0
                for (token, weight) in zip(tokens, weights) {
                    if words.contains(token) { sum += weight } else if name.contains(token) { sum += weight * Self.nameWeight }
                }
                guard sum > 0 else { continue }
                let score = sum / total
                let start = max(0, s.t - 0.5), end = min(entry.duration, s.t + 0.5)
                // Extend only while the score stays equal, so a better moment gets its own, tight hit.
                if var hit = open, s.t - lastT <= Self.maxGap, abs(hit.score - score) < 1e-6 {
                    hit.end = end
                    open = hit
                } else {
                    if let hit = open { hits.append(hit) }
                    open = BrollHit(path: entry.path, start: start, end: end, score: score)
                }
                lastT = s.t
            }
            if let hit = open { hits.append(hit) }
        }
        hits.sort { ($0.score, $1.path, $1.start) > ($1.score, $0.path, $0.start) }
        return Array(hits.prefix(limit)).map {
            BrollHit(path: $0.path, start: $0.start, end: $0.end, score: ($0.score * 1000).rounded() / 1000)
        }
    }
}
