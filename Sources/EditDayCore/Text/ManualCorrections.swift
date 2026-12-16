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
    }

    public static let anchorTolerance = 0.25
    /// Extras key pinning an orphaned legacy correction to the engine whose word indices it uses.
    public static let engineKey = "engine"

    public static func apply(
        _ corrections: [Transcript.Correction], to transcript: WordTranscript, previousEngine: String?
    ) -> Result {
        var out = transcript
        var updated: [Transcript.Correction] = []
        var applied = 0, orphaned = 0
        for var c in corrections {
            if let index = locate(&c, in: transcript, previousEngine: previousEngine) {
                c.word = index
                out.words[index].text = c.text
                applied += 1
            } else {
                orphaned += 1
            }
            updated.append(c)
        }
        return Result(transcript: out, corrections: updated, applied: applied, orphaned: orphaned)
    }

    /// The word index `c` applies to, or nil (orphan). May upgrade/pin `c`.
    static func locate(_ c: inout Transcript.Correction, in t: WordTranscript, previousEngine: String?) -> Int? {
        if let start = c.start { return anchor(start: start, original: c.original, in: t.words) }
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
    static func anchor(start: Double, original: String?, in words: [Word]) -> Int? {
        let window = words.indices.filter { abs(words[$0].start - start) <= anchorTolerance + 1e-9 }
        func nearest(_ ids: [Int]) -> Int? { ids.min { abs(words[$0].start - start) < abs(words[$1].start - start) } }
        if let original {
            let key = TextNormalizer.normalize(original)
            if let hit = nearest(window.filter { TextNormalizer.normalize(words[$0].text) == key }) { return hit }
        }
        return nearest(window)
    }
}
