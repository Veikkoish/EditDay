import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let simRaw = repoRoot.appendingPathComponent("refs/sim/raw.mp4")
private let hasSim = FileManager.default.fileExists(atPath: simRaw.path)
private let slow = ProcessInfo.processInfo.environment["EDITDAY_SLOW_TESTS"] == "1"

@Suite(.heavyMedia) struct RenderSimTests {
    /// The SIM raw is 1920×1080 HEVC with rotation −90: it must compose upright into 1080×1920.
    @Test(.enabled(if: hasSim))
    func simRawComposesUpright() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let timeline = RenderTimeline(width: 1080, height: 1920, fps: 30,
                                      segments: [.init(sourceId: "a", sourceIn: 10, sourceOut: 12, outputStart: 0)],
                                      captions: [])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": simRaw],
                                                       renderSize: CGSize(width: 540, height: 960), renderID: UUID())
        let out = dir.appendingPathComponent("sim-preview.mp4")
        _ = try await Exporter.export(built: built, timeline: timeline, to: out, preset: .preview, audio: .default,
                                      progress: nil)
        let info = try await RenderTestSupport.videoInfo(out)
        #expect(info.size == CGSize(width: 540, height: 960))
        #expect(abs(info.duration - 2.0) <= 1.0 / 30 + 1e-6)

        let rendered = try await RenderTestSupport.frame(out, at: 1.0)
        let reference = try await RenderTestSupport.frame(simRaw, at: 11.0)
        #expect(reference.width == 1080 && reference.height == 1920)
        let diff = RenderTestSupport.meanAbsDiff(rendered, reference, width: 54, height: 96)
        #expect(diff < 6, "upright diff \(diff)")
        // Sanity: the comparison would catch an upside-down frame.
        let flipped = try #require(rotate180(reference))
        let wrong = RenderTestSupport.meanAbsDiff(rendered, flipped, width: 54, height: 96)
        print("render sim: upright diff \(diff), flipped diff \(wrong)")
        #expect(wrong > diff * 2, "flipped diff \(wrong) vs \(diff)")
    }

    /// Render speed + loudness on the full SIM raw (EDITDAY_SLOW_TESTS=1). Writes workspace/p3-full.mp4.
    @Test(.enabled(if: hasSim && slow))
    func simFullFinalExport() async throws {
        let timeline = RenderTimeline(width: 1080, height: 1920, fps: 30,
                                      segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 115.2, outputStart: 0)],
                                      captions: [])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": simRaw], renderID: UUID())
        let out = repoRoot.appendingPathComponent("workspace/p3-full.mp4")
        let report = try await Exporter.export(built: built, timeline: timeline, to: out, preset: .final,
                                               audio: .default, progress: nil)
        print("p3-full: elapsed \(report.elapsed) s for \(report.duration) s; in \(String(describing: report.loudnessIn)); "
              + "out \(String(describing: report.loudnessOut)); gain \(report.gainDB) dB")
        let info = try await RenderTestSupport.videoInfo(out)
        #expect(info.size == CGSize(width: 1080, height: 1920))
        let lout = try #require(report.loudnessOut)
        #expect(abs(lout.integratedLUFS - -14) <= 1)
        #expect(lout.truePeakDBTP <= -1 + 0.1)
    }

    /// Cancelling mid-export (while the video pump is appending) throws `.cancelled` promptly instead of hanging.
    /// The cancel is triggered by the first progress report, not a fixed sleep.
    @Test(.enabled(if: hasSim), .timeLimit(.minutes(1)))
    func exportCancels() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let timeline = RenderTimeline(width: 1080, height: 1920, fps: 30,
                                      segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 60, outputStart: 0)],
                                      captions: [])
        let out = dir.appendingPathComponent("cancel.mp4")
        let (progress, progressSink) = AsyncStream.makeStream(of: Double.self)
        let task = Task {
            defer { progressSink.finish() }
            let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": simRaw],
                                                           renderID: UUID())
            return try await Exporter.export(built: built, timeline: timeline, to: out, preset: .final,
                                             audio: .default, progress: { progressSink.yield($0) })
        }
        for await fraction in progress where fraction > 0 && fraction < 0.9 { break }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("export finished despite cancel")
        } catch {
            #expect(error as? RenderError == .cancelled, "\(error)")
        }
    }

    private func rotate180(_ image: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: CGFloat(image.width), y: CGFloat(image.height))
        ctx.rotate(by: .pi)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
}
