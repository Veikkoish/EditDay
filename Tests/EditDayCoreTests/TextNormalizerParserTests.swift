import Foundation
import Testing
@testable import EditDayCore

@Suite struct TextNormalizerTests {
    @Test func normalizesWords() {
        #expect(TextNormalizer.normalize("Hello,") == "hello")
        #expect(TextNormalizer.normalize("It’s") == "it's")
        #expect(TextNormalizer.normalize("one-way") == "one-way")
        #expect(TextNormalizer.normalize("\"Ki\"") == "ki")
        #expect(TextNormalizer.normalize("2¹²⁸") == "2^128")
        #expect(TextNormalizer.normalize("3.4") == "3.4")
        #expect(TextNormalizer.normalize("—") == "")
        #expect(TextNormalizer.normalize("eSIM.") == "esim")
    }

    @Test func tokenizesText() {
        #expect(TextNormalizer.tokens("key… without it — it's never sent") == ["key", "without", "it", "it's", "never", "sent"])
        #expect(TextNormalizer.tokens("Ki is 128 bits so there are 2¹²⁸ keys.") == ["ki", "is", "128", "bits", "so", "there", "are", "2^128", "keys"])
        #expect(TextNormalizer.tokens("a 'quoted' word - here") == ["a", "quoted", "word", "here"])
        #expect(TextNormalizer.tokens("") == [])
    }

    @Test func surfaceKeepsCase() {
        let t = TextNormalizer.surfaceTokens("called Ki. SIM card")
        #expect(t.map(\.surface) == ["called", "Ki", "SIM", "card"])
        #expect(t.map(\.norm) == ["called", "ki", "sim", "card"])
    }
}

@Suite struct ScriptParserTests {
    static let sample = """
        # My Title

        **Format:** talking head
        **Runtime:** ~60s

        Hello there, this is the API demo. [broll: screen recording]
        We use iPhone and Node.js and the Ki value.

        [broll: chip close-up]
        Second paragraph with C3PO.

        In the comments:
        Not spoken at all, LineShine.
        """

    @Test func parsesStructure() {
        let s = ScriptParser.parse(Self.sample)
        #expect(s.title == "My Title")
        #expect(s.paragraphs.count == 2)
        #expect(s.paragraphs[0] == "Hello there, this is the API demo. We use iPhone and Node.js and the Ki value.")
        #expect(s.paragraphs[1] == "Second paragraph with C3PO.")
        #expect(s.brollMarkers == [BrollMarker(text: "screen recording", paragraphIndex: 0), BrollMarker(text: "chip close-up", paragraphIndex: 1)])
        #expect(!s.spokenText.contains("LineShine"))
        #expect(!s.spokenText.contains("Format"))
        #expect(s.terms == ["API", "iPhone", "Node.js", "Ki", "C3PO"])
    }

    /// "The" as a term put a capital in the middle of every sentence, and "NOT" in every "not".
    @Test func ordinaryWordsAreNotTerms() {
        let script = """
            They said "It never works." The coil gets hot (really hot!) And that is NOT the plan, and it does not help.
            I asked Will about the SIMs, the IT team and the US price.
            """
        #expect(ScriptParser.parse(script).terms == ["Will", "SIMs", "US"])
    }

    @Test func simScriptTerms() throws {
        let url = TestFiles.repoRoot.appendingPathComponent("refs/sim/script.md")
        let s = ScriptParser.parse(try String(contentsOf: url, encoding: .utf8))
        #expect(s.title == "How SIM cards prove you hold a key without revealing it")
        for term in ["Ki", "SIM", "eSIM", "one-way"] { #expect(s.terms.contains(term), "missing \(term)") }
        for absent in ["I've", "I'll", "LineShine", "Shenzhen", "Here's", "Your"] {
            #expect(!s.terms.contains(absent), "unexpected \(absent)")
        }
        #expect(!s.spokenText.contains("quintillion"))
        #expect(s.spokenText.hasPrefix("How would you prove"))
        #expect(s.spokenText.hasSuffix("The secret never moves."))
    }

    @Test func vocabularyMergesAndDedupes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vocab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = dir.appendingPathComponent("p.txt"), global = dir.appendingPathComponent("g.txt")
        try "# project\nki\nLoRa\n\n".write(to: project, atomically: true, encoding: .utf8)
        try "lora\nKiCad\n".write(to: global, atomically: true, encoding: .utf8)
        let script = ParsedScript(spokenText: "", paragraphs: [], terms: ["Ki", "SIM"])
        let v = VocabularyBuilder.build(script: script, projectVocab: project, globalVocab: global)
        #expect(v.terms == ["Ki", "SIM", "LoRa", "KiCad"])
        let missing = VocabularyBuilder.build(script: nil, projectVocab: dir.appendingPathComponent("none"), globalVocab: nil)
        #expect(missing.terms.isEmpty)
    }
}
