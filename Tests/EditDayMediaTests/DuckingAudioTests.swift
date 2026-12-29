import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Ducking and volume points as they are heard. The sound is one steady level, so every sample shows the gain it got.
@Suite(.heavyMedia) struct DuckingAudioTests {
    private static let level: Float = 0.5
    private static let seconds = 12.0

    private struct Setup {
        var folder: URL, video: URL, timeline: RenderTimeline, audio: ProjectAudio

        func built() async throws -> BuiltComposition {
            try await CompositionBuilder.build(timeline: timeline, sources: ["a": video], renderID: UUID(), audio: audio, projectDir: folder)
        }
        /// One channel of the sound as exported, before mastering.
        func samples() async throws -> [Float] {
            let built = try await built(), channels = built.audioChannels
            let pcm = try await AudioPass.readFaded(built, frames: Int(DuckingAudioTests.seconds * 48_000))
            return stride(from: 0, to: pcm.count, by: channels).map { pcm[$0] }
        }
    }

    private func setup(_ change: (inout ProjectAudioTrack) -> Void) throws -> Setup {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wav = try AudioSilenceTests.writeWAV([Float](repeating: Self.level, count: Int(Self.seconds + 2) * 48_000), sampleRate: 48_000)
        try FileManager.default.moveItem(at: wav, to: folder.appendingPathComponent("music.wav"))
        var timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0)], captions: [])
        timeline.sequenceEnd = Self.seconds
        timeline.speech = HeardSpeech(spans: [.init(4, 6)])
        var audio = ProjectAudio()
        audio.camera.muted = true
        var track = ProjectAudioTrack(id: UUID(), name: "Music", asset: "music.wav", referenceSource: nil, offset: 0)
        track.sourceDuration = Self.seconds + 2
        change(&track)
        audio.tracks = [track]
        return Setup(folder: folder, video: try CutawayRenderTests.fixture("rotated", "mp4"), timeline: timeline, audio: audio)
    }

    @Test func musicIsDownUnderSpeechAndBackInTheGaps() async throws {
        let s = try setup { $0.duck = AudioDuck(by: 12); $0.level.gainDB = -6 }
        defer { try? FileManager.default.removeItem(at: s.folder) }
        let samples = try await s.samples()
        func decibels(_ time: Double) -> Double { 20 * log10(Double(samples[Int(time * 48_000)] / Self.level)) }
        for time in [1.0, 3.6, 8.0, 11] { #expect(abs(decibels(time) + 6) < 0.1, "\(time) s: \(decibels(time))") }
        for time in [4.0, 5, 6, 6.4] { #expect(abs(decibels(time) + 18) < 0.1, "\(time) s: \(decibels(time))") }
    }

    /// Level × volume points × fades × ducking, at every moment, without a jump between two samples.
    @Test func everythingTogetherIsWhatTheEnvelopeSays() async throws {
        let s = try setup {
            $0.duck = AudioDuck(by: 15)
            $0.offset = -0.5
            $0.trimIn = 1.2
            $0.fades = ClipFades(fadeIn: 5, fadeOut: 3)
            $0.volumeKeyframes = [(2.0, -20.0), (5, 0), (5.02, -30), (9, -3)].map { VolumeKeyframe(time: $0.0, gainDB: $0.1) }
            $0.level.gainDB = -3
        }
        defer { try? FileManager.default.removeItem(at: s.folder) }
        let samples = try await s.samples(), track = s.audio.tracks[0]
        let shape = TrackEnvelope(track, duration: Self.seconds + 2, timeline: s.timeline)
        var worst = 0.0, jump: Float = 0
        for i in stride(from: 48_000, to: samples.count - 4800, by: 7) {
            let time = Double(i) / 48_000
            // The one steep place is allowed a millisecond.
            if abs(time - 4.51) > 0.02 { worst = max(worst, abs(Double(samples[i] / Self.level) - Double(track.level.volume) * shape.gain(at: time + 0.5, output: time))) }
        }
        for (a, b) in zip(samples, samples.dropFirst()) { jump = max(jump, abs(a - b)) }
        #expect(worst < 0.004, "\(worst)")
        #expect(jump < 0.01, "\(jump)")
        #expect(samples[..<Int(0.69 * 48_000)].allSatisfy { $0 == 0 })
    }

    /// Without points and ducking the ramps are those of before this feature, to the last bit.
    @Test func fadesAloneAreUnchanged() {
        func before(_ fades: ClipFades, asset: CMTimeRange, first: Double, last: Double, output: CMTime, speed: Double) -> [CompositionBuilder.AudioRamp] {
            let duration = asset.duration.seconds, normalized = fades.normalized(duration: duration), origin = asset.start.seconds
            let points = ([first, last, origin + normalized.fadeIn, origin + duration - normalized.fadeOut]).filter { $0 >= first && $0 <= last }.sorted()
            return zip(points, points.dropFirst()).compactMap { a, b in
                let start = output + CompositionBuilder.time((a - first) / speed), end = output + CompositionBuilder.time((b - first) / speed)
                return b > a && end > start ? .init(range: CMTimeRange(start: start, end: end), start: Float(normalized.gain(at: a - origin, duration: duration)),
                                                    end: Float(normalized.gain(at: b - origin, duration: duration))) : nil
            }
        }
        for _ in 0..<300 {
            let fades = ClipFades(fadeIn: .random(in: 0...6), fadeOut: .random(in: 0...6)), speed = Double.random(in: 0.5...2)
            let asset = CMTimeRange(start: CompositionBuilder.time(.random(in: 0...2)), duration: CompositionBuilder.time(.random(in: 3...10)))
            let first = CompositionBuilder.time(asset.start.seconds + .random(in: 0...1)), last = CompositionBuilder.time(asset.end.seconds - .random(in: 0...1))
            let output = CompositionBuilder.time(.random(in: 0...20))
            let now = CompositionBuilder.fadeRamps(fades, asset: asset, sourceStart: first, sourceEnd: last, outputStart: output, speed: speed)
            let old = before(fades, asset: asset, first: first.seconds, last: last.seconds, output: output, speed: speed)
            #expect(now.map(\.range) == old.map(\.range) && now.map(\.start) == old.map(\.start) && now.map(\.end) == old.map(\.end))
        }
    }

    @Test func aTrackThatUsesNeitherGetsNoRampsAtAll() async throws {
        let s = try setup { _ in }
        defer { try? FileManager.default.removeItem(at: s.folder) }
        let built = try await s.built()
        #expect(built.audioRamps.isEmpty)
        #expect(try await s.samples()[48_000] == Self.level.rounded16)
    }

    /// AVFoundation stops the app with an exception when two ramps of a track lie over each other. Many short clips of a linked
    /// recording at odd speeds, with everything switched on, must never do that.
    @Test func rampsNeverOverlap() async throws {
        for round in 0..<12 {
            var s = try setup {
                $0.referenceSource = "a"
                $0.offset = .random(in: -0.3...0.3)
                // Not a voice, so that it is ducked too.
                $0.voice = false
                $0.duck = AudioDuck(by: .random(in: 1...40))
                $0.fades = ClipFades(fadeIn: .random(in: 0...1), fadeOut: .random(in: 0...1))
                $0.volumeKeyframes = (0..<8).map { _ in VolumeKeyframe(time: .random(in: 0...2), gainDB: .random(in: -60...0)) }
            }
            defer { try? FileManager.default.removeItem(at: s.folder) }
            var at = Double.random(in: 0...0.1), segments: [RenderTimeline.Segment] = []
            for _ in 0..<40 {
                let from = Double.random(in: 0...1.5), length = Double.random(in: 0.05...0.4), speed = Double.random(in: 0.5...2)
                segments.append(.init(sourceId: "a", sourceIn: from, sourceOut: from + length, outputStart: at, includeAudio: nil, speed: speed))
                at += length / speed + (round.isMultiple(of: 2) ? 0 : .random(in: 0...0.01))
            }
            s.timeline.segments = segments
            s.timeline.sequenceEnd = nil
            s.timeline.speech = HeardSpeech(spans: [.init(3, 4), .init(8, 8.5)])
            let built = try await s.built(), ramps = try #require(built.audioRamps.values.first)
            #expect(ramps.count > 40)
            for (a, b) in zip(ramps, ramps.dropFirst()) { #expect(a.range.end <= b.range.start && a.range.duration > .zero && b.range.duration > .zero) }
            // This is where it would stop.
            #expect(built.audioMix(master: 0.7) != nil)
        }
    }

    /// Two pieces whose rounded ends cross by a tick.
    @Test func crossingRampsAreCutToSize() {
        func ramp(_ from: Int64, _ to: Int64) -> CompositionBuilder.AudioRamp {
            .init(range: CMTimeRange(start: CMTime(value: from, timescale: 30_000), end: CMTime(value: to, timescale: 30_000)), start: 0, end: 1)
        }
        let out = CompositionBuilder.separated([ramp(20, 30), ramp(0, 21), ramp(29, 30), ramp(30, 40)])
        #expect(out.map(\.range.start.value) == [0, 21, 30] && out.map(\.range.end.value) == [21, 30, 40])
    }
}

private extension Float {
    /// As a 16-bit file stores it.
    var rounded16: Float { (self * 32767).rounded() / 32768 }
}
