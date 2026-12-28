import Foundation

/// Goes down while somebody speaks. Only the wish is stored; where that is comes from the edit (`HeardSpeech`, `DuckCurve`).
public struct AudioDuck: Codable, Equatable, Sendable {
    /// How much lower, in dB.
    public var by: Double
    public var extras: [String: JSONValue] = [:]

    public static let range = 1.0...40.0
    public static let standard = 12.0

    public init(by: Double = standard) { self.by = by }

    public var isValid: Bool { by.isFinite && Self.range.contains(by) }

    enum CodingKeys: String, ExtrasCodingKeys { case by }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        by = try c.decodeIfPresent(Double.self, forKey: .by) ?? Self.standard
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(by, forKey: .by)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

/// The volume of a sound at one moment of its recording, on top of the track's level. Between two of them it changes evenly.
public struct VolumeKeyframe: Codable, Equatable, Sendable {
    /// Seconds in the recording, like `trimIn`: moving, trimming and splitting the clip change nothing.
    public var time: Double
    public var gainDB: Double
    public var extras: [String: JSONValue] = [:]

    public init(time: Double, gainDB: Double) { self.time = time; self.gainDB = gainDB }

    enum CodingKeys: String, ExtrasCodingKeys { case time, gainDB }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Double.self, forKey: .time)
        gainDB = try c.decode(Double.self, forKey: .gainDB)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(time, forKey: .time)
        try c.encode(gainDB, forKey: .gainDB)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }
}

/// The volume points of one sound, in order. Linear in loudness as the player ramps it (amplitude), like the fades.
public struct VolumeCurve: Equatable, Sendable {
    public private(set) var keys: [VolumeKeyframe]

    /// Closer together would be heard as a click.
    public static let spacing = 0.02
    public static let bottom = -60.0

    /// What cannot be used is left out, levels are kept within −60…0 dB, and of points that are too close the last one counts.
    public init(_ keys: [VolumeKeyframe]?) {
        var out: [VolumeKeyframe] = []
        for var key in (keys ?? []).filter({ $0.time.isFinite && $0.gainDB.isFinite }).enumerated()
            .sorted(by: { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }).map(\.element) {
            key.gainDB = Self.clamp(key.gainDB)
            while let last = out.last, key.time - last.time < Self.spacing - 1e-9 { out.removeLast() }
            out.append(key)
        }
        self.keys = out
    }

    public static func isValid(_ keys: [VolumeKeyframe]?) -> Bool {
        (keys ?? []).allSatisfy { $0.time.isFinite && (bottom...0).contains($0.gainDB) }
    }

    /// Nil when there are none, as it is stored.
    public var stored: [VolumeKeyframe]? { keys.isEmpty ? nil : keys }

    static func clamp(_ gainDB: Double) -> Double { min(0, max(bottom, gainDB)) }
    public static func amplitude(_ gainDB: Double) -> Double { pow(10, clamp(gainDB) / 20) }
    public static func decibels(_ amplitude: Double) -> Double { amplitude > 0 ? clamp(20 * log10(amplitude)) : bottom }

    /// 0…1. Before the first point and after the last one it stays as it is there.
    public func amplitude(at time: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return 1 }
        if time <= first.time { return Self.amplitude(first.gainDB) }
        if time >= last.time { return Self.amplitude(last.gainDB) }
        var low = 0, high = keys.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if keys[middle].time <= time { low = middle } else { high = middle }
        }
        let a = keys[low], b = keys[high], part = (time - a.time) / (b.time - a.time)
        let from = Self.amplitude(a.gainDB)
        return from + (Self.amplitude(b.gainDB) - from) * part
    }

    public func gainDB(at time: Double) -> Double { Self.decibels(amplitude(at: time)) }

    /// The parts of `range` that are not turned all the way down.
    func audible(in range: ClosedRange<Double>) -> [ClosedRange<Double>] {
        guard keys.contains(where: { $0.gainDB <= Self.bottom }), let first = keys.first, let last = keys.last else { return [range] }
        var out: [ClosedRange<Double>] = []
        func add(_ low: Double, _ high: Double) {
            let low = max(low, range.lowerBound), high = min(high, range.upperBound)
            guard low < high else { return }
            if let end = out.last, abs(end.upperBound - low) < 1e-9 { out[out.count - 1] = end.lowerBound...high } else { out.append(low...high) }
        }
        if first.gainDB > Self.bottom { add(-.greatestFiniteMagnitude, first.time) }
        for (a, b) in zip(keys, keys.dropFirst()) where a.gainDB > Self.bottom || b.gainDB > Self.bottom { add(a.time, b.time) }
        if last.gainDB > Self.bottom { add(last.time, .greatestFiniteMagnitude) }
        return out
    }

    // MARK: - Editing

    /// With a point at `time`; one that is there already, or too close to stay beside it, makes way.
    public func setting(_ gainDB: Double, at time: Double) -> Self {
        var rest = keys, extras: [String: JSONValue] = [:]
        rest.removeAll { key in
            guard abs(key.time - time) < Self.spacing - 1e-9 else { return false }
            extras = key.extras
            return true
        }
        var new = VolumeKeyframe(time: time, gainDB: gainDB)
        new.extras = extras
        return Self(rest + [new])
    }

    /// Without the point nearest to `time`, if one is within `reach` of it.
    public func removing(near time: Double, reach: Double) -> Self? {
        guard let i = keys.indices.min(by: { abs(keys[$0].time - time) < abs(keys[$1].time - time) }),
              abs(keys[i].time - time) <= reach else { return nil }
        var copy = self
        copy.keys.remove(at: i)
        return copy
    }

    /// Point `index` somewhere else, but never past its neighbours or out of `limits`.
    public func moving(_ index: Int, to time: Double, gainDB: Double, limits: ClosedRange<Double>) -> Self {
        guard keys.indices.contains(index), time.isFinite, gainDB.isFinite else { return self }
        var copy = self
        let low = max(limits.lowerBound, index > 0 ? keys[index - 1].time + Self.spacing : -.infinity)
        let high = min(limits.upperBound, index + 1 < keys.count ? keys[index + 1].time - Self.spacing : .infinity)
        copy.keys[index].time = low <= high ? min(high, max(low, time)) : keys[index].time
        copy.keys[index].gainDB = Self.clamp(gainDB)
        return copy
    }

    /// The same curve for a new recording that holds only `range` of this one, moved to its start or played backwards.
    public func cut(to range: ClosedRange<Double>, backwards: Bool = false) -> Self {
        guard !keys.isEmpty else { return self }
        var out = keys.filter { range.contains($0.time) }
        for edge in [range.lowerBound, range.upperBound] where !out.contains(where: { abs($0.time - edge) < Self.spacing }) {
            out.append(VolumeKeyframe(time: edge, gainDB: gainDB(at: edge)))
        }
        for i in out.indices { out[i].time = backwards ? range.upperBound - out[i].time : out[i].time - range.lowerBound }
        let same = Set(out.map(\.gainDB)).count == 1
        return Self(same && keys.count == 1 ? [out[0]] : out)
    }

    /// Clips of one recording become one again: each part keeps what it had.
    static func joined(_ parts: [(keys: [VolumeKeyframe]?, range: ClosedRange<Double>)]) -> [VolumeKeyframe]? {
        guard let first = parts.first, parts.contains(where: { $0.keys != first.keys }) else { return parts.first?.keys }
        return Self(parts.flatMap { part -> [VolumeKeyframe] in
            // Half the spacing on both sides of the join.
            let edge = min(spacing, (part.range.upperBound - part.range.lowerBound) / 4)
            let inner = (part.range.lowerBound + edge / 2)...(part.range.upperBound - edge / 2), curve = Self(part.keys)
            return curve.keys.filter { $0.time > inner.lowerBound && $0.time < inner.upperBound }
                + [inner.lowerBound, inner.upperBound].map { VolumeKeyframe(time: $0, gainDB: curve.gainDB(at: $0)) }
        }).stored
    }
}
