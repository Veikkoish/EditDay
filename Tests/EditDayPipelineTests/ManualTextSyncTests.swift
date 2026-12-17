import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite(.serialized) struct ManualTextSyncTests {
    let f: SessionFixture
    init() throws { f = try SessionFixture() }

    var wordsURL: URL { f.dir.appendingPathComponent(TranscriptFiles.wordsFile) }
    var capURL: URL { f.dir.appendingPathComponent(TranscriptFiles.captionsFile) }
    var markerURL: URL { f.dir.appendingPathComponent(ManualTextSync.markerFile) }

    func words() throws -> WordTranscript { try TranscriptFiles.read(WordTranscript.self, wordsURL) }
    func texts() throws -> [String] { try words().words.map(\.text) }
    func timings(_ t: WordTranscript) -> [[UInt64]] { t.words.map { [$0.start.bitPattern, $0.end.bitPattern] } }
    func cards() throws -> [CaptionCard] { try TranscriptFiles.read([CaptionCard].self, capURL) }

    func setText(_ s: ProjectSession, _ index: Int, _ text: String) async throws -> ProjectSnapshot {
        try await s.setWordText(index, text: text, wordsDigest: await s.content.wordsDigest,
                                expected: EditBase(await s.snapshot))
    }

    @Test func wordTextChangesOnlyThatWordAndFreezesCards() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let before = try words()
        let preCards = try #require(await s.content.inputs.cards)
        let v0 = await s.snapshot.version
        #expect(!FileManager.default.fileExists(atPath: capURL.path))
        let saved = try await setText(s, 1, "  their ")
        #expect(saved.version == v0 + 1)
        let after = try words()
        #expect(after.words.map(\.text) == ["hello", "their", "friend", "second", "part", "here", "now"])
        #expect(timings(after) == timings(before))
        // Session content already shows it (no watcher needed).
        let content = await s.content
        #expect(content.transcript[1].text == "their")
        #expect(content.captions.contains { $0.text.contains("their") })
        // captions.json was absent: the pre-edit cards (pre-boundary grouping) were frozen, and they are fresh.
        #expect(try cards() == preCards && ManualTextSync.isFresh(projectDir: f.dir))
        #expect(try TranscriptFiles.read([AppliedCorrection].self, markerURL)
            == [AppliedCorrection(word: 1, start: 1.0, original: "there", text: "their")])
        let entry = try await s.history(limit: 1).first
        #expect(entry?.command == "word-text")
        // Unchanged text adds no version; empty / multi-line text is refused.
        #expect(try await setText(s, 1, "their").version == saved.version)
        await #expect(throws: PipelineError.self) { _ = try await setText(s, 1, "  ") }
        await #expect(throws: PipelineError.self) { _ = try await setText(s, 1, "a\nb") }
        #expect(ManualTextSync.isFresh(projectDir: f.dir))
    }

    @Test func freshCaptionsStayFreshAndUnchanged() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let custom = [CaptionCard(text: "x", start: 0.5, end: 2.0, firstWord: 0, lastWord: 2),
                      CaptionCard(text: "y", start: 3.5, end: 5.5, firstWord: 3, lastWord: 6)]
        try await Task.sleep(for: .milliseconds(20))
        try TranscriptFiles.write(custom, to: capURL)
        #expect(ManualTextSync.isFresh(projectDir: f.dir))
        await s.reload()
        _ = try await setText(s, 4, "bit")
        #expect(try cards() == custom && ManualTextSync.isFresh(projectDir: f.dir))
    }

    @Test func frozenCardsIgnoreCaptionBoundaries() async throws {
        // A split recorded in project.json is applied on top of the grouping, never baked into captions.json:
        // undoing the split must still un-split.
        try f.store.mutate(command: "caption-split") { p in
            p.captions.boundaries = [Captions.Boundary(op: .split, at: 1.0)]
            return "split"
        }
        let s = try await ProjectSession.open(f.dir, watch: false)
        let grouped = try #require(await s.content.inputs.cards)
        let split = await s.content.inputs.detailed.cards
        #expect(split != grouped)  // the split is in effect
        _ = try await setText(s, 5, "there")
        #expect(try cards() == grouped)
        _ = try await s.undo()  // word-text
        _ = try await s.undo()  // split
        let unsplit = await s.content.inputs.detailed.cards
        #expect(unsplit == grouped)
    }

    @Test func undoRedoAndExternalRevertReconcile() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let original = try words()
        let edited = try await setText(s, 2, "pal")
        _ = try await s.undo()
        let shown = await s.content.transcript[2].text
        #expect(try words() == original && shown == "friend")
        _ = try await s.redo()
        #expect(try texts()[2] == "pal")
        // fb history --revert without the app.
        _ = try HistoryService(projectDir: f.dir).revert(to: edited.version - 1)
        #expect(try words() == original)
        #expect(try ManualTextSync.reconcile(projectDir: f.dir, project: try f.store.load()) == false)  // idempotent
    }

    @Test func reEditedTwiceThenUndoneTwice() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        let original = try words()
        _ = try await setText(s, 0, "hi")
        _ = try await setText(s, 0, "hey")
        #expect(try texts()[0] == "hey")
        let c = try f.store.load().transcript?.corrections ?? []
        #expect(c.count == 1 && c[0].original == "hello")
        _ = try await s.undo()
        #expect(try texts()[0] == "hi")
        _ = try await s.undo()
        #expect(try words() == original)
    }

    @Test func repeatedWordsKeepSeparateCorrections() async throws {
        // A stutter: two "the" within the anchor window.
        var t = try words()
        t.words[0] = Word(text: "the", start: 0.5, end: 0.6)
        t.words[1] = Word(text: "the", start: 0.65, end: 0.9)
        try TranscriptFiles.write(t, to: wordsURL)
        let s = try await ProjectSession.open(f.dir, watch: false)
        _ = try await setText(s, 0, "a")
        _ = try await setText(s, 1, "they")
        #expect(try texts()[0...1] == ["a", "they"])
        #expect(try f.store.load().transcript?.corrections.count == 2)
        _ = try await s.undo()
        #expect(try texts()[0...1] == ["a", "the"])
        _ = try await s.undo()
        #expect(try words() == t)
    }

    @Test func handEditOfCorrectionsHealsOnRefreshAndAfterACrash() async throws {
        let s = try await ProjectSession.open(f.dir, watch: false)
        // A hand edit / crash: project.json has a correction words.json does not show yet.
        try f.store.mutate(command: "external") { p in
            p.transcript = Transcript(engine: "fake", file: TranscriptFiles.wordsFile,
                                      corrections: [Transcript.Correction(word: 6, text: "later", original: "now", start: 5.0)])
            return "hand"
        }
        await s.reload()
        let shown = await s.content.transcript[6].text
        #expect(try texts()[6] == "later" && shown == "later")
        // Simulate a crash before the reconcile: words.json back to the old text, marker gone.
        var t = try words()
        t.words[6].text = "now"
        try TranscriptFiles.write(t, to: wordsURL)
        try FileManager.default.removeItem(at: markerURL)
        // Legacy reading ("all current corrections are applied") cannot see it; a marker can.
        try ManualTextSync.writeMarker([], projectDir: f.dir)
        let reopened = try await ProjectSession.open(f.dir, watch: false)
        let reshown = await reopened.content.transcript[6].text
        #expect(try texts()[6] == "later" && reshown == "later")
    }

    @Test func legacyProjectWithoutMarkerLoadsUnchanged() async throws {
        var t = try words()
        t.words[3].text = "2nd"
        try TranscriptFiles.write(t, to: wordsURL)
        try f.store.mutate(command: "legacy") { p in
            p.transcript = Transcript(engine: "fake", file: TranscriptFiles.wordsFile,
                                      corrections: [Transcript.Correction(word: 3, text: "2nd", original: "second", start: 3.5)])
            return "legacy"
        }
        let bytes = try Data(contentsOf: wordsURL)
        let s = try await ProjectSession.open(f.dir, watch: false)
        #expect(try Data(contentsOf: wordsURL) == bytes && !FileManager.default.fileExists(atPath: markerURL.path))
        #expect(!FileManager.default.fileExists(atPath: capURL.path))
        // An edit on a legacy project keeps the legacy correction and adds the new one.
        _ = try await setText(s, 4, "bit")
        #expect(try texts()[3...4] == ["2nd", "bit"])
        _ = try await s.undo()
        #expect(try texts()[3...4] == ["2nd", "part"])
    }

    @Test func reconcileWaitsForTheProjectLock() throws {
        try f.store.mutate(command: "c") { p in
            p.transcript = Transcript(engine: "fake", file: TranscriptFiles.wordsFile,
                                      corrections: [Transcript.Correction(word: 0, text: "hi", original: "hello", start: 0.5)])
            return "c"
        }
        try ManualTextSync.writeMarker([], projectDir: f.dir)
        let project = try f.store.load()
        // A writer (fb transcribe's writeWords) holds the lock: reconcile waits for it, then runs.
        let held = try f.store.acquireExclusive()
        let released = Date().addingTimeInterval(0.3)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { held.release() }
        #expect(try ManualTextSync.reconcile(projectDir: f.dir, project: project))
        let first = try texts()[0]
        #expect(Date() >= released && first == "hi")
        // Held past the timeout: typed `.locked`, nothing written.
        let blocker = try f.store.acquireExclusive()
        defer { blocker.release() }
        let bytes = try Data(contentsOf: wordsURL)
        try ManualTextSync.writeMarker([], projectDir: f.dir)
        #expect(throws: PipelineError.self) {
            try ManualTextSync.reconcile(projectDir: f.dir, project: ProjectStore(directory: f.dir).load())
        }
        #expect(try Data(contentsOf: wordsURL) == bytes)
    }
}
