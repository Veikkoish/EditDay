import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

struct ExportValidationTests {
    @Test func diskHeadroomAndOutputChecks() throws {
        let bytes = ExportValidation.requiredBytes(duration: 60, bitsPerSecond: 12_000_000)
        #expect(bytes > 150_000_000)
        #expect(throws: RenderError.self) { try ExportValidation.checkSpace(available: 1, required: bytes, path: "/tmp/out") }
        try ExportValidation.checkSpace(available: nil, required: bytes, path: "/tmp/out")
        try ExportValidation.checkSpace(available: bytes, required: bytes, path: "/tmp/out")
        try ExportValidation.check(duration: 10.02, expected: 10, fps: 30, hasVideo: true,
                                   hasAudio: true, expectsAudio: true, path: "/tmp/out")
        #expect(throws: RenderError.self) {
            try ExportValidation.checkVideo(duration: 9, expected: 10, size: CGSize(width: 64, height: 64),
                expectedSize: CGSize(width: 64, height: 64), fps: 30, path: "/tmp/out")
        }
        #expect(throws: RenderError.self) {
            try ExportValidation.checkVideo(duration: 10, expected: 10, size: CGSize(width: 64, height: 32),
                expectedSize: CGSize(width: 64, height: 64), fps: 30, path: "/tmp/out")
        }
        for (duration, video, audio) in [(9.0, true, true), (10.0, false, true), (10.0, true, false)] {
            #expect(throws: RenderError.self) {
                try ExportValidation.check(duration: duration, expected: 10, fps: 30, hasVideo: video,
                                           hasAudio: audio, expectsAudio: true, path: "/tmp/out")
            }
        }
    }

    @Test func cancelledVerificationPreservesOldOutputAndRemovesPartialFile() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        let id = UUID()
        OverlayRegistry.register(RedCaptionProvider(), for: id)
        defer { OverlayRegistry.unregister(id) }
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 0.75, outputStart: 0)
        ], captions: [])
        let out = dir.appendingPathComponent("existing.mp4")
        let original = Data("previous successful export".utf8)
        try original.write(to: out)
        let result = await Task { () -> Result<Void, RenderError> in
            do throws(RenderError) {
                let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: id)
                _ = try await Exporter.export(built: built, timeline: timeline, to: out, preset: .preview,
                    audio: .default, progress: nil, mastering: CancelVerification())
                return .success(())
            } catch { return .failure(error) }
        }.value
        if case .failure(let error) = result { #expect(error == .cancelled) }
        else { Issue.record("Expected cancellation") }
        #expect(try Data(contentsOf: out) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["existing.mp4"])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: id)
        _ = try await Exporter.export(built: built, timeline: timeline, to: out, preset: .preview, audio: .default)
        #expect(try await RenderTestSupport.videoInfo(out).hasAudio)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["existing.mp4"])
    }
}

private struct CancelVerification: AudioMastering {
    func measure(samples: [Float], sampleRate: Double, channels: Int) -> Loudness {
        DefaultMastering().measure(samples: samples, sampleRate: sampleRate, channels: channels)
    }
    func limit(_ samples: inout [Float], sampleRate: Double, channels: Int, ceilingDBTP: Double) {
        DefaultMastering().limit(&samples, sampleRate: sampleRate, channels: channels, ceilingDBTP: ceilingDBTP)
    }
    func measure(file: URL) async throws(RenderError) -> Loudness {
        withUnsafeCurrentTask { $0?.cancel() }
        return Loudness(integratedLUFS: -20, truePeakDBTP: -1, samplePeakDBFS: -1)
    }
}
