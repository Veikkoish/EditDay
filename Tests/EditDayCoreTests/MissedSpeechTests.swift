import Foundation
import Testing
@testable import EditDayCore

@Suite struct MissedSpeechTests {
    /// "When you put it through the first" is heard once; the second take's start (4–6 s) is a gap with sound.
    static let words = say("When you put it through the first", from: 1) + say("coil, it makes a field.", from: 6.2)

    static func say(_ text: String, from start: Double) -> [Word] {
        text.split(separator: " ").enumerated().map { i, w in
            Word(text: String(w), start: start + Double(i) * 0.3, end: start + Double(i) * 0.3 + 0.25)
        }
    }

    @Test func onlyLongGapsWithSoundAreHeardAgain() throws {
        let gap = try #require(MissedSpeech.gaps(in: Self.words, silences: [0...1, 3.1...4]).first)
        #expect(abs(gap.lowerBound - 3.9) < 1e-6 && gap.upperBound == 6.2)
        #expect(MissedSpeech.gaps(in: Self.words, silences: [3.1...6.1]).isEmpty, "a silent gap is a pause")
        #expect(MissedSpeech.gaps(in: Self.words, silences: [3.1...4, 4.3...6.1]).isEmpty, "a cough")
        #expect(MissedSpeech.gaps(in: Self.say("one two three", from: 0), silences: []).isEmpty)
    }

    @Test func aRepeatIsAddedInItsPlaceAndMadeUpWordsAreNot() throws {
        let gap = 3.9...6.2
        let added = try #require(MissedSpeech.adding(Self.say("When you put it through the first", from: 4), in: gap, to: Self.words))
        #expect(added.count == Self.words.count + 7)
        #expect(zip(added, added.dropFirst()).allSatisfy { $0.start <= $1.start })
        #expect(RetakeDetector.detect(added, options: RoughcutOptions()).count == 1)
        for text in ["Thank you for watching this", "[Music]", "the first", ""] {
            #expect(MissedSpeech.adding(Self.say(text, from: 4), in: gap, to: Self.words) == nil)
        }
    }

    /// "… a human hair and it | bends.": the second look heard the start of "bends." too.
    @Test func theWordAfterTheGapIsNotAddedTwice() throws {
        let words = Self.say("The glass is thin and it", from: 0) + Self.say("bends.", from: 5)
        let heard = Self.say("The glass is thin and it", from: 3) + [Word(text: "bends.", start: 4.85, end: 4.95)]
        let added = try #require(MissedSpeech.adding(heard, in: 2...5, to: words))
        #expect(added.map(\.text).joined(separator: " ") == "The glass is thin and it The glass is thin and it bends.")
        #expect(added.last?.start == 5)
    }
}
