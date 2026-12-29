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
/// - **Restart after a full stop**: speech recognition also ends an abandoned sentence with a full stop. When the later copy
///   repeats the whole attempt after a pause and goes straight on, the attempt is dropped if it has ≥ 5 tokens, or ≥ 3 and ends
///   in a word no sentence ends in ("the", "of", …). "Never give up. Never give up on your dreams." stays.
/// - **Restart with more words**: as above, but up to three words were added on the way; needs ≥ 6 tokens (`saysMoreInstead`).
/// - **Announced**: "Let me do that again" right before the later copy (`RetakeCue`).
/// - **Parallel lines** ("I tried it once. I tried it twice.") differ in their last word and only pause in between: both stay.
/// - **Lists** ("one is for the old phones, one is for the new phones") stay when nobody paused.
/// - **Restart inside a sentence** ("I opened the back of the | the back of the phone"), also when recognition wrote no punctuation:
///   ≥ 4 words (3 when they leave it hanging) said again exactly, right after a pause, and then going straight on.
/// The earlier attempt is dropped from its first token (with an "um" right before it) to just before the later copy; scanning resumes
/// at the later copy so chained retakes ("A, A, A …") keep only the last.
///
/// Repeated words and pauses count in every language with spaces between its words. The rules about what a word means (hanging words,
/// stutters, announcements) are for English alone; elsewhere they are left out, so fewer retakes are found, not wrong ones.
enum RetakeDetector {
    static let breakEnders = TextPieces.breaks.union(["…"])
    static let sentenceEnders = TextPieces.sentenceEnders.subtracting(["…"])
    /// Words that leave a sentence hanging.
    static let dangling: Set<String> = ["the", "a", "an", "of", "and", "or", "but", "if", "because", "with", "from", "into", "my", "your",
                                        "our", "their", "its", "every", "than", "as", "when", "while", "which", "whose"]

    /// Small words that people say twice while thinking.
    private static let stuttered: Set<String> = ["the", "a", "an", "to", "of", "in", "on", "and", "i", "it", "is", "we", "my"]

    struct Tok {
        var word: Int
        var norm: String
        /// A sound made while thinking.
        var isFiller = false
        /// Rules about its meaning apply.
        var isEnglish = true
    }

    static func detect(_ words: [Word], options: RoughcutOptions) -> [RetakeInfo] {
        guard options.language.findsRetakes else { return [] }
        let english = options.language.isEnglish, fillers = options.language.hesitations
        var toks: [Tok] = []
        for i in words.indices {
            let n = TextNormalizer.normalize(words[i].text)
            if n.isEmpty { continue }
            // "The the field" is "the field" with a stutter. After a pause it is a restart.
            if english, stuttered.contains(n), let last = toks.last, last.norm == n, last.word == i - 1, words[i].start - words[i - 1].end <= 0.1,
               words[i - 1].text.last?.isPunctuation == false { continue }
            toks.append(Tok(word: i, norm: n, isFiller: fillers.contains(n), isEnglish: english))
        }
        var found: [RetakeInfo] = []
        var p = 0
        while p < toks.count {
            let copy = isClauseStart(p, toks: toks, words: words, options: options)
                ? laterCopy(of: p, toks: toks, words: words, options: options) ?? announced(p, toks: toks, words: words, options: options)
                : restartInside(p, toks: toks, words: words, options: options)
            if let (q, m) = copy {
                var from = p
                let handled = found.last?.droppedWords.upperBound ?? -1
                while from > 0, toks[from - 1].word > handled, toks[from - 1].isFiller { from -= 1 }
                let dropFirst = toks[from].word, dropLast = toks[q].word - 1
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
        if prev.isFiller { return true }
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
            if restartsAfterStop(p, q, matched: m, toks: toks, words: words, options: options)
                || saysSentenceAgain(p, q, matched: m, toks: toks, words: words, options: options)
                || saysMoreInstead(p, q, matched: m, toks: toks, words: words, options: options) { return (q, m) }
            guard !hasSentenceEnd(from: toks[p].word, to: toks[q].word - 1, words: words),
                  isIncomplete(p, q, matched: m, toks: toks, words: words, options: options) else { continue }
            if p + m == q {
                if longMatch { return (q, m) }
                continue
            }
            guard attemptLen - m <= 12, !isParallel(p, q, matched: m, toks: toks, words: words),
                  !isList(p, q, matched: m, toks: toks, words: words, options: options), breaksOff(before: q, toks: toks, words: words, options: options) else { continue }
            return (q, m)
        }
        return nil
    }

    /// A restart from the middle of a sentence, or where nothing shows that a new one began.
    static func restartInside(_ p: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> (Int, Int)? {
        let t0 = words[toks[p].word].start
        var q = p + 3
        while q < toks.count, words[toks[q].word].start - t0 <= options.retakeWindow, !endsSentence(words[toks[q - 1].word].text) {
            defer { q += 1 }
            let m = q - p
            guard words[toks[q].word].start - words[toks[q - 1].word].end > options.retakePause, q + m < toks.count, m >= 4 || hangs(p, q, toks: toks),
                  (0..<m).allSatisfy({ toks[p + $0].norm == toks[q + $0].norm }),
                  words[toks[q + m].word].start - words[toks[q + m - 1].word].end <= options.retakePause else { continue }
            return (q, m)
        }
        return nil
    }

    static func restartsAfterStop(_ p: Int, _ q: Int, matched m: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        guard p + m == q, q + m < toks.count, m >= 5 || m >= 3 && hangs(p, q, toks: toks) else { return false }
        func pause(before k: Int) -> Bool { words[toks[k].word].start - words[toks[k - 1].word].end > options.retakePause }
        // Finished questions and exclamations are meant; so is a sentence inside the attempt.
        if pause(before: q + m) {
            // The repeat was given up at the same word: then it counts if the next one goes on.
            guard pause(before: q), q + 2 * m <= toks.count, (0..<m).allSatisfy({ toks[q + $0].norm == toks[q + m + $0].norm }),
                  !hasSentenceEnd(from: toks[p].word, to: toks[q - 1].word - 1, words: words) else { return false }
            return restartsAfterStop(q, q + m, matched: m, toks: toks, words: words, options: options)
        }
        let last = words[toks[q - 1].word].text
        // "The hard part is the alignment. If the": given up in its second sentence.
        let secondSentence = hasSentenceEnd(from: toks[p].word, to: toks[q - 1].word - 1, words: words)
        let givenUp = hangs(p, q, toks: toks) || secondSentence && !endsSentence(last)
        // Recognition writes "if the | the hard part" with one "the", in front of the pause.
        guard pause(before: q) || givenUp && m >= 5 && pause(before: q + 1), givenUp || !secondSentence && (last.hasSuffix(".") || breaks(last)) else { return false }
        // "It works. It works. And …": the repeat is a finished sentence too.
        return givenUp || !endsSentence(words[toks[q + m - 1].word].text)
    }

    /// "The hard part is the alignment. If the | The hard part is the alignment. …": given up in the second sentence, then the first
    /// one said again in full. What follows does not matter, recognition may have missed its first words.
    static func saysSentenceAgain(_ p: Int, _ q: Int, matched m: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        m >= 5 && p + m < q && hangs(p + m, q, toks: toks) && endsSentence(words[toks[p + m - 1].word].text)
            && endsSentence(words[toks[q + m - 1].word].text) && !hasSentenceEnd(from: toks[p + m].word, to: toks[q].word - 1, words: words)
            && words[toks[q].word].start - words[toks[q - 1].word].end > options.retakePause
    }

    /// "That is why the back of the. | That is why the whole back of the phone gets warm.": every word of an attempt that stopped
    /// inside a phrase, again in the same order after a pause, with up to three more in between, and then going straight on.
    static func saysMoreInstead(_ p: Int, _ q: Int, matched m: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        let last = words[toks[q - 1].word].text
        guard m >= 3, q - p >= 6, hangs(p, q, toks: toks), last.hasSuffix(".") || breaks(last), !hasSentenceEnd(from: toks[p].word, to: toks[q - 1].word - 1, words: words),
              words[toks[q].word].start - words[toks[q - 1].word].end > options.retakePause else { return false }
        var k = q
        for attempt in p..<q {
            while k < toks.count, toks[k].norm != toks[attempt].norm {
                guard !endsSentence(words[toks[k].word].text) else { return false }
                k += 1
            }
            k += 1
            guard k < toks.count, k - q <= attempt - p + 4, !endsSentence(words[toks[k - 1].word].text) else { return false }
        }
        return words[toks[k].word].start - words[toks[k - 1].word].end <= options.retakePause
    }

    /// The attempt [p, q) ends in a word that needs more after it. "The reason is" does, "here it is" does not.
    static func hangs(_ p: Int, _ q: Int, toks: [Tok]) -> Bool {
        guard toks[q - 1].isEnglish else { return false }
        let last = toks[q - 1].norm
        // "They love being" needs more, "a human being" and "for the time being" do not.
        if last == "being" { return q - 2 >= p && !["human", "living", "well", "time"].contains(toks[q - 2].norm) }
        guard ["is", "are", "was", "were"].contains(last) else { return dangling.contains(last) }
        let subject = q - 2 >= p ? toks[q - 2].norm : ""
        return !["it", "he", "she", "they", "we", "you", "i", "this", "that", "these", "those", "there", "here"].contains(subject)
    }

    static func isParallel(_ p: Int, _ q: Int, matched m: Int, toks: [Tok], words: [Word]) -> Bool {
        guard m == q - p - 1, q + m < toks.count, !toks[q - 1].isFiller,
              !breaks(words[toks[q - 1].word].text), !breaks(words[toks[q].word - 1].text) else { return false }
        // "We need to mak … we need to make": a word broken off.
        return !toks[q + m].norm.hasPrefix(toks[q - 1].norm) && !hangs(p, q, toks: toks)
    }

    /// "One coil is for the old phones, one coil is for the new phones, and …": finished clauses with a comma, said without stopping.
    static func isList(_ p: Int, _ q: Int, matched m: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        let last = words[toks[q - 1].word]
        return last.text.hasSuffix(",") && words[toks[q].word].start - last.end <= options.retakePause && m >= 3
            && !toks[q - 1].isFiller && !hangs(p, q, toks: toks)
    }

    /// Ends in a comma, a dash or trailing dots ("..." is how Whisper writes them).
    static func breaks(_ text: String) -> Bool { text.last.map { breakEnders.contains($0) } ?? false || text.hasSuffix("..") }

    static func endsSentence(_ text: String) -> Bool {
        // "「すごい！」": the quotation ends the sentence too.
        let last = text.last.map { "」』）".contains($0) } == true ? text.last { !"」』）".contains($0) } : text.last
        return last.map { sentenceEnders.contains($0) } ?? false && !text.hasSuffix("..")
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
    static func isIncomplete(_ p: Int, _ q: Int, matched m: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        let attemptLen = q - p
        if m >= 4, hangs(p, q, toks: toks), words[toks[q].word].start - words[toks[q - 1].word].end > options.retakePause { return true }
        let laterLen = clauseLength(from: q, limit: attemptLen + 2, matched: m, toks: toks, words: words, options: options)
        guard attemptLen < laterLen else { return false }
        if laterLen >= attemptLen + 2 { return true }
        let last = toks[q - 1]
        // All of it again, word for word, then the missing word and the full stop that the attempt did not get.
        if m >= 5, p + m == q, words[toks[q].word].start - words[last.word].end > 0.15, words[last.word].text.last?.isPunctuation == false, endsSentence(words[toks[q + laterLen - 1].word].text) { return true }
        if last.isFiller { return true }
        return breaks(words[last.word].text) || breaks(words[toks[q].word - 1].text)
    }

    /// Tokens from `q` up to and including the first sentence end, stopping before a pause > `retakePause`
    /// (or at the end of the words); counting stops at `limit`. A pause inside the `matched` words is only rough word timing.
    static func clauseLength(from q: Int, limit: Int, matched: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Int {
        var n = 0
        var k = q
        while k < toks.count, n < limit {
            if k >= q + max(matched, 1), words[toks[k].word].start - words[toks[k - 1].word].end > options.retakePause { break }
            n += 1
            if endsSentence(words[toks[k].word].text) { break }
            k += 1
        }
        return n
    }

    static func breaksOff(before q: Int, toks: [Tok], words: [Word], options: RoughcutOptions) -> Bool {
        let last = toks[q - 1]
        if breaks(words[toks[q].word - 1].text) || breaks(words[last.word].text) { return true }
        if last.isFiller { return true }
        return words[toks[q].word].start - words[last.word].end > options.retakePause
    }

    static func hasSentenceEnd(from a: Int, to b: Int, words: [Word]) -> Bool {
        guard a <= b else { return false }
        return words[a...b].contains { endsSentence($0.text) }
    }
}
