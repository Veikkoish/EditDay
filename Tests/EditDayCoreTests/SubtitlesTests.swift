import Foundation
import Testing
@testable import EditDayCore

@Suite struct SubtitlesTests {
    func cards(_ items: [(String, Double, Double)]) -> [RenderTimeline.Caption] { items.map { .init(text: $0.0, start: $0.1, end: $0.2) } }

    @Test func cardsJoinIntoSentencesAndPausesSplitThem() throws {
        let text = try #require(Subtitles.srt(cards([
            ("This is", 0.5, 0.9), ("a phone.", 0.9, 1.4), ("It charges", 1.4, 2), ("without a cable", 2, 2.8), ("and", 4, 4.2), ("then stops", 4.2, 3723.0045)])))
        #expect(text == """
        1
        00:00:00,500 --> 00:00:01,400
        This is a phone.

        2
        00:00:01,400 --> 00:00:02,800
        It charges without a cable

        3
        00:00:04,000 --> 00:00:04,200
        and

        4
        00:00:04,200 --> 01:02:03,005
        then stops

        """)
        #expect(Subtitles.srt([]) == nil)
        #expect(Subtitles.srt(cards([(" \n ", 0, 1)])) == nil)
    }

    /// Entries never overlap, never have a blank line inside, stay readable, and no word is lost.
    @Test func linesStayReadable() {
        var state: UInt64 = 7
        func next(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(n)) }
        for _ in 0..<300 {
            var at = 0.0
            let items = (0..<40).map { i -> RenderTimeline.Caption in
                let start = max(0, at + Double(next(12) - 2) / 10), end = start + Double(1 + next(12)) / 10
                at = end
                return .init(text: (0...next(3)).map { _ in String(repeating: "ab", count: 1 + next(5)) }.joined(separator: next(9) == 0 ? "\n\n" : " ") + (next(6) == 0 ? "." : ""),
                             start: start, end: end)
            }
            let lines = Subtitles.lines(items)
            #expect(zip(lines, lines.dropFirst()).allSatisfy { $0.end <= $1.start + 0.0011 && $0.end > $0.start })
            #expect(lines.allSatisfy { $0.end - $0.start <= Subtitles.longest + 0.001 && Subtitles.wrapped($0.text).split(separator: "\n").count <= 2 })
            #expect(lines.allSatisfy { Subtitles.wrapped($0.text).split(separator: "\n").allSatisfy { $0.count <= Subtitles.lineLength } })
            let sorted = items.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            #expect(lines.flatMap { $0.text.split(separator: " ") } == sorted.flatMap { $0.text.split(whereSeparator: \.isWhitespace) })
        }
    }
}

@Suite struct WebVTTTests {
    @Test func itSaysItsLanguage() throws {
        let captions = [RenderTimeline.Caption(text: "Hyvää & <päivää>", start: 0.5, end: 2)]
        #expect(Subtitles.vtt(captions, language: SpeechLanguage(stored: "fi"))
            == "WEBVTT\nKind: captions\nLanguage: fi\n\n00:00:00.500 --> 00:00:02.000\nHyvää &amp; &lt;päivää&gt;\n")
        #expect(Subtitles.vtt([], language: .english) == nil)
    }
}
