import Foundation

/// The frame that stands for the finished video before it plays. Kept by the moment of the footage it shows, so it goes
/// along when earlier parts are cut, moved or sped up. Unknown JSON fields are kept in `extras`.
public struct VideoCover: Codable, Sendable, Equatable {
    /// Timeline seconds when it was chosen. Decides only where no footage was under it, or the footage is gone.
    public var time: Double
    /// The V1 clip and source it was chosen on, and the second of that source which is shown.
    public var cut: String?
    public var source: String?
    public var at: Double?
    /// Seconds into a freeze frame, whose picture is one moment for all of its length.
    public var hold: Double?
    public var extras: [String: JSONValue] = [:]

    /// The frame of `map` at `time`.
    public init(at time: Double, in map: TimelineMap) {
        self.time = time
        guard let entry = map.entries.first(where: { $0.outputStart <= time + Self.slack && time + Self.slack < $0.outputEnd }) else { return }
        cut = entry.cutID; source = entry.sourceId
        at = entry.source(atOutput: time)
        if entry.isFrozen { hold = max(0, time - entry.outputStart) }
    }

    /// Less than any frame; rounding must not find the clip before.
    private static let slack = 1e-4

    /// Where the cover is now.
    public struct Place: Sendable, Equatable {
        /// Timeline seconds of a whole frame.
        public let time: Double
        /// Its own moment is no longer in the video; this is the nearest that is.
        public let isMoved: Bool

        public init(time: Double, isMoved: Bool) { self.time = time; self.isMoved = isMoved }
    }

    /// Its frame in the edit as it is now. The clip it was chosen on comes first, then another part of the footage with that
    /// moment (a split gives new ids), the one nearest to where it was. Footage that was cut: the nearest frame left of it.
    public func place(in map: TimelineMap, duration: Double, fps: Double) -> Place {
        let last = max(0, Self.lastFrame(before: duration, fps: fps))
        func frame(_ entry: TimelineMap.Entry, _ output: Double) -> Double {
            let first = (entry.outputStart * fps - Self.slack * fps).rounded(.up) / fps
            return min(max(Self.frame(output, fps: fps), first), Self.lastFrame(before: entry.outputEnd, fps: fps), last)
        }
        guard let source, let at else {
            let now = min(Self.frame(max(0, time), fps: fps), last)
            return Place(time: now, isMoved: time >= duration + 1 / fps)
        }
        let own = map.entries.first { $0.cutID == cut && $0.sourceId == source }
        if let own, own.isFrozen {
            let into = hold ?? 0
            return Place(time: frame(own, own.outputStart + into), isMoved: false)
        }
        let footage = map.entries.filter { $0.sourceId == source && !$0.isFrozen }
        func has(_ entry: TimelineMap.Entry) -> Bool { entry.sourceIn <= at + Self.slack && at + Self.slack < entry.sourceOut }
        if let own, has(own) { return Place(time: frame(own, own.output(atSource: at)), isMoved: false) }
        if let other = footage.filter(has).min(by: { abs($0.output(atSource: at) - time) < abs($1.output(atSource: at) - time) }) {
            return Place(time: frame(other, other.output(atSource: at)), isMoved: false)
        }
        func gap(_ entry: TimelineMap.Entry) -> Double { max(entry.sourceIn - at, at - entry.sourceOut) }
        guard let nearest = footage.min(by: { gap($0) < gap($1) }) else {
            return Place(time: min(Self.frame(max(0, time), fps: fps), last), isMoved: true)
        }
        return Place(time: frame(nearest, nearest.output(atSource: at)), isMoved: true)
    }

    /// The frame on screen at `t`.
    private static func frame(_ t: Double, fps: Double) -> Double { (t * fps + 0.01).rounded(.down) / fps }
    private static func lastFrame(before end: Double, fps: Double) -> Double { ((end * fps - 0.01).rounded(.up) - 1) / fps }

    enum CodingKeys: String, ExtrasCodingKeys { case time, cut, source, at, hold }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Double.self, forKey: .time)
        cut = try c.decodeIfPresent(String.self, forKey: .cut)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        at = try c.decodeIfPresent(Double.self, forKey: .at)
        hold = try c.decodeIfPresent(Double.self, forKey: .hold)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(time, forKey: .time)
        try c.encodeIfPresent(cut, forKey: .cut)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(at, forKey: .at)
        try c.encodeIfPresent(hold, forKey: .hold)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}
