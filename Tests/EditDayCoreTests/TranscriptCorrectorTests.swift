import Foundation
import Testing
@testable import EditDayCore

func timedWords(_ text: String, step: Double = 0.3) -> [Word] {
    text.split(separator: " ").enumerated().map { i, w in
        Word(text: String(w), start: Double(i) * step, end: Double(i) * step + step * 0.8, confidence: 0.9)
    }
}

@Suite struct TranscriptCorrectorTests {
    static func simScript() throws -> ParsedScript {
        let url = TestFiles.repoRoot.appendingPathComponent("refs/sim/script.md")
        return ScriptParser.parse(try String(contentsOf: url, encoding: .utf8))
    }

    static func run(_ text: String, script: ParsedScript) -> (WordTranscript, [TranscriptCorrector.Change]) {
        let t = WordTranscript(engine: "test", words: timedWords(text))
        let vocab = VocabularyBuilder.build(script: script, projectVocab: nil, globalVocab: nil)
        let r = TranscriptCorrector.correct(t, script: script, vocabulary: vocab)
        return (r.transcript, r.changes)
    }

    @Test func kaiBecomesKiButKeyStays() throws {
        let (out, changes) = Self.run("Inside the sim is a secret key called Kai. Your carrier holds", script: try Self.simScript())
        let texts = out.words.map(\.text)
        #expect(texts == ["Inside", "the", "SIM", "is", "a", "secret", "key", "called", "Ki.", "Your", "carrier", "holds"])
        #expect(changes.contains(TranscriptCorrector.Change(index: 8, from: "Kai.", to: "Ki.")))
        #expect(changes.count == 2)
        // Timings and confidences kept.
        let original = timedWords("Inside the sim is a secret key called Kai. Your carrier holds")
        #expect(out.words.map(\.start) == original.map(\.start))
        #expect(out.words.map(\.end) == original.map(\.end))
        #expect(out.words.map(\.confidence) == original.map(\.confidence))
    }

    @Test func esimVariants() throws {
        let script = try Self.simScript()
        let (one, _) = Self.run("a separate sim card or esim chip is always needed", script: script)
        #expect(one.words[5].text == "eSIM")
        let (isim, _) = Self.run("a separate sim card or isim chip is always needed", script: script)
        #expect(isim.words[5].text == "eSIM")
        // Two-word "e sim" is not merged (word indices must stay stable).
        let (two, _) = Self.run("a separate sim card or e sim chip is always needed", script: script)
        #expect(two.words.count == 11)
        #expect(two.words.map(\.text)[5...6] == ["e", "sim"])
    }

    @Test func divergentSentenceUntouched() {
        let script = ScriptParser.parse("The network sends a random challenge to the SIM. The chip answers with a response.")
        let text = "the network sends a random challenge to the sim honestly this took me ages to get my head round the chip answers with a response"
        let (out, changes) = Self.run(text, script: script)
        #expect(changes == [TranscriptCorrector.Change(index: 8, from: "sim", to: "SIM")])
        #expect(out.words[9...19].map(\.text) == Array(text.split(separator: " ").map(String.init)[9...19]))
    }

    @Test func contextRuleFixesNearMissOnlyWithExactNeighbours() {
        let script = ScriptParser.parse("We measured the voltage across the resistor before soldering.")
        let (out, changes) = Self.run("we measured the voltages across the resistor before soldering", script: script)
        #expect(out.words[3].text == "voltage")
        #expect(changes.count == 1)
        // Off-script neighbours: no change.
        let (out2, changes2) = Self.run("we measured voltages wildly then", script: script)
        #expect(out2.words[2].text == "voltages")
        #expect(changes2.isEmpty)
    }

    @Test func retakeOnlyTermFixes() throws {
        let script = try Self.simScript()
        // The repeated phrase aligns once globally; the other copy is fitted locally (near-verbatim retake).
        let text = "your sim mixes this number with kai using a keyed your sim mixes this number with kai using a keyed one way function burned into the chip"
        let (out, changes) = Self.run(text, script: script)
        let vocab = Set(VocabularyBuilder.build(script: script, projectVocab: nil, globalVocab: nil).terms)
        for c in changes { #expect(vocab.contains(c.to), "non-term change \(c)") }
        #expect(out.words.count == 27)
        #expect(out.words.map(\.text).filter { $0 == "Ki" }.count == 2)
        #expect(out.words.map(\.text).filter { $0 == "keyed" }.count == 2)
        #expect(changes.map(\.index) == changes.map(\.index).sorted())
    }

    @Test func fullSimTake() throws {
        let script = try Self.simScript()
        let (out, changes) = Self.run(simTakeTranscript.replacingOccurrences(of: "\n", with: " "), script: script)
        let vocab = Set(VocabularyBuilder.build(script: script, projectVocab: nil, globalVocab: nil).terms)
        for c in changes { #expect(vocab.contains(TextNormalizer.trimOuterPunctuation(c.to)), "non-term change \(c)") }
        let texts = out.words.map(\.text)
        #expect(!texts.contains("kai"))
        #expect(texts.filter { $0 == "Ki" }.count == 5)
        let joined = texts.joined(separator: " ")
        for adLib in [
            "so if somebody sniffed the traffic they still could not work out the key",
            "honestly this part took me a while to wrap my head around", "follow for more",
        ] { #expect(joined.contains(adLib), "ad-lib changed: \(adLib)") }
        #expect(!texts.contains("eSIM") && !texts.contains("one-way"))  // "e sim" / "one way" stay split
        #expect(!changes.contains { $0.from == "key" })
        print("TranscriptCorrector full sim take: \(changes.count) changes: \(changes.map { "\($0.from)→\($0.to)" })")
    }

    /// Real SIM take: "keyed one way algorithm" vs script "keyed one-way function". The traceback interleaves
    /// `.onlyB(function)` between `.both(one, one-way)` and `.onlyA(way)`; "one" must not become "one-way".
    @Test func splitHyphenatedWordNotHalfReplaced() throws {
        let script = try Self.simScript()
        let text = simTakeTranscript.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "keyed one way function burned", with: "keyed one way algorithm burned")
        let (out, changes) = Self.run(text, script: script)
        let joined = out.words.map(\.text).joined(separator: " ")
        #expect(joined.contains("keyed one way algorithm burned"))
        #expect(!joined.contains("one-way"))
        #expect(!changes.contains { $0.to.contains("one-way") })
        // Short form, and "e sim" vs "eSIM".
        let (short, _) = Self.run("a keyed one way algorithm burned into the chip", script: script)
        #expect(!short.words.map(\.text).contains("one-way"))
        let (esim, _) = Self.run("but a separate sim card or e sim chip is always needed", script: script)
        #expect(esim.words.map(\.text)[5...7] == ["or", "e", "sim"])
        #expect(!esim.words.map(\.text).contains("eSIM"))
    }

    static let simWorkspace = TestFiles.repoRoot.appendingPathComponent("workspace/sim")

    /// Real openai take of the SIM video ("keyed one way algorithm"), when present locally.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: simWorkspace.appendingPathComponent("derived/words.openai.json").path)))
    func realOpenAITakeKeepsOneWaySplit() throws {
        let raw = try JSONDecoder().decode(
            WordTranscript.self, from: Data(contentsOf: Self.simWorkspace.appendingPathComponent("derived/words.openai.json")))
        let script = ScriptParser.parse(try String(contentsOf: Self.simWorkspace.appendingPathComponent("script.md"), encoding: .utf8))
        let vocab = VocabularyBuilder.build(script: script, projectVocab: nil, globalVocab: nil)
        let joined = TranscriptCorrector.correct(raw, script: script, vocabulary: vocab).transcript.words.map(\.text).joined(separator: " ")
        #expect(!joined.contains("one-way way"))
    }

    @Test func tooLongReportsSkip() {
        let script = ScriptParser.parse((0..<4100).map { "s\($0)" }.joined(separator: " "))
        let t = WordTranscript(engine: "t", words: timedWords((0..<4100).map { "w\($0)" }.joined(separator: " ")))
        let r = TranscriptCorrector.correct(t, script: script, vocabulary: Vocabulary())
        #expect(r.skippedReason == TranscriptCorrector.tooLongReason && r.changes.isEmpty && r.transcript == t)
        let ok = TranscriptCorrector.correct(WordTranscript(engine: "t", words: timedWords("hello")), script: ScriptParser.parse("Hello"), vocabulary: Vocabulary())
        #expect(ok.skippedReason == nil)
    }

    @Test func emptyInputs() {
        let script = ScriptParser.parse("Hello world")
        let empty = WordTranscript(engine: "t", words: [])
        #expect(TranscriptCorrector.correct(empty, script: script, vocabulary: Vocabulary()).changes.isEmpty)
        let t = WordTranscript(engine: "t", words: timedWords("hello"))
        #expect(TranscriptCorrector.correct(t, script: ScriptParser.parse(""), vocabulary: Vocabulary()).transcript == t)
    }
}
