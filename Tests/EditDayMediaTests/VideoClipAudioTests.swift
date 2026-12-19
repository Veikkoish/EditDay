import AVFoundation
import EditDayCore
import Testing
@testable import EditDayMedia

struct VideoClipAudioTests {
    @Test func noVideoMappingsDoesNotAddAnEmptyAudioTrack() async throws {
        let asset = AVURLAsset(url: try CutawayRenderTests.fixture("rotated", "mp4"))
        let composition = AVMutableComposition()
        let video = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let result = try await CompositionBuilder.addVideoAudio(asset: asset, video: video, composition: composition)
        #expect(result.tracks.isEmpty)
        #expect(try await composition.loadTracks(withMediaType: .audio).isEmpty)
    }

    @Test(.enabled(if: renderHasFFmpeg)) func optedInClipsFollowTrimAndLoopsAndExportSound() async throws {
        let overlay = try CutawayRenderTests.fixture("rotated", "mp4")
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try RenderTestSupport.makeRotatedSource(in: dir)
        let id = UUID()
        OverlayRegistry.register(RedCaptionProvider(), for: id)
        defer { OverlayRegistry.unregister(id) }
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 3, outputStart: 0)
        ], captions: [], cutaways: [
            .init(id: "one", kind: "video", asset: "clip.mp4", outputStart: 0.25, outputEnd: 1,
                  assetIn: 0.1, lane: -1, mediaOffset: 0.1, includeAudio: true),
            .init(id: "two", kind: "video", asset: "clip.mp4", outputStart: 1.25, outputEnd: 3,
                  lane: -1, mediaOffset: 0.25, isManual: true, includeAudio: true)
        ])
        var audio = ProjectAudio()
        audio.camera.muted = true
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
            cutawayAssets: ["one": overlay, "two": overlay], renderID: id, audio: audio)
        try #require(built.audioTracks.count == 3)
        for (video, audio) in zip(built.videoTracks.dropFirst(), built.audioTracks.dropFirst()) {
            let videoMappings = try await video.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
            let audioMappings = try await audio.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
            #expect(videoMappings.count == audioMappings.count)
            for (v, a) in zip(videoMappings, audioMappings) {
                #expect(abs(v.source.start.seconds - a.source.start.seconds) < 0.001)
                #expect(abs(v.target.start.seconds - a.target.start.seconds) < 0.001)
                #expect(abs(v.target.duration.seconds - a.target.duration.seconds) < 0.001)
            }
        }
        let samples = try await AudioPass.read(built, frames: 3 * 48000)
        #expect(samples.prefix(4800).allSatisfy { abs($0) < 0.0001 })
        #expect(samples.dropFirst(24000).prefix(12000).contains { abs($0) > 0.001 })
        #expect(samples.dropFirst(72000).contains { abs($0) > 0.001 })
        let out = dir.appendingPathComponent("video-audio.mp4")
        let report = try await Exporter.export(built: built, timeline: timeline, to: out, preset: .preview, audio: .default)
        #expect(try await RenderTestSupport.videoInfo(out).hasAudio)
        #expect(report.loudnessOut != nil)
    }

    @Test(.enabled(if: renderHasFFmpeg)) func oldClipsAndGraphicsStaySilent() async throws {
        let dir = try RenderTestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try RenderTestSupport.makeRotatedSource(in: dir)
        let overlay = try CutawayRenderTests.fixture("rotated", "mp4")
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 2, outputStart: 0)
        ], captions: [], cutaways: [
            .init(id: "old", kind: "video", asset: "clip.mp4", outputStart: 0, outputEnd: 0.75, lane: -1),
            .init(id: "graphic", kind: "video", asset: "clip.mp4", outputStart: 1, outputEnd: 1.75, includeAudio: true)
        ])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source],
            cutawayAssets: ["old": overlay, "graphic": overlay], renderID: UUID())
        #expect(built.audioTracks.count == 1)
        #expect(built.drawnCutaways == 2)
    }
}
