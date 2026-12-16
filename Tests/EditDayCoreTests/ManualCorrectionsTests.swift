import Foundation
import Testing
@testable import EditDayCore

@Suite struct ManualCorrectionsTests {
    static func transcript(_ engine: String, _ words: [(String, Double)]) -> WordTranscript {
        WordTranscript(engine: engine, words: words.map { Word(text: $0.0, start: $0.1, end: $0.1 + 0.2) })
    }

    // apple: "inside the sim is a key called kai" ; whisper splits differently, so indices shift by one.
    static let apple = transcript("apple", [("inside", 0), ("the", 0.3), ("sim", 0.6), ("is", 0.9), ("called", 1.2), ("kai", 1.5)])
    static let whisper = transcript(
        "whisper", [("in", 0), ("side", 0.15), ("the", 0.3), ("sim", 0.62), ("is", 0.9), ("called", 1.2), ("Kye.", 1.55)])

    @Test func engineSwitchReanchorsByTime() {
        let c = Transcript.Correction(word: 5, text: "Ki", original: "kai", start: 1.5)
        let a = ManualCorrections.apply([c], to: Self.apple, previousEngine: "apple")
        #expect(a.transcript.words[5].text == "Ki" && a.applied == 1 && a.orphaned == 0)
        let w = ManualCorrections.apply([c], to: Self.whisper, previousEngine: "apple")
        #expect(w.applied == 1 && w.orphaned == 0)
        #expect(w.transcript.words[6].text == "Ki")
        #expect(w.transcript.words[5].text == "called")
        #expect(w.corrections[0].word == 6 && w.corrections[0].start == 1.5)
    }

    @Test func prefersTextMatchWithinWindow() {
        let t = Self.transcript("x", [("a", 1.0), ("sim", 1.2), ("b", 1.25)])
        let c = Transcript.Correction(word: 0, text: "SIM", original: "sim", start: 1.25)
        let r = ManualCorrections.apply([c], to: t, previousEngine: "x")
        #expect(r.corrections[0].word == 1 && r.transcript.words[1].text == "SIM")
    }

    @Test func unmatchedIsOrphanedAndKept() {
        let far = Transcript.Correction(word: 2, text: "SIM", original: "sim", start: 9.0)
        let r = ManualCorrections.apply([far], to: Self.whisper, previousEngine: "apple")
        #expect(r.applied == 0 && r.orphaned == 1)
        #expect(r.corrections == [far])
        #expect(r.transcript == Self.whisper)
    }

    @Test func legacyAppliesOnlyOnSameEngineAndIsUpgraded() {
        let legacy = Transcript.Correction(word: 5, text: "Ki")
        let same = ManualCorrections.apply([legacy], to: Self.apple, previousEngine: "apple")
        #expect(same.applied == 1 && same.transcript.words[5].text == "Ki")
        #expect(same.corrections[0].original == "kai" && same.corrections[0].start == 1.5)

        // Engine switch: orphaned, pinned to its engine, and stays orphaned on the next run of the new engine.
        let switched = ManualCorrections.apply([legacy], to: Self.whisper, previousEngine: "apple")
        #expect(switched.applied == 0 && switched.orphaned == 1)
        #expect(switched.transcript == Self.whisper)
        let pinned = switched.corrections[0]
        #expect(pinned.extras[ManualCorrections.engineKey] == .string("apple") && pinned.word == 5)
        let again = ManualCorrections.apply([pinned], to: Self.whisper, previousEngine: "whisper")
        #expect(again.orphaned == 1 && again.transcript == Self.whisper)
        // Back on its own engine it applies again.
        let back = ManualCorrections.apply([pinned], to: Self.apple, previousEngine: "whisper")
        #expect(back.applied == 1 && back.corrections[0].extras[ManualCorrections.engineKey] == nil)

        // Out of range: kept, not applied.
        let out = ManualCorrections.apply([.init(word: 99, text: "x")], to: Self.apple, previousEngine: "apple")
        #expect(out.orphaned == 1 && out.corrections.count == 1)
    }
}
