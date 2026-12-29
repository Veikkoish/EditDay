import Foundation

/// The speaker says so: "Was that good? Let me do that again." and then the line once more. The first take goes, and the remark.
/// Only remarks about the recording count. "Say that again" is also said for weight, and "try again" or "one more time" in a demo.
extension RetakeDetector {
    private static let cues: [[String]] = ["do that again", "redo that", "redo it", "start over", "take two", "take three", "from the top"]
        .map { $0.split(separator: " ").map(String.init) }
    /// What may stand in front of a cue in the same sentence, and after it.
    private static let leads: Set<String> = ["let", "me", "lets", "let's", "ill", "i'll", "i'm", "i", "will", "gonna", "going", "to", "ok", "okay",
                                             "sorry", "wait", "no", "nope", "alright", "right", "actually", "well", "just", "yeah", "oh", "again"]
    /// More words than this after the first copy's sentence are not a remark on that sentence.
    private static let longestAside = 8

    /// The take that a remark right before token `q` gives up: the last sentence before it that starts with the same ≥ 3 words.
    static func announced(_ p: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> (Int, Int)? {
        guard toks[p].isEnglish else { return nil }
        let t0 = words[toks[p].word].start
        var q = p + 3
        while q < toks.count, words[toks[q].word].start - t0 <= options.retakeWindow {
            defer { q += 1 }
            let m = matched(p, q, toks: toks)
            guard m >= 3, let remark = remark(before: q, toks: toks, words: words, options: options), remark >= p + 3 else { continue }
            let sentenceEnd = (p..<remark).first { endsSentence(words[toks[$0].word].text) } ?? remark
            guard remark - sentenceEnd - 1 <= longestAside else { return nil }
            let closer = (p + 1..<remark).contains {
                isClauseStart($0, toks: toks, words: words, options: options) && matched($0, q, toks: toks) >= 3
            }
            return closer ? nil : (q, m)
        }
        return nil
    }

    private static func matched(_ p: Int, _ q: Int, toks: [Tok]) -> Int {
        var m = 0
        while p + m < q, q + m < toks.count, toks[p + m].norm == toks[q + m].norm { m += 1 }
        return m
    }

    /// Where the remark ending right before `q` starts. It is a sentence of its own: "If you do that again" is not one.
    private static func remark(before q: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Int? {
        guard isClauseStart(q, toks: toks, words: words, options: options) else { return nil }
        var end = q
        while end > 0, toks[end - 1].isFiller || ["ok", "okay", "so"].contains(toks[end - 1].norm) { end -= 1 }
        for cue in cues where end >= cue.count && toks[(end - cue.count)..<end].map(\.norm) == cue {
            var start = end - cue.count
            while start > 0, !isClauseStart(start, toks: toks, words: words, options: options), leads.contains(toks[start - 1].norm) { start -= 1 }
            return isClauseStart(start, toks: toks, words: words, options: options) ? start : nil
        }
        return nil
    }
}
