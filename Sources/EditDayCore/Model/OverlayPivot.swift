import Foundation


/// The point an overlay turns about, in fractions of its box, with the shape of the canvas, without which fractions cannot be turned.
/// Pictures turn about their middle. A graphic's box is the whole page, so that turns about what is on it (`RenderInputs`).
public struct OverlayPivot: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    /// Width / height of the canvas.
    public var aspect: Double

    public init(x: Double = 0.5, y: Double = 0.5, aspect: Double = 9.0 / 16) { self.x = x; self.y = y; self.aspect = aspect }

    /// Where it lies on the canvas once `box` is moved and enlarged by `t`.
    public func point(in box: NormalizedRect, _ t: OverlayTransform) -> (x: Double, y: Double) {
        let r = GraphicFootprint.rect(box, t)
        return (r.x + x * r.width, r.y + y * r.height)
    }

    /// `(dx, dy)` in canvas fractions turned clockwise by `degrees`, as on the screen.
    public func turned(_ dx: Double, _ dy: Double, by degrees: Double) -> (x: Double, y: Double) {
        let a = degrees * .pi / 180, w = dx * aspect
        return ((w * cos(a) - dy * sin(a)) / aspect, w * sin(a) + dy * cos(a))
    }
}
