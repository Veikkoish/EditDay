import Foundation
import Testing
@testable import EditDayCore

/// A transcript-like take of refs/sim/script.md: most sentences verbatim, flubs, a retake,
/// recognizer errors ("kai"), skipped sentences and a few off-script sentences.
let simTakeTranscript = """
    how would you prove you hold a key without revealing it
    i've been working with cellular tech recently and ran into the problem of why the network credentials \
    can't just be stored with your data but a separate sim card or e sim chip is always needed
    here's why inside the sim is a secret key called kai your carrier holds the only other copy
    the chip is built so kai can never leave it it's never sent over the air and even your phone's own \
    processor can't read it
    so how does the network know it's really you it sends a challenge in the form of a uh random number
    your sim mixes this number with kai using a keyed one way function burned into the chip and produces a response
    your sim mixes this number with kai using a keyed one way function and produces a response
    honestly this part took me a while to wrap my head around
    meanwhile the network does the exact same math with its copy of kai if the answers match you get connected
    pretty cool but the wild thing is that it was designed back in the eighties
    the forward step is cheap on purpose but going backwards is basically impossible
    so if somebody sniffed the traffic they still could not work out the key
    they'd have to guess again and again until something matches and that would take trillions of years
    anyway that's the trick proving you know a secret without saying it
    a leaked secret is a disaster but a leaked answer is worthless every response works exactly once
    follow for more
    """

@Suite struct ScriptMatcherTests {
    static let inlineA = ScriptParser.parse("""
        # Coffee
        Today I want to talk about why espresso tastes bitter when the grind is too fine.
        The water spends too long in the puck and pulls out harsh compounds.
        """)
    static let inlineB = ScriptParser.parse("""
        # Bikes
        Every bike needs its chain cleaned more often than you think.
        A dirty chain wears out the cassette and the chainrings much faster.
        """)

    @Test func inlineScriptsScoreAndRank() {
        let take = TextNormalizer.tokens(
            "so today i want to talk about why espresso tastes uh bitter when the grind is too fine "
                + "the water spends too long in the puck and yeah")
        let a = ScriptMatcher.score(transcript: take, script: Self.inlineA)
        let b = ScriptMatcher.score(transcript: take, script: Self.inlineB)
        #expect(a >= 0.5)
        #expect(b < 0.1)
        let urlA = URL(fileURLWithPath: "/s/a.md"), urlB = URL(fileURLWithPath: "/s/b.md")
        let best = ScriptMatcher.bestMatch(transcript: take, candidates: [(urlB, Self.inlineB), (urlA, Self.inlineA)])
        #expect(best?.url == urlA)
        #expect(ScriptMatcher.bestMatch(transcript: take, candidates: [(urlB, Self.inlineB)]) == nil)
    }

    @Test func edgeCases() {
        let empty = ScriptParser.parse("")
        #expect(ScriptMatcher.score(transcript: ["a", "b", "c"], script: empty) == 0)
        #expect(ScriptMatcher.score(transcript: [], script: Self.inlineA) == 0)
        // Fewer than 10 shingles on either side: 0, even for an exact quote.
        #expect(ScriptMatcher.score(transcript: ["espresso"], script: Self.inlineA) == 0)
        let tiny = ScriptParser.parse("Today I want to talk about espresso.")
        #expect(ScriptMatcher.score(transcript: TextNormalizer.tokens("today i want to talk about espresso"), script: tiny) == 0)
    }

    /// A one-line note quoting a SIM sentence verbatim must not beat the full SIM script.
    @Test func shortNoteDoesNotBeatFullScript() throws {
        let url = TestFiles.repoRoot.appendingPathComponent("refs/sim/script.md")
        let sim = ScriptParser.parse(try String(contentsOf: url, encoding: .utf8))
        let note = ScriptParser.parse(
            "Idea: your sim mixes this number with kai using a keyed one way function and produces a response")
        let take = TextNormalizer.tokens(simTakeTranscript)
        let noteScore = ScriptMatcher.score(transcript: take, script: note)
        let simScore = ScriptMatcher.score(transcript: take, script: sim)
        print("ScriptMatcher sim take: note \(noteScore), sim \(simScore)")
        #expect(noteScore > 0 && noteScore < 0.2)
        #expect(simScore > noteScore)
        let a = URL(fileURLWithPath: "/s/a-note.md"), b = URL(fileURLWithPath: "/s/sim.md")
        #expect(ScriptMatcher.bestMatch(transcript: take, candidates: [(a, note), (b, sim)])?.url == b)
    }

    @Test func simTakeAgainstSimScript() throws {
        let url = TestFiles.repoRoot.appendingPathComponent("refs/sim/script.md")
        let script = ScriptParser.parse(try String(contentsOf: url, encoding: .utf8))
        let score = ScriptMatcher.score(transcript: TextNormalizer.tokens(simTakeTranscript), script: script)
        print("ScriptMatcher sim take vs refs/sim/script.md: \(score)")
        #expect(score >= 0.5)
    }

    static let scriptsFolder = URL(fileURLWithPath: NSString(string: "~/Documents/EditDay/Scripts").expandingTildeInPath)

    @Test(.enabled(if: FileManager.default.fileExists(atPath: scriptsFolder.path)))
    func simTakeAgainstYapsFolder() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.scriptsFolder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let candidates = try files.map { ($0, ScriptParser.parse(try String(contentsOf: $0, encoding: .utf8))) }
        let take = TextNormalizer.tokens(simTakeTranscript)
        for (url, script) in candidates {
            let s = ScriptMatcher.score(transcript: take, script: script)
            print("ScriptMatcher sim take vs \(url.lastPathComponent): \(s)")
            if url.lastPathComponent == "sim.md" { #expect(s >= 0.5) } else { #expect(s < 0.2, "\(url.lastPathComponent)") }
        }
        #expect(ScriptMatcher.bestMatch(transcript: take, candidates: candidates)?.url.lastPathComponent == "sim.md")
    }
}
