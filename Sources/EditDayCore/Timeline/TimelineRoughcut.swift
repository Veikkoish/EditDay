import Foundation

/// A rough cut of an edited timeline, for a transcript of what that timeline plays (`TimelineTranscript`).
///
/// `Roughcut` decides what goes, in timeline time, so it sees retakes and pauses across clips and recordings. Clips keep
/// their settings and overlays stay with their footage, as after cutting words. Clips nobody speaks in are never touched.
public enum TimelineRoughcut {
    public struct Plan: Sendable, Equatable {
        /// Timeline ranges to remove, in order, each inside one clip.
        public var removed: [Removal]
        /// The words as they play, and the retakes among them (indices into `words`).
        public var words: [Word]
        public var retakes: [RetakeInfo]
        public var silenceDetectorUnreliable: Bool
    }

    /// `silences` are in source time, per source id.
    public static func plan(words: WordTranscript, cuts: [Cut], silences: [String: [ClosedRange<Double>]],
                            options: RoughcutOptions = .default) -> Plan {
        let map = TimelineMap(cuts: cuts)
        var spoken = Set<Int>(), played: [Word] = []
        for word in words.words {
            guard let source = word.source ?? words.source,
                  let index = map.entryIndex(forSource: source, time: (word.start + word.end) / 2) else { continue }
            let entry = map.entries[index]
            spoken.insert(index)
            var word = word
            (word.start, word.end) = (entry.output(atSource: word.start), entry.output(atSource: word.end))
            played.append(word)
        }
        played.sort { $0.start < $1.start }
        guard !played.isEmpty else { return Plan(removed: [], words: [], retakes: [], silenceDetectorUnreliable: false) }

        var quiet: [ClosedRange<Double>] = []
        for index in spoken.sorted() {
            let entry = map.entries[index]
            for silence in silences[entry.sourceId] ?? []
            where silence.lowerBound < entry.sourceOut && silence.upperBound > entry.sourceIn {
                let range = entry.output(atSource: silence.lowerBound)...entry.output(atSource: silence.upperBound)
                // A pause that goes on in the next clip is one pause.
                if let last = quiet.last, range.lowerBound - last.upperBound < 0.02 {
                    quiet[quiet.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
                } else { quiet.append(range) }
            }
        }
        let result = Roughcut.plan(words: played, silences: quiet, sourceId: "", sourceDuration: map.duration, options: options)
        let removed = result.removed.flatMap { removal in
            spoken.sorted().compactMap { index -> Removal? in
                let entry = map.entries[index]
                let start = max(removal.start, entry.outputStart), end = min(removal.end, entry.outputEnd)
                return end - start > CutEditor.sliver ? Removal(start: start, end: end, reason: removal.reason) : nil
            }
        }
        return Plan(removed: removed, words: played, retakes: result.retakes,
                    silenceDetectorUnreliable: result.silenceDetectorUnreliable)
    }

    /// Removes the planned ranges; later clips and everything on top of them move up.
    public static func apply(_ removed: [Removal], to project: inout Project) {
        let before = project, cuts = TimelineBuilder.effectiveCuts(project)
        var kept = cuts
        // Last first, so earlier times still mean the same.
        for range in removed.reversed() { kept = CutEditor.removeOutputRange(range.start...range.end, cuts: kept) }
        project.cuts = CutEditor.keepingGaps(kept, from: cuts)
        for range in removed.reversed() { PrecisionPicture.ripple(&project, range.start..<range.end, adjustSections: false) }
        ExtractedSound.follow(&project, from: before)
        project.remapSections(from: before)
    }
}
