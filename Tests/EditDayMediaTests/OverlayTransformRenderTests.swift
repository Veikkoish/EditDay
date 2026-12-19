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

}
