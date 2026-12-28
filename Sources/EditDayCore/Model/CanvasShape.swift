import Foundation

/// The shapes a video can have. Every one is 1080 pixels on its shorter side.
public enum CanvasShape: String, Codable, CaseIterable, Sendable {
    case vertical = "9:16"
    case portrait = "4:5"
    case square = "1:1"
    case wide = "16:9"

    public var size: PixelSize {
        switch self {
        case .vertical: PixelSize(width: 1080, height: 1920)
        case .portrait: PixelSize(width: 1080, height: 1350)
        case .square: PixelSize(width: 1080, height: 1080)
        case .wide: PixelSize(width: 1920, height: 1080)
        }
    }

    public var name: String {
        switch self {
        case .vertical: "Vertical"
        case .portrait: "Portrait"
        case .square: "Square"
        case .wide: "Wide"
        }
    }

    /// "9:16", "9x16" or "vertical".
    public init?(text: String) {
        let wanted = text.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "x", with: ":")
        guard let shape = Self.allCases.first(where: { $0.rawValue == wanted || $0.name.lowercased() == wanted }) else { return nil }
        self = shape
    }

    /// Small enough to play smoothly: about as many pixels as 540×960, on whole, even pixels.
    var previewSize: PixelSize {
        switch self {
        case .vertical: PixelSize(width: 540, height: 960)
        case .portrait: PixelSize(width: 648, height: 810)
        case .square: PixelSize(width: 720, height: 720)
        case .wide: PixelSize(width: 960, height: 540)
        }
    }

    /// Edges that lie on every so many pixels of the video are on whole pixels of the preview too.
    var edgeStep: Double {
        switch self {
        case .vertical, .wide: 4
        case .portrait: 10
        case .square: 6
        }
    }
}

public extension Format {
    var aspect: Double { Double(width) / Double(max(1, height)) }

    /// Nil for a size of its own, which only a hand-written project has.
    var shape: CanvasShape? {
        CanvasShape.allCases.first { abs(aspect * Double($0.size.height) / Double($0.size.width) - 1) < 0.01 }
    }

    /// Fills a phone held upright, so that the phone apps lay their buttons over it.
    var fillsPhone: Bool { Double(height) * 9 >= Double(width) * 16 * 0.99 }

    /// The size the preview, stills and draft renders are drawn at.
    var previewSize: PixelSize {
        if let shape { return shape.previewSize }
        let scale = (Double(540 * 960) / Double(max(1, width) * max(1, height))).squareRoot()
        func even(_ side: Int) -> Int { max(2, Int((Double(side) * scale / 2).rounded()) * 2) }
        return PixelSize(width: even(width), height: even(height))
    }

    /// The same rate in another shape.
    func shaped(_ shape: CanvasShape) -> Format {
        var out = self
        (out.width, out.height) = (shape.size.width, shape.size.height)
        return out
    }
}

public extension CaptionStyle {
    /// `size` is a part of the height of a 9:16 video. In another shape the letters are as big against its shorter side, so
    /// that captions are not tiny in a square or wide video.
    func drawn(on format: Format) -> CaptionStyle {
        let height = Double(format.height), reference = Double(min(format.width, format.height)) * 16 / 9
        guard height > 0, height < reference else { return self }
        var out = self
        out.size *= reference / height
        return out
    }
}

/// What may lie over the edges of a video of some shape.
public struct SafeZones: Sendable, Equatable {
    /// The apps that lay their buttons and titles over it; none for a shape they do not show full screen.
    public let platforms: [Platform]
    /// Room to the edges of what is free.
    public let margin: Double
    /// All apps, also when they do not apply, to place captions alike in every shape.
    private let all: [Platform]

    public init(format: Format, platforms: [Platform]) {
        all = platforms
        self.platforms = format.fillsPhone ? platforms : []
        margin = format.fillsPhone ? 0.01 : 0.05
    }

    /// Top and bottom of the free part of the height.
    private static func band(_ platforms: [Platform], margin: Double) -> ClosedRange<Double> {
        guard !platforms.isEmpty else { return margin...(1 - margin) }
        let top = platforms.map(\.safeZone.y).max() ?? 0, bottom = platforms.map(\.safeZone.maxY).min() ?? 1
        return top...max(top, bottom)
    }

    /// A caption height chosen for `old` in a video that has these zones: as far down the free part as before. Unchanged
    /// where the same zones hold.
    public func height(_ y: Double, from old: SafeZones) -> Double {
        let mine = Self.band(platforms, margin: margin), theirs = Self.band(old.platforms, margin: old.margin)
        guard mine != theirs, theirs.upperBound > theirs.lowerBound else { return y }
        let part = min(1, max(0, (y - theirs.lowerBound) / (theirs.upperBound - theirs.lowerBound)))
        let moved = mine.lowerBound + part * (mine.upperBound - mine.lowerBound)
        return min(0.9, max(0.1, (moved * 1000).rounded() / 1000))
    }

    /// Whether the apps' zones and phone previews say anything about this video.
    public var hasPhones: Bool { !platforms.isEmpty }

    /// Those of a 9:16 video, which caption styles are made for.
    public var vertical: SafeZones { SafeZones(format: .vertical1080, platforms: all) }
}

public extension RenderTimeline {
    var format: Format { Format(width: width, height: height, fps: fps) }
}
