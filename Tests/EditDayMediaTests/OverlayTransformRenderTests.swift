import CoreImage
import EditDayCore
import Testing
@testable import EditDayMedia

struct OverlayTransformRenderTests {
    @Test func scalingTranslationAndOpacityBlendWithoutChangingTheBackground() throws {
        let canvas = CGSize(width: 64, height: 64)
        let bounds = CGRect(origin: .zero, size: canvas)
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: bounds)
        let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: bounds)
        let layer = EditDayCompositor.transformedOverlay(red, box: bounds,
            transform: OverlayTransform(x: 0.25, y: 0.25, scale: 0.5, opacity: 0.5), canvas: canvas)
        let image = layer.composited(over: blue)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func pixel(x: Int, y: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let inside = pixel(x: 50, y: 10)
        #expect(abs(Int(inside[0]) - 128) <= 2 && abs(Int(inside[2]) - 128) <= 2 && inside[3] == 255)
        #expect(pixel(x: 5, y: 5) == [0, 0, 255, 255])
        #expect(pixel(x: 50, y: 50) == [0, 0, 255, 255], "Positive Y must move down in top-left editor coordinates")
        let unchanged = EditDayCompositor.transformedOverlay(red, box: bounds, transform: nil, canvas: canvas)
        #expect(unchanged.extent == bounds)
    }
    @Test func pictureFadeMultipliesOpacityAndZeroFadeRevealsBackground() {
        let size = CGSize(width: 4, height: 4), box = CGRect(x: 0, y: 0, width: 4, height: 4)
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: box)
        let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: box)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func pixel(_ layer: CIImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(layer.composited(over: blue), toBitmap: &bytes, rowBytes: 4,
                bounds: CGRect(x: 1, y: 1, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let faded = EditDayCompositor.transformedOverlay(red, box: box, transform: OverlayTransform(opacity: 0.4), canvas: size, fade: 0.5)
        #expect(abs(Int(pixel(faded)[0]) - 51) <= 2)
        let off = EditDayCompositor.transformedOverlay(red, box: box, transform: nil, canvas: size, fade: 0)
        #expect(pixel(off) == [0, 0, 255, 255])
    }

    /// A graphic with a backdrop moves without showing the backdrop's edge; without one it moves as it is.
    @Test func aBackdropStaysOverTheCanvasWhileTheGraphicMoves() {
        let size = CGSize(width: 40, height: 40), box = CGRect(origin: .zero, size: size)
        let shade = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.5)).cropped(to: box)
        let dot = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 10, y: 10, width: 20, height: 20))
        let graphic = dot.composited(over: shade), white = CIImage(color: .white).cropped(to: box)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func grey(_ look: OverlayLook, backdrop: Bool, transform: OverlayTransform? = nil) -> Int {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(EditDayCompositor.transformedOverlay(graphic, box: box, transform: transform, canvas: size, look: look, hasBackdrop: backdrop)
                .composited(over: white), toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 2, y: 37, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return Int(bytes[1])
        }
        for look in [OverlayLook(y: 0.5), OverlayLook(scale: 0.5)] {
            #expect(abs(grey(look, backdrop: true) - 128) <= 2 && grey(look, backdrop: false) == 255)
            // Made smaller by hand, its edge shows at rest too.
            #expect(grey(look, backdrop: true, transform: OverlayTransform(scale: 0.5)) == 255)
        }
        #expect(abs(grey(.rest, backdrop: true) - 128) <= 2)
    }

    @Test func rotationIsClockwiseAboutThePivot() {
        let canvas = CGSize(width: 40, height: 80), box = CGRect(origin: .zero, size: canvas)
        // A bar from the middle up to the top edge.
        let bar = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 18, y: 40, width: 4, height: 16))
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func red(_ t: OverlayTransform, _ pivot: OverlayPivot?, _ x: Int, _ y: Int) -> Bool {
            var bytes = [UInt8](repeating: 0, count: 4)
            let image = EditDayCompositor.transformedOverlay(bar, box: box, transform: t, canvas: canvas, pivot: pivot)
                .composited(over: CIImage(color: .black).cropped(to: box))
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return bytes[0] > 200
        }
        let quarter = OverlayTransform(rotation: 90)
        #expect(red(quarter, nil, 32, 40) && !red(quarter, nil, 8, 40) && !red(quarter, nil, 20, 52), "Up turns to the right")
        #expect(red(OverlayTransform(rotation: -90), nil, 8, 40))
        // About the top of the bar (20 % down from the top is y 64 here, 30 % is 56): it hangs to the left.
        #expect(red(quarter, OverlayPivot(x: 0.5, y: 0.3, aspect: 0.5), 10, 56))
        // Moved first, then turned about the moved pivot.
        #expect(red(OverlayTransform(y: 0.25, rotation: 90), nil, 32, 20))
    }
}
