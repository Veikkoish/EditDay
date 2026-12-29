import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

@Suite(.heavyMedia) struct ClipFadeAudioTests {
    @Test func linkedTrimUsesOriginalAssetEnvelope() {
        let asset = CMTimeRange(start: .zero, duration: CompositionBuilder.time(4))
        let ramps = CompositionBuilder.fadeRamps(ClipFades(fadeIn: 1, fadeOut: 1), asset: asset,
            sourceStart: CompositionBuilder.time(0.5), sourceEnd: CompositionBuilder.time(3.5),
            outputStart: CompositionBuilder.time(2))
        #expect(ramps.count == 3)
        #expect(ramps.first?.range.start.seconds == 2)
        #expect(ramps.first?.start == 0.5 && ramps.first?.end == 1)
        #expect(ramps.last?.start == 1 && ramps.last?.end == 0.5)
        #expect(ramps.last?.range.end.seconds == 5)
    }

    @Test func decodedAudioFadesAndRespectsMute() async throws {
        let video = try CutawayRenderTests.fixture("rotated", "mp4")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let samples = (0..<16_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000) * 0.2) }
        let wav = try AudioSilenceTests.writeWAV(samples)
        defer { try? FileManager.default.removeItem(at: wav) }
        try FileManager.default.copyItem(at: wav, to: folder.appendingPathComponent("tone.wav"))
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)
        ], captions: [], cutaways: [])
        var audio = ProjectAudio()
        audio.camera.muted = true
        var clip = ProjectAudioTrack(id: UUID(), name: "Tone", asset: "tone.wav", referenceSource: nil, offset: 0)
        clip.fades = ClipFades(fadeIn: 0.3, fadeOut: 0.3)
        clip.level.gainDB = -6
        audio.tracks = [clip]
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": video], renderID: UUID(),
                                                      audio: audio, projectDir: folder)
        let pcm = try await AudioPass.read(built, frames: 48_000)
        func rms(_ start: Double, _ end: Double) -> Double {
            let channels = built.audioChannels
            let slice = pcm[(Int(start * 48_000) * channels)..<(Int(end * 48_000) * channels)]
            return sqrt(slice.reduce(0.0) { $0 + Double($1 * $1) } / Double(slice.count))
        }
        let middle = rms(0.4, 0.6)
        #expect(abs(middle - 0.2 / sqrt(2) * pow(10, -6.0 / 20)) < 0.005)
        #expect(rms(0.02, 0.08) < middle * 0.4)
        #expect(rms(0.92, 0.98) < middle * 0.4)
        let muted = built.audioTracks.last
        let mix = try #require(built.audioMix(master: 0))
        let params = try #require(mix.inputParameters.first { $0.trackID == muted?.trackID })
        var start: Float = -1
        #expect(params.getVolumeRamp(for: CompositionBuilder.time(0.1), startVolume: &start, endVolume: nil, timeRange: nil))
        #expect(start == 0)
    }
    @Test func trimmedMusicPlaysOnlyTheTrimmedRangeAtItsOffset() async throws {
        let video = try CutawayRenderTests.fixture("rotated", "mp4")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let samples = (0..<16_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000) * 0.2) }
        let wav = try AudioSilenceTests.writeWAV(samples)
        defer { try? FileManager.default.removeItem(at: wav) }
        try FileManager.default.copyItem(at: wav, to: folder.appendingPathComponent("tone.wav"))
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)
        ], captions: [], cutaways: [])
        var audio = ProjectAudio()
        audio.camera.muted = true
        var clip = ProjectAudioTrack(id: UUID(), name: "Tone", asset: "tone.wav", referenceSource: nil, offset: 0)
        clip.trimIn = 0.25; clip.trimOut = 0.75
        audio.tracks = [clip]
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": video], renderID: UUID(),
                                                      audio: audio, projectDir: folder)
        let pcm = try await AudioPass.read(built, frames: 48_000)
        func rms(_ start: Double, _ end: Double) -> Double {
            let channels = built.audioChannels
            let slice = pcm[(Int(start * 48_000) * channels)..<(Int(end * 48_000) * channels)]
            return sqrt(slice.reduce(0.0) { $0 + Double($1 * $1) } / Double(slice.count))
        }
        #expect(rms(0.3, 0.7) > 0.05)
        #expect(rms(0.0, 0.2) < 0.01)
        #expect(rms(0.8, 0.99) < 0.01)
    }

    /// Trimmed sound, and music longer than the video, must not stop dead in the middle of a wave: that clicks.
    @Test func trimmedEdgesAndTheEndOfTheVideoAreSoftened() async throws {
        let video = try CutawayRenderTests.fixture("rotated", "mp4")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A steady level shows every edge.
        let wav = try AudioSilenceTests.writeWAV([Float](repeating: 0.5, count: 32_000))
        defer { try? FileManager.default.removeItem(at: wav) }
        try FileManager.default.copyItem(at: wav, to: folder.appendingPathComponent("level.wav"))
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)
        ], captions: [], cutaways: [])
        for (trimIn, trimOut) in [(0.25, 0.75), (0.25, nil)] as [(Double?, Double?)] {
            var audio = ProjectAudio()
            audio.camera.muted = true
            var clip = ProjectAudioTrack(id: UUID(), name: "Level", asset: "level.wav", referenceSource: nil, offset: 0)
            clip.trimIn = trimIn; clip.trimOut = trimOut
            audio.tracks = [clip]
            let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": video], renderID: UUID(),
                                                          audio: audio, projectDir: folder)
            let pcm = try await AudioPass.readFaded(built, frames: 48_000)
            let steps = stride(from: built.audioChannels, to: pcm.count, by: built.audioChannels).map { abs(pcm[$0] - pcm[$0 - built.audioChannels]) }
            #expect((steps.max() ?? 1) < 0.05)
            #expect(abs(pcm[24_000 * built.audioChannels] - 0.5) < 0.01)
            #expect(abs(pcm.last ?? 1) < 0.01)
        }
    }

    @Test func decodedLinkedCutsKeepTheOriginalFadeEnvelope() async throws {
        let source = try CutawayRenderTests.fixture("rotated", "mp4")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let samples = (0..<16_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000) * 0.2) }
        let wav = try AudioSilenceTests.writeWAV(samples)
        defer { try? FileManager.default.removeItem(at: wav) }
        try FileManager.default.copyItem(at: wav, to: folder.appendingPathComponent("mic.wav"))
        let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: 0.25, outputStart: 0),
            .init(sourceId: "a", sourceIn: 0.75, sourceOut: 1, outputStart: 0.25)
        ], captions: [])
        var audio = ProjectAudio()
        audio.camera.muted = true
        var mic = ProjectAudioTrack(id: UUID(), name: "Mic", asset: "mic.wav", referenceSource: "a", offset: 0)
        mic.fades = ClipFades(fadeIn: 0.3, fadeOut: 0.3)
        mic.level.gainDB = -6
        audio.tracks = [mic]
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": source], renderID: UUID(), audio: audio, projectDir: folder)
        let pcm = try await AudioPass.read(built, frames: 24_000)
        func rms(_ start: Double, _ end: Double) -> Double {
            let slice = pcm[(Int(start * 48_000) * built.audioChannels)..<(Int(end * 48_000) * built.audioChannels)]
            return sqrt(slice.reduce(0.0) { $0 + Double($1 * $1) } / Double(slice.count))
        }
        let before = rms(0.2, 0.23), after = rms(0.27, 0.3)
        #expect(before > 0.04 && after > 0.04)
        #expect(abs(before - after) < 0.01)
        #expect(rms(0.02, 0.06) < before * 0.4)
        #expect(rms(0.44, 0.48) < after * 0.4)
    }

}
