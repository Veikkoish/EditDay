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

    /// Leaves clips alone whose words are said by something else, such as a voice-over: cutting the picture under it would
    /// leave the voice whole and move everything after it out of step.
    public static func plan(words: WordTranscript, project: Project, silences: [String: [ClosedRange<Double>]],
                            options: RoughcutOptions = .default) -> Plan {
        plan(words: words, cuts: TimelineBuilder.effectiveCuts(project), silences: silences, options: options,
             untouched: spokenOver(words: words, project: project, silences: silences))
    }

    /// `silences` are in source time, per source id. `untouched`: ids of clips to leave whole.
    public static func plan(words: WordTranscript, cuts: [Cut], silences: [String: [ClosedRange<Double>]],
                            options: RoughcutOptions = .default, untouched: Set<String> = []) -> Plan {
        let map = TimelineMap(cuts: cuts)
        var spoken = Set<Int>(), played: [Word] = []
        for word in words.words {
            guard let source = word.source ?? words.source,
                  let index = map.entryIndex(forSource: source, time: (word.start + word.end) / 2),
                  !untouched.contains(map.entries[index].cutID) else { continue }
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
        let repeats = repeatedSpeech(words: words, map: map, played: played, options: options)
        let removed = result.removed.flatMap { removal in
            spoken.sorted().compactMap { index -> Removal? in
                let entry = map.entries[index]
                let start = max(removal.start, entry.outputStart), end = min(removal.end, entry.outputEnd)
                return end - start > CutEditor.sliver ? Removal(start: start, end: end, reason: removal.reason) : nil
            }
        }
        .flatMap { without(repeats, in: $0) }
        return Plan(removed: removed, words: played, retakes: result.retakes,
                    silenceDetectorUnreliable: result.silenceDetectorUnreliable)
    }

    /// Clips under sound of its own (not a microphone linked to the recording, not sound taken out of the clip) that cannot
    /// have said their words: the camera is muted or was quiet at the time, or nothing is known about its sound.
    static func spokenOver(words: WordTranscript, project: Project, silences: [String: [ClosedRange<Double>]]) -> Set<String> {
        let cuts = TimelineBuilder.effectiveCuts(project), map = TimelineMap(cuts: cuts), tracks = project.audioMix?.tracks ?? []
        let linked = Set(tracks.compactMap(\.referenceSource))
        let free = tracks.filter { $0.referenceSource == nil && !$0.level.muted && !ExtractedSound.sits($0, on: map) }
        guard !free.isEmpty else { return [] }
        let muted = Set(cuts.filter { $0.includeAudio == false }.map(\.id))
        var said: [Int: [Word]] = [:]
        for word in words.words {
            guard let source = word.source ?? words.source,
                  let index = map.entryIndex(forSource: source, time: (word.start + word.end) / 2) else { continue }
            said[index, default: []].append(word)
        }
        var out = Set<String>()
        for (index, spoken) in said {
            let entry = map.entries[index], quiet = silences[entry.sourceId] ?? []
            guard !linked.contains(entry.sourceId), free.contains(where: {
                $0.offset + ($0.trimIn ?? 0) < entry.outputEnd && ($0.outputEnd ?? .infinity) > entry.outputStart
            }) else { continue }
            let extracted = tracks.contains { $0.origin?.source == entry.sourceId && ExtractedSound.sits($0, on: map) }
            let unheard = spoken.filter { word in quiet.contains { $0.contains((word.start + word.end) / 2) } }.count
            if quiet.isEmpty || (muted.contains(entry.cutID) && !extracted) || 2 * unheard >= spoken.count { out.insert(entry.cutID) }
        }
        return out
    }

    /// Where footage plays again, its words are tied to the first place only. This is where the others are heard (timeline time).
    private static func repeatedSpeech(words: WordTranscript, map: TimelineMap, played: [Word],
                                       options: RoughcutOptions) -> [ClosedRange<Double>] {
        let repeated = Set(map.entries.map(\.sourceId)).filter { map.playsTwice($0) }
        guard !repeated.isEmpty else { return [] }
        var again: [(start: Double, end: Double, again: Bool)] = played.map { ($0.start, $0.end, false) }
        for word in words.words {
            guard let source = word.source ?? words.source, repeated.contains(source) else { continue }
            let middle = (word.start + word.end) / 2, home = map.entryIndex(forSource: source, time: middle)
            for (index, entry) in map.entries.enumerated()
            where index != home && !entry.isFrozen && entry.sourceId == source && middle >= entry.sourceIn && middle <= entry.sourceOut {
                again.append((entry.output(atSource: word.start), entry.output(atSource: word.end), true))
            }
        }
        var spans: [ClosedRange<Double>] = [], open = false
        for word in again.sorted(by: { $0.start < $1.start }) {
            defer { open = word.again }
            guard word.again else { continue }
            let range = (word.start - options.padBefore)...max(word.start, word.end + options.padAfter)
            // Pauses between them stay too: nothing said here was looked at.
            if open, let last = spans.last { spans[spans.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound) } else {
                spans.append(range)
            }
        }
        return spans
    }

    private static func without(_ kept: [ClosedRange<Double>], in removal: Removal) -> [Removal] {
        var out: [Removal] = [], cursor = removal.start
        for range in kept where range.upperBound > cursor && range.lowerBound < removal.end {
            if range.lowerBound - cursor > CutEditor.sliver { out.append(Removal(start: cursor, end: range.lowerBound, reason: removal.reason)) }
            cursor = max(cursor, range.upperBound)
        }
        if removal.end - cursor > CutEditor.sliver { out.append(Removal(start: cursor, end: removal.end, reason: removal.reason)) }
        return out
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
