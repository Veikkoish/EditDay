import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayGraphics
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

/// The highlighted word and keywords through the session, `eday` and the whole render.
@Suite(.heavyMedia) struct CaptionAnimationTests {
    /// Captions "hello there" (0.5–1.4 s), "friend", "second part here", "now" over the footage, drawn in red and green to find them.
    private static func fixture(video: Bool = false, _ change: @escaping (inout Project) -> Void = { _ in }) throws -> SessionFixture {
        let f = try SessionFixture(video: video)
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 6)]
            change(&p)
            return "setup"
        }
        return f
    }

    private static func red(_ p: inout Project) {
        p.captions.highlight = .color
        p.captions.highlightColor = "#FF0000"
        p.captions.keywordColor = "#00FF00"
        p.captions.size = 0.06
    }

    /// Mean x (0…1) of the pixels that are nearly pure red or green in the caption's band; nil without any.
    private static func middle(_ image: CGImage, green: Bool = false) throws -> Double? {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        try px.withUnsafeMutableBytes { bytes in
            let c = try #require(CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var sum = 0.0, count = 0.0
        for i in (w * h * 6 / 10)..<(w * h * 8 / 10) {
            let (r, g, b) = (px[i * 4], px[i * 4 + 1], px[i * 4 + 2])
            if (green ? g : r) > 235, (green ? r : g) < 20, b < 20 { (sum, count) = (sum + Double(i % w), count + 1) }
        }
        return count > 20 ? sum / count / Double(w) : nil
    }

    private static func stills(_ session: ProjectSession, _ times: [Double]) async throws -> [CGImage] {
        try await StillFrame.images(content: await session.content, atOutput: times)
    }

    private static func dark(_ session: ProjectSession) async throws {
        try await session.setOff([.picture("c1")], off: true, name: "c1", expected: EditBase(await session.snapshot))
    }

    // MARK: - Drawn

    @Test(.enabled(if: hasFFmpeg)) func theHighlightFollowsTheVoice() async throws {
        let f = try Self.fixture(video: true, Self.red)
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await Self.dark(session)
        // Frames 15, 29 | 30, 41: "there" starts at 1.0 s; between the words (0.9–1.0 s) the first one stays lit.
        let x = try await Self.stills(session, [15, 28, 29, 30, 41].map { Double($0) / 30 }).map { try #require(try Self.middle($0)) }
        #expect(x[0] < 0.45 && x[1] == x[0] && x[2] == x[0], "\(x)")
        #expect(x[3] > 0.55 && x[4] == x[3], "\(x)")
        // Off with the row, off with an emptied caption.
        try await session.setCaptionText(card: 0, text: "")
        #expect(try Self.middle(try await Self.stills(session, [0.6])[0]) == nil)
        try await session.setCaptionText(card: 0, text: nil)
        var rows = EditorTrackState()
        rows.captionsHidden = true
        try rows.save(directory: f.dir)
        await session.reloadContent()
        #expect(try Self.middle(try await Self.stills(session, [0.6])[0]) == nil)
    }

    /// The default look goes through the compositor as it always did: the still caption, byte for byte, on the same frame.
    @Test(.enabled(if: hasFFmpeg)) func aStillLookIsDrawnAsEver() async throws {
        let f = try Self.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let plain = try await Self.stills(session, [0.6, 1.2, 4.2])
        // A word that is marked and unmarked, and kinds this version does not know, leave nothing behind.
        try await session.setKeywords(true, words: [0], wordsDigest: await session.content.wordsDigest, expected: EditBase(await session.snapshot))
        let marked = try await Self.stills(session, [0.6])[0]
        #expect(try #require(plain[0].dataProvider?.data) as Data != #require(marked.dataProvider?.data) as Data)
        try await session.clearKeywords(expected: EditBase(await session.snapshot))
        try f.store.mutate(command: "newer") { ($0.captions.highlight, $0.captions.pop) = (.unknown("glow"), .unknown("spin")); return "x" }
        await session.reloadContent()
        for (a, b) in zip(plain, try await Self.stills(session, [0.6, 1.2, 4.2])) {
            #expect(try #require(a.dataProvider?.data) as Data == #require(b.dataProvider?.data) as Data)
        }
        #expect(try f.store.load().captions.highlight == .unknown("glow"))
    }

    /// `eday frame`, the player and the export show the same, also while words pop in.
    @Test(.enabled(if: hasFFmpeg), arguments: ["spoken-word", "word-box", "word-by-word", "keywords"])
    func previewStillAndExportAgree(_ preset: String) async throws {
        let f = try Self.fixture(video: true) { p in
            p.style = preset
            p.captions.keywords = [.init(start: 1, text: "there")]
        }
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let file = f.dir.appendingPathComponent("drawn.mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: file, projectDir: f.dir)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frames = [15, 16, 29, 30, 31, 40, 105, 121]
        for (n, still) in zip(frames, try await Self.stills(session, frames.map { Double($0) / 30 })) {
            let off = HDRFootageTests.difference(still, try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image)
            #expect(off < 3, "\(preset) frame \(n): \(off)")
        }
        try await Self.dark(session)
        for (time, image) in try await TransitionTests.played(session, at: [0.6, 1.03, 4.2]) {
            let off = HDRFootageTests.difference(try await Self.stills(session, [time])[0], image)
            #expect(off < 1, "\(preset) player at \(time): \(off)")
        }
    }

    /// Safe zones are measured on the largest state, which is the only one there is.
    @Test func boundsAreThoseOfTheDrawnCaption() async throws {
        let f = try Self.fixture { ($0.style, $0.captions.highlight) = ("bold-box", .box) }
        defer { withExtendedLifetime(f) {} }
        let content = try await ProjectSession.open(f.dir, watch: false).content, timeline = content.timeline
        let bounds = CaptionBounds.normalized(content: content), canvas = CGSize(width: 1080, height: 1920)
        #expect(bounds.count == timeline.captions.count)
        for (caption, rect) in zip(timeline.captions, bounds) {
            let words = try #require(timeline.animatedWords(of: caption))
            let part = CaptionPart(words: 0..<words.count, spoken: 0)
            let drawn = try #require(CaptionRasterizer().render(text: caption.text, words: words, part: part,
                                                                style: content.inputs.style, placement: content.inputs.captionPlacement,
                                                                canvas: canvas))
            #expect(abs(rect.x * 1080 - drawn.frame.minX) < 0.01 && abs(rect.width * 1080 - drawn.frame.width) < 0.01)
        }
    }

    // MARK: - Edits

    @Test func styleAndKeywordsAreOneUndoStepEach() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), start = await session.snapshot
        func base() async -> EditBase { EditBase(await session.snapshot) }
        try await session.setCaptionStyle(CaptionStyleEdit(preset: "word-box", highlightColor: "#FF4D8D"), base: base())
        #expect(await session.content.inputs.style.highlight == .box)
        let first = await session.content.timeline.captions[0]
        let marked = try await session.setKeywords(true, caption: first.id, places: [1], expected: base())
        #expect(marked.version == start.version + 2 && marked.project.captions.keywords == [.init(start: 1, text: "there", source: "a")])
        // Already so: nothing is saved.
        #expect(try await session.setKeywords(true, caption: first.id, places: [1], expected: base()).version == marked.version)
        // A preset replaces the look, not the marks; `none` turns off what a preset has.
        let off = try await session.setCaptionStyle(CaptionStyleEdit(preset: "spoken-word", highlight: CaptionHighlight.none), base: base())
        #expect(off.project.captions.highlightColor == nil && off.project.captions.keywords.count == 1)
        #expect(await session.content.timeline.captionLook == nil)
        #expect(try await session.undo().project.captions.highlightColor == "#FF4D8D")
        for bad in [CaptionStyleEdit(highlight: .unknown("glow")), CaptionStyleEdit(highlightColor: "red"),
                    CaptionStyleEdit(pop: .unknown("x")), CaptionStyleEdit(keywordColor: "#12")] {
            await #expect(throws: PipelineError.self) { try await session.setCaptionStyle(bad, base: base()) }
        }
        await #expect(throws: PipelineError.self) { try await session.setKeywords(false, caption: first.id, expected: EditBase(start)) }
        let digest = await session.content.wordsDigest
        await #expect(throws: PipelineError.self) { try await session.setKeywords(true, words: [99], wordsDigest: digest, expected: base()) }
    }

    /// Correcting the word and grouping the captions again leaves the mark on it.
    @Test func marksStayThroughACorrectionAndNewCaptions() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.setKeywords(true, words: [3, 4])
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setWordText(4, text: "party", wordsDigest: await session.content.wordsDigest, expected: EditBase(await session.snapshot))
        _ = try GenerateCaptions().run(lowercase: true, projectDir: f.dir)
        #expect(try await edits.captionKeywords().keywords.map(\.text) == ["second", "party"])
        let before = try SubtitleText.of(f)
        _ = try await edits.setCaptionStyle(["preset=word-by-word"])
        #expect(try SubtitleText.of(f) == before && !before.isEmpty)
    }

    private enum SubtitleText {
        static func of(_ f: SessionFixture) throws -> String {
            Subtitles.srt(try RenderInputs.load(projectDir: f.dir).timeline.shownCaptions) ?? ""
        }
    }

    @Test func throughEday() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.setCaptionStyle(["preset=clean", "highlight=box", "highlightColor=#FF9F0A", "pop=card", "box=on", "size=0.05"])
        let report = try await edits.captionStyle()
        #expect(report.style.highlight == .box && report.style.pop == .card && report.style.box && report.style.size == 0.05)
        #expect(report.humanLines[0].contains("highlight=box highlightColor=#FF9F0A pop=card"))
        for bad in ["glow=1", "size=9", "highlight", "highlight=glow", "box=maybe", "color=red"] {
            await #expect(throws: PipelineError.self, "\(bad)") { try await edits.setCaptionStyle([bad]) }
        }
        #expect(try await edits.setCaptionStyle(["highlight=none", "highlightColor=#FFFFFF"]).lines.last?.contains("highlight is off") == true)
        #expect(try await edits.setKeywords(true, at: 0.6, word: "There").lines[0].hasPrefix("keyword \"There\""))
        #expect(try await edits.setKeywords(true, words: [6]).lines.count == 1)
        #expect(try await edits.captionKeywords().humanLines == ["1 s there in \"hello there\"", "5 s now"])
        #expect(try await edits.setKeywords(true, words: [6]).lines[0].contains("already so"))
        #expect(try await edits.setKeywords(false, at: 0.6, word: nil).version > 0)
        await #expect(throws: PipelineError.self) { try await edits.setKeywords(true, at: 0.6, word: "battery") }
        await #expect(throws: PipelineError.self) { try await edits.setKeywords(true, at: 3, word: nil) }
        // A word that is cut keeps its mark for when it comes back.
        try f.store.mutate(command: "cut") { $0.cuts = [Cut(id: "c1", source: "a", in: 0, out: 3)]; return "x" }
        #expect(try await edits.captionKeywords().humanLines == ["now: not on the timeline now"])
        #expect(try await edits.setKeywords(true, words: [5]).lines.last?.contains("shows in no") == true)
        _ = try await edits.clearKeywords()
        #expect(try await edits.captionKeywords().keywords.isEmpty)
    }

    /// A look saved for new projects carries the new settings, "off" included.
    @Test func newProjectsStartWithTheSavedLook() throws {
        let sb = try Sandbox()
        for (highlight, wanted) in [(CaptionHighlight.box, CaptionHighlight.box), (.none, .none)] {
            var style = try StyleLoader.load(name: "spoken-word").caption
            (style.highlight, style.highlightColor, style.pop, style.keywordColor) = (highlight, "#FF9F0A", .card, "#4CD964")
            let saved = try JSONDecoder().decode(CaptionDefault.self, from: JSONEncoder().encode(CaptionDefault(preset: "spoken-word", style: style)))
            let made = try NewProject(paths: sb.paths).run(name: "Look \(highlight)", projectsDir: sb.root, captionDefault: saved)
            let now = try RenderInputs.load(projectDir: URL(fileURLWithPath: made.path)).style
            #expect(now == style && now.highlight == wanted)
        }
    }
}
