import EditDayCore
import Foundation
import Testing
@testable import EditDaySpeech

@Suite struct AppleWordSplitterTests {
    @Test func oneRunPerWordWithSpaceRuns() {
        let runs = [
            AppleRun(text: "Hello", start: 0.0, end: 0.4, confidence: 0.9),
            AppleRun(text: " ", start: nil, end: nil, confidence: nil),
            AppleRun(text: "world.", start: 0.5, end: 0.9, confidence: 0.7),
        ]
        let words = AppleWordSplitter.words(from: runs)
        #expect(words == [Word(text: "Hello", start: 0, end: 0.4, confidence: 0.9),
                          Word(text: "world.", start: 0.5, end: 0.9, confidence: 0.7)])
    }

    @Test func leadingSpaceInsideRuns() {
        let runs = [
            AppleRun(text: "I", start: 0.0, end: 0.1, confidence: nil),
            AppleRun(text: " like", start: 0.2, end: 0.5, confidence: nil),
            AppleRun(text: " Ki", start: 0.6, end: 0.9, confidence: nil),
        ]
        #expect(AppleWordSplitter.words(from: runs).map(\.text) == ["I", "like", "Ki"])
    }

    @Test func multiWordRunSharesTimeByLength() {
        let words = AppleWordSplitter.words(from: [AppleRun(text: "ab cd", start: 1.0, end: 2.0, confidence: nil)])
        #expect(words.map(\.text) == ["ab", "cd"])
        #expect(words[0].start == 1.0 && abs(words[0].end - 1.5) < 1e-9)
        #expect(abs(words[1].start - 1.5) < 1e-9 && words[1].end == 2.0)
    }

    @Test func fragmentsWithoutSpaceJoin() {
        let runs = [
            AppleRun(text: "e", start: 1.0, end: 1.1, confidence: 0.5),
            AppleRun(text: "SIM", start: 1.1, end: 1.5, confidence: 1.0),
        ]
        let words = AppleWordSplitter.words(from: runs)
        #expect(words.count == 1)
        #expect(words[0].text == "eSIM" && words[0].start == 1.0 && words[0].end == 1.5)
        #expect(words[0].confidence == 0.75)
    }

    @Test func untimedPunctuationAttachesToPreviousWord() {
        let runs = [
            AppleRun(text: "Done", start: 0, end: 0.3, confidence: nil),
            AppleRun(text: ".", start: nil, end: nil, confidence: nil),
            AppleRun(text: " Next", start: 0.5, end: 0.8, confidence: nil),
        ]
        let words = AppleWordSplitter.words(from: runs)
        #expect(words.map(\.text) == ["Done.", "Next"])
        #expect(words[0].end == 0.3)
    }

    @Test func emptyAndWhitespaceOnly() {
        #expect(AppleWordSplitter.words(from: []).isEmpty)
        #expect(AppleWordSplitter.words(from: [AppleRun(text: "  ", start: 0, end: 1, confidence: nil)]).isEmpty)
    }

    @Test func contextualStringsDeduplicated() {
        #expect(AppleSpeechEngine.contextualStrings(Vocabulary(terms: ["Ki", " Ki ", "", "SIM"])) == ["Ki", "SIM"])
    }
}
