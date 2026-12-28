import Foundation

/// The frame rates a video can have, in frames per second.
public enum FrameRate: Double, CaseIterable, Sendable {
    case fps24 = 24, fps25 = 25, fps30 = 30, fps50 = 50, fps60 = 60

    public var title: String { String(Int(rawValue)) }

    /// "60" or "60 fps".
    public init?(text: String) {
        let number = text.lowercased().replacingOccurrences(of: "fps", with: "").trimmingCharacters(in: .whitespaces)
        guard let value = Double(number), let rate = Self(rawValue: value) else { return nil }
        self = rate
    }

    /// The rate footage was recorded at: 29.97 counts as 30. Nil for slow motion and anything else no video is made in.
    public init?(footage fps: Double) {
        guard let rate = Self.allCases.min(by: { abs($0.rawValue - fps) < abs($1.rawValue - fps) }), abs(rate.rawValue / max(fps, 1) - 1) < 0.015 else { return nil }
        self = rate
    }
}

public extension Format {
    var rate: FrameRate? { FrameRate(rawValue: fps) }
}

public extension Project {
    /// The rate of most of the footage on V1, by the time it is on screen; of all recordings while V1 is empty. Offered, never applied.
    var footageRate: FrameRate? {
        let files = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seconds: [FrameRate: Double] = [:]
        func add(_ source: Source?, _ length: Double) {
            guard let source, source.blender == nil, let rate = source.fps.flatMap(FrameRate.init(footage:)) else { return }
            seconds[rate, default: 0] += length
        }
        if cuts.isEmpty { for source in sources { add(source, source.duration) } } else { for cut in cuts { add(files[cut.source], cut.out - cut.in) } }
        return seconds.max { ($0.value, $0.key.rawValue) < ($1.value, $1.key.rawValue) }?.key
    }
}

/// What to change about the video as a whole; nil stays.
public struct FormatEdit: Sendable, Equatable {
    public var shape: CanvasShape?
    public var rate: FrameRate?

    public init(shape: CanvasShape? = nil, rate: FrameRate? = nil) { self.shape = shape; self.rate = rate }

    public func applied(to format: Format) -> Format {
        var out = shape.map(format.shaped) ?? format
        if let rate { out.fps = rate.rawValue }
        return out
    }
}
