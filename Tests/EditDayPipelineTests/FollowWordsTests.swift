import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct FollowWordsTests {
    private func words(_ source: String, _ starts: [Double]) -> WordTranscript {
        WordTranscript(engine: "fake", source: source, words: starts.map { Word(text: "w", start: $0, end: $0 + 0.2) })
    }

    private func cue(after new: WordTranscript) -> JSONValue? {
        var p = Project.new(id: "p", title: "P")
        p.sources = [Source(id: "a", mediaId: "a", path: "a.mov", role: .talent, duration: 10), Source(id: "b", mediaId: "b", path: "b.mov", duration: 10)]
        var c = Cutaway(id: "c1", start: .word(1), end: .word(2), kind: .motion,
                        params: .object(["template": .string("counter"), "cues": .object(["years": .object(["word": .int(2)])])]))
        c.manualRange = 1...3
        p.cutaways = [c]
        Transcribe.followWords(&p, from: words("a", [0, 1, 2, 3]), to: new)
        return p.cutaways[0].params?["cues"]?["years"]
    }

    @Test func cuesFollowTheSameRecording() {
        #expect(cue(after: words("a", [0, 0.5, 1, 2.1, 3]))?["word"]?.intValue == 3)
    }

    /// Word 2 of another recording is another word: the template's own timing is better than a random moment.
    @Test func cuesOfAnotherRecordingGo() {
        #expect(cue(after: words("b", [0, 1, 2, 3])) == nil)
    }
}
