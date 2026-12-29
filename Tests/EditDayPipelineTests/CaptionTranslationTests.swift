import EditDayGraphics
import Foundation
import Testing
@testable import EditDayCore
@testable import EditDayPipeline

/// Captions "hello there" (0.5–1.4 s), "friend", "second part here", "now" in another language, beside the original.
@Suite struct CaptionTranslationTests {
    private static let finnish = SpeechLanguage(stored: "fi")
    private static let originals = ["hello there", "friend", "second part here", "now"]

    private struct Open {
        let f: SessionFixture
        let session: ProjectSession
        func content() async -> SessionContent { await session.content }
        func base() async -> EditBase { EditBase(await session.snapshot) }
        func translate(_ texts: [Int: String], show: Bool = true) async throws {
            _ = try await session.setTranslations(texts, language: finnish, wordsDigest: await content().wordsDigest, expected: await base())
            if show { _ = try await session.showCaptions(in: finnish, expected: await base()) }
        }
        func drawn() async -> [String] { await content().timeline.shownCaptions.map(\.text) }
    }

    private func open(_ change: @escaping (inout Project) -> Void = { _ in }) async throws -> Open {
        let f = try SessionFixture()
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 6)]
            change(&p)
            return "setup"
        }
        return Open(f: f, session: try await ProjectSession.open(f.dir, watch: false))
    }

    @Test func aTranslationIsDrawnAndTheOriginalStays() async throws {
        let o = try await open()
        #expect(await o.drawn() == Self.originals)
        try await o.translate([0: "hei siellä", 1: "ystävä", 2: "toinen osa", 3: ""], show: false)
        #expect(await o.drawn() == Self.originals)
        _ = try await o.session.showCaptions(in: Self.finnish, expected: await o.base())
        let content = await o.content(), timeline = content.timeline
        // The last caption shows nothing new: the text before it stays.
        #expect(timeline.shownCaptions.map(\.text) == ["hei siellä", "ystävä", "toinen osa", "toinen osa"])
        #expect(timeline.captions.map(\.text) == Self.originals && zip(timeline.captions, timeline.shownCaptions).allSatisfy { $0.start == $1.start && $0.end == $1.end })
        #expect(content.captions.map(\.text) == Self.originals && content.captions.map(\.shownText) == timeline.shownCaptions.map(\.text))
        #expect(content.inputs.style.language == "fi" && content.shownTranslation == Self.finnish)
        #expect(CaptionBounds.normalized(content: content).count == 4)
        // One entry for a text over two captions, in a file that names its language.
        let file = try SubtitleExport.run(projectDir: o.f.dir).file
        let srt = try String(contentsOf: o.f.dir.appendingPathComponent(file), encoding: .utf8)
        #expect(file.hasSuffix(".fi.srt") && srt.components(separatedBy: "toinen osa").count == 2 && !srt.contains("hello"))
        // Back as spoken, by undo or by choice.
        _ = try await o.session.showCaptions(in: nil, expected: await o.base())
        #expect(await o.drawn() == Self.originals)
        #expect(await o.content().timeline.translated == nil)
    }

    @Test func eitherLanguageIsExportedWhicheverIsShown() async throws {
        let o = try await open()
        try await o.translate([0: "hei", 1: "ystävä", 2: "toinen", 3: "nyt"])
        func text(_ language: String?) throws -> String {
            try String(contentsOf: o.f.dir.appendingPathComponent(try SubtitleExport.run(projectDir: o.f.dir, language: language).file), encoding: .utf8)
        }
        #expect(try text("original").contains("hello there") && text("en").contains("hello there") && text("Finnish").contains("ystävä") && text(nil).contains("ystävä"))
        #expect(throws: PipelineError.self) { try text("sv") }
        #expect(try o.f.store.load().captions.shown == "fi")
    }

    @Test func whatIsNotTranslatedStaysAndIsReported() async throws {
        let o = try await open()
        try await o.translate([0: "", 2: "toinen osa täällä"])
        #expect(await o.drawn() == ["hello there", "friend", "toinen osa täällä", "now"])
        let messages = ExportChecks.untranslated(await o.content()).map(\.message)
        #expect(messages == ["3 captions have no Finnish translation."])
        // The words were corrected after the translation was made.
        _ = try await o.session.setWordText(3, text: "third", wordsDigest: await o.content().wordsDigest, expected: await o.base())
        let unit = try #require(await o.content().translation(Self.finnish).first { $0.index == 2 })
        #expect(unit.isStale && unit.text == "toinen osa täällä" && unit.original == "third part here")
        #expect(ExportChecks.untranslated(await o.content()).map(\.message).contains("1 caption changed after it was translated."))
    }

    /// The words of a translation are said at no known time, so nothing in it lights up or comes in word by word.
    @Test func anAnimatedLookStandsStillInATranslation() async throws {
        let o = try await open { $0.captions.highlight = .box; $0.captions.pop = .word }
        try await o.translate([0: "hei siellä"])
        let timeline = await o.content().timeline
        #expect(timeline.animatedWords(of: timeline.shownCaptions[0]) == nil && timeline.animatedWords(of: timeline.shownCaptions[1]) != nil)
    }

    @Test func itFollowsCutsAndCaptionsTheUserMoves() async throws {
        let o = try await open()
        try await o.translate([0: "hei siellä", 1: "ystävä", 2: "toinen osa täällä", 3: "nyt"])
        // "part" is cut out: both halves of the card keep its text, as one subtitle.
        _ = try await o.session.removeWords(4...4, wordsDigest: await o.content().wordsDigest)
        #expect(await o.drawn() == ["hei siellä", "ystävä", "toinen osa täällä", "toinen osa täällä", "nyt"])
        #expect(await o.content().timeline.shownCaptions.map(\.continues) == [false, false, false, true, false])
        #expect(await o.content().translation(Self.finnish).map(\.original) == ["hello there", "friend", "second here", "now"])
        // An edit that turns a caption into a manual one keeps the original's text and finds its translation again.
        let id = try #require(await o.content().timeline.captions.first?.id)
        _ = try await o.session.edit(command: "test") { project, content throws(PipelineError) in
            var caption = content.timeline.captions[0]
            caption.manual = true
            caption.start += 0.1
            project.captions.manual.append(caption)
            project.captions.suppressed.append(content.inputs.detailed.cards[0].originKey)
            return "moved"
        }
        let saved = try o.f.store.load().captions
        #expect(saved.manual.first?.text == "hello there" && saved.manual.first?.continues == nil && saved.manual.first?.id == id)
        #expect(await o.drawn().first == "hei siellä")
        // Its own text from now on.
        try await o.translate([0: "terve"])
        #expect(await o.drawn().first == "terve")
        #expect(try o.f.store.load().captions.translations.first?.cards.contains { $0.caption == id } == true)
    }

    /// A text stays only behind the caption it was written after: never over what somebody says after a cut.
    @Test func aTextDoesNotStayBehindAnotherSentence() async throws {
        let o = try await open()
        try await o.translate([0: "hei siellä", 1: "ystävä, toinen osa", 2: "", 3: ""])
        #expect(await o.drawn() == ["hei siellä", "ystävä, toinen osa", "ystävä, toinen osa", "ystävä, toinen osa"])
        // One in the middle of the phrase may go.
        _ = try await o.session.removeWords(3...5, wordsDigest: await o.content().wordsDigest)
        #expect(await o.drawn() == ["hei siellä", "ystävä, toinen osa", "ystävä, toinen osa"])
        _ = try await o.session.restoreWords(3...5, wordsDigest: await o.content().wordsDigest)
        // The one it began with is cut.
        _ = try await o.session.removeWords(2...2, wordsDigest: await o.content().wordsDigest)
        #expect(await o.drawn() == ["hei siellä", "second part here", "now"])
        #expect(ExportChecks.untranslated(await o.content()).map(\.message) == ["2 captions have no Finnish translation."])
        _ = try await o.session.restoreWords(2...2, wordsDigest: await o.content().wordsDigest)
        #expect(await o.drawn()[3] == "ystävä, toinen osa")
        // Or hidden.
        let card = await o.content().inputs.detailed.cards[1]
        _ = try await o.session.setCaptionText(card: 1, text: "", wordsDigest: await o.content().wordsDigest, start: card.start, end: card.end)
        #expect(await o.drawn() == ["hei siellä", "second part here", "now"])
    }

    @Test func whatStaysFollowsTheTextWrittenBeforeIt() async throws {
        let o = try await open()
        // Written before there is anything to stay, and then after it.
        try await o.translate([1: "", 2: ""])
        #expect(await o.drawn() == Self.originals)
        try await o.translate([0: "kaikki"], show: false)
        #expect(await o.drawn() == ["kaikki", "kaikki", "kaikki", "now"])
        try await o.translate([1: "ystävä"], show: false)
        #expect(await o.drawn() == ["kaikki", "ystävä", "ystävä", "now"])
        try await o.translate([1: ""], show: false)
        #expect(await o.drawn() == ["kaikki", "kaikki", "kaikki", "now"])
    }

    /// Splitting a caption leaves two manual ones of the same card.
    @Test func halvesOfASplitCaptionShareTheTextUntilEachHasItsOwn() async throws {
        let o = try await open()
        try await o.translate([0: "hei siellä"])
        _ = try await o.session.edit(command: "test") { project, content throws(PipelineError) in
            let whole = content.timeline.captions[0], middle = (whole.start + whole.end) / 2
            for (text, start, end) in [("hello", whole.start, middle), ("there", middle, whole.end)] {
                var half = whole
                (half.manual, half.identity, half.text, half.start, half.end) = (true, "half-\(text)", text, start, end)
                project.captions.manual.append(half)
            }
            project.captions.suppressed.append(content.inputs.detailed.cards[0].originKey)
            return "split"
        }
        #expect(await o.content().timeline.shownCaptions.prefix(2).map(\.continues) == [false, true])
        let srt = try #require(Subtitles.srt(await o.content().timeline.shownCaptions))
        #expect(srt.components(separatedBy: "hei siellä").count == 2)
        try await o.translate([1: "siellä"], show: false)
        #expect(await o.drawn().prefix(2) == ["hei siellä", "siellä"])
    }

    @Test func eachLanguageIsKeptAndCanGo() async throws {
        let o = try await open(), swedish = SpeechLanguage(stored: "sv")
        try await o.translate([0: "hei"])
        _ = try await o.session.setTranslations([0: "hej"], language: swedish, wordsDigest: await o.content().wordsDigest, expected: await o.base())
        #expect(await o.content().translationLanguages == [Self.finnish, swedish])
        #expect(await o.drawn().first == "hei")
        _ = try await o.session.removeTranslation(Self.finnish, expected: await o.base())
        #expect(try o.f.store.load().captions.shown == nil && o.f.store.load().captions.translations.map(\.language) == ["sv"])
        let base = await o.base(), digest = await o.content().wordsDigest
        await #expect(throws: PipelineError.self) { try await o.session.showCaptions(in: Self.finnish, expected: base) }
        await #expect(throws: PipelineError.self) { try await o.session.setTranslations([9: "x"], language: swedish, wordsDigest: digest, expected: base) }
        await #expect(throws: PipelineError.self) { try await o.session.setTranslations([0: "x"], language: .english, wordsDigest: digest, expected: base) }
        await #expect(throws: PipelineError.self) { try await o.session.setTranslations([0: "x"], language: .auto, wordsDigest: digest, expected: base) }
    }

    /// What the app does: an empty translation is shown at once, and a caption is written in place, in pieces of a cut card too.
    @Test func anEmptyTranslationIsFilledInOneByOne() async throws {
        let o = try await open()
        _ = try await o.session.addTranslation(Self.finnish, expected: await o.base())
        #expect(await o.content().shownTranslation == Self.finnish)
        #expect(await o.drawn() == Self.originals)
        _ = try await o.session.removeWords(4...4, wordsDigest: await o.content().wordsDigest)
        #expect(await o.content().captions.map { $0.id } == [0, 1, 2, 3, 4])
        let unit = try #require(await o.content().translationUnit(of: 3))
        #expect(unit.index == 2 && unit.text == nil && unit.original == "second here")
        try await o.translate([unit.index: "toinen"], show: false)
        #expect(await o.content().captions.map(\.translation) == [nil, nil, "toinen", "toinen", nil])
        // Adding it again only shows it.
        _ = try await o.session.showCaptions(in: nil, expected: await o.base())
        #expect(await o.content().translationUnit(of: 3) == nil)
        _ = try await o.session.addTranslation(Self.finnish, expected: await o.base())
        #expect(await o.drawn()[2] == "toinen")
    }

    @Test func anAgentTranslatesFromAList() async throws {
        let o = try await open(), edits = AgentEdits(projectDir: o.f.dir)
        let list = try await edits.captionTranslation(Self.finnish)
        #expect(list.humanLines == ["Finnish, v\(list.version): 0 of 4 captions translated", "0=hello there", "1=friend", "", "2=second part here", "3=now"])
        let texts = try AgentEdits.translations(["0=hei = moi", "", "# note", "1=", " 2 = toinen osa"])
        #expect(texts == [0: "hei = moi", 1: "", 2: " toinen osa"])
        let result = try await edits.translateCaptions(texts, to: Self.finnish)
        #expect(result.lines == ["Finnish: 3 of 4 captions (v\(result.version))", "still in the original: 3", "shown with: eday captions show fi"])
        _ = try await edits.showCaptions(in: Self.finnish)
        let shown = try await edits.captionTranslation(Self.finnish).humanLines
        #expect(shown.contains("0=hello there  => hei = moi") && shown.contains("1=friend  => (the text before it stays)") && shown[0].hasSuffix("; shown"))
        for bad in [["x=1"], ["no number"], ["0=a", "0=b"]] { #expect(throws: PipelineError.self) { try AgentEdits.translations(bad) } }
        #expect(throws: PipelineError.self) { try AgentEdits.language("klingonish") }
        // A change since the list was made is refused.
        await #expect(throws: PipelineError.self) { try await AgentEdits(projectDir: o.f.dir, atVersion: list.version).translateCaptions([3: "nyt"], to: Self.finnish) }
    }
}
