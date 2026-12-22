import AVFoundation
import CoreImage
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

@Suite struct ClipSpeedAdjustRenderTests {
    @Test func speedScalesCompositionDuration() async throws {
        let video = try CutawayRenderTests.fixture("rotated", "mp4")
        func duration(_ speed: Double) async throws -> Double {
            let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
                .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0, cropMode: "center", includeAudio: nil,
                      speed: speed)
            ], captions: [], cutaways: [])
            let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": video], renderID: UUID())
            return built.duration.seconds
        }
        #expect(abs(try await duration(1) - 1) < 0.01)
        #expect(abs(try await duration(4) - 0.25) < 0.01)
    }

    @Test func adjustChangesPixelsAndIdentityDoesNot() {
        let base = CIImage(color: CIColor(red: 0.3, green: 0.3, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        func pixel(_ image: CIImage) -> [Float] {
            var out = [Float](repeating: 0, count: 4)
            EditDayCompositor.ciContext.render(image, toBitmap: &out, rowBytes: 16, bounds: CGRect(x: 1, y: 1, width: 1, height: 1),
                                               format: .RGBAf, colorSpace: nil)
            return out
        }
        let plain = pixel(base)
        func graded(_ a: ColorAdjust) -> [Float] {
            var grades = GradeSet()
            grades.clips["c"] = GradeStage.make(a)
            return pixel(EditDayCompositor.graded(base, by: grades, of: "c", canvas: CGSize(width: 4, height: 4)))
        }
        #expect(graded(ColorAdjust()) == plain)
        #expect(graded(ColorAdjust(exposure: 1))[0] > plain[0] + 0.1)
        let warm = graded(ColorAdjust(temperature: 0.8))
        #expect(warm[0] > warm[2])
        // The cube draws what the maths says.
        let grade = ColorAdjust(exposure: 0.4, contrast: 0.3, saturation: 0.2, temperature: 0.3, shadows: 0.2)
        let expected = GradeMath.apply(grade, to: SIMD3(0.3, 0.3, 0.3)), drawn = graded(grade)
        for c in 0..<3 { #expect(abs(Double(drawn[c]) - expected[c]) < 0.01) }
    }
}
