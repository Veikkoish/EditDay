import Foundation

/// How far down music is at each moment of the video, from who speaks when. Calm on purpose: it is down before the first word, waits
/// after the last one and comes up slowly, and only for a pause that is long enough to hear music in.
public struct DuckCurve: Equatable, Sendable {
    public static let attack = 0.3, hold = 0.5, release = 0.9
    /// In a shorter pause, also at the start and the end of the video, the music stays down.
    public static let rest = 2.5

    /// Goes down from `from` to `low`, up again from `until` to `back`.
    struct Dip: Equatable, Sendable { var from: Double, low: Double, until: Double, back: Double }
    let dips: [Dip]
    /// Amplitude while it is down.
    let bottom: Double

    public init(_ speech: HeardSpeech, by decibels: Double, duration: Double) {
        let range = AudioDuck.range
        bottom = pow(10, -(decibels.isFinite ? min(range.upperBound, max(range.lowerBound, decibels)) : 0) / 20)
        var joined: [HeardSpeech.Span] = []
        for span in speech.spans {
            if let last = joined.last, span.start - last.end < Self.rest { joined[joined.count - 1].end = max(last.end, span.end) } else { joined.append(span) }
        }
        dips = joined.map { span in
            var dip = Dip(from: span.start - Self.attack, low: span.start, until: span.end + Self.hold, back: span.end + Self.hold + Self.release)
            if span.start < Self.rest { (dip.from, dip.low) = (-.infinity, -.infinity) }
            if duration - span.end < Self.rest { (dip.until, dip.back) = (.infinity, .infinity) }
            return dip
        }
    }

    /// 0…1.
    public func gain(at time: Double) -> Double {
        var low = 0, high = dips.count
        while low < high {
            let middle = (low + high) / 2
            if dips[middle].back > time { high = middle } else { low = middle + 1 }
        }
        guard low < dips.count, dips[low].from < time else { return 1 }
        let dip = dips[low]
        if time < dip.low { return 1 + (bottom - 1) * (time - dip.from) / (dip.low - dip.from) }
        if time > dip.until { return bottom + (1 - bottom) * (time - dip.until) / (dip.back - dip.until) }
        return bottom
    }

    /// Where it bends, between two times.
    func bends(from start: Double, to end: Double) -> [Double] {
        dips.flatMap { [$0.from, $0.low, $0.until, $0.back] }.filter { $0 > start && $0 < end }
    }
}

/// Everything that changes the volume of a sound while it plays: fades × volume points × ducking, each 0…1. The track's level, mute
/// and the master gain are fixed factors on top (`TrackLevel.volume`). Player, export, meter and timeline all ask here.
public struct TrackEnvelope: Equatable, Sendable {
    /// First usable second of the recording and how long it plays.
    let start: Double, length: Double
    let fades: ClipFades?
    let volume: VolumeCurve
    public let duck: DuckCurve?

    public init(start: Double, length: Double, fades: ClipFades?, volume: [VolumeKeyframe]? = nil, duck: DuckCurve? = nil) {
        self.start = start; self.length = length; self.duck = duck
        self.volume = VolumeCurve(volume)
        self.fades = fades.flatMap { $0.isValid && ($0.fadeIn > 0 || $0.fadeOut > 0) && length.isFinite && length > 0 ? $0.normalized(duration: length) : nil }
    }

    /// `duration`: of the recording. `timeline`: says who speaks when, and how long the video is.
    public init(_ track: ProjectAudioTrack, duration: Double, timeline: RenderTimeline) {
        let first = max(0, track.trimIn ?? 0)
        self.init(start: first, length: min(duration, track.trimOut ?? duration) - first, fades: track.fades,
                  volume: track.volumeKeyframes, duck: Self.duck(track, timeline: timeline))
    }

    public static func duck(_ track: ProjectAudioTrack, timeline: RenderTimeline) -> DuckCurve? {
        guard track.ducks, let duck = track.duck, let speech = timeline.speech, !speech.spans.isEmpty else { return nil }
        return DuckCurve(speech, by: duck.by, duration: timeline.duration)
    }

    /// Nothing changes while it plays.
    public var isFlat: Bool { fades == nil && volume.keys.isEmpty && duck == nil }

    /// 0…1 at second `at` of the recording, heard at output time `output`.
    public func gain(at: Double, output: Double) -> Double { factors(at, output).reduce(1, *) }

    private func factors(_ at: Double, _ output: Double) -> [Double] {
        [fades?.gain(at: at - start, duration: length) ?? 1, volume.amplitude(at: at), duck?.gain(at: output) ?? 1]
    }

    public struct Step: Equatable, Sendable {
        /// Seconds of the recording.
        public var from: Double, to: Double
        public var start: Double, end: Double
    }

    /// Largest error of the straight steps against the real curve (amplitude).
    static let precision = 0.001

    /// The curve as straight steps that follow each other, for the stretch `first`…`last` of the recording, which plays from
    /// `output` at `speed`. Empty when flat.
    public func steps(from first: Double, to last: Double, output: Double, speed: Double = 1) -> [Step] {
        guard !isFlat, last > first, speed > 0, first.isFinite, last.isFinite else { return [] }
        func placed(_ at: Double) -> Double { output + (at - first) / speed }
        var points = [first, last]
        if let fades { points += [start + fades.fadeIn, start + length - fades.fadeOut] }
        points += volume.keys.map(\.time)
        points += duck?.bends(from: output, to: placed(last)).map { first + ($0 - output) * speed } ?? []
        points = points.filter { $0 >= first && $0 <= last }.sorted()
        var steps: [Step] = []
        for (a, b) in zip(points, points.dropFirst()) where b > a {
            // One factor alone is straight here. Several together bend: their product is off by at most a quarter of these changes.
            let from = factors(a, placed(a)), to = factors(b, placed(b))
            let change = zip(from, to).map { abs($0 - $1) }
            let bend = change[0] * change[1] + change[0] * change[2] + change[1] * change[2]
            let count = max(1, Int((bend / (4 * Self.precision)).squareRoot().rounded(.up)))
            var before = (at: a, gain: from.reduce(1, *))
            for i in 1...count {
                let at = i == count ? b : a + (b - a) * Double(i) / Double(count)
                let gain = i == count ? to.reduce(1, *) : self.gain(at: at, output: placed(at))
                steps.append(Step(from: before.at, to: at, start: before.gain, end: gain))
                before = (at, gain)
            }
        }
        return steps
    }
}
