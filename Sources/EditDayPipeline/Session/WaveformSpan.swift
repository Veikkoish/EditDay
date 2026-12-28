import EditDayCore

/// A stretch of the timeline and the sound that plays there, for drawing its waveform. Mirrors how `CompositionBuilder` places sound.
public struct WaveformSpan: Sendable, Equatable {
    /// On the timeline (seconds).
    public var range: Range<Double>
    /// Seconds into the sound file where `range` begins.
    public var audioAt: Double
    public var pace: Pace
    /// The footage second at the start of `range`, for a ramp, which counts in those.
    public var footageAt: Double

    public init(range: Range<Double>, audioAt: Double, pace: Pace = .normal, footageAt: Double? = nil) {
        self.range = range; self.audioAt = audioAt; self.pace = pace; self.footageAt = footageAt ?? audioAt
    }

    /// The camera's own sound under a clip; nil when the clip plays without it.
    public init?(_ segment: RenderTimeline.Segment) {
        guard segment.includeAudio != false, segment.freeze == nil, segment.outputEnd > segment.outputStart else { return nil }
        self.init(range: segment.outputStart..<segment.outputEnd, audioAt: segment.sourceIn, pace: segment.pace)
    }

    /// Where a sound of `duration` seconds plays: once, or under every clip of the recording it is linked to.
    public static func spans(of track: ProjectAudioTrack, duration: Double, entries: [TimelineMap.Entry]) -> [WaveformSpan] {
        let first = max(0, track.trimIn ?? 0), last = min(duration, track.trimOut ?? duration)
        guard first < last else { return [] }
        guard let source = track.referenceSource else {
            let from = max(0, track.offset + first), to = track.offset + last
            return from < to ? [WaveformSpan(range: from..<to, audioAt: from - track.offset)] : []
        }
        return entries.compactMap { clip in
            guard clip.sourceId == source, !clip.isFrozen else { return nil }
            let from = max(track.offset + first, clip.sourceIn), to = min(track.offset + last, clip.sourceOut)
            guard from < to else { return nil }
            func output(_ time: Double) -> Double { clip.outputStart + clip.pace.length(from: clip.sourceIn, to: time) }
            return WaveformSpan(range: output(from)..<output(to), audioAt: from - track.offset, pace: clip.pace, footageAt: clip.pace.ramp == nil ? nil : from)
        }
    }

    /// The second of the sound file heard at a timeline time (kept inside the span).
    public func recording(at time: Double) -> Double {
        audioAt - footageAt + pace.source(from: footageAt, after: min(max(time, range.lowerBound), range.upperBound) - range.lowerBound)
    }

    /// When a second of the sound file is heard, also outside the span.
    public func time(ofRecording second: Double) -> Double {
        range.lowerBound + pace.length(from: footageAt, to: second - audioAt + footageAt)
    }

    /// The loudest of `peaks` (`LinkedWaveform.rate` a second) heard between two timeline times.
    public func peak(_ peaks: [UInt8], from: Double, to: Double) -> UInt8? {
        let rate = Double(LinkedWaveform.rate)
        let a = max(0, Int(recording(at: from) * rate)), b = min(peaks.count, Int((recording(at: to) * rate).rounded(.up)))
        return a < b ? peaks[a..<b].max() : nil
    }
}
