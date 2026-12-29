import CoreGraphics
import EditDayMedia
import EditDayVision
import Foundation
import Synchronization
import Testing
@testable import EditDayCore
@testable import EditDayPipeline

/// A style on new footage, on an edited video and on one of another shape and language.
@Suite struct ApplyStyleTests {
    struct Talk: SpeechEngine {
        let id = "fake"
        var words: [Word]
        var language: String?
        func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
            // A pause that is heard again holds nothing.
            WordTranscript(engine: "fake", language: language, words: audio.lastPathComponent.hasPrefix("editday-gap") ? [] : words)
        }
    }

    static let spoken: [ClosedRange<Double>] = [0.5...1.4, 2.2...3.0, 3.7...4.5, 5.3...5.7]
    static let words: [Word] = [("we", 0.5, 0.9), ("built", 1.0, 1.4), ("a", 2.2, 2.6), ("motor", 2.7, 3.0), ("that", 3.7, 4.1), ("runs", 4.2, 4.5), ("cold", 5.3, 5.7)]
        .map { Word(text: $0.0, start: $0.1, end: $0.2) }

    static var style: CreatorStyle {
        var parts = StyleParts(), look = CaptionStyle.default, framing = StyleFraming(), mix = ProjectAudio(), grade = ColorAdjust()
        parts.pacing = StylePacing(before: 0.05, after: 0.06, longestPause: 0.3)
        (framing.picture, framing.punchIn, framing.punchInScale) = (StyleFraming.face, StyleFraming.alternate, 1.12)
        parts.framing = framing
        parts.transitions = StyleTransitions(every: 3, transition: ClipTransition(.dip, seconds: 0.3))
        (look.color, look.size, look.centerY, look.highlight) = ("#FFE600", 0.06, 0.6, .box)
        parts.captions = CaptionDefault(preset: "outline", style: look)
        parts.overlays = StyleOverlays(animateIn: OverlayAnimation(.pop), fades: ClipFades(fadeIn: 0.2, fadeOut: 0.2))
        grade.saturation = -1
        grade.extras["later"] = .bool(true)
        parts.color = grade
        mix.camera.gainDB = -6
        mix.loudness = -16
        parts.audio = StyleAudio(mix: mix, duck: AudioDuck(by: 14))
        return CreatorStyle(name: "Mine", parts: parts)
    }

    /// Recordings beside an empty timeline, as uploads from the phone arrive. The film is 540 pixels high, so the video is small.
    private func imported(_ ids: [String] = ["a"], _ change: (inout Project) -> Void = { _ in }) async throws -> SessionFixture {
        let f = try SessionFixture()
        for file in [TranscriptFiles.wordsFile, "derived/audio/a.wav"] { try FileManager.default.removeItem(at: f.dir.appendingPathComponent(file)) }
        for id in ids { try await WideFilm.write(to: f.dir.appendingPathComponent("media/\(id).mov"), seconds: 6) }
        try f.store.mutate(command: "ingest") { p in
            p.sources = ids.enumerated().map { i, id in
                Source(id: id, mediaId: "sha256:\(id)", path: "media/\(id).mov", role: i == 0 ? .talent : .broll, duration: 6, display: PixelSize(width: 960, height: 540), fps: 30)
            }
            p.timelineCleared = true
            (p.format.width, p.format.height) = (540, 960)
            change(&p)
            return "ingest"
        }
        return f
    }

    private func apply(_ f: SessionFixture, _ style: CreatorStyle = Self.style, parts: Set<StylePart>? = nil, words: [Word] = Self.words,
                       language: String? = nil, asked: @escaping @Sendable (String) -> Void = { _ in },
                       fails: Bool = false) async throws -> StyleReport {
        let hear: AudioExtraction = { _, wav throws(MediaError) in
            do { try SessionFixture.writeWAV(to: wav, seconds: 6, tones: Self.spoken) } catch { throw .io(path: "wav", message: "\(error)") }
            return 6
        }
        let transcribe = Transcribe(paths: f.sb.paths, engineFactory: { engine, _ throws(PipelineError) in
            asked(engine)
            if fails { throw .user("no model") }
            return Talk(words: words, language: language)
        }, extractAudio: hear, timelineAudio: { _, wav throws(PipelineError) in
            do throws(MediaError) { return try await hear(wav, wav) } catch { throw .media(error) }
        })
        return try await FaceCache.$finder.withValue(WideFilm.finder) {
            try await ApplyStyle(paths: f.sb.paths, transcribe: transcribe, roughcut: PlanRoughcut(paths: f.sb.paths, extractAudio: hear)).run(style, parts: parts, projectDir: f.dir)
        }
    }

    private func item(_ report: StyleReport, _ part: StylePart) -> StyleReport.Item? { report.items.first { $0.part == part } }

    @Test func footageBesideAnEmptyTimelineBecomesAnEdit() async throws {
        let f = try await imported(), start = try f.store.load(), engines = Mutex<[String]>([])
        try Config(speechEngine: "openai").save(paths: f.sb.paths)
        let report = try await apply(f) { name in engines.withLock { $0.append(name) } }
        #expect(engines.withLock { $0 } == ["whisper"], "never a service that costs money")
        let p = try f.store.load()
        #expect(report.changed && report.version == p.version && p.version == start.version + 2, "what was heard, and the edit")
        #expect(p.timelineCleared == nil && p.cuts.count == 4, "\(p.cuts)")
        for (cut, said) in zip(p.cuts, Self.spoken) { #expect(abs(cut.in - said.lowerBound + 0.05) < 0.04 && abs(cut.out - said.upperBound - 0.06) < 0.04, "\(cut.in)–\(cut.out)") }
        #expect(p.cuts.allSatisfy { $0.crop?.followsFace == true })
        #expect(p.cuts.map { $0.transition?.kind } == [nil, nil, nil, .dip])
        #expect(p.cuts.map { $0.punchIn?.scale } == [nil, 1.12, nil, nil], "none under the transition")
        #expect(p.captions.color == "#FFE600" && p.captions.size == 0.06 && p.captions.centerY == 0.6 && p.captions.highlight == .box && p.style == "outline")
        #expect(p.grade == Self.style.parts.color && p.audioMix?.camera.gainDB == -6 && p.audioMix?.loudness == -16)
        #expect(item(report, .overlays)?.applied == nil && item(report, .format)?.note == "the style says nothing about it")
        #expect(report.humanLines.count < 14, "\(report.humanLines)")

        // To a picture: the face in the middle, without color, with a caption on it.
        var content = try SessionContent.load(project: p, projectDir: f.dir)
        #expect(!content.captions.isEmpty)
        let still = try await StillFrame.image(content: content, atOutput: 0.4)
        content.inputs.detailed.timeline.captions = []
        let bare = try await StillFrame.image(content: content, atOutput: 0.4)
        #expect(still.dataProvider?.data as Data? != bare.dataProvider?.data as Data?)
        let face = try #require(WideFilm.faces(in: bare).first)
        #expect(abs(face.midX - 0.5) < 0.06, "\(face)")

        // One step back: the footage beside an empty timeline again, and its words.
        _ = try HistoryService(projectDir: f.dir).undo()
        let undone = try f.store.load()
        #expect(undone.cuts.isEmpty && undone.timelineCleared == true && undone.grade == nil && undone.captions == start.captions && undone.transcript != nil)
        // Again, without listening again.
        engines.withLock { $0 = [] }
        _ = try await apply(f) { name in engines.withLock { $0.append(name) } }
        #expect(engines.withLock { $0 }.isEmpty)
        #expect(try f.store.load().cuts == p.cuts)
    }

    @Test func aStyleInWords() {
        let parts = Self.style.parts
        #expect(parts.summary(.pacing) == "keeps pauses up to 0.3 s, 0.05 s before and 0.06 s after speech")
        #expect(parts.summary(.audio) == "camera -6 dB, -16 LUFS, music 14 dB lower under speech")
        #expect(parts.summary(.format) == nil)
    }

    @Test func severalRecordingsInOrder() async throws {
        let f = try await imported(["a", "b"])
        // Said on the timeline: the first four words in a, the others in b, which starts at 6 s.
        let words = Self.words.prefix(4) + Self.words.map { Word(text: $0.text, start: $0.start + 6, end: $0.end + 6) }
        let report = try await apply(f, words: Array(words)), p = try f.store.load()
        #expect(p.cuts.map(\.source) == ["a", "a", "b", "b", "b", "b"], "\(p.cuts) \(report)")
        #expect(report.steps.first?.contains("2 clips") == true)
        #expect(abs((p.cuts.last?.out ?? 0) - 5.76) < 0.05)
        #expect(p.clipJoins.dropFirst().allSatisfy { $0.isJoin }, "no gaps")
    }

    @Test func anEditedVideoKeepsItsCuts() async throws {
        let f = try await imported { p in
            p.timelineCleared = nil
            p.cuts = [Cut(id: "x1", source: "a", in: 0.4, out: 1.5), Cut(id: "x2", source: "a", in: 2.1, out: 4.6)]
            var photo = Cutaway(id: "k1", start: .t(0.5), end: .t(1), kind: .photo, asset: "assets/x.png"), own = photo
            own.id = "k2"
            own.animateIn = OverlayAnimation(.slide)
            photo.manualRange = 0.5...1
            own.manualRange = 1.2...2
            p.cutaways = [photo, own]
            var mix = ProjectAudio()
            mix.camera.muted = true
            mix.tracks = [ProjectAudioTrack(id: UUID(), name: "Song", asset: "assets/audio/s.m4a", referenceSource: nil, offset: 0)]
            p.audioMix = mix
        }
        let before = try f.store.load()
        var style = Self.style
        style.parts.format = StyleFormat(Format.vertical1080.shaped(.wide))
        let report = try await apply(f, style), p = try f.store.load()
        #expect(p.version == before.version + 1 && p.transcript == nil)
        #expect(p.cuts.map(\.id) == ["x1", "x2"] && zip(p.cuts, before.cuts).allSatisfy { $0.in == $1.in && $0.out == $1.out })
        #expect(p.format == before.format && item(report, .pacing)?.applied == nil && item(report, .format)?.applied == nil)
        #expect(p.cuts.map { $0.punchIn != nil } == [false, true])
        #expect(p.cutaways[0].animateIn == OverlayAnimation(.pop) && p.cutaways[0].fades != nil && p.cutaways[1].animateIn == OverlayAnimation(.slide))
        #expect(p.audioMix?.camera.muted == true && p.audioMix?.tracks.first?.duck == AudioDuck(by: 14) && p.audioMix?.tracks.first?.asset == "assets/audio/s.m4a")
        #expect(item(report, .transitions)?.applied == nil, "one join is too few for one in three")
        _ = try HistoryService(projectDir: f.dir).undo()
        #expect(try f.store.load().sameContent(as: before))

        // Asked for: it is heard and cut again, together with what lies over it.
        let recut = try await apply(f, parts: ApplyStyle.parts(recut: true, projectDir: f.dir),
                                    words: [Word(text: "we", start: 0.1, end: 1), Word(text: "run", start: 1.2, end: 2), Word(text: "cold", start: 2.7, end: 3.5)])
        let after = try f.store.load()
        #expect(item(recut, .pacing)?.applied != nil && after.cuts.count == 3 && abs(TimelineMap(cuts: after.cuts).duration - 2.95) < 0.1, "\(recut.humanLines)")
        #expect(after.format == before.format)
    }

    @Test func anotherShapeAndLanguage() async throws {
        let f = try await imported { p in p.format = Format.vertical1080.shaped(.wide); p.language = "ja" }
        let words = zip(["私", "たち", "は", "モーター", "を", "作り", "ました"], Self.words).map { Word(text: $0, start: $1.start, end: $1.end) }
        var style = Self.style
        let report = try await apply(f, style, words: words, language: "ja"), p = try f.store.load()
        #expect(p.format.shape == .wide && p.language == "ja" && p.cuts.count == 4)
        #expect(p.cuts.allSatisfy { $0.crop?.followsFace != true }, "the film has the shape of the video")
        #expect(item(report, .framing)?.note?.contains("shape of the video") == true)
        let zones = SafeZones(format: p.format, platforms: try PlatformLoader.loadAll())
        #expect(p.captions.centerY == zones.height(0.6, from: zones.vertical) && p.captions.centerY != 0.6)
        #expect(try !SessionContent.load(project: p, projectDir: f.dir).captions.isEmpty)
        // A style that has a shape gives it to a video that is not edited yet.
        _ = try HistoryService(projectDir: f.dir).undo()
        style.parts.format = StyleFormat(Format.vertical1080)
        _ = try await apply(f, style)
        let upright = try f.store.load()
        #expect(upright.format == .vertical1080 && upright.captions.centerY == 0.6 && upright.cuts.allSatisfy { $0.crop?.followsFace == true })
    }

    @Test(arguments: StylePart.allCases) func eachPartCanBeSwitchedOff(_ part: StylePart) async throws {
        let f = try SessionFixture()
        try f.store.mutate(command: "test") { p in p.sources[0].display = PixelSize(width: 1080, height: 1920); return "x" }
        var style = Self.style
        style.parts.format = StyleFormat(Format.vertical1080.shaped(.square))
        let before = try f.store.load(), report = try await apply(f, style, parts: Set(StylePart.allCases).subtracting([part])), p = try f.store.load()
        #expect(item(report, part)?.applied == nil && item(report, part)?.note == "switched off" && report.items.count == StylePart.allCases.count)
        #expect((p.cuts.count == 1) == (part == .pacing))
        #expect((p.format == before.format) == (part == .format))
        #expect((p.captions.color == nil) == (part == .captions))
        #expect((p.grade == nil) == (part == .color))
        #expect((p.audioMix == nil) == (part == .audio))
    }

    /// On footage where faces are followed and clips go closer when they are on.
    @Test func framingAndTransitionsCanBeSwitchedOff() async throws {
        let f = try await imported(), all = Set(StylePart.allCases)
        _ = try await apply(f, parts: all.subtracting([.framing]))
        var p = try f.store.load()
        #expect(p.cuts.count == 4 && p.cuts.allSatisfy { $0.punchIn == nil && $0.crop?.followsFace != true } && p.cuts.contains { $0.transition != nil })
        _ = try HistoryService(projectDir: f.dir).undo()
        _ = try await apply(f, parts: all.subtracting([.transitions, .overlays]))
        p = try f.store.load()
        #expect(p.cuts.allSatisfy { $0.transition == nil } && p.cuts.map { $0.punchIn != nil } == [false, true, false, true])
    }

    @Test func otherFootageIsNamed() async throws {
        let f = try await imported(["a", "b"]) { $0.timelineCleared = nil }
        let report = try await apply(f)
        #expect(try f.store.load().cuts.allSatisfy { $0.source == "a" })
        #expect(report.steps.contains { $0.contains("b.mov off the timeline") }, "\(report.steps)")
    }

    /// What cannot be done is said, and the rest is there.
    @Test func withoutSpeechTheRestIsApplied() async throws {
        let f = try await imported()
        let report = try await apply(f, fails: true), p = try f.store.load()
        #expect(p.cuts.count == 1 && p.cuts[0].crop?.followsFace == true && p.grade != nil)
        #expect(item(report, .pacing)?.note?.contains("no model") == true)
        let empty = try SessionFixture()
        try empty.store.mutate(command: "test") { p in p.sources = []; return "x" }
        await #expect(throws: PipelineError.self) { try await apply(empty) }
    }

    @Test func cancellingChangesNothing() async throws {
        let f = try await imported(), before = try f.store.load()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await apply(f)
        }
        await #expect(throws: PipelineError.self) { try await task.value }
        let after = try f.store.load()
        #expect(after.cuts.isEmpty && after.grade == before.grade && after.timelineCleared == true)
    }

    /// Saved from one finished video and applied to another, it gives the same edit.
    @Test func fromOneVideoToTheNext() async throws {
        let f = try await imported(), library = StyleLibrary(paths: f.sb.paths)
        _ = try await apply(f)
        let made = try f.store.load(), style = try library.read(from: f.dir, named: " My Style ")
        #expect(style.name == "My Style" && style.id == "my-style")
        #expect(throws: PipelineError.self) { try library.style(orDefault: nil) }
        try library.save(style)
        #expect(throws: PipelineError.self) { try library.save(style) }
        try library.save(style, replacing: true)
        #expect(library.list().styles == [style] && library.defaultStyle == style)
        let text = try String(contentsOf: library.folder.appendingPathComponent("my-style.json"), encoding: .utf8)
        for secret in ["motor", "media/", "sha256", made.title, made.id] { #expect(!text.contains(secret), "\(secret)") }

        let next = try await imported { p in p.title = "Next" }
        _ = try await apply(next, try library.style(named: "my style"))
        let p = try next.store.load()
        #expect(zip(p.cuts, made.cuts).allSatisfy { abs($0.in - $1.in) < 0.05 && abs($0.out - $1.out) < 0.05 && $0.crop == $1.crop })
        #expect(p.cuts.count == made.cuts.count && p.grade == made.grade && p.audioMix == made.audioMix && p.captions.color == made.captions.color)

        // Which one is "my style" when there are two, and files that cannot be read.
        var other = style
        other.name = "Second"
        try library.save(other)
        #expect(library.defaultStyle == nil)
        try library.setDefault(other)
        #expect(library.defaultStyle == other)
        try Data("{\"name\": 3}".utf8).write(to: library.folder.appendingPathComponent("broken.json"))
        #expect(library.list().problems.count == 1 && library.list().styles.count == 2)
        #expect(throws: PipelineError.user(library.list().problems[0])) { try library.style(named: "Broken") }
        #expect(try library.remove(named: "second") == other)
        #expect(library.defaultStyle == style)
        #expect(try Config.load(paths: f.sb.paths).defaultStyle == nil)
    }

    /// A LUT is a file: the style keeps its own copy, and the next video gets one.
    @Test func aLUTComesAlong() async throws {
        let f = try await imported(), library = StyleLibrary(paths: f.sb.paths)
        _ = try await apply(f)
        let cube = f.dir.deletingLastPathComponent().appendingPathComponent("film-\(f.dir.lastPathComponent).cube")
        try LUTTests.swapped(5).write(to: cube)
        defer { try? FileManager.default.removeItem(at: cube) }
        _ = try await AgentEdits(projectDir: f.dir).applyLUT(cube, ["video"], amount: 0.5)
        let style = try library.read(from: f.dir, named: "Film"), lut = try #require(style.parts.color?.lut)
        try library.save(style, from: f.dir)
        try FileManager.default.removeItem(at: f.dir.appendingPathComponent(lut.file))  // the style is whole without the first video

        // Each fixture has a home of its own; both videos are edited with the same styles.
        let next = try await imported(), same = StyleLibrary(paths: next.sb.paths).folder
        try FileManager.default.createDirectory(at: same.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: library.folder, to: same)
        _ = try await apply(next, try library.style(named: "Film"))
        let p = try next.store.load()
        #expect(p.grade?.lut == lut && LUTFiles.load([lut], in: next.dir)[lut.file]?.size == 5)
        #expect(LUTFiles.problems(p, projectDir: next.dir).isEmpty)
    }
}
