@preconcurrency import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia
@testable import EditDayPipeline

/// Ducking and volume points from `eday` to the player and the export. Words of the fixture: 0.5–2.0 s and 3.5–5.5 s of 6 s.
@Suite struct DuckingSessionTests {
    private let music = UUID(), voice = UUID()

    /// 9 s of music under a 6 s clip, and a voice-over that is not there yet.
    private func fixture(video: Bool = false, _ change: (inout Project, inout ProjectAudio) -> Void = { _, _ in }) throws -> SessionFixture {
        let f = try SessionFixture(video: video)
        try Self.steady(f.dir.appendingPathComponent("assets/audio/song.wav"), seconds: 9, level: 0.25)
        try Self.steady(f.dir.appendingPathComponent("assets/audio/voice.wav"), seconds: 1, level: 0.001)
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 6)]
            var mix = ProjectAudio()
            // No sourceDuration, as in older projects.
            mix.tracks = [ProjectAudioTrack(id: music, name: "song.wav", asset: "assets/audio/song.wav", referenceSource: nil, offset: 0)]
            change(&p, &mix)
            p.audioMix = mix
            return "setup"
        }
        return f
    }

    private static func steady(_ url: URL, seconds: Int, level: Float) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 48_000)))
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData?[0][i] = level }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    private func track(_ f: SessionFixture, _ id: UUID? = nil) throws -> ProjectAudioTrack {
        try #require(f.store.load().audioMix?.tracks.first { $0.id == id ?? music })
    }

    @Test func duckingIsOneUndoStepAndFollowsLaterCuts() async throws {
        let f = try fixture(), edits = AgentEdits(projectDir: f.dir)
        let before = try f.store.load()
        let made = try await edits.duck([], by: 14)
        #expect(made.version == before.version + 1 && made.id == music.uuidString && made.lines.first?.contains("14 dB") == true)
        #expect(try track(f).duck == AudioDuck(by: 14))
        let session = try await ProjectSession.open(f.dir, watch: false)
        #expect(await session.content.timeline.speech?.spans == [.init(0.5, 2), .init(3.5, 5.5)])
        // "second part" goes: the speech after it comes earlier, and nothing was stored about it.
        _ = try await session.removeWords(3...4)
        let later = try #require(await session.content.timeline.speech)
        #expect(later.spans.last.map { $0.end < 5.5 } == true)
        _ = try await session.undo()
        _ = try await session.undo()
        #expect(await session.content.timeline.speech == nil)
        #expect(try f.store.load().audioMix == before.audioMix)
        let again = try await edits.duck([music.uuidString.lowercased()], by: nil)
        #expect(again.lines.last?.contains("nothing changed") == true)
    }

    @Test func voicesAreRefusedAndMusicCanBeTold() async throws {
        let f = try fixture { _, mix in
            mix.tracks.append(ProjectAudioTrack(id: voice, name: "narration.wav", asset: "assets/audio/voice.wav", referenceSource: nil, offset: 7))
        }
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.setVoice(voice.uuidString, true)
        await #expect(throws: PipelineError.self) { _ = try await edits.duck([voice.uuidString], by: 12) }
        await #expect(throws: PipelineError.self) { _ = try await edits.duck([], by: 60) }
        await #expect(throws: PipelineError.self) { _ = try await edits.duck(["nope"], by: 12) }
        #expect(try await edits.duck([], by: 12).id == music.uuidString)
        let session = try await ProjectSession.open(f.dir, watch: false)
        #expect(await session.content.timeline.speech?.spans.last == .init(7, 8))
        let items = try await TimelineReport.load(projectDir: f.dir).items
        #expect(items.first { $0.id == music.uuidString }?.settings["duck"] == .string("12 dB under speech"))
        #expect(items.first { $0.id == voice.uuidString }?.settings["voice"] == .bool(true))
    }

    @Test func volumePointsTakeTimelineSeconds() async throws {
        let f = try fixture { _, mix in (mix.tracks[0].offset, mix.tracks[0].trimIn) = (-1, 2) }
        let edits = AgentEdits(projectDir: f.dir)
        func points(_ list: String...) throws -> [VolumePoint] {
            var out: [VolumePoint] = []
            for text in list { out.append(try VolumePoint(text)) }
            return out
        }
        let made = try await edits.setVolume(music.uuidString, points("2=-18", "4.5=0"))
        #expect(try track(f).volumeKeyframes?.map(\.time) == [3, 5.5] && made.lines.first?.contains("2=-18 4.5=0") == true)
        _ = try await edits.setVolume(music.uuidString, points("2=off", "5=-6"))
        #expect(try track(f).volumeKeyframes?.map(\.gainDB) == [0, -6])
        #expect(try await TimelineReport.load(projectDir: f.dir).items.last?.settings["volume"] == .string("4.5=0 5=-6"))
        // It starts at 1 s and there is no point at 3 s.
        await #expect(throws: PipelineError.self) { _ = try await edits.setVolume(music.uuidString, points("0.5=-6")) }
        await #expect(throws: PipelineError.self) { _ = try await edits.setVolume(music.uuidString, points("3=off")) }
        _ = try await edits.setVolume(music.uuidString, [], clear: true)
        #expect(try track(f).volumeKeyframes == nil)
        for bad in ["3", "x=1", "3=5", "-1=-3", "3=-61", "3=nan"] { #expect(throws: PipelineError.self) { _ = try VolumePoint(bad) } }
    }

    @Test func aMixWithImpossibleValuesIsRefused() async throws {
        let f = try fixture(), session = try await ProjectSession.open(f.dir, watch: false)
        let base = EditBase(await session.snapshot), good = try #require(await session.snapshot.project.audioMix)
        var loud = good, deep = good
        loud.tracks[0].volumeKeyframes = [VolumeKeyframe(time: 1, gainDB: 6)]
        deep.tracks[0].duck = AudioDuck(by: -12)
        for wrong in [loud, deep] { await #expect(throws: PipelineError.self) { _ = try await session.setAudioMix(wrong, expected: base) } }
    }

    @Test func withoutATranscriptItIsSaid() async throws {
        let f = try fixture()
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        let made = try await AgentEdits(projectDir: f.dir).duck([], by: 12)
        #expect(made.lines.contains { $0.contains("nothing is transcribed") })
        #expect(try await TimelineReport.load(projectDir: f.dir).humanLines.contains { $0.contains("nothing is transcribed") })
    }

    /// A voice-over that may not go to a platform is not in that export, so the music stays up there.
    @Test func speechOfAnotherPlatformDoesNotCount() throws {
        let f = try fixture { p, mix in
            mix.camera.muted = true
            mix.tracks[0].duck = AudioDuck()
            var over = ProjectAudioTrack(id: voice, name: "Voice-over", asset: "assets/audio/voice.wav", referenceSource: nil, offset: 2)
            over.platforms = ["youtube"]
            mix.tracks.append(over)
        }
        let inputs = try RenderInputs.load(projectDir: f.dir), mix = try #require(inputs.project.audioMix)
        #expect(inputs.timeline.speech?.spans == [.init(2, 3)])
        #expect(inputs.speech(in: mix.forPlatform("youtube"))?.spans == [.init(2, 3)])
        #expect(inputs.speech(in: mix.forPlatform("tiktok"))?.spans.isEmpty == true)
    }

    @Test func soloKeepsTheMusicAsItIsInTheVideo() throws {
        let f = try fixture { _, mix in mix.tracks[0].duck = AudioDuck() }
        let content = try SessionContent.load(project: f.store.load(), projectDir: f.dir)
        let alone = content.hearing(only: .tracks([music]))
        #expect(alone.inputs.project.audioMix?.camera.muted == true && alone.timeline.speech == content.timeline.speech && alone.timeline.speech != nil)
    }

    @Test func theMeterShowsTheDuckedLevel() throws {
        let f = try fixture { _, mix in mix.tracks[0].duck = AudioDuck(by: 24) }
        let content = try SessionContent.load(project: f.store.load(), projectDir: f.dir), track = try track(f)
        let sound = SoundMeter.Sound(spans: WaveformSpan.spans(of: track, duration: 9, entries: []), peaks: Array(repeating: 255, count: 1800), level: track.level,
                                     envelope: TrackEnvelope(track, duration: 9, timeline: content.timeline))
        #expect(abs(SoundMeter.reading([sound], at: 1) - 0.5) < 0.01 && SoundMeter.reading([sound], at: 7.5) == 1)
    }

    /// Reads what a player item plays, through the mix the player gets. Off the main actor, where web pages render against a deadline.
    private func heard(_ asset: AVAsset, _ mix: AVAudioMix?, seconds: Double) async throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: try await asset.loadTracks(withMediaType: .audio), audioSettings: AudioPass.pcmSettings(channels: 1))
        output.audioMix = mix
        reader.add(output)
        #expect(reader.startReading())
        var out: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            let bytes = part.count * 4
            #expect(part.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0.baseAddress!) } == noErr)
            out += part
        }
        return Array(out.prefix(Int(seconds * 48_000)))
    }

    /// The camera is silent here (its words count through a microphone), so all that is heard is the steady music.
    @Test(.enabled(if: hasFFmpeg)) func thePlayerAndTheExportSoundTheSame() async throws {
        let f = try fixture(video: true) { _, mix in
            mix.camera.muted = true
            mix.tracks[0].duck = AudioDuck(by: 12)
            mix.tracks[0].fades = ClipFades(fadeIn: 0, fadeOut: 1)
            mix.tracks[0].volumeKeyframes = [VolumeKeyframe(time: 2.5, gainDB: 0), VolumeKeyframe(time: 5, gainDB: -6)]
            var mic = ProjectAudioTrack(id: voice, name: "Mic", asset: "assets/audio/voice.wav", referenceSource: "a", offset: 1)
            mic.sourceDuration = 1
            mix.tracks.append(mic)
        }
        let content = try SessionContent.load(project: f.store.load(), projectDir: f.dir), seconds = 9.0
        #expect(content.timeline.speech?.spans == [.init(1, 2)])
        let preview = try await PreviewBuilder.makePlayerItem(content: content, projectVersion: 1)
        let player = await MainActor.run { (asset: preview.playerItem.asset, mix: preview.playerItem.audioMix) }
        let played = try await heard(player.asset, player.mix, seconds: seconds)
        let built = try await CompositionBuilder.build(timeline: content.timeline, sources: content.inputs.sources, renderID: UUID(),
                                                       audio: content.inputs.project.audioMix, projectDir: f.dir)
        #expect(built.audioChannels == 1)
        let exported = try await AudioPass.readFaded(built, frames: Int(seconds * 48_000))
        #expect(played.count == exported.count)
        // All but the few milliseconds that the export softens at the ends of sounds.
        let differ = zip(played, exported).filter { abs($0 - $1) > 1e-5 }.count
        #expect(differ < 48 * 20, "\(differ) samples differ")
        func decibels(_ time: Double) -> Double { 20 * log10(Double(exported[Int(time * 48_000)]) / 0.25) }
        #expect(abs(decibels(0.2) + 12) < 0.1 && abs(decibels(7.5) + 6) < 0.1, "\(decibels(0.2)) \(decibels(7.5))")

        // The final file: its loudness is measured with the music down.
        let summary = try await RenderProject(paths: f.sb.paths).run(preview: true, projectDir: f.dir)
        let measured = LoudnessMeter.measure(samples: exported, sampleRate: 48_000, channels: 1).integratedLUFS
        #expect(abs((summary.lufsIn ?? 0) - measured) < 0.1)
    }

    /// A cut list makes the track anew and keeps what belongs to it.
    @Test func relinkingKeepsTheSettings() throws {
        let f = try fixture { _, mix in
            mix.tracks[0].volumeKeyframes = [VolumeKeyframe(time: 1, gainDB: -9)]
            mix.tracks[0].voice = false
            mix.tracks[0].duck = AudioDuck()
        }
        let list = CutList(version: 1, cuts: [.init(source: "a", in: 0, out: 4)], audio: .init(track: music, links: [.init(source: "a", offset: 0)]))
        let made = try ApplyCutList.apply(list, to: f.store.load())
        let track = try #require(made.audioMix?.tracks.first)
        #expect(track.volumeKeyframes?.count == 1 && track.duck != nil && track.voice == false && track.referenceSource == "a")
    }
}
