import EditDayCore
import Foundation
import Testing
@testable import EditDayVision

@Suite struct RegionTrackerTests {
    private let rect = NormalizedRect(x: 0.35, y: 0.4, width: 0.3, height: 0.16)

    /// Largest distance of a tracked corner from where it really is, in fractions of the picture.
    private func error(_ track: RegionTrack, seedFrame: Int, map: (Int) -> AffineMap) -> Double {
        let w = MovingPicture.size.width, h = MovingPicture.size.height
        return track.samples.map { s in
            let n = Int((s.time * 30).rounded())
            guard let back = map(seedFrame).inverse else { return 1 }
            let truth = back.then(map(n)).scaled(x: 1 / w, y: 1 / h)
            return rect.corners.map { let a = s.map.apply($0), b = truth.apply($0); return hypot(a.x - b.x, a.y - b.y) }.max() ?? 1
        }.max() ?? 1
    }

    @Test(arguments: [true, false]) func followsAMovingTurningPicture(turned: Bool) async throws {
        let map = { (n: Int) in
            let t = Double(n) / 30
            return MovingPicture.move(x: 50 * sin(t * 2), y: 70 * t, turn: 0.12 * sin(t * 3), zoom: 1 + 0.2 * t)
        }
        let url = try await MovingPicture.write(frames: 45, turned: turned, map: map)
        defer { try? FileManager.default.removeItem(at: url) }
        // Pointed out in the middle, so it is followed both ways.
        let track = try await RegionTracker().track(url: url, range: 0...1.5, seeds: [RegionSeed(time: 20.0 / 30, corners: rect.corners)])
        #expect(track.samples.count == 45)
        #expect(!track.samples.contains { !$0.seen })
        #expect(zip(track.samples, track.samples.dropFirst()).allSatisfy { $0.time < $1.time })
        #expect(error(track, seedFrame: 20, map: map) < 0.004)
    }

    @Test func comesBackAfterSomethingPassedInFront() async throws {
        let map = { (n: Int) in MovingPicture.move(x: Double(n) * 0.7, y: Double(n) * 0.4) }
        // Frames 15–27 cover the thing and all around it.
        let url = try await MovingPicture.write(frames: 45, map: map) { (15..<28).contains($0) ? CGRect(x: 0, y: 130, width: 360, height: 420) : nil }
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try await RegionTracker().track(url: url, range: 0...1.5, seeds: [RegionSeed(time: 0, corners: rect.corners)])
        #expect(track.samples.contains { !$0.seen })
        let end = RegionTrack(samples: track.samples.filter { $0.time > 29.0 / 30 }, usedSurroundings: false)
        #expect(end.samples.filter(\.seen).count == 15)
        #expect(error(end, seedFrame: 0, map: map) < 0.006)
    }

    @Test func aSecondLookCorrectsThePath() async throws {
        let url = try await MovingPicture.write(frames: 30) { MovingPicture.move(x: Double($0), y: 0) }
        defer { try? FileManager.default.removeItem(at: url) }
        // The second look puts the outline elsewhere on purpose: the path has to pass through both.
        let moved = NormalizedRect(x: rect.x + 0.02 + 20.0 / 360, y: rect.y + 0.03, width: rect.width, height: rect.height)
        let track = try await RegionTracker().track(url: url, range: 0...1, seeds: [
            RegionSeed(time: 0, corners: rect.corners), RegionSeed(time: 20.0 / 30, corners: moved.corners)])
        func corner(_ frame: Int) throws -> PicturePoint {
            try #require(track.samples.first { abs($0.time - Double(frame) / 30) < 0.001 }).map.apply(rect.corners[0])
        }
        let (start, second, middle, end) = (try corner(0), try corner(20), try corner(10), try corner(29))
        #expect(abs(start.x - rect.x) < 0.003)
        #expect(abs(second.y - moved.y) < 0.003)
        #expect(abs(middle.y - (rect.y + 0.015)) < 0.004)
        #expect(abs(end.y - moved.y) < 0.004)
    }

    @Test func nothingToRecogniseIsAnError() async throws {
        let url = try await MovingPicture.write(frames: 5, map: { _ in MovingPicture.move(x: 5000, y: 0) })
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: VisionError.self) {
            _ = try await RegionTracker().track(url: url, range: 0...0.1, seeds: [RegionSeed(time: 0, corners: rect.corners)])
        }
    }

    @Test func cornersMayBeCountedFromAnywhere() async throws {
        let c = rect.corners, moved = c.map { PicturePoint(x: $0.x + 0.1, y: $0.y - 0.05) }
        for order in [[0, 1, 2, 3], [2, 3, 0, 1], [1, 2, 3, 0], [3, 2, 1, 0], [0, 3, 2, 1]] {
            #expect(RegionTracker.matched(order.map { moved[$0] }, to: c) == moved)
        }
        let url = try await MovingPicture.write(frames: 20) { _ in MovingPicture.move(x: 0, y: 0) }
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try await RegionTracker().track(url: url, range: 0...0.6, seeds: [
            RegionSeed(time: 0, corners: c), RegionSeed(time: 0.6, corners: [c[2], c[3], c[0], c[1]])])
        #expect(error(track, seedFrame: 0) { _ in MovingPicture.move(x: 0, y: 0) } < 0.004)
    }
}
