import Foundation

/// Applies manual word corrections (`project.json` → `transcript.corrections`) to a transcript.
///
/// Word indices differ between engines, so a correction is located by time and text, not by index:
/// - With `start`: the word starting within `anchorTolerance` of it whose normalized text equals `original`
///   (nearest such word), else the nearest word in that window. `word` is updated to the anchored index.
/// - Legacy (no `start`): applied by index only to the engine it was made on (`extras["engine"]`, else the
///   engine the project transcript had before this rebuild), and only if `original` (when set) still matches.
///   An applied legacy correction is upgraded with `original`/`start`, so it is time-anchored from then on.
/// Corrections that can't be placed are "orphaned": kept unchanged (a legacy one is pinned to its engine
/// via `extras["engine"]`) but not applied. Corrections are never dropped.
public enum ManualCorrections {
    public struct Result: Sendable, Equatable {
        public var transcript: WordTranscript
        /// Every input correction, in order, with re-anchored indices / upgraded fields.
        public var corrections: [Transcript.Correction]
        public var applied: Int
        public var orphaned: Int
        /// What was applied, for the `derived/words.manual.json` marker (`original` = the text before).
        public var appliedList: [AppliedCorrection] = []
    }

    public static let anchorTolerance = 0.25
    /// Extras key pinning an orphaned legacy correction to the engine whose word indices it uses.
    public static let engineKey = "engine"
    /// Extras key naming the source the corrected word belongs to: with several clips, times alone are ambiguous.
    public static let sourceKey = "source"

    /// Extras key naming the language a correction was made in, set when another one is heard. "teh → the" has no place in Finnish.
    public static let languageKey = "language"

    /// `corrections` made on `old`, marked as such when `new` is in another language, so that they wait instead of landing on its words.
    public static func kept(_ corrections: [Transcript.Correction], from old: WordTranscript?, for new: WordTranscript) -> [Transcript.Correction] {
        guard let old, old.spoken.base != new.spoken.base else { return corrections }
        return corrections.map { c in
            var c = c
            if c.extras[languageKey] == nil { c.extras[languageKey] = .string(old.spoken.code) }
            return c
        }
    }

    static func fits(_ c: Transcript.Correction, _ t: WordTranscript) -> Bool {
        guard let language = c.extras[languageKey]?.stringValue else { return true }
        return SpeechLanguage(stored: language).base == t.spoken.base
    }

    public static func apply(
        _ corrections: [Transcript.Correction], to transcript: WordTranscript, previousEngine: String?
    ) -> Result {
        var out = transcript
        var updated: [Transcript.Correction] = []
        var applied = 0, orphaned = 0
        var list: [AppliedCorrection] = []
        for var c in corrections {
            if let index = locate(&c, in: transcript, previousEngine: previousEngine) {
                c.word = index
                list.append(AppliedCorrection(word: index, start: transcript.words[index].start,
                                              original: transcript.words[index].text, text: c.text,
                                              source: transcript.words[index].source))
                out.words[index].text = c.text
                applied += 1
            } else {
                orphaned += 1
            }
            updated.append(c)
        }
        return Result(transcript: out, corrections: updated, applied: applied, orphaned: orphaned, appliedList: list)
    }

    /// The word index `c` applies to, or nil (orphan). May upgrade/pin `c`.
    static func locate(_ c: inout Transcript.Correction, in t: WordTranscript, previousEngine: String?) -> Int? {
        guard fits(c, t) else { return nil }
        if let start = c.start { return anchor(start: start, original: c.original, source: c.extras[sourceKey]?.stringValue, in: t) }
        let engine = c.extras[engineKey]?.stringValue ?? previousEngine
        let originalMatches = c.original.map { o in
            t.words.indices.contains(c.word) && TextNormalizer.normalize(o) == TextNormalizer.normalize(t.words[c.word].text)
        } ?? true
        guard engine == t.engine, t.words.indices.contains(c.word), originalMatches else {
            if c.extras[engineKey] == nil, let engine { c.extras[engineKey] = .string(engine) }
            return nil
        }
        c.original = t.words[c.word].text
        c.start = t.words[c.word].start
        c.extras[engineKey] = nil
        return c.word
    }

    /// Nearest word within the tolerance, preferring words whose normalized text equals `original`.
    /// `source` limits the search to that clip's words. Without one, words that name their own clip need the same text.
    static func anchor(start: Double, original: String?, source: String?, in t: WordTranscript) -> Int? {
        let words = t.words
        let window = words.indices.filter {
            abs(words[$0].start - start) <= anchorTolerance + 1e-9
                && (source == nil || (words[$0].source ?? t.source) == nil || (words[$0].source ?? t.source) == source)
        }
        func nearest(_ ids: [Int]) -> Int? { ids.min { abs(words[$0].start - start) < abs(words[$1].start - start) } }
        if let original {
            let key = TextNormalizer.normalize(original)
            if let hit = nearest(window.filter { TextNormalizer.normalize(words[$0].text) == key }) { return hit }
        }
        if source == nil, window.contains(where: { words[$0].source != nil }) { return nil }
        return nearest(window)
    }
}

/// One correction as it was baked into `derived/words.json` (the `derived/words.manual.json` marker).
/// `original` is the word's text before the correction; `start` locates the word.
public struct AppliedCorrection: Codable, Sendable, Equatable {
    public var word: Int
    public var start: Double
    public var original: String
    public var text: String
    public var source: String?

    public init(word: Int, start: Double, original: String, text: String, source: String? = nil) {
        self.word = word; self.start = start; self.original = original; self.text = text; self.source = source
    }
}

extension ManualCorrections {
    /// `c` with the text of word `word` (of `t`, the current `words.json`) set to `text`.
    /// - A correction the word is showing (same text, anchored within `anchorTolerance`, nearest) keeps its `original`/`start` (the real pre-edit text) and gets the new
    ///   `text`; setting it back to its `original` removes it.
    /// - Otherwise a time-anchored correction (`start` + `original` from `t`) is appended.
    /// Unknown words and unchanged text return `c` unchanged.
    public static func upsert(_ c: [Transcript.Correction], word: Int, text: String,
                              in t: WordTranscript) -> [Transcript.Correction] {
        guard t.words.indices.contains(word) else { return c }
        let w = t.words[word]
        var out = c
        // The correction the word is showing: same text, anchored to this word (nearest start; legacy: index).
        let showing = out.indices.filter { i in
            guard out[i].text == w.text, fits(out[i], t) else { return false }
            guard let start = out[i].start else { return out[i].word == word }
            if let source = out[i].extras[sourceKey]?.stringValue, let mine = w.source ?? t.source, source != mine { return false }
            return abs(start - w.start) <= anchorTolerance + 1e-9
        }
        if let i = showing.min(by: { a, b in
            abs((out[a].start ?? w.start) - w.start) < abs((out[b].start ?? w.start) - w.start)
        }) {
            if let original = out[i].original, original == text {
                out.remove(at: i)
            } else {
                out[i].text = text
                out[i].word = word
                if out[i].start == nil { out[i].start = w.start }
            }
            return out
        }
        guard w.text != text else { return c }
        out.append(Transcript.Correction(word: word, text: text, original: w.text, start: w.start,
                                         extras: w.source.map { [sourceKey: .string($0)] } ?? [:]))
        return out
    }

    /// Makes `t` (the current `words.json`, with `applied` baked in) carry exactly `corrections`.
    /// - Every applied entry whose word still shows its `text` is reverted to `original` (on a scratch copy);
    ///   each correction is then located on that copy the way `apply` does and its text set.
    /// - Only `.text` ever changes (timings and other fields are copied through), and words that neither an
    ///   applied entry nor a correction touch are never rewritten.
    /// `changed` is true when the transcript or the applied list differs from the input.
    public static func reconcile(_ t: WordTranscript, applied: [AppliedCorrection],
                                 corrections: [Transcript.Correction])
        -> (transcript: WordTranscript, applied: [AppliedCorrection], changed: Bool)
    {
        var base = t
        for a in applied.reversed() {
            guard let i = appliedIndex(a, in: base), base.words[i].text == a.text else { continue }
            base.words[i].text = a.original
        }
        var out = base
        var list: [AppliedCorrection] = []
        for correction in corrections {
            var c = correction
            guard let i = locate(&c, in: base, previousEngine: t.engine) else { continue }
            list.append(AppliedCorrection(word: i, start: base.words[i].start, original: base.words[i].text, text: c.text,
                                          source: base.words[i].source))
            out.words[i].text = c.text
        }
        return (out, list, out != t || list != applied)
    }

    /// The marker a legacy project (no `words.manual.json`) implies: every current correction counts as applied
    /// where its word in `t` shows its text.
    public static func assumedApplied(_ t: WordTranscript, corrections: [Transcript.Correction]) -> [AppliedCorrection] {
        corrections.compactMap { correction in
            var c = correction
            guard fits(c, t) else { return nil }
            let index: Int?
            if let start = c.start {
                index = anchor(start: start, original: c.text, source: c.extras[sourceKey]?.stringValue, in: t)
            } else {
                index = locate(&c, in: t, previousEngine: t.engine)
            }
            guard let i = index, t.words[i].text == correction.text else { return nil }
            return AppliedCorrection(word: i, start: t.words[i].start, original: correction.original ?? t.words[i].text,
                                     text: correction.text, source: t.words[i].source)
        }
    }

    /// Where an applied entry sits: its recorded index when that word still starts at `start`, else by time.
    static func appliedIndex(_ a: AppliedCorrection, in t: WordTranscript) -> Int? {
        if t.words.indices.contains(a.word), abs(t.words[a.word].start - a.start) < 1e-6,
           t.words[a.word].source == a.source { return a.word }
        return anchor(start: a.start, original: a.text, source: a.source, in: t)
    }
}
