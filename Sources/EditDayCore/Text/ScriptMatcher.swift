import Foundation

/// Scores how well a transcript matches a script.
public enum ScriptMatcher {
    public static let defaultThreshold = 0.35

    /// Below this many distinct word 3-gram shingles on either side, the score is 0 (too little text to judge).
    public static let minShingles = 10

    /// 0…1: the harmonic mean of (share of the transcript's word 3-gram shingles found in the script) and
    /// (share of the script's shingles found in the transcript), i.e. 2·|T∩S| / (|T| + |S|). Set-based, so
    /// retakes don't double-count. Both sides must cover each other: a one-line note quoting the take, or a
    /// short take of a long script, scores low (a take covering < ~25 % of its script falls below 0.35).
    /// Either side with fewer than `minShingles` shingles scores 0.
    public static func score(transcript: [String], script: ParsedScript) -> Double {
        score(transcript: transcript, scriptTokens: script.tokens)
    }

    public static func score(transcript: [String], scriptTokens: [String]) -> Double {
        let t = shingles(transcript, n: 3)
        let s = shingles(scriptTokens, n: 3)
        guard t.count >= minShingles, s.count >= minShingles else { return 0 }
        return 2 * Double(t.intersection(s).count) / Double(t.count + s.count)
    }

    /// The best-scoring candidate at or above `threshold` (first wins on ties).
    public static func bestMatch(
        transcript: [String], candidates: [(URL, ParsedScript)], threshold: Double = defaultThreshold
    ) -> (url: URL, score: Double)? {
        var best: (url: URL, score: Double)?
        for (url, script) in candidates {
            let s = score(transcript: transcript, script: script)
            if s >= threshold, s > (best?.score ?? -1) { best = (url, s) }
        }
        return best
    }

    static func shingles(_ tokens: [String], n: Int) -> Set<String> {
        guard tokens.count >= n, n > 0 else { return [] }
        var out: Set<String> = []
        for i in 0...(tokens.count - n) { out.insert(tokens[i..<(i + n)].joined(separator: " ")) }
        return out
    }
}
