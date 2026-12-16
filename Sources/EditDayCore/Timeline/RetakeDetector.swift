import Foundation

/// Finds abandoned attempts ("retakes" and false starts) in a word list. Conservative: when unsure, keeps both.
///
/// Heuristic, on normalized tokens (punctuation-only words ignored):
/// - The earlier attempt must start a clause: first token, or the previous word ends in punctuation,
///   is a filler, or is followed by a pause > `retakePause`.
/// - A later copy starts within `retakeWindow` seconds and repeats the attempt's first tokens:
///   - **long match**: ≥ 3 tokens equal, or
///   - **short false start**: ≥ 2 tokens equal, the attempt is ≤ 8 tokens, and ≥ 70 % of its tokens
///     reappear in the later copy (e.g. "the phone sends the only, the phone only sends …").
/// - The attempt holds no sentence end (a finished sentence is not a retake) and is **incomplete**: it is shorter
///   than the later copy's clause (tokens from the later copy up to its first sentence end or pause >
///   `retakePause`) AND it ends in a filler / trailing comma-dash-ellipsis, or the later clause runs ≥ 2 tokens
///   past the attempt's length (cut off mid-phrase). A complete repeat ("never give up. never give up." or
///   the same sentence twice with a pause between) is kept.
/// - **Immediate restart** (the later copy starts right where the repeated part ends) needs ≥ 3 equal tokens
///   ("again and again and" is deliberate); otherwise the attempt must break off right before the later copy
///   (trailing comma/dash/ellipsis, a filler, or a pause > `retakePause`) and be ≤ 12 tokens past the match.
/// The earlier attempt is dropped from its first token to just before the later copy; scanning resumes
/// at the later copy so chained retakes ("A, A, A …") keep only the last.
enum RetakeDetector {
    static let fillers: Set<String> = ["um", "uh", "erm", "er", "ah", "hmm", "mm", "uhm"]
    static let breakEnders: Set<Character> = [",", "-", "—", "–", "…", ";", ":"]
    static let sentenceEnders: Set<Character> = [".", "?", "!"]

    struct Tok { var word: Int; var norm: String }

    static func detect(_ words: [Word], options: RoughcutOptions) -> [RetakeInfo] {
        let toks: [Tok] = words.indices.compactMap { i in
            let n = TextNormalizer.normalize(words[i].text)
            return n.isEmpty ? nil : Tok(word: i, norm: n)
        }
        var found: [RetakeInfo] = []
        var p = 0
        while p < toks.count {
            if isClauseStart(p, toks: toks, words: words, options: options),
               let (q, m) = laterCopy(of: p, toks: toks, words: words, options: options) {
                let dropFirst = toks[p].word, dropLast = toks[q].word - 1
                found.append(RetakeInfo(droppedWords: dropFirst...dropLast,
                                        keptWords: toks[q].word...toks[q + m - 1].word))
                p = q
            } else {
                p += 1
            }
        }
        return found
    }

    static func isClauseStart(_ p: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        guard p > 0 else { return true }
        let prevWord = words[toks[p].word - 1]
        let prev = toks[p - 1]
        if let c = prevWord.text.last, breakEnders.contains(c) || sentenceEnders.contains(c) { return true }
        if fillers.contains(prev.norm) { return true }
        return words[toks[p].word].start - words[prev.word].end > options.retakePause
    }

    /// The first later copy (token index, matched length) that makes the attempt at `p` abandoned.
    static func laterCopy(of p: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> (Int, Int)? {
        let t0 = words[toks[p].word].start
        var q = p + 1
        while q < toks.count, words[toks[q].word].start - t0 <= options.retakeWindow {
            defer { q += 1 }
            var m = 0
            while p + m < q, q + m < toks.count, toks[p + m].norm == toks[q + m].norm { m += 1 }
            let attemptLen = q - p
            let longMatch = m >= 3
            let shortMatch = m >= 2 && attemptLen <= 8 && bagOverlap(p, q, toks: toks) >= 0.7
            guard longMatch || shortMatch else { continue }
            guard !hasSentenceEnd(from: toks[p].word, to: toks[q].word - 1, words: words),
                  isIncomplete(p, q, toks: toks, words: words, options: options) else { continue }
            if p + m == q {
                if longMatch { return (q, m) }
                continue
            }
            guard attemptLen - m <= 12, breaksOff(before: q, toks: toks, words: words, options: options) else { continue }
            return (q, m)
        }
        return nil
    }

    /// Fraction of the attempt's tokens [p, q) that reappear in the later copy (same length + 4 tokens).
    static func bagOverlap(_ p: Int, _ q: Int, toks: [Tok]) -> Double {
        let len = q - p
        var later: [String: Int] = [:]
        for k in q..<min(toks.count, q + len + 4) { later[toks[k].norm, default: 0] += 1 }
        var hit = 0
        for k in p..<q where (later[toks[k].norm] ?? 0) > 0 {
            later[toks[k].norm, default: 0] -= 1; hit += 1
        }
        return len > 0 ? Double(hit) / Double(len) : 0
    }

    /// The attempt [p, q) is shorter than the later copy's clause and either breaks off (filler, comma/dash) or
    /// is cut off mid-phrase (the later clause continues ≥ 2 tokens past the attempt's length).
    static func isIncomplete(_ p: Int, _ q: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        let attemptLen = q - p
        let laterLen = clauseLength(from: q, limit: attemptLen + 2, toks: toks, words: words, options: options)
        guard attemptLen < laterLen else { return false }
        if laterLen >= attemptLen + 2 { return true }
        let last = toks[q - 1]
        if fillers.contains(last.norm) { return true }
        return [words[last.word].text, words[toks[q].word - 1].text].contains { t in
            t.last.map { breakEnders.contains($0) } ?? false
        }
    }

    /// Tokens from `q` up to and including the first sentence end, stopping before a pause > `retakePause`
    /// (or at the end of the words); counting stops at `limit`.
    static func clauseLength(from q: Int, limit: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Int {
        var n = 0
        var k = q
        while k < toks.count, n < limit {
            if k > q, words[toks[k].word].start - words[toks[k - 1].word].end > options.retakePause { break }
            n += 1
            if let c = words[toks[k].word].text.last, sentenceEnders.contains(c) { break }
            k += 1
        }
        return n
    }

    static func breaksOff(before q: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        let last = toks[q - 1]
        let lastText = words[toks[q].word - 1].text
        if let c = lastText.last, breakEnders.contains(c) { return true }
        if let c = words[last.word].text.last, breakEnders.contains(c) { return true }
        if fillers.contains(last.norm) { return true }
        return words[toks[q].word].start - words[last.word].end > options.retakePause
    }

    static func hasSentenceEnd(from a: Int, to b: Int, words: [Word]) -> Bool {
        guard a <= b else { return false }
        return words[a...b].contains { w in w.text.last.map { sentenceEnders.contains($0) } ?? false }
    }
}
