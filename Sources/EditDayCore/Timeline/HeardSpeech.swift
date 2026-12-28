import Foundation

/// When somebody is heard speaking, in output time. Worked out from the edit each time, never stored. See `DuckCurve`.
///
/// Speech is the transcript's words wherever their footage plays and is heard (from the camera, a microphone linked to it or sound
/// taken out of it), and all of every voice-over clip. What is muted or turned all the way down is not heard. A clip whose picture
/// is hidden still is.
public struct HeardSpeech: Codable, Equatable, Sendable {
    public struct Span: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
    }

    /// In order, apart from each other.
    public var spans: [Span] = []
    /// Nothing is transcribed, so all of a clip that is heard counts as speech.
    public var guessed = false
    /// Footage that is heard and was never listened to, while other footage was: it does not count as speech.
    public var unknown: [String] = []

    public init(spans: [Span] = [], guessed: Bool = false, unknown: [String] = []) {
        self.spans = Self.merged(spans); self.guessed = guessed; self.unknown = unknown
    }

    /// Pauses between words that nothing needs to know about.
    static let pause = 0.5

    static func merged(_ spans: [Span]) -> [Span] {
        var out: [Span] = []
        for span in spans.filter({ $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
            if let last = out.last, span.start - last.end < pause { out[out.count - 1].end = max(last.end, span.end) } else { out.append(span) }
        }
        return out
    }

    /// What the user should know about it; nil when all is as expected. `name` turns a source id into a file name.
    public func note(_ name: (String) -> String) -> String? {
        if guessed { return "nothing is transcribed yet, so it stays low under all of every clip that has sound" }
        if spans.isEmpty && unknown.isEmpty { return "nobody is heard speaking, so it does not go down" }
        guard !unknown.isEmpty else { return nil }
        return "the words in \(unknown.map(name).joined(separator: ", ")) are not known, so it does not go down there (transcribe the timeline)"
    }

    /// `mix`: what plays; its tracks know how long they are (`sourceDuration`).
    public static func find(in project: Project, mix: ProjectAudio, words: WordTranscript?, map: TimelineMap) -> HeardSpeech {
        let cuts = Dictionary(TimelineBuilder.effectiveCuts(project).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let silentFiles = Set(project.sources.filter { $0.hasAudio == false }.map(\.id))
        let main = words?.source ?? TimelineBuilder.talentSource(project)?.id ?? ""
        var said: [String: [(middle: Double, word: Word)]] = [:]
        for word in words?.words ?? [] where word.end > word.start && !TimelineBuilder.isPunctuationOnly(word.text) {
            said[word.source ?? main, default: []].append(((word.start + word.end) / 2, word))
        }
        for id in said.keys { said[id]?.sort { $0.middle < $1.middle } }
        let tracks = mix.tracks.filter(\.isHeard)
        var spans: [Span] = [], unknown: [String] = []
        for entry in map.entries where !entry.isFrozen {
            let camera = !mix.camera.muted && mix.camera.gainDB > VolumeCurve.bottom && cuts[entry.cutID]?.includeAudio != false
                && !silentFiles.contains(entry.sourceId)
            // In source seconds.
            var heard: [ClosedRange<Double>] = camera ? [entry.sourceIn...entry.sourceOut] : tracks.flatMap { $0.voice(of: entry) }
            if words?.followsTimeline == true, !camera {
                // The transcript is of all that played, so a voice on another track is in it too.
                heard += tracks.filter { $0.referenceSource == nil && $0.origin == nil && $0.voice != false && $0.duck == nil }
                    .flatMap { $0.heardRanges }.compactMap { range in
                        let low = max(range.lowerBound, entry.outputStart), high = min(range.upperBound, entry.outputEnd)
                        return low < high ? entry.source(atOutput: low)...entry.source(atOutput: high) : nil
                    }
            }
            guard !heard.isEmpty else { continue }
            func place(_ low: Double, _ high: Double) { spans.append(Span(entry.output(atSource: low), entry.output(atSource: high))) }
            guard let words else {
                for range in heard { place(range.lowerBound, range.upperBound) }
                continue
            }
            guard let mine = said[entry.sourceId] else {
                if !words.followsTimeline, entry.sourceId != main, !unknown.contains(entry.sourceId) { unknown.append(entry.sourceId) }
                continue
            }
            var i = firstIndex(in: mine, from: entry.sourceIn)
            while i < mine.count, mine[i].middle <= entry.sourceOut {
                let (middle, word) = mine[i]
                if heard.contains(where: { $0.contains(middle) }) { place(word.start, word.end) }
                i += 1
            }
        }
        // Sound taken out of a clip says what it says wherever it plays now, also past the end of its picture.
        for track in tracks where track.referenceSource == nil && track.voice != false {
            guard let origin = track.origin else { continue }
            let ranges = track.heardRanges
            guard let mine = said[origin.source] else {
                if words == nil || track.voice == true { spans += ranges.map { Span($0.lowerBound, $0.upperBound) } } else if words?.followsTimeline != true,
                    origin.source != main, !ranges.isEmpty, !unknown.contains(origin.source) { unknown.append(origin.source) }
                continue
            }
            let shift = track.offset - origin.start
            for range in ranges {
                var i = firstIndex(in: mine, from: range.lowerBound - shift)
                while i < mine.count, mine[i].middle + shift <= range.upperBound {
                    spans.append(Span(max(0, mine[i].word.start + shift), mine[i].word.end + shift))
                    i += 1
                }
            }
        }
        let guessed = words == nil && !spans.isEmpty
        for track in tracks where track.isVoiceOver { spans += track.heardRanges.map { Span($0.lowerBound, $0.upperBound) } }
        return HeardSpeech(spans: spans, guessed: guessed, unknown: unknown)
    }

    private static func firstIndex(in words: [(middle: Double, word: Word)], from time: Double) -> Int {
        var low = 0, high = words.count
        while low < high {
            let middle = (low + high) / 2
            if words[middle].middle >= time { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

public extension ProjectAudioTrack {
    static let voiceOverName = "Voice-over"

    /// Speech rather than music: said by the user, or a voice-over, a linked microphone or sound taken out of a clip.
    var isVoice: Bool { voice ?? (referenceSource != nil || origin != nil || name == Self.voiceOverName) }

    /// A voice with a place of its own on the timeline. Every moment of it counts as speech.
    var isVoiceOver: Bool { referenceSource == nil && origin == nil && isVoice }

    /// Whether it goes down under speech. The voice itself never does.
    var ducks: Bool { duck != nil && !isVoice }

    internal var isHeard: Bool { !level.muted && level.gainDB > VolumeCurve.bottom }

    /// The part of the recording that can play.
    internal var usable: ClosedRange<Double>? {
        let low = max(0, trimIn ?? 0), high = min(sourceDuration ?? .greatestFiniteMagnitude, trimOut ?? .greatestFiniteMagnitude)
        return low < high ? low...high : nil
    }

    /// Where a sound of its own is heard, in output time. Empty when its length is not known.
    internal var heardRanges: [ClosedRange<Double>] {
        guard referenceSource == nil, let usable, usable.upperBound < .greatestFiniteMagnitude else { return [] }
        return VolumeCurve(volumeKeyframes).audible(in: usable).compactMap { range in
            let low = max(0, range.lowerBound + offset), high = range.upperBound + offset
            return low < high ? low...high : nil
        }
    }

    /// Where a linked microphone plays the voice of a V1 clip, in source seconds.
    internal func voice(of entry: TimelineMap.Entry) -> [ClosedRange<Double>] {
        guard isVoice, let usable, referenceSource == entry.sourceId else { return [] }
        return VolumeCurve(volumeKeyframes).audible(in: usable).compactMap { range in
            let low = max(entry.sourceIn, range.lowerBound + offset), high = min(entry.sourceOut, range.upperBound + offset)
            return low < high ? low...high : nil
        }
    }

    /// The second of the recording that is heard at an output time; nil where it does not play.
    func recordingTime(atOutput time: Double, map: TimelineMap) -> Double? {
        guard let usable, time.isFinite else { return nil }
        var at: Double?
        if let source = referenceSource {
            at = map.entries.first { !$0.isFrozen && $0.sourceId == source && $0.outputStart <= time + 1e-6 && time <= $0.outputEnd + 1e-6 }
                .map { $0.source(atOutput: time) - offset }
        } else { at = time - offset }
        guard let at, at >= usable.lowerBound - 1e-6, at <= usable.upperBound + 1e-6 else { return nil }
        return min(usable.upperBound, max(usable.lowerBound, at))
    }

    /// Where a second of the recording is heard first; nil when it does not play.
    func outputTime(ofRecording time: Double, map: TimelineMap) -> Double? {
        guard let usable, time >= usable.lowerBound - 1e-6, time <= usable.upperBound + 1e-6 else { return nil }
        guard let source = referenceSource else { return time + offset >= -1e-6 ? max(0, time + offset) : nil }
        return map.outputTime(forSource: source, time: time + offset)
    }
}
