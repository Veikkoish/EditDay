import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// An engine with a given id and words.
struct WordsEngine: SpeechEngine {
    let id: String
    var words: [Word]
    func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
        WordTranscript(engine: id, model: "m", words: words)
    }
}

/// Echoes the vocabulary hints into `model`.
struct HintEchoEngine: SpeechEngine {
    let id = "echo"
    func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
        WordTranscript(engine: id, model: hints.terms.joined(separator: ","), words: spokenWords("hello there"))
    }
}

private let sentence = "inside the sim is a secret key called Kai. Your carrier holds a copy of the same key."

extension SpeechFixture {
    func transcribe(_ engine: any SpeechEngine) -> Transcribe {
        Transcribe(paths: sb.paths, engineFactory: { _, _ in engine }, extractAudio: { _, _ in 10.0 })
    }
    func words() throws -> WordTranscript {
        try JSONDecoder().decode(WordTranscript.self, from: Data(contentsOf: dir.appendingPathComponent("derived/words.json")))
    }
}

@Suite struct ManualCorrectionPipelineTests {
    @Test func engineSwitchReanchorsAndOrphansWithoutDeleting() async throws {
        let fx = try SpeechFixture(withScripts: false)
        let a = spokenWords(sentence)
        _ = try await fx.transcribe(WordsEngine(id: "a", words: a)).run(engine: "a", projectDir: fx.dir)
        // "Kai." is word 8 at 2.4 s; one correction that can't exist in any other take.
        try fx.store.mutate(command: "fix") { p in
            p.transcript?.corrections = [
                .init(word: 8, text: "Ki!", original: "Kai.", start: 2.4),
                .init(word: 3, text: "IS", original: "is", start: 50),
            ]
            return "fix"
        }
        // Engine b splits "inside" into two words: every later index shifts by one, times stay.
        var b = a
        b[0] = Word(text: "in", start: 0, end: 0.1)
        b.insert(Word(text: "side", start: 0.12, end: 0.25), at: 1)
        let s = try await fx.transcribe(WordsEngine(id: "b", words: b)).run(engine: "b", projectDir: fx.dir)
        #expect(s.userCorrections == 1 && s.orphanedCorrections == 1)
        #expect(s.humanLines.contains("1 corrections orphaned (kept in project.json, not applied)"))
        let cur = try fx.words()
        #expect(cur.words[9].text == "Ki!" && cur.words[8].text == "called")
        let stored = try fx.store.load().transcript
        #expect(stored?.engine == "b")
        #expect(stored?.corrections.map(\.word) == [9, 3])
        #expect(stored?.corrections.count == 2)
    }

    @Test func legacyCorrectionNotAppliedAcrossEngines() async throws {
        let fx = try SpeechFixture(withScripts: false)
        let a = spokenWords(sentence)
        _ = try await fx.transcribe(WordsEngine(id: "a", words: a)).run(engine: "a", projectDir: fx.dir)
        try fx.store.mutate(command: "fix") { p in p.transcript?.corrections = [.init(word: 8, text: "Ki!")]; return "fix" }
        var b = a
        b.insert(Word(text: "um", start: 0, end: 0.05), at: 0)
        let engineB = fx.transcribe(WordsEngine(id: "b", words: b))
        let s = try await engineB.run(engine: "b", projectDir: fx.dir)
        #expect(s.userCorrections == 0 && s.orphanedCorrections == 1)
        let afterSwitch = try fx.words()
        #expect(!afterSwitch.words.contains { $0.text == "Ki!" })
        // Still orphaned on the next run of the same (new) engine.
        let again = try await engineB.run(engine: "b", projectDir: fx.dir)
        let afterRerun = try fx.words()
        #expect(again.orphanedCorrections == 1 && !afterRerun.words.contains { $0.text == "Ki!" })
        #expect(try fx.store.load().transcript?.corrections.count == 1)
    }
}

@Suite struct CaptionsStalenessTests {
    @Test func transcribeAndRelinkDropCaptions() async throws {
        let fx = try SpeechFixture(withScripts: false)
        let captions = fx.dir.appendingPathComponent("derived/captions.json")
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        _ = try GenerateCaptions().run(projectDir: fx.dir)
        #expect(FileManager.default.fileExists(atPath: captions.path))
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        #expect(!FileManager.default.fileExists(atPath: captions.path))
        _ = try GenerateCaptions().run(projectDir: fx.dir)
        let file = fx.sb.root.appendingPathComponent("mine.md")
        try "Inside the SIM is a secret key called Ki. Your carrier holds a copy of the same key.".write(
            to: file, atomically: true, encoding: .utf8)
        _ = try ScriptSet(paths: fx.sb.paths).run(file: file, projectDir: fx.dir)
        #expect(!FileManager.default.fileExists(atPath: captions.path))
    }

    @Test func evalRegroupsWhenCaptionsOlderThanWords() async throws {
        let fx = try SpeechFixture()
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        // Stale captions: one card spanning a bogus word range, older than words.json.
        let captions = fx.dir.appendingPathComponent("derived/captions.json")
        try TranscriptFiles.write([CaptionCard(text: "stale", start: 0, end: 9, firstWord: 0, lastWord: 99)], to: captions)
        let old = Date(timeIntervalSinceNow: -3600)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: captions.path)
        let ref = fx.sb.root.appendingPathComponent("ref", isDirectory: true)
        try FileManager.default.createDirectory(at: ref, withIntermediateDirectories: true)
        try TranscriptFiles.write([CaptionCard(text: "inside the sim", start: 0, end: 0.85)], to: ref.appendingPathComponent("captions.ref.json"))
        let s = try await Eval(paths: fx.sb.paths).run(reference: ref, projectDir: fx.dir)
        #expect(s.notes.contains("captions.json older than words.json; regrouped"))
        let fresh = try #require(s.report.captions)
        // Newer captions.json is used as-is.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: captions.path)
        let s2 = try await Eval(paths: fx.sb.paths).run(reference: ref, projectDir: fx.dir)
        #expect(!s2.notes.contains { $0.contains("regrouped") })
        #expect(s2.report.captions != fresh)
    }
}

@Suite struct TranscribeHintsTests {
    @Test func hintsComeFromLinkedScriptPath() async throws {
        let fx = try SpeechFixture(withScripts: false)
        try "Talk about Zorblax and Kwizzle today in this video here.".write(
            to: fx.dir.appendingPathComponent("script-other.md"), atomically: true, encoding: .utf8)
        try "Nothing special.".write(to: fx.dir.appendingPathComponent("script.md"), atomically: true, encoding: .utf8)
        try fx.store.mutate(command: "link") { p in p.script = ScriptLink(path: "script-other.md"); return "link" }
        let s = try await fx.transcribe(HintEchoEngine()).run(engine: "echo", projectDir: fx.dir)
        let hints = (s.model ?? "").split(separator: ",").map(String.init)
        #expect(hints.contains("Zorblax") && hints.contains("Kwizzle"))
    }
}
