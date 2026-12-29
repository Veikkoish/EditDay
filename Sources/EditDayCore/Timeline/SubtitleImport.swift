import Foundation

/// Subtitles from a file on the edited timeline: as the captions, or beside them as a translation. No new fields in `project.json`.
/// Imported captions are manual cards; while there is one, only they are shown (`TimelineBuilder`). Nothing else is changed,
/// so taking them away brings back what was there, also after the speech was transcribed again.
public enum SubtitleImport {
    /// `origin` of an imported caption. It stays with a caption that is moved or split.
    public static let origin = "srt"

    public struct Fit: Equatable, Sendable {
        public var cues: [SubtitleParser.Cue]
        /// Ended where the video ends.
        public var shortened = 0
        /// Started after it.
        public var pastEnd = 0
    }

    public static func fit(_ cues: [SubtitleParser.Cue], duration: Double) -> Fit {
        var out = Fit(cues: [])
        for var cue in cues {
            guard cue.start < duration - 0.001 else { out.pastEnd += 1; continue }
            if cue.end > duration {
                if cue.end - duration > 0.05 { out.shortened += 1 }
                cue.end = duration
            }
            out.cues.append(cue)
        }
        return out
    }

    /// The cues are what is shown from now on, instead of an earlier file too.
    public static func replace(_ cues: [SubtitleParser.Cue], project: inout Project, id: () -> String) {
        restoreAutomatic(&project)
        project.captions.manual += cues.map { cue in
            var caption = RenderTimeline.Caption(text: cue.text, start: cue.start, end: cue.end)
            caption.identity = id()
            caption.origin = origin
            caption.manual = true
            return caption
        }
        project.captions.shown = nil
    }

    public static func isImported(_ caption: RenderTimeline.Caption) -> Bool { caption.origin == origin }

    public static func hasImported(_ project: Project) -> Bool { project.captions.manual.contains(where: isImported) }

    /// The captions as they were before a file was imported.
    public static func restoreAutomatic(_ project: inout Project) { project.captions.manual.removeAll(where: isImported) }

    /// What is as wide as this fits on one line at the size captions are drawn in: 24 upright, more in wider shapes.
    static func lineWidth(_ format: Format) -> Double {
        min(Double(Subtitles.lineLength), 24 * Double(format.width) / Double(max(1, format.height)) * 16 / 9)
    }
    static let maxLines = 6

    /// A subtitle line is much longer than a caption card: it goes on several lines of about the same length, rather than
    /// being shrunk until it cannot be read.
    static func wrapped(_ text: String, width: Double = 24) -> String {
        var rest = TextPieces.split(text), lines: [String] = []
        var left = min(maxLines, Int((Double(TextPieces.width(text)) / width).rounded(.up)))
        while left > 1, rest.count > 1 {
            let target = Double(TextPieces.width(TextPieces.join(rest[...]))) / Double(left)
            var count = 1
            // No line begins with a piece that belongs to the word before it.
            while count < rest.count, TextPieces.clings(rest[count])
                    || abs(Double(TextPieces.width(TextPieces.join(rest[...count]))) - target) <= abs(Double(TextPieces.width(TextPieces.join(rest[..<count]))) - target) {
                count += 1
            }
            lines.append(TextPieces.join(rest[..<count]))
            rest.removeFirst(count)
            left -= 1
        }
        if !rest.isEmpty { lines.append(TextPieces.join(rest[...])) }
        return lines.count > 1 ? lines.joined(separator: "\n") : text
    }

    public static func unwrapped(_ text: String) -> String {
        TextPieces.join(text.split(whereSeparator: \.isNewline).map(String.init))
    }

    public struct Texts: Equatable, Sendable {
        /// By unit index, as `CaptionTranslations.set` takes them.
        public var texts: [Int: String]
        /// Cues said when no caption is.
        public var unplaced: Int
        /// Captions that no cue covers.
        public var untranslated: Int
    }

    /// Each cue goes to the caption it shares the most time with; a caption that a neighbour's cue also covers keeps that text.
    public static func translation(_ cues: [SubtitleParser.Cue], units: [CaptionTranslations.Unit], detailed: TimelineBuilder.Detailed) -> Texts {
        let owners = CaptionTranslations.owners(detailed), captions = detailed.timeline.captions
        let spans = units.map { unit -> (Double, Double) in
            let own = owners.indices.filter { owners[$0] == unit.index }.map { captions[$0] }
            return (captions[unit.index].start, own.map(\.end).max() ?? captions[unit.index].end)
        }
        func shared(_ cue: SubtitleParser.Cue, _ span: (Double, Double)) -> Double { min(cue.end, span.1) - max(cue.start, span.0) }
        var texts: [Int: [String]] = [:], unplaced = 0
        for cue in cues {
            var best: (unit: Int, time: Double)?
            for (n, span) in spans.enumerated() where shared(cue, span) > (best?.time ?? 0.001) { best = (n, shared(cue, span)) }
            if let best { texts[best.unit, default: []].append(cue.text) } else { unplaced += 1 }
        }
        var out: [Int: String] = [:], covering: [SubtitleParser.Cue] = [], untranslated = 0
        for (n, unit) in units.enumerated() {
            if let own = texts[n] {
                out[unit.index] = wrapped(TextPieces.join(own))
                covering = cues.filter { shared($0, spans[n]) > 0.001 }
            } else if covering.contains(where: { shared($0, spans[n]) > (spans[n].1 - spans[n].0) / 2 }) {
                out[unit.index] = ""
            } else {
                untranslated += 1
                covering = []
            }
        }
        return Texts(texts: out, unplaced: unplaced, untranslated: untranslated)
    }
}
