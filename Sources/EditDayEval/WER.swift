import EditDayCore
import Foundation

public struct SubstitutionCount: Codable, Sendable, Equatable {
    public var ref: String
    public var hyp: String
    public var count: Int
}

public struct WERResult: Codable, Sendable, Equatable {
    public var wer: Double
    public var substitutions: Int
    public var deletions: Int
    public var insertions: Int
    /// Number of reference tokens.
    public var n: Int
    public var topSubstitutions: [SubstitutionCount]
}

public enum WERMetric {
    public static func compute(reference: [String], hypothesis: [String], topN: Int = 10,
                               normalize: @Sendable (String) -> String = { TextNormalizer.normalize($0) }) -> WERResult {
        let r = Normalize.tokens(reference, normalize), h = Normalize.tokens(hypothesis, normalize)
        var s = 0, d = 0, i = 0
        var subs: [String: SubstitutionCount] = [:]
        for step in Alignment.align(r, h) {
            switch step.op {
            case .match: break
            case .deletion: d += 1
            case .insertion: i += 1
            case .substitution:
                s += 1
                if let a = step.ref, let b = step.hyp {
                    let key = r[a] + "\u{0}" + h[b]
                    subs[key, default: SubstitutionCount(ref: r[a], hyp: h[b], count: 0)].count += 1
                }
            }
        }
        let top = subs.values.sorted { ($0.count, $1.ref, $1.hyp) > ($1.count, $0.ref, $0.hyp) }.prefix(topN)
        let wer = r.isEmpty ? (h.isEmpty ? 0 : 1) : Double(s + d + i) / Double(r.count)
        return WERResult(wer: wer, substitutions: s, deletions: d, insertions: i, n: r.count, topSubstitutions: Array(top))
    }
}

public struct TermScore: Codable, Sendable, Equatable {
    public var term: String
    public var expected: Int
    public var correct: Int
}

public enum TermAccuracy {
    public static func compute(terms: [String], reference: [String], hypothesis: [String],
                               normalize: @Sendable (String) -> String = { TextNormalizer.normalize($0) }) -> [TermScore] {
        let r = Normalize.tokens(reference, normalize), h = Normalize.tokens(hypothesis, normalize)
        var matched = Set<Int>()
        for step in Alignment.align(r, h) where step.op == .match { if let a = step.ref { matched.insert(a) } }
        return terms.map { term in
            let t = Normalize.tokens([term], normalize).joined(separator: " ")
            var expected = 0, correct = 0
            for (idx, tok) in r.enumerated() where tok == t {
                expected += 1
                if matched.contains(idx) { correct += 1 }
            }
            return TermScore(term: term, expected: expected, correct: correct)
        }
    }

    /// Overall percentage over terms that occur in the reference (nil if none).
    public static func percent(_ scores: [TermScore]) -> Double? {
        let e = scores.reduce(0) { $0 + $1.expected }
        guard e > 0 else { return nil }
        return 100 * Double(scores.reduce(0) { $0 + $1.correct }) / Double(e)
    }
}
