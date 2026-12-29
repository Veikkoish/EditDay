@testable import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct TranscribeTimelineTests {
    private func fixture() throws -> SessionFixture {
        let f = try SessionFixture()
        try f.store.mutate(command: "test") { p in
            p.sources.append(Source(id: "b", mediaId: "sha256:y", path: "media/b.mp4", role: .broll, duration: 6))
            p.cuts = [Cut(id: "c1", source: "b", in: 3, out: 5), Cut(id: "c2", source: "a", in: 3, out: 5)]
            return "setup"
        }
        return f
    }

    private func transcribe(_ f: SessionFixture, _ text: String, during: @escaping @Sendable () -> Void = {}) -> Transcribe {
        Transcribe(paths: f.sb.paths, engineFactory: { _, _ in FakeEngine(text: text) }, timelineAudio: { _, _ in during(); return 4 })
    }

    @Test func captionsFollowTheEditAndRepeatRunsDoNotDouble() async throws {
        let f = try fixture()
        // "w0"…"w11" every 0.3 s: words 0–6 over b, the rest over a.
        let text = (0..<12).map { "w\($0)" }.joined(separator: " ")
        _ = try await transcribe(f, text).runTimeline(projectDir: f.dir)
        var content = try SessionContent.load(project: f.store.load(), projectDir: f.dir)
        #expect(content.transcript.allSatisfy(\.kept) && content.transcript.count == 12)
        #expect(content.transcript.enumerated().allSatisfy { abs(($1.outputStart ?? -1) - Double($0) * 0.3) < 1e-6 })
        #expect(content.captions.map(\.outputStart) == content.captions.map(\.outputStart).sorted())
        let count = content.captions.count

        // Pinned by a picture trim, plus one the user added.
        try f.store.mutate(command: "pin") { p in
            for var caption in content.timeline.captions {
                p.captions.suppressed.append(caption.origin ?? "")
                caption.manual = true
                p.captions.manual.append(caption)
            }
            var mine = RenderTimeline.Caption(text: "mine", start: 3.7, end: 3.9)
            mine.manual = true
            p.captions.manual.append(mine)
            return "pin"
        }
        _ = try await transcribe(f, text).runTimeline(projectDir: f.dir)
        content = try SessionContent.load(project: f.store.load(), projectDir: f.dir)
        #expect(content.captions.count == count + 1)
        #expect(content.captions.filter { $0.text == "mine" }.count == 1)
    }

    /// The gaps in such a transcript hold speech that was cut away; a new rough cut brought it back.
    @Test func aCutTimelineIsNeverUncut() async throws {
        let f = try SessionFixture()
        _ = try await transcribe(f, "one two").runTimeline(projectDir: f.dir)
        let words = f.dir.appendingPathComponent(TranscriptFiles.wordsFile)
        #expect(try TranscriptFiles.read(WordTranscript.self, words).ofEditedTimeline == nil)
        try f.store.mutate(command: "cut") { p in p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 3)]; return "cut" }
        _ = try await transcribe(f, "one two").runTimeline(projectDir: f.dir)
        #expect(try TranscriptFiles.read(WordTranscript.self, words).ofEditedTimeline == true)
        let summary = try await PlanRoughcut(paths: f.sb.paths).run(projectDir: f.dir)
        let cuts = try f.store.load().cuts
        #expect(summary.source == "timeline" && cuts.allSatisfy { $0.in >= 1 && $0.out <= 3 })
    }

    /// The engine leaves out a repeated sentence; the gap is heard again on its own.
    @Test func aGapWithSoundIsHeardAgain() async throws {
        struct Forgetful: SpeechEngine {
            let id = "fake"
            func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
                let line = ["we", "tried", "the", "first"].enumerated().map { Word(text: $1, start: 0.5 + Double($0) * 0.3, end: 0.7 + Double($0) * 0.3) }
                guard audio.lastPathComponent.hasPrefix("editday-gap") else {
                    return WordTranscript(engine: "fake", words: line + [Word(text: "coil", start: 5.2, end: 5.5)])
                }
                // The slice runs from the end of "first" (1.6 s) to "coil".
                let seconds = Double(((try? Data(contentsOf: audio).count) ?? 0) - 44) / 32_000
                guard abs(seconds - 3.6) < 0.01 else { return WordTranscript(engine: "fake", words: []) }
                return WordTranscript(engine: "fake", words: line.map { Word(text: $0.text, start: $0.start + 1.6, end: $0.end + 1.6) })
            }
        }
        let f = try SessionFixture()
        let wav = f.dir.appendingPathComponent("derived/audio/a.wav")
        let summary = try await Transcribe(paths: f.sb.paths, engineFactory: { _, _ in Forgetful() }, extractAudio: { _, _ in 6 },
                                           timelineAudio: { _, _ in 6 }).run(projectDir: f.dir)
        #expect(FileManager.default.fileExists(atPath: wav.path))
        #expect(summary.words == 9)
        let words = try TranscriptFiles.read(WordTranscript.self, f.dir.appendingPathComponent(TranscriptFiles.wordsFile)).words
        #expect(words.count == 9 && words.dropFirst(4).prefix(4).allSatisfy { $0.start > 3.5 && $0.end < 5.2 })
    }

    @Test func overlaysOnWordsKeepTheirPlace() async throws {
        let f = try fixture()
        try f.store.mutate(command: "overlay") { p in
            p.cutaways = [Cutaway(id: "k1", start: .word(3), end: .word(4), kind: .photo, asset: "assets/x.png")]
            return "overlay"
        }
        let before = try f.store.load()
        let old = try TranscriptFiles.read(WordTranscript.self, f.dir.appendingPathComponent(TranscriptFiles.wordsFile))
        let range = try #require(TimelineBuilder.soloOutputRange(of: before.cutaways[0], project: before, words: old))
        _ = try await transcribe(f, "one two three").runTimeline(projectDir: f.dir)
        #expect(try f.store.load().cutaways[0].manualRange == range)
    }

    @Test func aFailedRunKeepsTheOldTranscript() async throws {
        let f = try fixture()
        let words = f.dir.appendingPathComponent(TranscriptFiles.wordsFile)
        let before = try Data(contentsOf: words), project = try f.store.load()
        await #expect(throws: PipelineError.self) { try await transcribe(f, "").runTimeline(projectDir: f.dir) }
        let store = f.store
        await #expect(throws: PipelineError.self) {
            try await transcribe(f, "one two", during: {
                _ = try? store.mutate(command: "mute") { p in p.audioMix = ProjectAudio(); return "mix" }
            }).runTimeline(projectDir: f.dir)
        }
        #expect(try Data(contentsOf: words) == before)
        #expect(try f.store.load().transcript == project.transcript)
    }

    /// Cuts for one recording used to replace a timeline that also played another one.
    @Test func aRoughCutNeverDropsAnotherRecording() async throws {
        let f = try fixture(), rough = PlanRoughcut(paths: f.sb.paths)
        await #expect(throws: PipelineError.self) { try await rough.run(projectDir: f.dir) }
        _ = try await transcribe(f, (0..<12).map { "w\($0)" }.joined(separator: " ")).runTimeline(projectDir: f.dir)
        let summary = try await rough.run(projectDir: f.dir)
        #expect(summary.source == "timeline")
        #expect(Set(try f.store.load().cuts.map(\.source)) == ["a", "b"])
    }

    /// Titles can only follow footage that still plays in its own order at its own speed.
    @Test func aRoughCutNeverMisplacesTitles() async throws {
        let f = try SessionFixture(), rough = PlanRoughcut(paths: f.sb.paths)
        _ = try f.store.mutate(command: "t") { p in
            p.cuts = TimelineBuilder.effectiveCuts(p)
            p.cuts[0].speed = 2
            var c = Cutaway(id: "title", start: .t(0), end: .t(1), kind: .motion, params: TextCardPreset.all[0].params(text: "Hi"))
            c.manualRange = 0...1
            p.cutaways = [c]
            return "t"
        }
        let before = try f.store.load()
        await #expect { _ = try await rough.run(projectDir: f.dir) } throws: { String(describing: $0).contains("over the wrong words") }
        #expect(try f.store.load() == before)
    }

    /// New cuts for the recording play its camera sound again, on top of the sound taken out of a clip.
    @Test func aRoughCutNeverDoublesExtractedSound() async throws {
        let f = try SessionFixture(), rough = PlanRoughcut(paths: f.sb.paths)
        try f.store.mutate(command: "extract") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2, includeAudio: false)]
            var track = ProjectAudioTrack(id: UUID(), name: "a sound", asset: "sound.wav", referenceSource: nil, offset: 0)
            track.sourceDuration = 2
            track.origin = SoundOrigin(source: "a", start: 0)
            var mix = ProjectAudio()
            mix.tracks = [track]
            p.audioMix = mix
            return "extract"
        }
        let error = await #expect(throws: PipelineError.self) { try await rough.run(projectDir: f.dir) }
        #expect(error?.errorDescription?.contains("play it twice") == true)
        try f.store.mutate(command: "move") { p in p.audioMix?.tracks[0].offset = 5; return "move" }
        #expect(try await rough.run(dryRun: true, projectDir: f.dir).dryRun, "sound moved elsewhere is no reason to refuse")
    }

    /// The new words are written before the project; when that save fails, the old words must come back.
    @Test func aFailedSaveKeepsTheOldTranscript() async throws {
        let f = try fixture(), fm = FileManager.default
        _ = try await transcribe(f, "one two three").runTimeline(projectDir: f.dir)
        let derived = f.dir.appendingPathComponent("derived"), history = f.dir.appendingPathComponent(".history")
        try Data("[]".utf8).write(to: derived.appendingPathComponent("captions.json"))
        func files() throws -> [String: Data] {
            let names = try fm.contentsOfDirectory(atPath: derived.path).filter { $0.hasSuffix(".json") || $0.hasSuffix(".before") }
            return try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: derived.appendingPathComponent($0))) })
        }
        let before = try files(), project = try f.store.load()
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: history.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: history.path) }
        await #expect(throws: PipelineError.self) { try await transcribe(f, "four five six").runTimeline(projectDir: f.dir) }
        #expect(try files() == before)
        #expect(try f.store.load() == project)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: history.path)
        _ = try await transcribe(f, "four five six").runTimeline(projectDir: f.dir)
        #expect(try files().keys.allSatisfy { !$0.hasSuffix(".before") })
        #expect(try files()["words.json"] != before["words.json"])
    }

    @Test func rendersTheTimelinesOwnSound() async throws {
        let f = try SessionFixture(video: true)
        try f.store.mutate(command: "cut") { p in p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 3)]; return "cut" }
        let inputs = try RenderInputs.load(projectDir: f.dir)
        let out = f.dir.appendingPathComponent("derived/audio/timeline.wav")
        let seconds = try await Transcribe.liveTimelineAudio(inputs, out)
        #expect(abs(seconds - 2) < 0.02)
        #expect(try Data(contentsOf: out).dropFirst(44).contains { $0 > 8 && $0 < 248 })
    }

    @Test func deletingATrackIsOneUndoableEdit() async throws {
        let f = try fixture()
        try f.store.mutate(command: "overlay") { p in
            p.cutaways = [-1, -2, -3, 0].map { lane in
                var c = Cutaway(id: "k\(lane)", start: .t(3), end: .t(4), kind: .photo, asset: "assets/x.png")
                c.lane = lane
                return c
            }
            return "overlay"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let after = try await session.deleteTrack(lane: -2, expected: EditBase(before))
        #expect(after.project.cutaways.map(\.id) == ["k-1", "k-3", "k0"])
        #expect(after.project.cutaways.map(\.lane) == [-1, -2, 0])
        #expect(try await session.undo().project.cutaways == before.project.cutaways)
    }
}
