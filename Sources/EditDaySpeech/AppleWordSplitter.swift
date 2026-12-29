import EditDayCore
import Foundation

/// One attributed-string run of a SpeechTranscriber result: text plus its audio time range (seconds) if any.
struct AppleRun: Sendable, Equatable {
    var text: String
    var start: Double?
    var end: Double?
    var confidence: Double?
}

/// Splits SpeechTranscriber runs into words. A run may hold several words (its time range is then shared out
/// by character count) or a fragment of one (consecutive runs without whitespace are joined). Untimed text
/// (spaces, punctuation) attaches to the neighbouring word without changing its timing.
enum AppleWordSplitter {
    private struct Pending {
        var text = ""
        var start: Double?
        var end: Double?
        var confidences: [Double] = []
    }

    static func words(from runs: [AppleRun], language: SpeechLanguage = .english) -> [Word] {
        guard language.writesSpaces else { return unspaced(runs) }
        var words: [Word] = []
        var current = Pending()

        func flush() {
            let text = current.text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { current = Pending() }
            guard !text.isEmpty else { return }
            guard let start = current.start, let end = current.end else {
                // Untimed text (e.g. a lone punctuation run): attach to the previous word.
                if var last = words.popLast() {
                    last.text += text
                    words.append(last)
                }
                return
            }
            let conf = current.confidences.isEmpty
                ? nil : current.confidences.reduce(0, +) / Double(current.confidences.count)
            words.append(Word(text: text, start: start, end: max(end, start), confidence: conf))
        }

        for run in runs {
            for (piece, start, end) in split(run) {
                if piece.first?.isWhitespace == true { flush() }
                let core = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if !core.isEmpty {
                    current.text += core
                    if let start {
                        current.start = min(current.start ?? start, start)
                        current.end = max(current.end ?? start, end ?? start)
                        if let c = run.confidence { current.confidences.append(c) }
                    }
                }
                if piece.last?.isWhitespace == true { flush() }
            }
        }
        flush()
        return words
    }

    /// Japanese and Chinese: runs follow no word. A run without a time takes the end of the one before it.
    private static func unspaced(_ runs: [AppleRun]) -> [Word] {
        var end = 0.0
        return UnspacedWords.words(from: runs.map { run in
            let start = run.start ?? end
            end = max(start, run.end ?? start)
            return .init(text: run.text, start: start, end: end, confidence: run.confidence)
        })
    }

    /// Splits a run at whitespace into pieces that keep their surrounding whitespace, sharing the run's time
    /// range across the non-space pieces in proportion to their length.
    static func split(_ run: AppleRun) -> [(String, Double?, Double?)] {
        var pieces: [String] = []
        var buf = ""
        for ch in run.text {
            if ch.isWhitespace {
                if !buf.isEmpty, buf.last?.isWhitespace == false { pieces.append(buf); buf = "" }
                buf.append(ch)
            } else {
                buf.append(ch)
            }
        }
        if !buf.isEmpty { pieces.append(buf) }
        // Leading-whitespace-only pieces merge with the next piece so " word" stays one piece.
        var merged: [String] = []
        var carry = ""
        for p in pieces {
            if p.allSatisfy(\.isWhitespace) { carry += p; continue }
            merged.append(carry + p); carry = ""
        }
        if !carry.isEmpty {
            if merged.isEmpty { merged.append(carry) } else { merged[merged.count - 1] += carry }
        }

        guard let start = run.start, let end = run.end, merged.count > 1 else {
            return merged.map { ($0, run.start, run.end) }
        }
        let lengths = merged.map { Double(max(1, $0.trimmingCharacters(in: .whitespaces).count)) }
        let total = lengths.reduce(0, +)
        var t = start
        var out: [(String, Double?, Double?)] = []
        for (p, len) in zip(merged, lengths) {
            let next = t + (end - start) * len / total
            out.append((p, t, next))
            t = next
        }
        return out
    }
}
