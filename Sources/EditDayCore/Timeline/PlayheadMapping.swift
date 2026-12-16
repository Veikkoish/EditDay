import Foundation

extension TimelineMap {
    /// Maps an output time on `old` to the output time on `self` showing the same source instant.
    /// If that instant was removed, returns the start of the next kept range of the same source (in source
    /// time); if nothing of it follows, the end of the timeline. Clamped to `[0, duration]`.
    public func outputTime(mapping t: Double, from old: TimelineMap) -> Double {
        guard let s = old.sourceTime(forOutput: t) else { return min(max(t, 0), duration) }
        if let mapped = outputTime(forSource: s.sourceId, time: s.time) { return min(max(mapped, 0), duration) }
        let next = entries.filter { $0.sourceId == s.sourceId && $0.sourceIn >= s.time }
            .min { $0.sourceIn < $1.sourceIn }
        return next?.outputStart ?? duration
    }
}
