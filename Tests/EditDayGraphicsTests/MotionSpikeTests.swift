import Foundation
import Testing
@testable import EditDayGraphics

/// Phase 6 Task A, gate d3: the WebKit spike renders under `swift test` (main-actor WebKit, no blocking waits),
/// frame-exact before encode (a3) and after decode (b3); plus a canary for the `drawsBackground` KVC.
/// The time limit is for a render that hangs. It also counts waiting for the main actor, which alone takes 40–50 s in a full run.
@Suite(.serialized, .timeLimit(.minutes(3))) @MainActor
struct MotionSpikeTests {
    static func page(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "Fixtures/motion"))
    }

    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-motion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func barcodeClipIsFrameExactBeforeAndAfterEncode() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("a.mov"), second = dir.appendingPathComponent("b.mov")
        func options(_ out: URL, compare: URL?) throws -> MotionSpikeOptions {
            var options = MotionSpikeOptions(page: try Self.page("barcode"), output: out, width: 270, height: 480, fps: 30,
                                             seconds: 1, probe: .barcode, readback: true, compareWith: compare)
            // One encoder for both. In full runs the hardware one was free for one clip and taken for the other (maxDiff 28).
            options.softwareEncoder = true
            return options
        }
        let a = try await MotionSpikeRunner.run(try options(first, compare: nil))
        let b = try await MotionSpikeRunner.run(try options(second, compare: first))
        #expect(a.sizeExactFrames == 30 && a.snapshotWidth == 270 && a.snapshotHeight == 480)
        let pre = try #require(a.preEncode)
        #expect(pre.barcodeOK == 30 && pre.cssOK == 30 && pre.canvasOK == 30 && pre.clockOK == 30,
                "\(pre.firstFailure ?? "")")
        #expect(a.framesDigest == b.framesDigest, "pre-encode frames differ between runs")
        let back = try #require(b.readback)
        #expect(back.containsAlphaChannel && back.frames == 30)
        #expect(back.barcode?.barcodeOK == 30, "\(back.barcode?.firstFailure ?? "")")
        #expect((back.maxDiffVsOther ?? 255) <= 2)
    }

    /// Fails loudly if `setValue(false, forKey: "drawsBackground")` stops making the page transparent (ADR 0017).
    @Test func drawsBackgroundKVCKeepsThePageTransparent() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = try await MotionSpikeRunner.run(MotionSpikeOptions(
            page: try Self.page("alpha"), output: dir.appendingPathComponent("a.mov"), width: 270, height: 720,
            fps: 30, seconds: 0.1, method: .kvc, probe: .alpha))
        let p = try #require(report.preEncodePatches?.patches)
        #expect(p[0] == [0, 0, 0, 0], "transparent patch: \(p[0])")
        #expect(p[1] == [255, 255, 255, 255], "white patch: \(p[1])")
        #expect(abs(p[4][3] - 127.5) <= 2.5 && abs(p[4][0] - p[4][3]) <= 1, "50 % red: \(p[4])")
    }
}
