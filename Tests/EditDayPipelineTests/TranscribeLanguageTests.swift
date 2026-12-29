import EditDayCore
import EditDaySpeech
import Foundation
import Testing
@testable import EditDayPipeline

/// What was asked of the engine, over several runs.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [SpeechLanguage] = []
    func add(_ language: SpeechLanguage) { lock.withLock { list.append(language) } }
    var languages: [SpeechLanguage] { lock.withLock { list } }
}

private struct SpeakingEngine: SpeechEngine {
    let id = "fake"
    var text: String
    var language: String?
    var words: [Word]?
    func transcribe(audio: URL, hints: Vocabulary) async throws(SpeechError) -> WordTranscript {
        WordTranscript(engine: "fake", language: language, words: words ?? spokenWords(text))
    }
}

@Suite struct TranscribeLanguageTests {
    private func transcribe(_ fx: SpeechFixture, _ text: String, heard: String? = nil, asked: Asked = Asked()) -> Transcribe {
        Transcribe(paths: fx.sb.paths, engineFactory: { _, context in
            asked.add(context.language)
            return SpeakingEngine(text: text, language: heard)
        }, extractAudio: { _, _ in 10 }, timelineAudio: { _, _ in 10 })
    }

    @Test func englishUnlessSaidOtherwise() async throws {
        let fx = try SpeechFixture(), asked = Asked()
        let summary = try await transcribe(fx, "one two three", asked: asked).run(projectDir: fx.dir)
        #expect(asked.languages == [.english] && summary.languageDetected == nil)
        #expect(!summary.humanLines.contains { $0.hasPrefix("language") })
        #expect(try fx.store.load().language == nil)
        #expect(try TranscriptFiles.loadCurrent(projectDir: fx.dir).language == nil)
    }

    @Test func aChosenLanguageIsKeptAndUsedAgain() async throws {
        let fx = try SpeechFixture(), asked = Asked(), t = transcribe(fx, "hyvää päivää kaikille", asked: asked)
        let summary = try await t.run(language: SpeechLanguage("fi"), projectDir: fx.dir)
        #expect(summary.language == "fi" && summary.humanLines.contains("language: Finnish"))
        #expect(try fx.store.load().language == "fi")
        #expect(try TranscriptFiles.loadCurrent(projectDir: fx.dir).spoken.code == "fi")
        _ = try await t.run(projectDir: fx.dir)
        _ = try await t.runTimeline(projectDir: fx.dir)
        #expect(asked.languages.map(\.code) == ["fi", "fi", "fi"])
        _ = try await t.runTimeline(language: .english, projectDir: fx.dir)
        #expect(asked.languages.last == .english)
        #expect(try fx.store.load().language == nil)
    }

    @Test func detectingKeepsTheWishAndWhatWasHeard() async throws {
        let fx = try SpeechFixture()
        let summary = try await transcribe(fx, "hyvää päivää", heard: "fi").run(language: .auto, projectDir: fx.dir)
        #expect(summary.humanLines.contains("language: Finnish (detected)"))
        #expect(try fx.store.load().language == "auto")
        #expect(try TranscriptFiles.loadCurrent(projectDir: fx.dir).language == "fi")
    }

    /// A second look at a gap is too short to tell a language by.
    @Test func aGapIsHeardInTheLanguageThatWasDetected() async throws {
        let f = try SessionFixture(), asked = Asked()
        _ = try await Transcribe(paths: f.sb.paths, engineFactory: { _, context in
            asked.add(context.language)
            return SpeakingEngine(text: "", language: "fi", words: [Word(text: "yksi", start: 0.6, end: 1.9), Word(text: "kaksi", start: 5.2, end: 5.5)])
        }, extractAudio: { _, _ in 6 }).run(language: .auto, projectDir: f.dir)
        #expect(asked.languages.map(\.code) == ["auto", "fi"])
    }

    @Test func anotherLanguageLetsGoOfWhatWasTypedOverTheOld() async throws {
        let fx = try SpeechFixture()
        _ = try await transcribe(fx, "teh cat sat").run(projectDir: fx.dir)
        try fx.store.mutate(command: "fix") { p in
            p.transcript?.corrections = [.init(word: 0, text: "the", original: "teh", start: 0)]
            p.captions.overrides = [.init(card: 0, text: "The cat!", start: 0, end: 0.85)]
            return "fix"
        }
        // The same language again keeps both.
        _ = try await transcribe(fx, "teh cat sat").run(projectDir: fx.dir)
        #expect(try fx.store.load().captions.overrides.count == 1)
        #expect(try TranscriptFiles.loadCurrent(projectDir: fx.dir).words[0].text == "the")

        let summary = try await transcribe(fx, "se kissa istui").run(language: SpeechLanguage("fi"), projectDir: fx.dir)
        #expect(summary.captionsReplaced == true)
        let project = try fx.store.load()
        #expect(project.captions.overrides.isEmpty && project.transcript?.corrections.count == 1)
        #expect(try TranscriptFiles.loadCurrent(projectDir: fx.dir).words.map(\.text) == ["se", "kissa", "istui"])
        _ = try await transcribe(fx, "teh cat sat").run(language: .english, projectDir: fx.dir)
        #expect(try TranscriptFiles.loadCurrent(projectDir: fx.dir).words[0].text == "the")
    }

    @Test func newProjectsStartInTheChosenLanguage() throws {
        let sb = try Sandbox()
        try SpeechLanguages.setDefault(#require(SpeechLanguage("fi")), paths: sb.paths)
        func language(_ made: NewProjectSummary) throws -> String? { try ProjectStore(directory: URL(fileURLWithPath: made.path)).load().language }
        let root = sb.root.appendingPathComponent("made")
        #expect(try language(NewProject(paths: sb.paths).run(name: "one", projectsDir: root)) == "fi")
        #expect(try language(NewProject(paths: sb.paths).run(name: "two", projectsDir: root, language: .english)) == nil)
        try SpeechLanguages.setDefault(.english, paths: sb.paths)
        #expect(try Config.load(paths: sb.paths).speechLanguage == nil)
        #expect(try language(NewProject(paths: sb.paths).run(name: "three", projectsDir: root)) == nil)
    }

    @Test func theLanguageIsOneStepInHistory() async throws {
        let f = try SessionFixture(), session = try await ProjectSession.open(f.dir, watch: false), before = await session.snapshot
        let saved = try await session.setLanguage(#require(SpeechLanguage("fi")), expected: EditBase(before))
        #expect(saved.project.language == "fi" && saved.version == before.version + 1)
        let same = try await session.setLanguage(#require(SpeechLanguage("fi")), expected: EditBase(saved))
        #expect(same.version == saved.version)
    }

    @Test func theFactoryPassesTheLanguageOn() throws {
        let sb = try Sandbox()
        let context = EngineContext(paths: sb.paths, config: Config(), projectDir: sb.root, projectId: "p", audioDuration: 1, language: SpeechLanguage(stored: "fi"))
        #expect((try EngineFactories.live("whisper", context) as? WhisperCppEngine)?.language.code == "fi")
        #expect((try EngineFactories.live("apple", context) as? AppleSpeechEngine)?.language.code == "fi")
    }

    @Test func theReportSaysWhatTheModelCanDo() {
        var report = SpeechLanguagesReport(defaultLanguage: "en", whisperModel: "ggml-small.en.bin", whisper: ["en"], appleInstalled: ["en"], appleDownloadable: ["de"])
        #expect(report.humanLines == ["new projects: English", "whisper: only English; ggml-small.en.bin is an English-only model", "apple: English (en)",
                                      "apple, after a free download (--download <code>): German (de)"])
        report.whisper = []
        #expect(report.humanLines[1] == "whisper: no model installed")
    }
}
