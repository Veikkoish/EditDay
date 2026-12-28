import Foundation

/// A mark drawn onto a picture (an ellipse around a part, a box, an underline, or a spotlight that dims the rest).
/// It is placed in fractions of the upright, cropped picture, so it stays on its subject while the camera moves.
public struct PictureHighlight: Codable, Sendable, Equatable, Identifiable {
    public enum Shape: String, Codable, Sendable, CaseIterable { case ellipse, box, underline, spotlight }

    public static let defaultColor = "#FF9F0A"
    /// Seconds the mark takes to fade away when it ends before its clip.
    public static let fadeOut = 0.2

    public var id: String
    public var shape: Shape
    public var rect: NormalizedRect
    /// When drawing starts, in the original overlay's local seconds.
    public var start: Double
    /// When the mark is gone; nil keeps it to the end of the clip.
    public var end: Double?
    /// Seconds the stroke takes to draw on (a spotlight fades in over it). 0 = at once.
    public var draw: Double
    /// `#RRGGBB`.
    public var color: String
    /// Stroke width as a fraction of the canvas's shorter side; it does not grow with the camera's zoom.
    public var width: Double
    /// What it marks, e.g. "trackpad".
    public var name: String?
    /// Corners of the outline, in order around the thing; nil = the shape in `rect`.
    public var points: [PicturePoint]?
    /// An oval spotlight instead of a rounded box.
    public var round: Bool?
    /// How soft a spotlight's edge is, as a fraction of the canvas's shorter side (nil = sharp).
    public var soft: Double?
    /// How much a spotlight darkens the rest, 0…1 (nil = `defaultDim`).
    public var dim: Double?
    /// Tighter (below 1) or bigger (above 1) around its own middle.
    public var grow: Double?
    /// How it follows its subject; nil = it stays where it is in the picture.
    public var path: MarkPath?
    /// Unknown JSON fields, kept.
    public var extras: [String: JSONValue] = [:]

    public static let defaultDim = 0.55
    public static let growRange = 0.2...5.0

    public init(id: String, shape: Shape = .ellipse, rect: NormalizedRect, start: Double = 0, end: Double? = nil,
                draw: Double = 0.5, color: String = PictureHighlight.defaultColor, width: Double = 0.01) {
        self.id = id; self.shape = shape; self.rect = rect; self.start = start; self.end = end
        self.draw = draw; self.color = color; self.width = width
    }

    enum CodingKeys: String, ExtrasCodingKeys {
        case id, shape, rect, start, end, draw, color, width, name, points, round, soft, dim, grow, path
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        shape = try c.decodeIfPresent(Shape.self, forKey: .shape) ?? .ellipse
        rect = try c.decode(NormalizedRect.self, forKey: .rect)
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Double.self, forKey: .end)
        draw = try c.decodeIfPresent(Double.self, forKey: .draw) ?? 0.5
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? Self.defaultColor
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 0.01
        name = try c.decodeIfPresent(String.self, forKey: .name)
        points = try c.decodeIfPresent([PicturePoint].self, forKey: .points)
        round = try c.decodeIfPresent(Bool.self, forKey: .round)
        soft = try c.decodeIfPresent(Double.self, forKey: .soft)
        dim = try c.decodeIfPresent(Double.self, forKey: .dim)
        grow = try c.decodeIfPresent(Double.self, forKey: .grow)
        path = try c.decodeIfPresent(MarkPath.self, forKey: .path)
        extras = try decoder.decodeExtras(excluding: CodingKeys.knownNames)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(shape, forKey: .shape)
        try c.encode(rect, forKey: .rect)
        try c.encode(start, forKey: .start)
        try c.encodeIfPresent(end, forKey: .end)
        try c.encode(draw, forKey: .draw)
        try c.encode(color, forKey: .color)
        try c.encode(width, forKey: .width)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(points, forKey: .points)
        try c.encodeIfPresent(round, forKey: .round)
        try c.encodeIfPresent(soft, forKey: .soft)
        try c.encodeIfPresent(dim, forKey: .dim)
        try c.encodeIfPresent(grow, forKey: .grow)
        try c.encodeIfPresent(path, forKey: .path)
        try encoder.encodeExtras(extras, excluding: CodingKeys.knownNames)
    }

    public var isValid: Bool {
        [rect.x, rect.y, rect.width, rect.height, start, draw, width].allSatisfy(\.isFinite)
            && rect.width > 0 && rect.height > 0 && rect.x > -1 && rect.y > -1 && rect.maxX < 2 && rect.maxY < 2
            && start >= 0 && (0...30).contains(draw) && (0.001...0.1).contains(width)
            && (end.map { $0.isFinite && $0 > start } ?? true) && rgb != nil && !id.isEmpty
            && (points.map { (3...400).contains($0.count) && $0.allSatisfy { abs($0.x) < 3 && abs($0.y) < 3 } } ?? true)
            && (soft.map { (0...0.3).contains($0) } ?? true) && (dim.map { (0...1).contains($0) } ?? true)
            && (grow.map(Self.growRange.contains) ?? true) && (path?.isValid ?? true)
    }

    /// Red, green and blue in 0…1.
    public var rgb: (Double, Double, Double)? {
        guard color.count == 7, color.hasPrefix("#"), let v = UInt32(color.dropFirst(), radix: 16) else { return nil }
        return (Double(v >> 16 & 255) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255)
    }

    /// How much of the stroke is drawn and how opaque the mark is at `time`; nil when it does not show.
    public func state(at time: Double) -> (drawn: Double, opacity: Double)? {
        guard isValid, time >= start, end.map({ time < $0 }) ?? true else { return nil }
        let linear = draw > 0 ? min(1, (time - start) / draw) : 1
        // Fast off the mark, settling at the end, like a pen.
        let drawn = 1 - pow(1 - linear, 2)
        let opacity = end.map { min(1, max(0, ($0 - time) / Self.fadeOut)) } ?? 1
        let seen = path?.opacity(at: time) ?? 1
        return seen > 0 ? (drawn, opacity * seen) : nil
    }

    /// How the outline (in picture fractions) is moved at `time`: made tighter or bigger first, then along its path.
    public func map(at time: Double) -> AffineMap {
        let follow = path?.map(at: time) ?? .identity
        guard let grow, grow != 1 else { return follow }
        let box = points.map(NormalizedRect.around) ?? rect, x = box.x + box.width / 2, y = box.y + box.height / 2
        return AffineMap(a: grow, d: grow, tx: x * (1 - grow), ty: y * (1 - grow)).then(follow)
    }

    /// The box around the mark at `time`, in picture fractions.
    public func box(at time: Double) -> NormalizedRect {
        let map = map(at: time)
        return .around((points ?? rect.corners).map(map.apply))
    }

    /// The same mark on a clock that shows `delta` seconds more. Nil when it would be over before zero; one that would
    /// begin before zero is already partly drawn there.
    public func moved(by delta: Double) -> Self? {
        var mark = self
        mark.end = end.map { $0 + delta }
        if let end = mark.end, end <= 0 { return nil }
        mark.start += delta
        if mark.start < 0 { mark.draw = max(0, mark.draw + mark.start); mark.start = 0 }
        mark.path = path?.shifted(by: delta)
        return mark
    }
}
