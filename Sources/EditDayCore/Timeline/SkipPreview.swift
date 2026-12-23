import Foundation

/// Plays a moment of the edit as it would run without `skip`: a second before it, then a second after it. Changes nothing.
public struct SkipPreview: Sendable, Equatable {
    public enum Step: Sendable, Equatable { case play, jump(to: Double), stop }

    public let start: Double
    public let skip: ClosedRange<Double>
    public let stop: Double
    private var jumped = false

    /// Nil when there is nothing to skip inside a video of this length.
    public init?(skipping skip: ClosedRange<Double>, duration: Double, margin: Double = 1) {
        guard duration.isFinite, skip.lowerBound >= 0, skip.lowerBound < min(skip.upperBound, duration) else { return nil }
        self.skip = skip
        start = max(0, skip.lowerBound - margin)
        stop = min(duration, skip.upperBound + margin)
    }

    /// What to do when playback has reached `time` and is next asked about `interval` seconds later.
    public mutating func step(at time: Double, interval: Double) -> Step {
        if !jumped, time + interval / 2 >= skip.lowerBound {
            jumped = true
            return skip.upperBound < stop ? .jump(to: skip.upperBound) : .stop
        }
        return jumped && time + interval / 2 >= stop ? .stop : .play
    }
}
