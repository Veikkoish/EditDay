import AVFoundation
import CoreImage
import Foundation
import Synchronization
import Testing
@testable import EditDayVision

@Suite struct PersonMatteTests {
    @Test func orientationFollowsTheTrackRotation() {
        #expect(PersonMatte.orientation(for: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)) == .right)
        #expect(PersonMatte.orientation(for: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1920)) == .left)
        #expect(PersonMatte.orientation(for: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080)) == .down)
        #expect(PersonMatte.orientation(for: .identity) == .up)
    }

    /// An upright 3:4 mask stretched back into a landscape buffer: sizes and the corner that ends up where.
    @Test func anEmptyMaskIsNoticed() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 200)
        let empty = CIImage(color: .black).cropped(to: frame)
        let person = CIImage(color: .white).cropped(to: CGRect(x: 10, y: 0, width: 50, height: 100)).composited(over: empty)
        #expect(MatteJob.coverage(empty) < 0.003)
        #expect(abs(MatteJob.coverage(person) - 0.25) < 0.01)
    }

    @Test func bufferGeometryInvertsTheUprightStep() throws {
        // Upright 30×40 mask, white only in its top-left 15×20 quadrant (CI: y from the bottom).
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 20, width: 15, height: 20))
        let mask = white.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 30, height: 40)))
        let rot = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 36, ty: 0)  // -90 display rotation, natural 64×36
        let out = PersonMatte.toBufferGeometry(mask, transform: rot, natural: CGSize(width: 64, height: 36))
        #expect(out.extent == CGRect(x: 0, y: 0, width: 64, height: 36))
        // Going upright again (the compositor's step) must put white back in the top-left quadrant.
        let upright = CGAffineTransform(a: rot.a, b: -rot.b, c: -rot.c, d: rot.d, tx: 0, ty: 0)
        var back = out.transformed(by: upright)
        back = back.transformed(by: CGAffineTransform(translationX: -back.extent.minX, y: -back.extent.minY))
        #expect(back.extent.size == CGSize(width: 36, height: 64))
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func value(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
            var px = [UInt8](repeating: 0, count: 4)
            ctx.render(back, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
            return px[0]
        }
        #expect(value(4, 60) > 250)   // top-left (CI y high)
        #expect(value(30, 60) < 5)    // top-right
        #expect(value(4, 4) < 5)      // bottom-left
    }

    /// A cutout the user stops must end at once and leave nothing behind.
    @Test(.timeLimit(.minutes(1))) func cancellingStopsAtOnceAndLeavesNothing() async throws {
        let source = try await MovingPicture.write(frames: 60) { _ in MovingPicture.move(x: 0, y: 0) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("matte-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: source); try? FileManager.default.removeItem(at: dir) }
        let (reports, report) = AsyncStream.makeStream(of: Double.self)
        // The work waits for the cancel, so that a busy Mac cannot finish it first.
        let cancelled = DispatchSemaphore(value: 0), frames = Mutex(0)
        let task = Task {
            try await PersonMatte.generate(source: source, to: dir.appendingPathComponent("matte.mov"),
                                           mask: { _, _ in
                                               if frames.withLock({ $0 += 1; return $0 }) == 5 { cancelled.wait() }
                                               return nil
                                           }, progress: { report.yield($0) })
        }
        for await _ in reports { break }
        task.cancel()
        cancelled.signal()
        await #expect(throws: VisionError.self) { _ = try await task.value }
        #expect(frames.withLock { $0 } <= 6)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) == [])
    }

    /// The SIM spike: `EDITDAY_MATTE_SPIKE=<source> [EDITDAY_MATTE_LEVEL=accurate] swift test --filter matteSpike`.
    /// Writes the matte next to `EDITDAY_MATTE_OUT` and prints time, size and decode determinism.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EDITDAY_MATTE_SPIKE"] != nil))
    func matteSpike() async throws {
        let env = ProcessInfo.processInfo.environment
        let source = URL(fileURLWithPath: try #require(env["EDITDAY_MATTE_SPIKE"]))
        let level = MatteLevel(rawValue: env["EDITDAY_MATTE_LEVEL"] ?? "accurate") ?? .accurate
        let out = URL(fileURLWithPath: env["EDITDAY_MATTE_OUT"] ?? NSTemporaryDirectory() + "matte-\(level).mov")
        let report = try await PersonMatte.generate(source: source, to: out, level: level)
        print("matte \(level): \(report.frames) frames in \(report.wallSeconds) s (\(report.wallSeconds * 1000 / Double(report.frames)) ms/f), \(report.bytes) bytes, mask \(report.maskWidth)x\(report.maskHeight)")
        // Decode determinism: the same frames, sequentially and in random order, zero tolerance.
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let times = [1.0, 20.0, 50.0, 90.0].map { CMTime(seconds: $0, preferredTimescale: 600) }
        func data(_ t: CMTime) async throws -> Data {
            let image = try await gen.image(at: t).image
            return try #require(image.dataProvider?.data as Data?)
        }
        var seq: [Data] = []
        for t in times { seq.append(try await data(t)) }
        for i in [2, 0, 3, 1] { #expect(try await data(times[i]) == seq[i], "frame \(i) differs under random access") }
    }
}
