import EditDayCore
import Foundation
import Testing
@testable import EditDaySpeech

/// Trimmed whisper-cli `-ojf` output (shape as produced by whisper.cpp 1.7/1.8).
private let fixtureJSON = """
{
  "systeminfo": "test",
  "model": {"type": "large"},
  "params": {"model": "m.bin", "language": "en", "translate": false},
  "result": {"language": "en"},
  "transcription": [
    {
      "timestamps": {"from": "00:00:00,000", "to": "00:00:02,000"},
      "offsets": {"from": 0, "to": 2000},
      "text": " Hi, I'm Ki.",
      "tokens": [
        {"text": "[_BEG_]", "timestamps": {"from": "00:00:00,000", "to": "00:00:00,000"},
         "offsets": {"from": 0, "to": 0}, "id": 50365, "p": 0.98, "t_dtw": -1},
        {"text": " Hi", "offsets": {"from": 100, "to": 400}, "id": 2421, "p": 0.9, "t_dtw": 38},
        {"text": ",", "offsets": {"from": 400, "to": 420}, "id": 11, "p": 0.8, "t_dtw": 41},
        {"text": " I", "offsets": {"from": 500, "to": 600}, "id": 286, "p": 0.95, "t_dtw": 58},
        {"text": "'m", "offsets": {"from": 600, "to": 800}, "id": 478, "p": 0.85, "t_dtw": 78},
        {"text": " K", "offsets": {"from": 900, "to": 1000}, "id": 591, "p": 0.6, "t_dtw": 99},
        {"text": "i", "offsets": {"from": 1000, "to": 1300}, "id": 72, "p": 0.4, "t_dtw": 128},
        {"text": ".", "offsets": {"from": 1300, "to": 1310}, "id": 13, "p": 0.99, "t_dtw": 130},
        {"text": "[_TT_100]", "offsets": {"from": 2000, "to": 2000}, "id": 50465, "p": 0.5, "t_dtw": -1}
      ]
    },
    {
      "offsets": {"from": 2000, "to": 3000},
      "text": " SIM card",
      "tokens": [
        {"text": " SIM", "offsets": {"from": 2100, "to": 2500}, "p": 0.7},
        {"text": " card", "offsets": {"from": 2500, "to": 2900}, "p": 0.9}
      ]
    }
  ]
}
"""

private func token(_ text: String, _ from: Int, _ to: Int, p: Double? = 1, dtw: Int? = nil) -> WhisperOutput.Token {
    WhisperOutput.Token(text: text, offsets: .init(from: from, to: to), p: p, t_dtw: dtw)
}

@Suite struct WhisperParserTests {
    @Test func parsesFixtureWithTokenOffsets() throws {
        let words = try WhisperParser.words(fromJSON: Data(fixtureJSON.utf8), timing: .tokenOffsets)
        #expect(words.map(\.text) == ["Hi,", "I'm", "Ki.", "SIM", "card"])
        #expect(words[0].start == 0.1 && words[0].end == 0.4)  // comma does not extend timing
        #expect(words[1].start == 0.5 && words[1].end == 0.8)
        #expect(words[2].start == 0.9 && words[2].end == 1.3)
        #expect(abs((words[2].confidence ?? 0) - 0.5) < 1e-9)  // mean of 0.6 and 0.4
        #expect(words[3].start == 2.1 && words[4].end == 2.9)
    }

    @Test func parsesFixtureWithDTW() throws {
        let words = try WhisperParser.words(fromJSON: Data(fixtureJSON.utf8), timing: .dtw)
        #expect(words.map(\.text) == ["Hi,", "I'm", "Ki.", "SIM", "card"])
        for w in words { #expect(w.end >= w.start) }
        // Segments without t_dtw fall back to offsets.
        #expect(words[3].start == 2.1)
    }

    @Test func malformedJSONThrows() {
        #expect(throws: (any Error).self) {
            try WhisperParser.words(fromJSON: Data("{\"nope\": 1}".utf8), timing: .tokenOffsets)
        }
    }

    @Test func skipsSpecialTokens() {
        #expect(WhisperParser.isSpecial("[_BEG_]"))
        #expect(WhisperParser.isSpecial("[_TT_1500]"))
        #expect(WhisperParser.isSpecial("<|endoftext|>"))
        #expect(!WhisperParser.isSpecial(" [music]"))
        let words = WhisperParser.mergeTokens([token("[_BEG_]", 0, 0), token("[_TT_50]", 0, 0)], timing: .tokenOffsets)
        #expect(words.isEmpty)
    }

    @Test func firstTokenWithoutSpaceStartsWord() {
        let words = WhisperParser.mergeTokens([token("Hello", 0, 300), token(" there", 300, 600)], timing: .tokenOffsets)
        #expect(words.map(\.text) == ["Hello", "there"])
    }

    @Test func leadingPunctuationTokenStartsNothing() {
        // A segment that begins with punctuation attaches it to nothing (dropped), then words follow.
        let words = WhisperParser.mergeTokens([token(" -", 0, 100), token(" Yes", 100, 400)], timing: .tokenOffsets)
        #expect(words.map(\.text) == ["Yes"])
    }

    @Test func multiTokenWordSpansTokens() {
        let words = WhisperParser.mergeTokens(
            [token(" e", 1000, 1100, p: 0.5), token("SIM", 1100, 1500, p: 1.0), token("s", 1500, 1600, p: 0.9)],
            timing: .tokenOffsets)
        #expect(words.count == 1)
        #expect(words[0].text == "eSIMs")
        #expect(words[0].start == 1.0 && words[0].end == 1.6)
        #expect(abs((words[0].confidence ?? 0) - 0.8) < 1e-9)
    }

    @Test func punctuationAcrossSegmentsAttachesToLastWord() {
        let words = WhisperParser.mergeTokens([token(" done", 0, 500), token("...", 500, 600)], timing: .tokenOffsets)
        #expect(words.map(\.text) == ["done..."])
        #expect(words[0].end == 0.5)
    }

    @Test func missingProbabilityGivesNilConfidence() {
        let words = WhisperParser.mergeTokens([token(" a", 0, 100, p: nil)], timing: .tokenOffsets)
        #expect(words[0].confidence == nil)
    }

    @Test func dtwTimesShiftOnsetAndCapEnd() {
        let tokens = [token(" one", 0, 500, dtw: 40), token(" two", 500, 900, dtw: 85)]
        let words = WhisperParser.mergeTokens(tokens, timing: .dtw)
        let lead = WhisperParser.dtwLead
        #expect(abs(words[0].start - (0.40 - lead)) < 1e-9)
        #expect(abs(words[0].end - (0.85 - lead)) < 1e-9)  // next token's start (< start + 0.5)
        #expect(abs(words[1].start - (0.85 - lead)) < 1e-9)
        #expect(abs(words[1].end - (0.85 - lead + 0.4)) < 1e-9)  // last token: start + offsets duration
    }

    @Test func dtwEndCappedBeforePause() {
        // "it" then a 2 s pause: end must not stretch to the next word's onset.
        let tokens = [token(" it", 1000, 1200, dtw: 100), token(" Then", 1200, 3500, dtw: 330)]
        let words = WhisperParser.mergeTokens(tokens, timing: .dtw)
        #expect(abs(words[0].end - (1.0 - WhisperParser.dtwLead + 0.2)) < 1e-9)
    }

    @Test func dtwOnsetClampedAtZero() {
        let words = WhisperParser.mergeTokens([token(" a", 0, 100, dtw: 5)], timing: .dtw)
        #expect(words[0].start == 0)
    }

    @Test func segmentsBreakWordsAndCarryPunctuation() {
        let words = WhisperParser.mergeSegments(
            [[token(" end", 0, 400)], [token(".", 400, 450), token("Next", 500, 800)]], timing: .tokenOffsets)
        #expect(words.map(\.text) == ["end.", "Next"])
    }

    @Test func promptBuilding() {
        // Full sentences: Whisper copies the style of its prompt, and a bare list lost nearly every full stop.
        #expect(WhisperPrompt.text(for: Vocabulary(), language: .english) == "Hello. This is my new video. Let's start.")
        #expect(WhisperPrompt.text(for: Vocabulary(terms: ["  ", ""]), language: .english) == WhisperPrompt.text(for: Vocabulary(), language: .english))
        #expect(WhisperPrompt.text(for: Vocabulary(terms: ["Ki", " SIM ", "eSIM", "Ki"]), language: .english)
            == "Hello. This video is about Ki, SIM, eSIM. Let's start.")
    }

    @Test func aTranscriptThatOnlyRepeatsThePromptIsEmpty() throws {
        func words(_ text: String) -> [Word] { text.split(separator: " ").map { Word(text: String($0), start: 0, end: 1) } }
        let prompt = try #require(WhisperPrompt.text(for: Vocabulary(), language: .english))
        for echo in ["This is my new video.", "Let's start. Let's start.", "."] {
            #expect(WhisperParser.withoutEcho(words(echo), of: prompt).isEmpty)
        }
        let real = words("Let's start. This is a battery.")
        #expect(WhisperParser.withoutEcho(real, of: prompt) == real)
    }

    @Test func argumentsIncludePromptAndDTW() {
        let args = WhisperCppEngine.arguments(
            model: URL(fileURLWithPath: "/m/ggml-large-v3-turbo.bin"), audio: URL(fileURLWithPath: "/a.wav"),
            outBase: URL(fileURLWithPath: "/t/out"), hints: Vocabulary(terms: ["Ki", "SIM"]), timing: .dtw,
            modelName: "ggml-large-v3-turbo")
        #expect(args.starts(with: ["-m", "/m/ggml-large-v3-turbo.bin", "-l", "en", "-f", "/a.wav", "-ojf",
                                   "-of", "/t/out", "-np"]))
        #expect(args.contains("-nfa") && args.contains("-dtw") && args.contains("large.v3.turbo"))
        #expect(Array(args.suffix(2)) == ["--prompt", "Hello. This video is about Ki, SIM. Let's start."])
        let plain = WhisperCppEngine.arguments(
            model: URL(fileURLWithPath: "/m/x.bin"), audio: URL(fileURLWithPath: "/a.wav"),
            outBase: URL(fileURLWithPath: "/t/out"), hints: Vocabulary(), timing: .dtw, modelName: "x")
        #expect(!plain.contains("-dtw") && plain.contains("--prompt"))
    }

    @Test func dtwPresetNames() {
        #expect(WhisperCppEngine.dtwPreset(forModelName: "ggml-large-v3-turbo") == "large.v3.turbo")
        #expect(WhisperCppEngine.dtwPreset(forModelName: "ggml-base.en") == "base.en")
        #expect(WhisperCppEngine.dtwPreset(forModelName: "ggml-large-v3-turbo-q5_0") == nil)
    }

    @Test func missingBinaryAndModelErrors() async {
        let noBinary = WhisperCppEngine(modelPath: URL(fileURLWithPath: "/nope.bin"),
                                        binary: URL(fileURLWithPath: "/nonexistent/whisper-cli"))
        await #expect(throws: SpeechError.engineUnavailable(
            engine: "whisper", reason: "whisper-cli not found (brew install whisper-cpp)")) {
            _ = try await noBinary.transcribe(audio: URL(fileURLWithPath: "/a.wav"), hints: Vocabulary())
        }
        let noModel = WhisperCppEngine(modelPath: URL(fileURLWithPath: "/nonexistent/m.bin"),
                                       binary: URL(fileURLWithPath: "/bin/echo"))
        await #expect(throws: SpeechError.modelMissing(engine: "whisper", path: "/nonexistent/m.bin")) {
            _ = try await noModel.transcribe(audio: URL(fileURLWithPath: "/a.wav"), hints: Vocabulary())
        }
    }
}

@Test func readsWhisperProgress() {
    #expect(WhisperCppEngine.progress(in: "whisper_print_progress_callback: progress =  45%\nwhisper_print_progress_callback: progress =  90%\n") == 0.9)
    #expect(WhisperCppEngine.progress(in: "loading model") == nil)
}
