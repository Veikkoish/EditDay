@preconcurrency import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia
@testable import EditDayPipeline

/// Enhancing the voice from `eday` to the player and the export.
@Suite(.heavyMedia) struct VoiceEnhanceSessionTests {
    @Test func oneUndoStepAndSaidInTheTimeline() async throws {
        let f = try SessionFixture(), edits = AgentEdits(projectDir: f.dir)
        #expect(try await edits.enhanceVoice(off: true).lines.last?.contains("nothing changed") == true)
        #expect(try f.store.load().audioMix == nil)
        let made = try await edits.enhanceVoice()
        #expect(try f.store.load().audioMix?.voiceEnhance == 0.5 && made.lines.first?.contains("50 %") == true)
        #expect(try await edits.enhanceVoice().lines.last?.contains("nothing changed") == true)
        _ = try await edits.enhanceVoice(percent: 80)
        #expect(try await TimelineReport.load(projectDir: f.dir).humanLines[1] == "voice enhanced 80 %")
        for wrong in [0.0, 101, .nan] { await #expect(throws: PipelineError.self) { _ = try await edits.enhanceVoice(percent: wrong) } }
        let session = try await ProjectSession.open(f.dir, watch: false)
        _ = try await session.undo()
        #expect(try f.store.load().audioMix?.voiceEnhance == 0.5)
        var bad = ProjectAudio()
        bad.voiceEnhance = 1.5
        let base = EditBase(await session.snapshot)
        await #expect(throws: PipelineError.self) { _ = try await session.setAudioMix(bad, expected: base) }
        _ = try await edits.enhanceVoice(off: true)
        #expect(try await TimelineReport.load(projectDir: f.dir).voice == nil)
    }

    private func heard(_ item: PreviewItem, seconds: Double) async throws -> [Float] {
        let (asset, mix) = await MainActor.run { (item.playerItem.asset, item.playerItem.audioMix) }
        return try await PlayedSound.read(asset, mix, seconds: seconds)
    }

    /// Which file plays when. Decoding AAC in a composition gives slightly other samples from one time to the next on a busy Mac, so
    /// "the same as before" is asked of this and not of the samples.
    private func laidOut(_ item: PreviewItem) async throws -> [String] {
        let asset = await item.playerItem.asset
        var out: [String] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            for case let s as AVCompositionTrackSegment in try await track.load(.segments) {
                out.append("\(s.sourceURL?.path ?? "-") \(s.sourceTrackID) \(s.timeMapping.source) \(s.timeMapping.target)")
            }
        }
        return out
    }

    /// Plain until the file is made, then in the player exactly what the export has; switched off, exactly what it was.
    @Test(.enabled(if: hasFFmpeg)) func thePlayerAndTheExportSoundTheSame() async throws {
        let f = try SessionFixture(video: true), edits = AgentEdits(projectDir: f.dir)
        func content() throws -> SessionContent { try SessionContent.load(project: f.store.load(), projectDir: f.dir) }
        func laidOut() async throws -> [String] { try await self.laidOut(try await PreviewBuilder.makePlayerItem(content: try content(), projectVersion: 1)) }
        func played() async throws -> [Float] { try await heard(try await PreviewBuilder.makePlayerItem(content: try content(), projectVersion: 1), seconds: 5.9) }
        let plain = try await played(), asRecorded = try await laidOut()
        _ = try await edits.enhanceVoice(percent: 100)
        let inputs = try content().inputs
        #expect(VoiceCache.isMissing(inputs) && VoiceCache.existing(inputs) == VoiceFiles())
        #expect(try await laidOut() == asRecorded)

        #expect(try await VoiceCache.ensure(inputs))
        #expect(try await !VoiceCache.ensure(inputs) && !VoiceCache.isMissing(inputs))
        let voice = VoiceCache.existing(inputs)
        defer { for url in voice.sources.values { try? FileManager.default.removeItem(at: url) } }
        #expect(Set(voice.sources.keys) == ["a"])
        let clear = try await played()
        #expect(clear != plain && clear.count == plain.count)
        let swapped = try await laidOut()
        #expect(swapped.count == asRecorded.count && !swapped.isEmpty && swapped.allSatisfy { $0.contains("editday-voice") })
        let built = try await CompositionBuilder.build(timeline: inputs.timeline, sources: inputs.sources, renderID: UUID(), audio: inputs.project.audioMix,
                                                       projectDir: f.dir, voice: voice)
        let exported = try await AudioPass.readFaded(built, frames: clear.count)
        #expect(zip(clear, exported).filter { abs($0 - $1) > 1e-5 }.count < 48 * 20)
        // An export makes what is missing by itself.
        for url in voice.sources.values { try FileManager.default.removeItem(at: url) }
        let summary = try await RenderProject(paths: f.sb.paths).run(preview: true, projectDir: f.dir)
        #expect(!VoiceCache.isMissing(inputs))
        #expect(abs((summary.lufsIn ?? 0) - LoudnessMeter.measure(samples: exported, sampleRate: 48_000, channels: 1).integratedLUFS) < 0.2)

        _ = try await edits.enhanceVoice(off: true)
        #expect(try await laidOut() == asRecorded)
    }

    /// Listening to a muted voice alone plays it enhanced too, so its file is asked for as well as those of the edit.
    @Test func aMutedVoiceHeardAlone() async throws {
        let f = try SessionFixture()
        for name in ["media/a.mp4", "assets/v.wav"] {
            let file = f.dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SessionFixture.writeWAV(to: file, seconds: 3, tones: [0...3])
        }
        var track = ProjectAudioTrack(id: UUID(), name: "Voice", asset: "assets/v.wav", referenceSource: nil, offset: 0), mix = ProjectAudio()
        (track.voice, track.level.muted) = (true, true)
        (mix.tracks, mix.voiceEnhance) = ([track], 0.5)
        try f.store.mutate(command: "test") { $0.audioMix = mix; return "x" }
        let content = try await ProjectSession.open(f.dir, watch: false).content, solo = AudioSolo.tracks([track.id])
        #expect(VoiceCache.wanted(content.inputs).map(\.sound) == [.source("a")])
        let both = content.enhancing(also: solo).inputs
        #expect(VoiceCache.wanted(both).map(\.sound) == [.source("a"), .track(track.id)])
        #expect(VoiceCache.wanted(content.hearing(only: solo).inputs).map(\.sound) == [.track(track.id)])
        #expect(content.enhancing(also: nil) == content)
    }

    /// Two that ask at once share the work; one that gives up is let go.
    @Test func givingUp() async throws {
        let f = try SessionFixture(), file = f.dir.appendingPathComponent("media/a.mp4")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SessionFixture.writeWAV(to: file, seconds: 60, tones: [0...60])
        _ = try await AgentEdits(projectDir: f.dir).enhanceVoice(percent: 40)
        let inputs = try RenderInputs.load(projectDir: f.dir)
        let work = Task { try await VoiceCache.ensure(inputs) }
        work.cancel()
        do { _ = try await work.value; Issue.record("not cancelled") } catch let error as PipelineError {
            guard case .render(.cancelled) = error else { Issue.record("\(error)"); return }
        }
    }
}
