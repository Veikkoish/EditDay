import CoreGraphics
import CoreText
import EditDayCore
import Foundation
import Testing
@testable import EditDayGraphics

/// Captions in other scripts: letters from the system's fonts, lines from right to left, and the box behind the right word.
@Suite struct CaptionLanguageRenderTests {
    private let canvas = CGSize(width: 1080, height: 1920)
    private func placement() throws -> LayerPlacement { SafeArea.captionPlacement(style: .default, platforms: try PlatformLoader.loadAll()) }

    private func style(_ language: String?, highlight: CaptionHighlight = .box) -> CaptionStyle {
        var style = CaptionStyle.default
        style.language = language
        style.highlight = highlight
        return style
    }

    /// Middle of the yellow box while each word is said, as a fraction of the caption's width, and the frames.
    private func boxes(_ text: String, _ language: String) throws -> (middles: [Double], frames: Set<CGRect>) {
        let words = CaptionWords.timed(RenderTimeline.Caption(text: text, start: 0, end: 3)), place = try placement(), r = CaptionRasterizer()
        var middles: [Double] = [], frames: Set<CGRect> = []
        for i in words.indices {
            let image = try #require(r.render(text: text, words: words, part: CaptionPart(words: 0..<words.count, spoken: i), style: style(language), placement: place, canvas: canvas))
            frames.insert(image.frame)
            let data = try #require(image.image.dataProvider?.data) as Data, w = image.image.width
            var sum = 0, count = 0
            for y in 0..<image.image.height {
                for x in 0..<w {
                    let p = y * image.image.bytesPerRow + x * 4
                    if data[p] > 240, data[p + 1] > 200, data[p + 2] < 40, data[p + 3] > 250 { sum += x; count += 1 }
                }
            }
            #expect(count > 100, "\(text): no box behind \(words[i].text)")
            middles.append(Double(sum) / Double(max(1, count)) / Double(w))
        }
        return (middles, frames)
    }

    @Test func theBoxFollowsTheDirectionOfTheText() throws {
        for (text, language) in [("فشلت الرحلة الأولى", "ar"), ("הטיסה הראשונה נכשלה", "he")] {
            let shown = try boxes(text, language)
            #expect(shown.middles == shown.middles.sorted(by: >) && shown.frames.count == 1, "\(text) \(shown.middles)")
        }
        for (text, language) in [("今日は飛行機を作ります", "ja"), ("第一次飞行失败了", "zh"), ("ฉันสร้างเครื่องบิน", "th"), ("Tänään rakennan näin", "fi"), ("오늘은 작은 비행기", "ko")] {
            let shown = try boxes(text, language)
            #expect(shown.middles.count > 1 && shown.middles == shown.middles.sorted() && shown.frames.count == 1, "\(text) \(shown.middles)")
        }
        // A Latin name in an Arabic line stands where it is read: between the two others.
        let mixed = try boxes("هذا iPhone جديد", "ar").middles
        #expect(mixed.count == 3 && mixed[0] > mixed[1] && mixed[1] > mixed[2], "\(mixed)")
    }

    @Test func everyLetterIsDrawn() {
        let texts = ["Hyvää yötä, ÅÄÖ": "fi", "Größenmaßstäbe": "de", "今日は飛行機を作ります": "ja", "飞机翅膀": "zh",
                     "飛機翅膀": "zh-Hant", "안녕하세요": "ko",
                     "เครื่องบินลำเล็ก": "th", "فشلت الرحلة": "ar",
                     "היום אני בונה": "he", "हवाई जहाज़": "hi", "Привет, мир": "ru", "Γειά σου": "el", "ışık İyi": "tr"]
        for preset in StyleLoader.presets {
            for (text, language) in texts {
                var style = preset.style
                style.language = language
                let line = CaptionRasterizer.line(text, style: style, font: CaptionRasterizer.makeFont(style: style, size: 60))
                for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                    let count = CTRunGetGlyphCount(run)
                    var glyphs = [CGGlyph](repeating: 0, count: count)
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                    let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String]
                    #expect(!glyphs.contains(0) && font.map { !(CTFontCopyPostScriptName($0 as! CTFont) as String).contains("LastResort") } == true, "\(preset.id): \(text)")
                }
            }
        }
    }

    /// Naming the language changes nothing for text that needs nothing of it.
    @Test func latinTextLooksTheSameInAnyLanguage() throws {
        let place = try placement()
        for language in ["fi", "de", "fr"] {
            let plain = CaptionRasterizer().render(text: "Hello there", style: style(nil, highlight: .none), placement: place, canvas: canvas)
            let named = CaptionRasterizer().render(text: "Hello there", style: style(language, highlight: .none), placement: place, canvas: canvas)
            #expect(plain.frame == named.frame && plain.image.dataProvider?.data == named.image.dataProvider?.data)
        }
    }

    @Test func smallLettersFollowTheLanguage() {
        var turkish = style("tr")
        turkish.lowercase = true
        #expect(CaptionRasterizer.shown("IŞIK", style: turkish) == "ışık")
        turkish.language = nil
        #expect(CaptionRasterizer.shown("IS IT", style: turkish) == "is it")
    }

    @Test func aLongWordShrinksToFit() throws {
        let place = try placement(), room = min(CaptionStyle.default.maxWidth, place.box.width) * canvas.width
        let image = CaptionRasterizer().render(text: "Donaudampfschifffahrtsgesellschaft", style: style("de", highlight: .none), placement: place, canvas: canvas)
        #expect(image.frame.width <= room + 1 && image.frame.width > 0.95 * room)
    }
}
