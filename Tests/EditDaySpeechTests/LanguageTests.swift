import EditDayCore
import Foundation
import Testing
@testable import EditDaySpeech

private func language(_ code: String) -> SpeechLanguage { SpeechLanguage(stored: code) }

private func token(_ text: String, _ from: Int, _ to: Int) -> WhisperOutput.Token {
    .init(text: text, offsets: .init(from: from, to: to), p: 1, t_dtw: nil)
}

@Suite struct WhisperLanguageTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editday-language-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A file that begins as a whisper.cpp model with `words` words does.
    private func model(_ name: String, words: UInt32, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try (Data("lmgg".utf8) + withUnsafeBytes(of: words.littleEndian) { Data($0) } + Data(count: 32)).write(to: url)
        return url
    }

    private func arguments(_ code: String, _ terms: [String] = []) -> [String] {
        WhisperCppEngine.arguments(model: URL(fileURLWithPath: "/m/ggml-large-v3-turbo.bin"), audio: URL(fileURLWithPath: "/a.wav"), outBase: URL(fileURLWithPath: "/t/out"),
                                   hints: Vocabulary(terms: terms), timing: .dtw, modelName: "ggml-large-v3-turbo", language: language(code))
    }

    @Test func englishIsAskedForAsBefore() {
        #expect(arguments("en", ["Ki"]) == ["-m", "/m/ggml-large-v3-turbo.bin", "-l", "en", "-f", "/a.wav", "-ojf", "-of", "/t/out", "-np",
                                            "-nfa", "-dtw", "large.v3.turbo", "--prompt", "Hello. This video is about Ki. Let's start."])
    }

    @Test func thePromptIsInTheLanguage() {
        #expect(Array(arguments("fi", ["Ki", "SIM"]).suffix(2)) == ["--prompt", "Hei. Tämän videon aiheet: Ki, SIM. Aloitetaan."])
        #expect(Array(arguments("ja", ["SIM", "Ki"]).suffix(2)) == ["--prompt", "こんにちは。この動画のテーマはSIM、Kiです。始めましょう。"])
        #expect(arguments("pt-BR").contains("pt") && arguments("zh-Hant").contains("zh"))
        #expect(arguments("zh-Hant").last != arguments("zh").last)
        // No sentence known in it: none rather than an English one, which would pull the transcript towards English.
        #expect(!arguments("sw").contains("--prompt"))
        #expect(arguments("sw", ["Ki"]).last == "Ki.")
    }

    @Test func aModelSaysWhatItCanHear() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let many = try model("ggml-large-v3-turbo.bin", words: 51866, in: dir), older = try model("ggml-medium.bin", words: 51865, in: dir)
        let english = try model("ggml-small.en.bin", words: 51864, in: dir), quantized = try model("ggml-small.en-q5_1.bin", words: 51865, in: dir)
        #expect(WhisperModel.languages(at: many)?.count == 100 && WhisperModel.languages(at: older)?.count == 99)
        #expect(WhisperModel.languages(at: english) == [.english] && WhisperModel.languages(at: quantized) == [.english])
        #expect(WhisperModel.problem(with: .english, at: english) == nil && WhisperModel.problem(with: language("fi"), at: many) == nil)
        #expect(WhisperModel.problem(with: language("fi"), at: english)?.contains("only knows English. For Finnish") == true)
        #expect(WhisperModel.problem(with: .auto, at: english)?.contains("only knows English") == true)
        #expect(WhisperModel.problem(with: language("yue"), at: older)?.contains("does not know") == true)
        // Not a model at all: whisper-cli says so better.
        let other = dir.appendingPathComponent("x.bin")
        try Data("hello world".utf8).write(to: other)
        #expect(WhisperModel.languages(at: other) == nil && WhisperModel.languages(at: dir.appendingPathComponent("none")) == nil)
    }

    /// whisper-cli stood in for by a script that keeps its arguments and answers as whisper does.
    @Test func detectingAsksFirstAndThenHearsInThatLanguage() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try model("ggml-large-v3-turbo.bin", words: 51866, in: dir)
        let tool = dir.appendingPathComponent("whisper-cli"), log = dir.appendingPathComponent("calls"), audio = dir.appendingPathComponent("a.wav")
        try Data().write(to: audio)
        try """
            #!/bin/bash
            echo "$*" >> '\(log.path)'
            while [ $# -gt 0 ]; do [ "$1" = -of ] && out=$2; [ "$1" = -dl ] && only=1; shift; done
            if [ -n "$only" ]; then echo '{"result":{"language":"fi"},"transcription":[]}' > "$out.json"; else
            echo '{"result":{"language":"fi"},"transcription":[{"tokens":[{"text":" Hyvää","offsets":{"from":0,"to":400}},{"text":" päivää","offsets":{"from":400,"to":900}},{"text":".","offsets":{"from":900,"to":950}}]}]}' > "$out.json"; fi
            """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        func calls() throws -> [String] { try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init) }

        let heard = try await WhisperCppEngine(modelPath: model, binary: tool, language: .auto).transcribe(audio: audio, hints: Vocabulary())
        #expect(heard.language == "fi" && heard.words.map(\.text) == ["Hyvää", "päivää."])
        #expect(try calls().count == 2 && calls()[0].contains("-l auto -dl") && calls()[1].contains("-l fi") && calls()[1].contains("Aloitetaan."))
        // A language that is known is not asked about.
        _ = try await WhisperCppEngine(modelPath: model, binary: tool, language: language("fi")).transcribe(audio: audio, hints: Vocabulary())
        #expect(try calls().count == 3)
        // An English-only model is never started for it.
        let english = try self.model("ggml-small.en.bin", words: 51864, in: dir)
        await #expect { _ = try await WhisperCppEngine(modelPath: english, binary: tool, language: language("fi")).transcribe(audio: audio, hints: Vocabulary()) }
            throws: { "\($0)".contains("only knows English") }
        #expect(try calls().count == 3)
    }

    @Test func aSegmentWithoutSpacesBecomesWords() {
        let tokens = [token("今日", 0, 400), token("は", 400, 600), token("飛行", 600, 1000), token("機を", 1000, 1400), token("。", 1400, 1500)]
        let words = WhisperParser.unspacedWords([tokens, [token("[_TT_1]", 0, 0), token("学校", 2000, 2400)]], timing: .tokenOffsets)
        #expect(words.map(\.text).joined() == "今日は飛行機を。学校")
        #expect(words.count >= 5 && words.last?.start == 2)
        #expect(zip(words, words.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-9 })
    }

    /// "飛" as three tokens of one byte each makes a file that is not text.
    @Test func lettersSplitOverTokensAreRead() throws {
        let bytes = Array("飛".utf8)
        var json = Data(#"{"result":{"language":"ja"},"transcription":[{"tokens":[{"text":"今日は","offsets":{"from":0,"to":600}}"#.utf8)
        for (i, byte) in bytes.enumerated() {
            json += Data(#",{"text":""#.utf8) + [byte] + Data(#"","offsets":{"from":\#(600 + i * 100),"to":\#(700 + i * 100)}}"#.utf8)
        }
        json += Data(#",{"text":"ぶ","offsets":{"from":900,"to":1100}}]}]}"#.utf8)
        #expect(String(data: json, encoding: .utf8) == nil)
        let words = try WhisperParser.words(fromJSON: json, timing: .tokenOffsets, language: language("ja"))
        #expect(words.map(\.text).joined() == "今日は飛ぶ" && words.last?.end == 1.1)
        #expect(try WhisperParser.document(json).transcription[0].tokens?.map(\.text) == ["今日は", "飛", "ぶ"])
    }

    @Test func marksStayWithTheirWord() {
        let spanish = [token(" ¿", 0, 50), token("Qué", 50, 300), token(" es", 300, 500), token("?", 500, 520), token(" «", 600, 610), token("Sí", 610, 800), token("»", 800, 820)]
        #expect(WhisperParser.mergeSegments([spanish], timing: .tokenOffsets, language: language("es")).map(\.text) == ["¿Qué", "es?", "«Sí»"])
        let french = [token(" C'", 0, 100), token("est", 100, 200), token(" quoi", 200, 500), token(" ?", 500, 520), token(" Oui", 600, 800)]
        #expect(WhisperParser.mergeSegments([french], timing: .tokenOffsets, language: language("fr")).map(\.text) == ["C'est", "quoi?", "Oui"])
    }

    @Test func anEchoIsHeardInAnyLanguage() throws {
        for code in ["fi", "ja", "zh", "ar", "de"] {
            let language = language(code), prompt = try #require(WhisperPrompt.text(for: Vocabulary(), language: language))
            let echo = TextPieces.split(prompt).map { Word(text: $0, start: 0, end: 1) }
            #expect(WhisperParser.withoutEcho(echo, of: prompt).isEmpty, "\(code)")
            #expect(!WhisperParser.withoutEcho(echo + [Word(text: "飛行機", start: 1, end: 2)], of: prompt).isEmpty)
        }
    }

    @Test func appleTextWithoutSpacesBecomesWords() {
        let runs = [AppleRun(text: "今日は", start: 0, end: 0.6, confidence: 1), AppleRun(text: "学校。", start: 0.6, end: 1.4, confidence: 1), AppleRun(text: " ", start: nil, end: nil, confidence: nil)]
        #expect(AppleWordSplitter.words(from: runs, language: language("ja")).map(\.text) == ["今日", "は", "学校。"])
        #expect(AppleWordSplitter.words(from: runs).count == 1)
    }

    /// The engine never starts a download: a language that is not on this Mac is an answer that says how to get it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EDITDAY_SLOW_TESTS"] == "1"))
    func appleSaysWhatIsMissing() async throws {
        await #expect { _ = try await AppleSpeechEngine(language: language("fi")).transcribe(audio: URL(fileURLWithPath: "/a.wav"), hints: Vocabulary()) }
            throws: { "\($0)".contains("does not know Finnish") }
        await #expect { _ = try await AppleSpeechEngine(language: .auto).transcribe(audio: URL(fileURLWithPath: "/a.wav"), hints: Vocabulary()) }
            throws: { "\($0)".contains("cannot detect") }
    }
}
