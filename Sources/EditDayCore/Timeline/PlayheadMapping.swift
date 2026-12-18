import Foundation

extension TimelineMap {
    /// Maps an output time on `old` to the output time on `self` showing the same source instant.
    /// If that instant was removed, returns the start of the next kept range of the same source (in source
    /// time); if nothing of it follows, the end of the timeline. Clamped to `[0, duration]`.
    public func outputTime(mapping t: Double, from old: TimelineMap) -> Double {
        guard let s = old.sourceTime(forOutput: t) else { return min(max(t, 0), duration) }
        let previous = old.entries.first { t + 1e-9 < $0.outputEnd } ?? old.entries.last
        let matches = entries.filter {
            $0.sourceId == s.sourceId && $0.sourceIn <= s.time && s.time <= $0.sourceOut
        }
        // A split can change the ID of the right half while leaving output time unchanged.
        if let entry = matches.first(where: { $0.cutID == previous?.cutID })
            ?? matches.min(by: {
                abs($0.outputStart + s.time - $0.sourceIn - t) < abs($1.outputStart + s.time - $1.sourceIn - t)
            }) {
            return min(max(entry.outputStart + s.time - entry.sourceIn, 0), duration)
        }
        let next = entries.filter { $0.sourceId == s.sourceId && $0.sourceIn >= s.time }
            .min { $0.sourceIn < $1.sourceIn }
        return next?.outputStart ?? duration
    }
}
