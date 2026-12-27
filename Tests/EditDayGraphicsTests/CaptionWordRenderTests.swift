import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayGraphics

/// Captions drawn word by word: same place whatever is said, readable, and like the still ones where nothing stands out.
@Suite struct CaptionWordRenderTests {
    private let canvas = CGSize(width: 540, height: 960)
    private func placement() throws -> LayerPlacement { SafeArea.captionPlacement(style: .default, platforms: try PlatformLoader.loadAll()) }

    private func words(_ text: String, keywords: Set<Int> = []) -> [CaptionWord] {
        var words = CaptionWords.timed(RenderTimeline.Caption(text: text, start: 0, end: 3))
        for i in keywords { words[i].isKeyword = true }
        return words
    }

    private func bytes(_ image: CGImage) throws -> Data { try #require(image.dataProvider?.data) as Data }

    /// Pixels close to `color` that are opaque, as x positions.
    private func columns(_ image: CGImage, _ color: (Int, Int, Int)) throws -> ClosedRange<Int>? {
        let data = try bytes(image)
        var out: ClosedRange<Int>?
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = y * image.bytesPerRow + x * 4
                let near = zip([color.0, color.1, color.2], 0..<3).allSatisfy { abs(Int(data[i + $1]) - $0) < 12 }
                if near, data[i + 3] > 250 { out = out.map { min($0.lowerBound, x)...max($0.upperBound, x) } ?? x...x }
            }
        }
        return out
    }

    /// Without anything that stands out the picture is the one of a still caption, byte for byte. Every still preset, long and short.
    @Test func nothingMarkedLooksLikeAStillCaption() throws {
        let place = try placement()
        for preset in StyleLoader.presets where !preset.isAnimated {
            for text in ["called Ki", "Hello, – world", "extraordinarily long caption text here", "Ünï 🙂 gyp"] {
                let still = CaptionRasterizer().render(text: text, style: preset.style, placement: place, canvas: canvas), w = words(text)
                let image = try #require(CaptionRasterizer().render(text: text, words: w, part: CaptionPart(words: 0..<w.count), style: preset.style,
                                                                    placement: place, canvas: canvas))
                #expect(image.frame == still.frame && CaptionRasterizer.frame(text: text, words: w, style: preset.style, placement: place, canvas: canvas) == still.frame)
                // A color emoji is a bitmap that rounds to another subpixel, less than a pixel away.
                guard !text.contains("🙂") else { continue }
                #expect(try bytes(image.image) == bytes(still.image), "\(preset.id) \(text)")
            }
        }
    }

    /// One frame for a caption, inside the safe zone, on one line or two.
    @Test func nothingMovesWhenAnotherWordIsSaid() throws {
        let place = try placement(), box = place.box
        for preset in StyleLoader.presets {
            for highlight in CaptionHighlight.known {
                var style = preset.style
                style.highlight = highlight
                for text in ["go", "Charging a phone", "the big battery\njust gypped it", "extraordinarily long caption text here"] {
                    let w = words(text), r = CaptionRasterizer()
                    let frames = try w.indices.map { i in
                        try #require(r.render(text: text, words: w, part: CaptionPart(words: 0..<w.count, spoken: i), style: style, placement: place, canvas: canvas)).frame
                    }
                    let whole = CaptionRasterizer.frame(text: text, words: w, style: style, placement: place, canvas: canvas)
                    #expect(frames.allSatisfy { $0 == whole }, "\(preset.id) \(highlight) \(text)")
                    #expect(whole.minX >= box.x * 540 - 1 && whole.maxX <= box.maxX * 540 + 1 && whole.minY >= box.y * 960 && whole.maxY <= box.maxY * 960)
                    // A word on its own lies inside the caption.
                    for i in w.indices {
                        let one = try #require(r.render(text: text, words: w, part: CaptionPart(words: i..<(i + 1), spoken: i, isCard: false), style: style,
                                                        placement: place, canvas: canvas))
                        #expect(whole.insetBy(dx: -0.5, dy: -0.5).contains(one.frame))
                    }
                }
            }
        }
    }

    @Test func theWordAndTheKeywordTakeTheirColors() throws {
        let place = try placement()
        var style = CaptionStyle.default
        (style.highlight, style.highlightColor, style.keywordColor) = (.color, "#FF0000", "#00FF00")
        let w = words("one two three", keywords: [2]), r = CaptionRasterizer()
        func image(_ spoken: Int) throws -> CGImage {
            try #require(r.render(text: "one two three", words: w, part: CaptionPart(words: 0..<3, spoken: spoken), style: style, placement: place, canvas: canvas)).image
        }
        let first = try #require(try columns(image(0), (255, 0, 0))), second = try #require(try columns(image(1), (255, 0, 0)))
        let key = try #require(try columns(image(0), (0, 255, 0)))
        #expect(first.upperBound < second.lowerBound && second.upperBound < key.lowerBound)
        // While it is said a keyword takes the highlight, so that the highlight never skips a word.
        #expect(try columns(image(2), (0, 255, 0)) == nil && columns(image(2), (255, 0, 0)) != nil)
        // Marked where nothing moves: a color of its own, whatever the text color.
        #expect(CaptionStyle(color: "#3dd6ff").keywordFill == "#FFE600" && CaptionStyle().keywordFill == "#3DD6FF")
        #expect(CaptionStyle(color: "#FFE600").highlightFill == "#FFFFFF")
    }

    @Test func textOnTheBoxCanBeRead() {
        #expect(CaptionRasterizer.readableColor("#FFFFFF", on: "#FFE600") == "#000000")
        #expect(CaptionRasterizer.readableColor("#FFFFFF", on: "#C2185B") == "#FFFFFF")
        #expect(CaptionRasterizer.readableColor("#FFE600", on: "#FFE600") == "#000000")
        #expect(CaptionRasterizer.readableColor("#000000", on: "#1A237E") == "#FFFFFF")
        for text in ["#FFFFFF", "#000000", "#FFE600", "#FF4D8D"] {
            for box in ["#FFFFFF", "#000000", "#808080", "#FF9F0A", "#3DD6FF", "#4CD964"] {
                let used = CaptionRasterizer.readableColor(text, on: box)
                #expect(CaptionRasterizer.contrast(used, box) >= CaptionRasterizer.readable, "\(text) on \(box)")
            }
        }
    }

    @Test func partsAreDrawnOnceAndEmptyOnesNotAtAll() throws {
        let place = try placement(), r = CaptionRasterizer(), w = words("one two")
        var style = CaptionStyle.default
        style.pop = .word
        func render(_ words: [CaptionWord], _ part: CaptionPart) -> CaptionImage? {
            r.render(text: "one two", words: words, part: part, style: style, placement: place, canvas: canvas)
        }
        let a = try #require(render(w, CaptionPart(words: 0..<1)))
        var later = w
        later[1].start += 0.4
        #expect(render(later, CaptionPart(words: 0..<1))?.image === a.image, "other times, same picture")
        #expect(render(w, CaptionPart(words: 0..<2))?.image !== a.image)
        #expect(render(w, CaptionPart(words: 0..<0)) == nil)
        style.box = true
        #expect(render(w, CaptionPart(words: 0..<0)) != nil, "the background box waits for its words")
    }

    /// Tiles and the sample show what a style does, and a still style stands still.
    @Test func samplesMoveOnlyWhereTheStyleDoes() throws {
        let size = CGSize(width: 300, height: 100)
        func image(_ preset: StyleLoader.Preset, _ t: Double) throws -> Data { try bytes(CaptionSample.image(style: preset.style, at: t, size: size)) }
        for preset in StyleLoader.presets {
            let a = try image(preset, 0.3), b = try image(preset, CaptionSample.telling)
            #expect((a != b) == (preset.style.highlight?.isDrawn == true || preset.style.pop == .word), "\(preset.id)")
        }
    }

    @Test func animatedPresets() throws {
        let animated = StyleLoader.presets.filter(\.isAnimated)
        #expect(animated.map(\.id) == ["spoken-word", "word-box", "word-by-word", "keywords"])
        for p in animated {
            let kinds = [p.style.highlight?.rawValue, p.style.pop?.rawValue].compactMap { $0 }
            #expect(!kinds.isEmpty && p.style.highlight.map(CaptionHighlight.known.contains) ?? true && p.style.pop.map(CaptionPop.known.contains) ?? true)
        }
    }
}
