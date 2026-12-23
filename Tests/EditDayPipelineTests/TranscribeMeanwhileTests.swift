import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// Transcribing takes minutes, and people go on editing.
@Suite struct TranscribeMeanwhileTests {
    /// Edits the project while it "listens".
    private struct EditingEngine: SpeechEngine {
        let id = "whisper"
        let store: ProjectStore
        let edit: @Sendable (inout Project) -> Void
        func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
            _ = try? store.mutate(command: "meanwhile") { edit(&$0); return "edit" }
            return WordTranscript(engine: "whisper", model: "m", words: spokenWords("hello there my friend"))
        }
    }

    private func transcribe(_ fx: SpeechFixture, app: Bool, _ edit: @escaping @Sendable (inout Project) -> Void) async throws {
        let store = fx.store
        let initial = app ? try store.load() : nil
        _ = try await Transcribe(paths: fx.sb.paths, engineFactory: { _, _ in EditingEngine(store: store, edit: edit) }, extractAudio: { _, _ in 10 })
            .run(projectDir: fx.dir, initialProject: initial)
    }

    @Test(arguments: [true, false]) func otherEditsStayAndTheWordsAreSaved(app: Bool) async throws {
        let fx = try SpeechFixture(withScripts: false)
        try await transcribe(fx, app: app) { p in
            p.style = "bold"
            p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 5)]
        }
        let project = try fx.store.load()
        #expect(project.style == "bold" && project.cuts.count == 1 && project.transcript?.engine == "whisper")
        #expect(try TranscriptFiles.loadCurrent(projectDir: fx.dir).words.count == 4)
    }

    /// The app's rough cut, as `ProjectModel.runLocalWorkflow` starts it.
    private func roughCut(_ fx: SpeechFixture) async throws {
        let digest = ProjectSnapshot.digest(of: try Data(contentsOf: fx.dir.appendingPathComponent(TranscriptFiles.wordsFile)))
        _ = try await PlanRoughcut(paths: fx.sb.paths, extractAudio: { _, to in
            try? SessionFixture.writeWAV(to: to, seconds: 10, tones: [0.5...9])
            return 10
        }).run(projectDir: fx.dir, initialProject: fx.store.load(), wordsDigest: digest)
    }

    @Test func aRoughCutAfterwardsKeepsWhatWasDoneMeanwhile() async throws {
        let edits: [@Sendable (inout Project) -> Void] = [
            { $0.cuts = [Cut(id: "c1", source: "a", in: 1, out: 5)] },
            { $0.cutaways = [Cutaway(id: "k", start: .t(0), end: .t(1), kind: .photo, asset: "assets/x.png")] },
        ]
        for edit in edits {
            let fx = try SpeechFixture(withScripts: false)
            try await transcribe(fx, app: true, edit)
            let before = try fx.store.load()
            await #expect(throws: PipelineError.self) { try await self.roughCut(fx) }
            #expect(try fx.store.load() == before)
        }
        let fx = try SpeechFixture(withScripts: false)
        try await transcribe(fx, app: true) { p in
            var mix = ProjectAudio()
            mix.tracks = [ProjectAudioTrack(id: UUID(), name: "music", asset: "assets/audio/m.wav", referenceSource: nil, offset: 0)]
            p.audioMix = mix
        }
        try await roughCut(fx)
        let project = try fx.store.load()
        #expect(!project.cuts.isEmpty && project.audioMix?.tracks.map(\.name) == ["music"])
    }

    @Test func aChangedRecordingIsRefusedInWords() async throws {
        let fx = try SpeechFixture(withScripts: false)
        let error = await #expect(throws: PipelineError.self) {
            try await transcribe(fx, app: true) { $0.sources[0].path = "media/other.mp4" }
        }
        #expect(error?.message == "transcribe failed: The recording, script or transcript changed while transcribing. Transcribe again.")
        #expect(try fx.store.load().transcript == nil)
    }

    /// Hears the same recording again, with a word more at the start.
    private struct Relisten: SpeechEngine {
        let id = "whisper"
        var words: [Word]
        func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
            WordTranscript(engine: "whisper", model: "m", words: words)
        }
    }

    /// Pictures on words, and beats of a graphic, name a word by its number, which changes when the words do.
    @Test func picturesStayOnTheirWordsWhenTheRecordingIsHeardAgain() async throws {
        let fx = try SpeechFixture(withScripts: false)
        try await transcribe(fx, app: false) { _ in }
        try fx.store.mutate(command: "pictures") { p in
            p.sources.append(Source(id: "b", mediaId: "sha256:b", path: p.sources[0].path, role: .talent, duration: 10))
            var graphic = Cutaway(id: "g", start: .word(1), end: .word(3), kind: .motion)
            graphic.params = .object(["cues": .object(["pop": .object(["word": .int(2)])])])
            p.cutaways = [graphic, Cutaway(id: "t", start: .t(0), end: .t(1), kind: .photo)]
            return "pictures"
        }
        func listen(_ source: String, _ words: [Word]) async throws -> Cutaway {
            _ = try await Transcribe(paths: fx.sb.paths, engineFactory: { _, _ in Relisten(words: words) }, extractAudio: { _, _ in 10 })
                .run(source: source, projectDir: fx.dir)
            let cutaways = try fx.store.load().cutaways
            #expect(cutaways[1] == Cutaway(id: "t", start: .t(0), end: .t(1), kind: .photo))
            return cutaways[0]
        }
        let more = [Word(text: "um", start: 0, end: 0.05)] + spokenWords("hello there my friend").map { Word(text: $0.text, start: $0.start + 0.06, end: $0.end + 0.06) }
        let again = try await listen("a", more)
        #expect(again.start == .word(2) && again.end == .word(4) && again.manualRange == nil)
        #expect(again.params?["cues"]?["pop"]?["word"]?.intValue == 3)
        // The words of another recording are not these words: the picture stays where it is.
        let other = try await listen("b", spokenWords("something else entirely was said here"))
        #expect(other.manualRange.map { abs($0.lowerBound - 0.36) < 0.01 && abs($0.upperBound - 1.21) < 0.01 } == true)
    }

    /// Hidden captions are times in the recording they were made from; in another recording they would hide other words.
    @Test func captionsHiddenInOneRecordingDoNotHideWordsOfAnother() async throws {
        let fx = try SpeechFixture(withScripts: false)
        try await transcribe(fx, app: false) { _ in }
        let hidden = CaptionCard(text: "there", start: 0.2, end: 0.6, firstWord: 1, lastWord: 1).originKey
        try fx.store.mutate(command: "hide") { p in
            p.sources.append(Source(id: "b", mediaId: "sha256:b", path: p.sources[0].path, role: .talent, duration: 10))
            p.captions.suppressed = [hidden]
            return "hide"
        }
        // The same recording again: still hidden.
        try await transcribe(fx, app: false) { _ in }
        #expect(try fx.store.load().captions.suppressed == [hidden])
        let store = fx.store
        _ = try await Transcribe(paths: fx.sb.paths, engineFactory: { _, _ in EditingEngine(store: store, edit: { _ in }) }, extractAudio: { _, _ in 10 })
            .run(source: "b", projectDir: fx.dir)
        #expect(try fx.store.load().captions.suppressed.isEmpty)
    }
}
