import Foundation

/// Corrects recognized words against the script the talent read from.
///
/// Transcript words are aligned to script tokens globally (Needleman–Wunsch; unrelated words cost more
/// than two gaps, so retakes and off-script sentences become gaps). An aligned script word replaces the
/// transcript word only when
/// (a) it is a vocabulary term, phonetically close, and at least one adjacent aligned pair is an exact
///     match (or the normalized forms are equal and only the casing differs, e.g. "esim" → "eSIM"), or
/// (b) edit similarity ≥ 0.75 and the aligned pairs immediately before and after are exact matches.
/// Runs of ≥ 3 transcript words left unaligned (retakes) get a second, local fitting alignment and the
/// same rules, but only when ≥ 60 % of the run matches the script exactly (ad-libs stay untouched).
/// Timings, word count and indices never change: two-word merges ("e sim" → "eSIM") are not done,
/// because cutaway anchors and manual corrections address words by index; such split words are left as said.
public enum TranscriptCorrector {
    public struct Change: Sendable, Equatable {
        /// Word index in the transcript.
        public var index: Int
        public var from: String
        public var to: String
        public init(index: Int, from: String, to: String) { self.index = index; self.from = from; self.to = to }
    }

    /// Outcome of `correct`. `skippedReason` is set when correction could not run at all.
    public struct Result: Sendable, Equatable {
        public var transcript: WordTranscript
        public var changes: [Change]
        public var skippedReason: String?
        public init(transcript: WordTranscript, changes: [Change], skippedReason: String? = nil) {
            self.transcript = transcript; self.changes = changes; self.skippedReason = skippedReason
        }
    }

    public static let contextSimilarity = 0.75
    public static let tooLongReason = "transcript too long"

    public static func correct(
        _ transcript: WordTranscript, script: ParsedScript, vocabulary: Vocabulary
    ) -> Result {
        // Units: one per transcript word with a non-empty normalized form.
        var wordIndex: [Int] = []
        var tokensA: [String] = []
        for (i, w) in transcript.words.enumerated() {
            let norm = TextNormalizer.normalize(w.text)
            if !norm.isEmpty { wordIndex.append(i); tokensA.append(norm) }
        }
        let scriptTokens = TextNormalizer.surfaceTokens(script.spokenText)
        let tokensB = scriptTokens.map(\.norm)
        guard !tokensA.isEmpty, !tokensB.isEmpty else { return Result(transcript: transcript, changes: []) }
        guard let raw = TokenAligner.align(tokensA, tokensB) else {
            return Result(transcript: transcript, changes: [], skippedReason: tooLongReason)
        }
        let pairs = anchored(raw, tokensA, tokensB)
        var terms: [String: String] = [:]
        for term in vocabulary.terms {
            let key = TextNormalizer.normalize(term)
            if !key.isEmpty, terms[key] == nil { terms[key] = term }
        }
        let ctx = Context(tokensA: tokensA, tokensB: tokensB, scriptTokens: scriptTokens, terms: terms, isEnglish: transcript.spoken.isEnglish)

        var result = transcript
        var changes: [Change] = []
        func apply(_ pairs: [TokenAligner.Pair]) {
            for (a, fix) in ctx.replacements(pairs) {
                let i = wordIndex[a]
                let original = transcript.words[i].text
                let newCore: String
                switch fix {
                case let .term(term): newCore = term
                case let .scriptWord(word): newCore = matchCase(of: core(original), to: word)
                }
                let newText = rewrap(original, core: newCore)
                if newText != original, result.words[i].text == original {
                    result.words[i].text = newText
                    changes.append(Change(index: i, from: original, to: newText))
                }
            }
        }
        apply(pairs)
        // Second pass: runs of unaligned transcript tokens (retakes) are fitted anywhere in the script and
        // used only if they are near-verbatim (ad-libs stay untouched). Tokens a fit leaves unaligned are
        // fitted again (a retake can restart mid-sentence), up to `maxRetakePasses`.
        var work = unalignedRuns(pairs).filter { $0.count >= minRetakeRun }
        var pass = 0
        while !work.isEmpty, pass < maxRetakePasses {
            pass += 1
            var next: [[Int]] = []
            for run in work {
                let local = run.map { tokensA[$0] }
                guard let fit = TokenAligner.align(local, tokensB, freeEndsInB: true) else { continue }
                let remapped: [TokenAligner.Pair] = anchored(fit, local, tokensB).map {
                    switch $0 {
                    case let .both(x, y): .both(run[x], y)
                    case let .onlyA(x): .onlyA(run[x])
                    case let .onlyB(y): .onlyB(y)
                    }
                }
                let exact = remapped.filter { if case let .both(x, y) = $0 { tokensA[x] == tokensB[y] } else { false } }
                let aligned = remapped.filter { if case .both = $0 { true } else { false } }
                // Identity over the aligned part, which must itself be a real stretch of the run.
                guard aligned.count >= minRetakeRun,
                    Double(exact.count) / Double(aligned.count) >= minRetakeIdentity
                else { continue }
                apply(remapped)
                next += unalignedRuns(remapped).filter { $0.count >= minRetakeRun }
            }
            work = next
        }
        changes.sort { $0.index < $1.index }
        return Result(transcript: result, changes: changes)
    }

    static let minRetakeRun = 3
    static let minRetakeIdentity = 0.6
    static let maxRetakePasses = 3

    /// Global alignment scatters stray words onto unrelated script words it has to skip anyway
    /// ("a" = "a" three sentences earlier). Keeps only aligned stretches of ≥ 3 consecutive pairs with
    /// ≥ 2 exact matches; pairs in weaker stretches become transcript-only (and so may form a retake run).
    static func anchored(_ pairs: [TokenAligner.Pair], _ a: [String], _ b: [String]) -> [TokenAligner.Pair] {
        var out = pairs
        var k = 0
        while k < out.count {
            guard case .both = out[k] else { k += 1; continue }
            var end = k
            var exact = 0
            while end < out.count, case let .both(x, y) = out[end] {
                if a[x] == b[y] { exact += 1 }
                end += 1
            }
            if end - k < minAnchor || exact < 2 {
                for i in k..<end { if case let .both(x, _) = out[i] { out[i] = .onlyA(x) } }
            }
            k = end
        }
        return out
    }

    static let minAnchor = 3

    /// Maximal runs of transcript-only tokens in order (script-only entries in between don't break a run).
    static func unalignedRuns(_ pairs: [TokenAligner.Pair]) -> [[Int]] {
        var runs: [[Int]] = []
        var current: [Int] = []
        for pair in pairs {
            switch pair {
            case let .onlyA(a): current.append(a)
            case .onlyB: continue
            case .both: if !current.isEmpty { runs.append(current); current = [] }
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// Replacement rules over one alignment.
    struct Context {
        let tokensA: [String]
        let tokensB: [String]
        let scriptTokens: [TextNormalizer.Token]
        let terms: [String: String]
        /// Which letters sound alike is only known for English.
        let isEnglish: Bool

        func isClose(_ said: String, _ written: String) -> Bool {
            isEnglish ? Phonetic.isClose(said, written) : Phonetic.editSimilarity(said, written) >= contextSimilarity
        }

        /// (transcript token index, fix) for every pair the rules accept.
        func replacements(_ pairs: [TokenAligner.Pair]) -> [(Int, Fix)] {
            func isExact(_ k: Int) -> Bool {
                guard pairs.indices.contains(k), case let .both(a, b) = pairs[k] else { return false }
                return tokensA[a] == tokensB[b]
            }
            func letters(_ a: Int) -> String { tokensA[a].filter { $0.isLetter || $0.isNumber } }
            /// True when `said` looks like half of a word split by the recognizer ("e sim" vs "eSIM",
            /// "one way" vs "one-way"): `said` plus the transcript word before or after it spells the script
            /// word. Uses transcript adjacency, not neighbouring pairs: the traceback can interleave script-only
            /// entries (`.both(one, one-way)`, `.onlyB(function)`, `.onlyA(way)`).
            func isSplitWord(_ a: Int, _ written: String) -> Bool {
                let target = written.filter { $0.isLetter || $0.isNumber }
                let core = letters(a)
                if tokensA.indices.contains(a - 1),
                    Phonetic.editSimilarity(letters(a - 1) + core, target) >= contextSimilarity
                { return true }
                if tokensA.indices.contains(a + 1),
                    Phonetic.editSimilarity(core + letters(a + 1), target) >= contextSimilarity
                { return true }
                return false
            }
            var out: [(Int, Fix)] = []
            for (k, pair) in pairs.enumerated() {
                guard case let .both(a, b) = pair else { continue }
                let said = tokensA[a], written = tokensB[b]
                if let term = terms[written] {
                    if said == written {
                        if term.contains(where: \.isUppercase) { out.append((a, .term(term))) }
                    } else if isClose(said, written), isExact(k - 1) || isExact(k + 1),
                        !isSplitWord(a, written)
                    {
                        out.append((a, .term(term)))
                    }
                } else if said != written, Phonetic.editSimilarity(said, written) >= contextSimilarity,
                    isExact(k - 1), isExact(k + 1), !isSplitWord(a, written)
                {
                    out.append((a, .scriptWord(scriptTokens[b].surface.lowercased())))
                }
            }
            return out
        }
    }

    /// A replacement: a vocabulary term (exact casing) or a script word (adapted to the said word's case).
    enum Fix { case term(String), scriptWord(String) }

    // MARK: - Text shape

    /// The word without outer punctuation.
    static func core(_ text: String) -> String { TextNormalizer.trimOuterPunctuation(text) }

    /// Replaces the core of `text`, keeping its leading/trailing punctuation.
    static func rewrap(_ text: String, core newCore: String) -> String {
        let keep: (Character) -> Bool = { $0.isLetter || $0.isNumber || TextNormalizer.superscripts[$0] != nil }
        guard let first = text.firstIndex(where: keep), let last = text.lastIndex(where: keep) else { return newCore }
        return String(text[..<first]) + newCore + String(text[text.index(after: last)...])
    }

    /// Applies the case pattern of `model` (ALL CAPS, Capitalized, lower) to `word`.
    static func matchCase(of model: String, to word: String) -> String {
        let letters = model.filter(\.isLetter)
        if letters.count > 1, letters.allSatisfy(\.isUppercase) { return word.uppercased() }
        if let f = letters.first, f.isUppercase { return word.prefix(1).uppercased() + word.dropFirst() }
        return word
    }
}
