import Foundation
import Testing
@testable import EditDayCore

@Suite struct SubtitleParserTests {
    private func parse(_ text: String) throws -> SubtitleParser.Parsed { try SubtitleParser.parse(Data(text.utf8)) }
    private func cue(_ start: Double, _ end: Double, _ text: String) -> SubtitleParser.Cue { .init(start: start, end: end, text: text) }

    @Test(arguments: [
        "1\n00:00:01,000 --> 00:00:02,500\nHello there\n",
        "\u{FEFF}1\r\n00:00:01,000 --> 00:00:02,500\r\nHello there\r\n",
        "00:00:01.000 --> 00:00:02.500\rHello there",
        "7\n0:00:01,0 --> 0:00:02,50 X1:1 Y1:2\nHello\nthere\n",
        "WEBVTT\nKind: captions\nLanguage: en\n\nSTYLE\n::cue { color: red }\n\nNOTE\n00:00 is not a time here\n\nintro\n00:01.000 --> 00:02.500 line:90%\n<v Anna><i>Hello</i> there\n",
        "1\n00:00:01,000 --> 00:00:02,500\n{\\an8}<font color=\"#fff\">Hello <00:00:01.500>there</font>\n",
    ])
    func forms(_ text: String) throws {
        #expect(try parse(text).cues == [cue(1, 2.5, "Hello there")])
    }

    @Test func encodings() throws {
        let text = "1\r\n00:00:01,000 --> 00:00:02,000\r\nPäivää “näin”\r\n"
        let expected = [cue(1, 2, "Päivää “näin”")]
        for encoding in [String.Encoding.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian, .windowsCP1252] {
            #expect(try SubtitleParser.parse(#require(text.data(using: encoding))).cues == expected)
        }
        let latin = try #require("00:01,000 --> 00:02,000\nÄ".data(using: .isoLatin1))
        #expect(try SubtitleParser.parse(latin).cues == [cue(1, 2, "Ä")])
    }

    @Test func untidyCuesAreOrderedAndCounted() throws {
        let parsed = try parse("""
        00:00:05,000 --> 00:00:06,000
        third

        00:00:01,000 --> 00:00:03,000
        first
        2
        00:00:02,000 --> 00:00:04,000
        second

        00:00:02,000 --> 00:00:02,500
        also

        00:00:07,000 --> 00:00:07,000
        nothing

        00:00:08,000 --> 00:00:09,000
        <i></i>

        a lost line
        """)
        #expect(parsed.cues == [cue(1, 2, "first"), cue(2, 4, "second also"), cue(5, 6, "third")])
        let counts: [Int] = [parsed.empty, parsed.zeroLength, parsed.joined, parsed.trimmed, parsed.stray]
        #expect(counts == Array(repeating: 1, count: 5))
    }

    @Test func refusals() {
        func failure(_ data: Data) -> SubtitleParser.Failure? {
            do throws(SubtitleParser.Failure) { _ = try SubtitleParser.parse(data); return nil } catch { return error }
        }
        #expect(failure(Data("just text".utf8)) == .noCues)
        #expect(failure(Data()) == .noCues)
        #expect(failure(Data("1\n00:00:01,000 --> soon\nHi".utf8)) == .badTime(line: 2))
        #expect(failure(Data("00:00:99,000 --> 00:01:00,000\nHi".utf8)) == .badTime(line: 1))
        #expect(failure(Data(repeating: 65, count: SubtitleParser.maxBytes + 1)) == .tooLarge)
        #expect(failure(Data([0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0, 0, 0, 0])) != nil)
        #expect(failure(Data("00:01.000 --> 00:02.000\n\(String(repeating: "a", count: 2000))".utf8)) == .tooMuchText(line: 1))
    }

    @Test func cutToTheVideo() {
        let fit = SubtitleImport.fit([cue(0, 1, "a"), cue(1, 5, "b"), cue(6, 7, "c")], duration: 3)
        #expect(fit == .init(cues: [cue(0, 1, "a"), cue(1, 3, "b")], shortened: 1, pastEnd: 1))
    }

    @Test func exportAndImportGiveTheSameCards() throws {
        // Short cards without full stops, which export would otherwise join, and a long one that it wraps.
        let cues = [cue(0, 0.5, "one"), cue(0.6, 1.2, "two"), cue(1.3, 4, "a much longer line that has to be wrapped onto two lines when it is written"),
                    cue(4, 5, "a < b & c")]
        var project = Project(id: "p", title: "p")
        var n = 0
        SubtitleImport.replace(cues, project: &project) { n += 1; return "srt-\(n)" }
        // Stored as written; on the video a long line is several, fewer in a wide picture.
        #expect(project.captions.manual[2].text == cues[2].text)
        func rows(_ format: Format) -> [String] {
            var shaped = project
            shaped.format = format
            shaped.timelineEnd = 6
            shaped.cuts = [Cut(id: "c1", source: "a", in: 0, out: 6)]
            let captions = TimelineBuilder.build(project: shaped, words: nil, captions: nil, style: CaptionStyle()).captions
            return captions.first { $0.start == 1.3 }?.text.split(separator: "\n").map(String.init) ?? []
        }
        var wide = Format.vertical1080
        (wide.width, wide.height) = (1920, 1080)
        #expect(rows(.vertical1080).count > rows(wide).count && rows(wide).count > 1)
        #expect(rows(.vertical1080).allSatisfy { $0.count <= 30 })
        let srt = try #require(Subtitles.srt(project.captions.manual))
        #expect(try parse(srt).cues == cues)
        let vtt = try #require(Subtitles.vtt(project.captions.manual, language: .english))
        #expect(try parse(vtt).cues == cues)
    }
}
