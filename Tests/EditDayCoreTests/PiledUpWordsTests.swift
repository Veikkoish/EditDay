import Testing
@testable import EditDayCore

struct PiledUpWordsTests {
    /// Whisper put 79 words of a ten-minute recording on one instant and then wrote them again with proper times.
    @Test func wordsPiledOnOneInstantAndHeardAgainAreRemoved() {
        func words(_ text: String, at start: Double, step: Double) -> [Word] {
            text.split(separator: " ").enumerated().map { Word(text: String($1), start: start + Double($0) * step, end: start + Double($0) * step + 0.1) }
        }
        let before = words("Every asset has a note.", at: 0, step: 0.3)
        let pile = words("projects get no extra tracks or fields a mismatched mat is refused with a note", at: 5, step: 0)
        let again = words("Projects get no extra tracks or fields. A mismatched matte is refused with a note.", at: 5.3, step: 0.3)
        #expect(PiledUpWords.removing(from: before + pile + again) == before + again)
        let spread = words("Motion takes the video cutaway", at: 5, step: 0.03), after = words("This takes the video cutaway path.", at: 5.3, step: 0.3)
        #expect(PiledUpWords.removing(from: before + spread + after) == before + after)
        // Not said again: the words are all there is.
        let other = words("Now something else entirely is said here, about batteries.", at: 5.3, step: 0.3)
        #expect(PiledUpWords.removing(from: before + pile + other) == before + pile + other)
        #expect(PiledUpWords.removing(from: again) == again)
    }

    /// The good copy can begin on the very instant of the pile.
    @Test func theFirstWordOfTheGoodCopyStays() {
        let pile = "projects get no extra tracks or fields".split(separator: " ").map { Word(text: String($0), start: 5, end: 5.1) }
        let again = "Projects get no extra tracks or fields.".split(separator: " ").enumerated().map {
            Word(text: String($1), start: 5 + Double($0) * 0.3, end: 5.2 + Double($0) * 0.3)
        }
        #expect(PiledUpWords.removing(from: pile + again) == again)
    }
}
