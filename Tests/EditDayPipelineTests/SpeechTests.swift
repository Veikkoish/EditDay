import EditDayCore
import EditDayServices
import Foundation
import Testing
@testable import EditDayPipeline

private let simScript = "Inside the SIM is a secret key called Ki. Your carrier holds a copy of the same key. The network sends a random challenge to the SIM."
private let spoken = "inside the sim is a secret key called Kai. Your carrier holds a copy of the same key. The network sends a random challenge to the sim."
private let otherScript = "Preheat the oven to two hundred degrees. Whisk the eggs with sugar until pale and fluffy. Fold in the flour gently."

struct FakeEngine: SpeechEngine {
    let id = "fake"
    var text = spoken
    func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
        WordTranscript(engine: "fake", model: "m", words: spokenWords(text))
    }
}

func spokenWords(_ text: String) -> [Word] {
    text.split(separator: " ").enumerated().map { i, w in
        Word(text: String(w), start: Double(i) * 0.3, end: Double(i) * 0.3 + 0.25, confidence: 0.9)
    }
}

struct SpeechFixture {
    let sb: Sandbox
    let dir: URL
    let scriptsDir: URL

    init(withScripts: Bool = true) throws {
        sb = try Sandbox()
        scriptsDir = sb.root.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        if withScripts {
            try simScript.write(to: scriptsDir.appendingPathComponent("sim.md"), atomically: true, encoding: .utf8)
            try otherScript.write(to: scriptsDir.appendingPathComponent("cake.md"), atomically: true, encoding: .utf8)
        }
        try Config(scriptsDir: scriptsDir.path).save(paths: sb.paths)
        let made = try sb.makeProject()
        dir = URL(fileURLWithPath: made.path)
        try ProjectStore(directory: dir).mutate(command: "test-source") { p in
            p.sources.append(Source(id: "a", mediaId: "sha256:x", path: "media/a.mp4", role: .talent, duration: 10))
            return "source"
        }
    }

    var transcribe: Transcribe {
        Transcribe(paths: sb.paths, engineFactory: { _, _ in FakeEngine() }, extractAudio: { _, _ in 10.0 })
    }
    var store: ProjectStore { ProjectStore(directory: dir) }
}

@Suite struct TranscribeTests {
    @Test func transcribeLinksScriptAndCorrects() async throws {
        let fx = try SpeechFixture()
        let before = try fx.store.load().version
        let s = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        #expect(s.engine == "fake" && s.source == "a" && s.words == 27)
        #expect(s.script?.name == "sim.md")
        #expect(s.corrections >= 1)
        #expect(s.examples.contains("Kai.→Ki."))
        let project = try fx.store.load()
        #expect(project.version == before + 1)
        #expect(project.transcript?.engine == "fake")
        #expect(project.transcript?.file == "derived/words.json")
        #expect(project.script?.path == "script.md")
        #expect(project.script?.origin?.hasSuffix("/scripts/sim.md") == true)
        #expect((project.script?.score ?? 0) > 0.35)
        #expect(FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent("script.md").path))
        let raw = try JSONDecoder().decode(WordTranscript.self, from: Data(contentsOf: fx.dir.appendingPathComponent("derived/words.fake.json")))
        let cur = try JSONDecoder().decode(WordTranscript.self, from: Data(contentsOf: fx.dir.appendingPathComponent("derived/words.json")))
        #expect(raw.source == "a")
        #expect(raw.words.contains { $0.text == "Kai." })
        #expect(cur.words.contains { $0.text == "Ki." } && !cur.words.contains { $0.text == "Kai." })
        #expect(cur.words.count == raw.words.count)
    }

    @Test func manualCorrectionsSurviveRetranscribe() async throws {
        let fx = try SpeechFixture()
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        try fx.store.mutate(command: "fix") { p in
            p.transcript?.corrections = [.init(word: 0, text: "Inside!"), .init(word: 9999, text: "x")]
            return "fix"
        }
        let s = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        #expect(s.userCorrections == 1 && s.orphanedCorrections == 1)
        #expect(s.humanLines.contains { $0.hasPrefix("1 corrections orphaned") })
        let cur = try JSONDecoder().decode(WordTranscript.self, from: Data(contentsOf: fx.dir.appendingPathComponent("derived/words.json")))
        #expect(cur.words[0].text == "Inside!")
        // Never deleted; the applied legacy one is upgraded to a time anchor.
        let stored = try fx.store.load().transcript?.corrections ?? []
        #expect(stored.count == 2 && stored[0].start == 0 && stored[0].original == "inside")
    }

    @Test func noMatchingScriptLinksNothing() async throws {
        let fx = try SpeechFixture(withScripts: false)
        try otherScript.write(to: fx.scriptsDir.appendingPathComponent("cake.md"), atomically: true, encoding: .utf8)
        let s = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        #expect(s.script == nil && s.corrections == 0)
        #expect(try fx.store.load().script == nil)
        #expect(!FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent("script.md").path))
        let m = try ScriptMatch(paths: fx.sb.paths).run(projectDir: fx.dir)
        #expect(m.linked == nil)
        #expect(try fx.store.load().version == s.version)
    }

    @Test func engineErrorsMapToExitCodes() async throws {
        let fx = try SpeechFixture()
        let t = Transcribe(paths: fx.sb.paths, engineFactory: { _, _ throws(PipelineError) in throw .speech(.modelMissing(engine: "whisper", path: "/x")) },
                           extractAudio: { _, _ in 1 })
        do { _ = try await t.run(projectDir: fx.dir); Issue.record("expected throw") } catch { #expect(error.exitCode == 3) }
        #expect(PipelineError.speech(.failed(engine: "e", message: "m")).exitCode == 1)
        #expect(PipelineError.speech(.permissionDenied(engine: "apple")).exitCode == 3)
    }
}

@Suite struct ScriptMatchTests {
    @Test func matchAfterTranscribeWithoutScripts_thenMatchLinks() async throws {
        let fx = try SpeechFixture(withScripts: false)
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        try simScript.write(to: fx.scriptsDir.appendingPathComponent("sim.md"), atomically: true, encoding: .utf8)
        try otherScript.write(to: fx.scriptsDir.appendingPathComponent("cake.md"), atomically: true, encoding: .utf8)
        let v = try fx.store.load().version
        let m = try ScriptMatch(paths: fx.sb.paths).run(projectDir: fx.dir)
        #expect(m.scores.count == 2 && m.scores[0].name == "sim.md")
        #expect(m.linked?.name == "sim.md")
        #expect(m.corrections >= 1)
        #expect(try fx.store.load().version == v + 1)
        let cur = try JSONDecoder().decode(WordTranscript.self, from: Data(contentsOf: fx.dir.appendingPathComponent("derived/words.json")))
        #expect(cur.words.contains { $0.text == "Ki." })
    }

    @Test func scriptSetCopiesAndLinks() async throws {
        let fx = try SpeechFixture(withScripts: false)
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        let file = fx.sb.root.appendingPathComponent("mine.md")
        try simScript.write(to: file, atomically: true, encoding: .utf8)
        let s = try ScriptSet(paths: fx.sb.paths).run(file: file, projectDir: fx.dir)
        #expect(s.linked?.name == "mine.md" && (s.linked?.score ?? 0) > 0.35)
        let p = try fx.store.load()
        #expect(p.script?.path == "script.md")
        #expect(try fx.store.activity().last?.command == "script-set")
    }
}

@Suite struct CaptionsViewTests {
    @Test func captionsWriteFile() async throws {
        let fx = try SpeechFixture()
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        let v = try fx.store.load().version
        let s = try GenerateCaptions().run(projectDir: fx.dir)
        #expect(s.cards > 5 && s.histogram.reduce(0, +) == s.cards && s.first.count == 5)
        let cards = try JSONDecoder().decode([CaptionCard].self, from: Data(contentsOf: fx.dir.appendingPathComponent("derived/captions.json")))
        #expect(cards.count == s.cards)
        #expect(try fx.store.load().version == v)
        let low = try GenerateCaptions().run(lowercase: true, projectDir: fx.dir)
        #expect(low.first[0].text == low.first[0].text.lowercased())
    }

    @Test func transcriptRangeAndLimit() async throws {
        let fx = try SpeechFixture()
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        let all = try TranscriptView().run(projectDir: fx.dir)
        #expect(all.sentences.count == 3 && all.more == 0 && all.totalWords == 27)
        #expect(all.humanLines[0].hasPrefix("[0] 00:00.0 inside"))
        let range = try TranscriptView().run(from: 10, to: 12, projectDir: fx.dir)
        #expect(range.words.map(\.index) == [10, 11, 12])
        #expect(range.sentences.count == 1 && range.sentences[0].firstIndex == 9 || range.sentences[0].firstIndex <= 10)
        // Cap.
        let long = (0..<40).map { "w\($0)." }.joined(separator: " ")
        let t = WordTranscript(engine: "x", words: spokenWords(long))
        try TranscriptFiles.write(t, to: fx.dir.appendingPathComponent("derived/words.json"))
        let capped = try TranscriptView().run(projectDir: fx.dir)
        #expect(capped.humanLines.count == 30)
        #expect(capped.humanLines.last?.contains("11 more") == true && capped.humanLines.last?.contains("--from 29") == true)
        #expect(capped.words.count == 40)
    }
}

@Suite struct EvalUsageTests {
    @Test func evalKnownWERAndCaptions() async throws {
        let fx = try SpeechFixture()
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        _ = try GenerateCaptions().run(projectDir: fx.dir)
        // No gold: still captions.
        let ref = fx.sb.root.appendingPathComponent("ref", isDirectory: true)
        try FileManager.default.createDirectory(at: ref, withIntermediateDirectories: true)
        let cards = [CaptionCard(text: "inside the sim", start: 0, end: 1), CaptionCard(text: "is a secret", start: 1, end: 2)]
        try TranscriptFiles.write(cards, to: ref.appendingPathComponent("captions.ref.json"))
        let noGold = try await Eval(paths: fx.sb.paths).run(reference: ref, projectDir: fx.dir)
        #expect(noGold.report.engines.isEmpty && noGold.report.captions != nil)
        #expect(noGold.markdown.contains("no gold transcript"))

        // Gold = spoken with "Ki" and one word dropped from 25 words: raw has Kai (1 sub), corrected 0.
        var gold = spokenWords(spoken.replacingOccurrences(of: "Kai.", with: "Ki."))
        gold.removeLast()
        gold.append(Word(text: "SIM!", start: 7, end: 7.2))
        let g = WordTranscript(engine: "gold", words: gold)
        try TranscriptFiles.write(g, to: ref.appendingPathComponent("transcript.gold.json"))
        try Data(#"{"terms":["Ki"]}"#.utf8).write(to: ref.appendingPathComponent("terms.json"))
        let s = try await Eval(paths: fx.sb.paths).run(reference: ref, projectDir: fx.dir)
        let row = try #require(s.report.engines.first)
        #expect(row.engine == "fake")
        #expect(abs(row.werRaw - 1.0 / 27) < 1e-9)
        #expect(row.werCorrected == 0)
        #expect(row.termAccuracyPercent == 100)
        #expect(FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent("eval/report.md").path))
        #expect(FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent("eval/report.json").path))
        #expect(s.humanLines.count <= 30)
    }

    @Test func usageAggregates() throws {
        let sb = try Sandbox()
        let ledger = UsageLedger(paths: sb.paths, config: Config(), pricing: try Pricing.bundled())
        let t = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01
        try ledger.record(UsageEntry(time: t, project: "p", service: "openai.whisper-1", operation: "t", units: 2, unit: "minute", estCostUSD: 0.012))
        try ledger.record(UsageEntry(time: t, project: "p", service: "openai.whisper-1", operation: "t", units: 1, unit: "minute", estCostUSD: 0.006))
        try ledger.record(UsageEntry(time: t, project: "p", service: "giphy.search", operation: "s", units: 1, unit: "call", estCostUSD: 0))
        try ledger.record(UsageEntry(time: t.addingTimeInterval(86400 * 40), project: "p", service: "brave.search", operation: "s", units: 1, unit: "query", estCostUSD: 0.005))
        var cfg = Config(); cfg.budgets["openai"] = 1
        try cfg.save(paths: sb.paths)
        let s = try UsageReport(paths: sb.paths).run(month: "2027-01")
        #expect(s.services.count == 2)
        let w = try #require(s.services.first { $0.service == "openai.whisper-1" })
        #expect(w.calls == 2 && w.units == 3 && abs(w.estUSD - 0.018) < 1e-9)
        #expect(abs(s.totalUSD - 0.018) < 1e-9)
        #expect(s.budgets.first?.key == "openai" && abs((s.budgets.first?.spentUSD ?? 0) - 0.018) < 1e-9)
        #expect(throws: PipelineError.self) { try UsageReport(paths: sb.paths).run(month: "2027-13") }
        #expect(try UsageReport(paths: sb.paths, now: t).run().month == "2027-01")
    }
}
