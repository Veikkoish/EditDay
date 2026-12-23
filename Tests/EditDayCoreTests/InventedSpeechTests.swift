import Testing
@testable import EditDayCore

struct InventedSpeechTests {
    private func words(_ text: String, at start: Double) -> [Word] {
        text.split(separator: " ").enumerated().map { Word(text: String($1), start: start + Double($0) * 0.4, end: start + Double($0) * 0.4 + 0.3) }
    }
    private func kept(_ words: [Word], _ silences: [ClosedRange<Double>], duration: Double = 100) -> String {
        InventedSpeech.removing(from: words, silences: silences, duration: duration).map(\.text).joined(separator: " ")
    }

    @Test func sentencesInSilenceAreDropped() {
        let all = words("It gets hot.", at: 0) + words("Thank you. Thank you.", at: 20) + words("So here it is.", at: 40)
        #expect(kept(all, [1.2...39.8]) == "It gets hot. So here it is.")
        // Right up against the next real sentence.
        #expect(kept(words("I'm going to go. So here it is.", at: 38.0), [1.2...39.9]) == "So here it is.")
        // Whisper times can run past the end of the file.
        #expect(kept(words("Thank you.", at: 29.6), [20...30], duration: 30) == "")
        #expect(kept(words("Let's start.", at: 3), [0...30], duration: 30) == "")
    }

    @Test func speechThatOnlyTouchesSilenceStays() {
        let line = words("It gets hot.", at: 10)
        #expect(kept(line, []) == "It gets hot.")
        #expect(kept(line, [5...10.6, 10.9...20]) == "It gets hot.", "a sound in the middle")
        #expect(kept(line, [5...11.2]) == "It gets hot.", "sound right after it: timed a little early")
        #expect(kept(words("So", at: 10), [5...11]) == "So", "single words are easily timed wrong")
        #expect(kept(words("So", at: 10), [5...20]) == "")
    }
}
