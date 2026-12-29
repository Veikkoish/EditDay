import Foundation
import Testing
@testable import EditDayCore
@testable import EditDayPipeline

/// Over the captions "hello there" (0.5–1.4 s), "friend", "second part here", "now" of a six second cut.
@Suite struct SubtitleImportTests {
    private static let originals = ["hello there", "friend", "second part here", "now"]

    private func open(_ srt: String) async throws -> (SessionFixture, ProjectSession, URL) {
        let f = try SessionFixture()
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 6)]
            return "setup"
        }
        let file = f.dir.appendingPathComponent("in.srt")
        try Data(srt.utf8).write(to: file)
        return (f, try await ProjectSession.open(f.dir, watch: false), file)
    }

    private func drawn(_ session: ProjectSession) async -> [String] { await session.content.timeline.shownCaptions.map(\.text) }

    @Test func replacesTheCaptionsInOneStepAndGoesBack() async throws {
        let (f, session, file) = try await open("""
        00:00:00,200 --> 00:00:02,000
        Imported one

        00:00:05,000 --> 00:00:09,000
        Imported two

        00:00:20,000 --> 00:00:21,000
        Too late
        """)
        #expect(await drawn(session) == Self.originals)
        let summary = try await session.importSubtitles(file, expected: EditBase(await session.snapshot))
        #expect(summary.imported == 2 && summary.language == nil)
        #expect(summary.notes == ["left out: 1 after the end of the video", "cut short: 1 at the end of the video"])
        #expect(await drawn(session) == ["Imported one", "Imported two"])
        #expect(await session.content.timeline.duration == 6)
        // Saved and read again.
        #expect(try f.store.load().captions.manual.map(\.end) == [2, 6])
        _ = try await session.useAutomaticCaptions(expected: EditBase(await session.snapshot))
        #expect(await drawn(session) == Self.originals)
        #expect(try f.store.load().captions.manual.isEmpty)
        // One undo brings the import back, a second the automatic ones.
        _ = try await session.undo()
        #expect(await drawn(session) == ["Imported one", "Imported two"])
        _ = try await session.undo()
        #expect(await drawn(session) == Self.originals)
        await #expect(throws: PipelineError.self) { try await session.useAutomaticCaptions(expected: EditBase(await session.snapshot)) }
    }

    /// The imported cards share an origin; a change of one leaves the others.
    @Test func importedCaptionsAreEditedOneByOne() async throws {
        let (f, session, file) = try await open("""
        00:00:00,500 --> 00:00:01,000
        one

        00:00:02,000 --> 00:00:02,500
        two

        00:00:03,000 --> 00:00:03,500
        three
        """)
        _ = try await session.importSubtitles(file, expected: EditBase(await session.snapshot))
        var captions = await session.content.timeline.captions
        _ = try await session.applyPrecision(.moveMany([.caption(captions[0].id)], by: 0.25), base: EditBase(await session.snapshot))
        captions = await session.content.timeline.captions
        _ = try await session.applyPrecision(.delete(.caption(captions[1].id)), base: EditBase(await session.snapshot))
        #expect(await drawn(session) == ["one", "three"])
        #expect(await session.content.timeline.captions.map(\.start) == [0.75, 3])
        #expect(try f.store.load().captions.manual.count == 2)
    }

    @Test func aLongLineIsBrokenOnTheVideoOnly() async throws {
        let long = "a line that is much too long for one row of the video"
        let (f, session, file) = try await open("00:00:01,000 --> 00:00:02,000\n\(long)\n")
        _ = try await session.importSubtitles(file, expected: EditBase(await session.snapshot))
        #expect(try f.store.load().captions.manual.map(\.text) == [long])
        #expect(await drawn(session).allSatisfy { $0.contains("\n") })
        #expect(await session.content.captions.map(\.text) == [long])
        // Its translation too, and the list of them stays one line a caption.
        let finnish = SpeechLanguage(stored: "fi")
        _ = try await session.setTranslations([0: "rivi joka on aivan liian pitkä videon yhdelle riville"], language: finnish,
                                              wordsDigest: await session.content.wordsDigest, expected: EditBase(await session.snapshot))
        _ = try await session.showCaptions(in: finnish, expected: EditBase(await session.snapshot))
        #expect(await drawn(session).allSatisfy { $0.contains("\n") })
        let report = try await AgentEdits(projectDir: f.dir).captionTranslation(finnish)
        #expect(report.humanLines.allSatisfy { !$0.contains("\n") })
    }

    /// Exported, imported and exported again: the same file.
    @Test func theExportedCaptionsComeBackTheSame() async throws {
        let (f, session, file) = try await open("")
        let first = try SubtitleExport.run(projectDir: f.dir, out: file)
        let text = try String(contentsOf: file, encoding: .utf8)
        _ = try await session.importSubtitles(file, expected: EditBase(await session.snapshot))
        let again = f.dir.appendingPathComponent("again.srt")
        _ = try SubtitleExport.run(projectDir: f.dir, out: again)
        #expect(!first.file.isEmpty && !text.isEmpty)
        #expect(try String(contentsOf: again, encoding: .utf8) == text)
    }

    @Test func aNewTranscriptKeepsTheImportedCaptions() async throws {
        let (f, session, file) = try await open("00:00:01,000 --> 00:00:02,000\nFrom the file\n")
        _ = try await session.importSubtitles(file, expected: EditBase(await session.snapshot))
        var project = try f.store.load()
        project.captions.removeGenerated()
        #expect(project.captions.manual.map(\.text) == ["From the file"])
        // Imported before there were words: they make no second set.
        let words = WordTranscript(engine: "fake", source: "a", words: SessionFixture.words)
        for transcript in [nil, words] {
            let timeline = TimelineBuilder.build(project: project, words: transcript, captions: nil, style: CaptionStyle())
            #expect(timeline.captions.map(\.text) == ["From the file"])
        }
    }

    @Test func anotherLanguageGoesBesideTheCaptions() async throws {
        let (f, session, file) = try await open("""
        00:00:00,500 --> 00:00:02,200
        hei ystävä

        00:00:05,500 --> 00:00:06,000
        ei mitään
        """)
        let before = await session.content.timeline.captions
        let summary = try await session.importSubtitles(file, language: SpeechLanguage(stored: "fi"), expected: EditBase(await session.snapshot))
        #expect(summary.language == "fi")
        let content = await session.content
        #expect(content.timeline.captions == before)
        #expect(content.timeline.shownCaptions.first?.text == "hei ystävä")
        #expect(try f.store.load().captions.shown == "fi")
        #expect(try f.store.load().captions.manual.isEmpty && f.store.load().captions.suppressed.isEmpty)
        _ = try await session.undo()
        #expect(await drawn(session) == Self.originals)
    }

    @Test func theSpokenLanguageReplaces() async throws {
        let (f, session, file) = try await open("00:00:01,000 --> 00:00:02,000\nAgain\n")
        let summary = try await session.importSubtitles(file, language: .english, expected: EditBase(await session.snapshot))
        #expect(summary.language == nil)
        #expect(await drawn(session) == ["Again"])
        _ = f
    }

    @Test func aBadFileChangesNothing() async throws {
        let (f, session, file) = try await open("00:00:30,000 --> 00:00:31,000\nLate\n")
        let base = EditBase(await session.snapshot)
        await #expect(throws: PipelineError.self) { try await session.importSubtitles(file, expected: base) }
        await #expect(throws: PipelineError.self) { try await session.importSubtitles(file.deletingLastPathComponent(), expected: base) }
        #expect(EditBase(await session.snapshot) == base)
        _ = f
    }
}
