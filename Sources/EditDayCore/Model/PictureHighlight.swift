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
    /// Stroke width as a fraction of the canvas width; it does not grow with the camera's zoom.
    public var width: Double

    public init(id: String, shape: Shape = .ellipse, rect: NormalizedRect, start: Double = 0, end: Double? = nil,
                draw: Double = 0.5, color: String = PictureHighlight.defaultColor, width: Double = 0.01) {
        self.id = id; self.shape = shape; self.rect = rect; self.start = start; self.end = end
        self.draw = draw; self.color = color; self.width = width
    }

    enum CodingKeys: String, CodingKey { case id, shape, rect, start, end, draw, color, width }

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
    }

    public var isValid: Bool {
        [rect.x, rect.y, rect.width, rect.height, start, draw, width].allSatisfy(\.isFinite)
            && rect.width > 0 && rect.height > 0 && rect.x > -1 && rect.y > -1 && rect.maxX < 2 && rect.maxY < 2
            && start >= 0 && (0...30).contains(draw) && (0.001...0.1).contains(width)
            && (end.map { $0.isFinite && $0 > start } ?? true) && rgb != nil && !id.isEmpty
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
        return (drawn, opacity)
    }
}
