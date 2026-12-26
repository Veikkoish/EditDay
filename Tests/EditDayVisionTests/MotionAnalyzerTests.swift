import EditDayCore
import Foundation
import Testing
@testable import EditDayVision

@Suite struct MotionAnalyzerTests {
    @Test(arguments: [true, false]) func measuresAShakyCamera(turned: Bool) async throws {
        let map = { (n: Int) in
            let t = Double(n) / 30
            return MovingPicture.move(x: 6 * sin(t * 20) + 40 * t, y: 5 * sin(t * 26), turn: 0.01 * sin(t * 17))
        }
        let url = try await MovingPicture.write(frames: 60, turned: turned, map: map)
        defer { try? FileManager.default.removeItem(at: url) }
        let motion = try await MotionAnalyzer().analyze(url: url)
        #expect(motion.isValid && motion.frames.count == 60 && motion.followed == 1 && motion.frames.last?.run == 0)
        let w = MovingPicture.size.width
        let first = try #require(map(0).inverse), worst = motion.frames.indices.map { n -> Double in
            let truth = first.then(map(n)).scaled(x: 1 / w, y: 1 / w), p = PicturePoint(x: 0.5, y: 0.9)
            guard let a = motion.frames[n].map?.apply(p) else { return 1 }
            return hypot(a.x - truth.apply(p).x, a.y - truth.apply(p).y)
        }.max()
        #expect((worst ?? 1) < 0.0015)
        #expect(motion.shake > 0.005)
    }

    @Test func aHardCutStartsANewRun() async throws {
        // Far enough that nothing of the first picture is left.
        let url = try await MovingPicture.write(frames: 40) { MovingPicture.move(x: $0 < 20 ? 0 : 390, y: Double($0)) }
        defer { try? FileManager.default.removeItem(at: url) }
        let motion = try await MotionAnalyzer().analyze(url: url)
        #expect(motion.frames.count == 40 && motion.followed == 1)
        #expect(motion.frames[..<20].allSatisfy { $0.run == 0 } && motion.frames[20...].allSatisfy { $0.run == 1 })
    }

    @Test func nothingToSeeIsLost() async throws {
        let url = try await MovingPicture.write(frames: 24, map: { _ in .identity }) {
            (8..<20).contains($0) ? CGRect(x: 0, y: 0, width: 360, height: 640) : nil
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let motion = try await MotionAnalyzer().analyze(url: url)
        #expect(motion.isValid && motion.frames[..<8].allSatisfy { $0.map != nil } && motion.frames[8..<20].allSatisfy { $0.map == nil })
        #expect(motion.frames[20...].allSatisfy { $0.map != nil })
    }
}
