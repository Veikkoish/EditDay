import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// S4: CLI word writes vs app edits, and `words.json` + marker under races and crashes.
@Suite(.serialized) struct PersistenceRaceTests {
    let f: SessionFixture
    init() throws { f = try SessionFixture() }

    var wordsURL: URL { f.dir.appendingPathComponent(TranscriptFiles.wordsFile) }
    var markerURL: URL { f.dir.appendingPathComponent(ManualTextSync.markerFile) }
    func texts() throws -> [String] { try TranscriptFiles.read(WordTranscript.self, wordsURL).words.map(\.text) }

    func relink(base: ProjectSnapshot) throws -> ScriptMatch.RelinkResult {
        try ScriptMatch.relink(ScriptLink(path: TranscriptFiles.scriptFile), base: base, store: f.store,
                               projectDir: f.dir, paths: f.sb.paths, command: "script-set")
    }

    // MARK: (a) fb script vs an app word edit

    @Test func scriptRelinkWithAStaleBaseRefusesAndKeepsTheAppEdit() async throws {
        let base = try f.store.loadSnapshot()  // fb script starts: reads the project, then runs the long job
        let s = try await ProjectSession.open(f.dir, watch: false)
        _ = try await s.setWordText(1, text: "their", wordsDigest: await s.content.wordsDigest,
                                    expected: EditBase(await s.snapshot))  // the app edit lands meanwhile
        let words = try Data(contentsOf: wordsURL), marker = try Data(contentsOf: markerURL)
        let afterEdit = try f.store.loadSnapshot()
        #expect(throws: ProjectSession.staleEdit) { try relink(base: base) }
        #expect(try Data(contentsOf: wordsURL) == words && Data(contentsOf: markerURL) == marker)
        let now = try f.store.loadSnapshot()
        #expect(EditBase(now) == EditBase(afterEdit) && now.project.script == nil)
        #expect(now.project.transcript?.corrections.map(\.text) == ["their"])
        // The rerun reads the new base and keeps the app edit.
        let result = try relink(base: now)
        #expect(try result.version == now.version + 1 && texts()[1] == "their")
        #expect(try f.store.load().transcript?.corrections.map(\.text) == ["their"])
    }

    @Test func scriptRelinkRefusesAHandEditThatKeptTheVersion() throws {
        let base = try f.store.loadSnapshot()
        var data = try Data(contentsOf: f.store.projectFile)
        data.append(contentsOf: Array("\n".utf8))
        try data.write(to: f.store.projectFile)
        #expect(throws: ProjectSession.staleEdit) { try relink(base: base) }
        #expect(try Data(contentsOf: f.store.projectFile) == data)
    }

    // MARK: (b) reconcile reads project.json under the lock

    @Test func reconcileUsesTheProjectWrittenWhileItWaitedForTheLock() throws {
        try ManualTextSync.writeMarker([], projectDir: f.dir)
        let inside = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        let store = f.store
        // An app edit holds the lock while it writes a correction; `fb undo`'s reconcile arrives meanwhile.
        Thread.detachNewThread {
            _ = try? store.mutate(command: "word-text") { p in
                inside.signal()
                Thread.sleep(forTimeInterval: 0.3)
                p.transcript = Transcript(engine: "fake", file: TranscriptFiles.wordsFile, corrections: [
                    Transcript.Correction(word: 0, text: "hi", original: "hello", start: 0.5),
                ])
                return "edit"
            }
            done.signal()
        }
        inside.wait()
        #expect(try ManualTextSync.reconcile(projectDir: f.dir))
        done.wait()
        #expect(try texts()[0] == "hi")
        #expect(try store.load().transcript?.corrections.count == 1)
        #expect(try ManualTextSync.reconcile(projectDir: f.dir) == false)
    }

    // MARK: (b) crash between words.json and its marker

    /// Every state a crash inside `ManualTextSync.writeWords` can leave (intent marker + old or new words) heals to
    /// the right text whether the correction is kept or later undone.
    @Test func everyCrashPointHealsForApplyAndRemove() throws {
        let w0 = try TranscriptFiles.read(WordTranscript.self, wordsURL)
        let c = [Transcript.Correction(word: 1, text: "their", original: "there", start: 1.0)]
        let edit = ManualCorrections.reconcile(w0, applied: [], corrections: c)
        let w1 = edit.transcript, l1 = edit.applied
        #expect(w1.words[1].text == "their" && l1.count == 1)
        // (marker before the crash, words on disk): apply = [] -> l1, remove = l1 -> [].
        let states: [([AppliedCorrection], WordTranscript)] = [
            ([] + l1, w0), ([] + l1, w1),  // apply: intent written, words old / new
            (l1 + [], w1), (l1 + [], w0),  // remove: intent written, words old / new
        ]
        for (marker, words) in states {
            for (corrections, expected) in [(c, "their"), ([], "there")] {
                try TranscriptFiles.write(words, to: wordsURL)
                try ManualTextSync.writeMarker(marker, projectDir: f.dir)
                try f.store.mutate(command: "set") { p in
                    p.transcript = Transcript(engine: "fake", file: TranscriptFiles.wordsFile, corrections: corrections)
                    return "set"
                }
                _ = try ManualTextSync.reconcile(projectDir: f.dir)
                #expect(try texts()[1] == expected, "marker \(marker.count), words \(words.words[1].text)")
                // And the healed state undoes cleanly.
                try f.store.mutate(command: "undo") { p in p.transcript?.corrections = []; return "undo" }
                _ = try ManualTextSync.reconcile(projectDir: f.dir)
                #expect(try texts() == w0.words.map(\.text))
            }
        }
    }

    @Test func writeWordsEndsWithTheNewMarker() throws {
        let w0 = try TranscriptFiles.read(WordTranscript.self, wordsURL)
        let c = [Transcript.Correction(word: 2, text: "pal", original: "friend", start: 1.5)]
        let edit = ManualCorrections.reconcile(w0, applied: [], corrections: c)
        try ManualTextSync.writeWords(edit.transcript, applied: edit.applied, previous: [], projectDir: f.dir)
        #expect(try ManualTextSync.readMarker(projectDir: f.dir) == edit.applied && texts()[2] == "pal")
    }
}
