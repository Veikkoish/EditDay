import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

/// What a LUT does to the picture, in the frame, the preview and the export.
@Suite(.heavyMedia) struct RenderLUTTests {
    private static func pixels(_ image: CGImage) throws -> [UInt8] {
        try #require(GradeRenderer.pixels(of: image, width: image.width)).rgba
    }

    private static func lut(_ data: Data, on f: SessionFixture, amount: Double = 1) async throws {
        let url = f.dir.appendingPathComponent("derived/x.cube")
        try data.write(to: url)
        _ = try await AgentEdits(projectDir: f.dir).applyLUT(url, ["video"], amount: amount)
    }

    private static func content(_ f: SessionFixture) async throws -> SessionContent { try await AgentEdits(projectDir: f.dir).open().content }

    @Test(.enabled(if: hasFFmpeg), arguments: [1, 0.5]) func theFrameIsWhatTheReferenceMakesOfIt(_ amount: Double) async throws {
        let f = try SessionFixture(video: true), plain = try await Self.content(f)
        #expect(!plain.timeline.captions.isEmpty)
        try await Self.lut(LUTTests.swapped(), on: f, amount: amount)
        let graded = try await Self.content(f), time = 0.7
        let before = try Self.pixels(try await StillFrame.image(content: plain, atOutput: time))
        let after = try Self.pixels(try await StillFrame.image(content: graded, atOutput: time))
        var footage = 0, caption = 0, wrong = 0
        for i in stride(from: 0, to: before.count, by: 4) {
            let (r, g, b) = (Double(before[i]), Double(before[i + 1]), Double(before[i + 2]))
            let want = (r + (b - r) * amount, g - g / 2 * amount, b + (r - b) * amount)
            let got = (Double(after[i]), Double(after[i + 1]), Double(after[i + 2]))
            func near(_ a: (Double, Double, Double)) -> Bool { max(abs(a.0 - got.0), abs(a.1 - got.1), abs(a.2 - got.2)) <= 3 }
            if near(want) { footage += 1 } else if near((r, g, b)) { caption += 1 } else { wrong += 1 }
        }
        let all = Double(before.count / 4)
        // The soft edge of the letters is neither.
        #expect(Double(footage) / all > 0.9 && Double(caption) / all > 0.004 && Double(wrong) / all < 0.02, "\(footage) \(caption) \(wrong)")
    }

    @Test(.enabled(if: hasFFmpeg)) func oneThatChangesNothingChangesNothing() async throws {
        let f = try SessionFixture(video: true)
        let before = try Self.pixels(try await StillFrame.image(content: try await Self.content(f), atOutput: 0.7))
        try await Self.lut(LUTTests.swapped(33, identity: true), on: f)
        let after = try Self.pixels(try await StillFrame.image(content: try await Self.content(f), atOutput: 0.7))
        #expect(zip(before, after).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    @Test(.enabled(if: hasFFmpeg)) func theExportShowsWhatTheFrameShows() async throws {
        let f = try SessionFixture(video: true)
        try await Self.lut(LUTTests.swapped(65), on: f)
        let file = f.dir.appendingPathComponent("renders/lut.mp4")
        let made = try await RenderProject(paths: f.sb.paths).run(preview: true, out: file, projectDir: f.dir)
        #expect(made.notes?.contains { $0.contains("LUT") } != true)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let exported = try await generator.image(at: CMTime(value: 21, timescale: 30)).image
        let frame = try await StillFrame.image(content: try await Self.content(f), atOutput: 0.7)
        #expect(ReverseClipsTests.difference(frame, exported) < 6)
        // A file that is gone does not stop an export.
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent("assets/luts"))
        let without = try await RenderProject(paths: f.sb.paths).run(preview: true, out: file, projectDir: f.dir)
        #expect(without.notes?.contains { $0.contains("LUT x is missing") } == true)
    }

    @Test func aLargeOneIsQuickEnoughToDrag() throws {
        let data = LUTTests.swapped(65), start = ContinuousClock.now
        let lut = try CubeFile.parse(data, id: "speed")
        let read = start.duration(to: .now)
        var grade = ColorAdjust()
        grade.lut = AppliedLUT(name: "a", file: "f")
        let begun = ContinuousClock.now
        for i in 0..<5 { grade.exposure = Double(i) / 10; _ = GradeMath.cube(grade, luts: ["f": lut]) }
        let each = begun.duration(to: .now) / 5
        print("65 points: read \(read), bake \(each)")
        // Of a debug build on a busy Mac. A release build reads one in 20 ms and bakes it in 11.
        #expect(read < .seconds(10) && each < .seconds(4))
    }
}
