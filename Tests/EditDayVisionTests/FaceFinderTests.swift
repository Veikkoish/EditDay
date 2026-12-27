import CoreGraphics
import Testing
@testable import EditDayVision

@Suite struct FaceFinderTests {
    @Test func boxesCountFromTheTop() {
        let face = FaceFinder.fromTop(CGRect(x: 0.2, y: 0.6, width: 0.1, height: 0.3))
        #expect(abs(face.x - 0.2) < 1e-9 && abs(face.y - 0.1) < 1e-9 && face.width == 0.1 && face.height == 0.3)
    }
}
