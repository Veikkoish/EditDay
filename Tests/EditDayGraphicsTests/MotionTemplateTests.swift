import CoreVideo
import EditDayCore
import Foundation
import JavaScriptCore
import Testing
@testable import EditDayGraphics

/// Layout guard for the seven bundled templates: rendered with `backdrop: none` at 270×480, everything a template ever
/// draws must stay inside `SafeArea.motionBox` (so also out of the caption band and the platforms' right columns).
@Suite(.serialized, .timeLimit(.minutes(3))) @MainActor
struct MotionTemplateTests {
    struct Sample: Sendable, CustomTestStringConvertible {
        let name: String
        let values: JSONValue
        var testDescription: String { name + (values.objectValue?["position"]?.stringValue.map { " \($0)" } ?? "") }
    }

    nonisolated static func strings(_ items: [String]) -> JSONValue { .array(items.map { .string($0) }) }

    /// Long-ish values, so the text fitting is exercised too.
    nonisolated static let samples: [Sample] = [
        Sample(name: "challenge-response", values: .object([:])),
        Sample(name: "counter", values: .object(["note": .string("2¹²⁸ keys ÷ 2×10¹⁸ guesses/s")])),
        Sample(name: "equation-build", values: .object([
            "title": .string("a title that is so much longer than usual that it has to wrap"),
            "terms": strings(["random number", "+", "a secret key that is long", "→", "response"]),
            "note": .string("a note under the equation that needs to shrink to fit")])),
        Sample(name: "transfer", values: .object([
            "title": .string("over the air"), "from": .string("your phone"), "to": .string("the network"),
            "fromIcon": .string("phone"), "toIcon": .string("tower"), "item": .string("a fairly long travelling item"),
            "result": .string("and a result line that is also fairly long")])),
        Sample(name: "labeled-diagram", values: .object([
            "title": .string("the SIM"), "icon": .string("chip"),
            "labels": strings(["stores Ki", "Ki never leaves", "a label that is much longer than the box", "four"])])),
        Sample(name: "text-card", values: .object([
            "text": .string("A very long title that has to wrap over several lines and still stay inside the box"),
            "size": .int(160), "position": .string("top"), "box": .bool(true)])),
        Sample(name: "text-card", values: .object(["text": .string("Lower third"), "position": .string("lower-third")])),
        Sample(name: "timeline", values: .object([
            "title": .string("same idea"),
            "events": .array([("1980s", "designed"), ("1991", "first GSM call"), ("2016", "eSIM"), ("today", "still works, unchanged")]
                .map { .object(["when": .string($0.0), "what": .string($0.1)]) })])),
    ]

    @Test(arguments: samples) func contentStaysInsideTheMotionBox(_ sample: Sample) async throws {
        let platforms = try PlatformLoader.loadAll()
        let style = CaptionStyle.default
        let box = SafeArea.motionBox(captionPlacement: SafeArea.captionPlacement(style: style, platforms: platforms),
                                     style: style, platforms: platforms)
        let dir = try MotionRendererTests.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("t.mov")
        let w = 270, h = 480
        let spec = MotionSpec(template: sample.name, values: sample.values, safeBox: box, backdrop: .none,
                              width: w, height: h, fps: 10, duration: 5)
        _ = try await WebKitMotionRenderer().render(spec, to: out, progress: nil)

        // Bounding box of A > 16, over every frame (scenes and moving items included) and for the final frame alone.
        var minX = w, minY = h, maxX = -1, maxY = -1, last = 0
        let source = try await AlphaClipReader.Source.load(out)
        let frames = try AlphaClipReader.decode(source) { _, buffer in
            last = 0
            _ = PixelFrames.withView(buffer) { v in
                for y in 0..<h {
                    for x in 0..<w where v.rgba(x, y).a > 16 {
                        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                        last += 1
                    }
                }
            }
        }
        #expect(frames == 50)
        #expect(last > 100, "the final frame must show content")
        let slack = 2.0
        #expect(Double(minX) >= box.x * Double(w) - slack)
        #expect(Double(maxX) <= box.maxX * Double(w) + slack, "right columns")
        #expect(Double(minY) >= box.y * Double(h) - slack)
        #expect(Double(maxY) <= box.maxY * Double(h) + slack, "caption band")
    }

    /// Every look setting reaches the picture: a green text, a blue accent and thick red lines.
    @Test func theSharedLookSettingsAreDrawn() async throws {
        let dir = try MotionRendererTests.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func amounts(_ look: [String: JSONValue]) async throws -> (red: Int, green: Int, blue: Int) {
            let out = dir.appendingPathComponent(UUID().uuidString + ".mov")
            let values = ["title": .string("title"), "icon": .string("tower"), "labels": Self.strings(["one", "two"])].merging(look) { $1 }
            let spec = MotionSpec(template: "labeled-diagram", values: .object(values), safeBox: .full, backdrop: .none,
                                  width: 270, height: 480, fps: 3, duration: 2)
            _ = try await WebKitMotionRenderer().render(spec, to: out, progress: nil)
            var frame = 0, red = 0, green = 0, blue = 0
            _ = try AlphaClipReader.decode(try await AlphaClipReader.Source.load(out)) { _, buffer in
                frame += 1
                guard frame == 6 else { return }
                _ = PixelFrames.withView(buffer) { v in
                    for y in 0..<480 { for x in 0..<270 {
                        let p = v.rgba(x, y)
                        guard p.a > 200 else { continue }
                        if p.r > 150, p.g < 90, p.b < 90 { red += 1 }
                        if p.g > 100, p.r < 90, p.b < 90 { green += 1 }
                        if p.b > 150, p.r < 90, p.g < 90 { blue += 1 }
                    } }
                }
            }
            return (red, green, blue)
        }
        let look: [String: JSONValue] = ["color": .string("#00FF00"), "accentColor": .string("#0000FF"), "lineColor": .string("#FF0000")]
        let thin = try await amounts(look), thick = try await amounts(look.merging(["lineWidth": .int(20)]) { $1 })
        #expect(thin.red > 50 && thin.green > 50 && thin.blue > 50, "\(thin)")
        #expect(thick.red > thin.red * 3 / 2, "\(thin) \(thick)")
    }

    /// It used to round to whole thousands and millions, and showed "5" for anything below 1.
    @Test func theCounterLandsOnTheNumberItWasGiven() throws {
        let page = try String(contentsOf: #require(MotionRenderers.templatesDirectory).appendingPathComponent("counter.html"), encoding: .utf8)
        let start = try #require(page.range(of: "const END_VALUE ="))
        let end = try #require(page.range(of: "// One size for every unit"))
        let script = page[start.lowerBound..<end.lowerBound]
        func shown(_ to: Double) throws -> String {
            let js = try #require(JSContext())
            let value = js.evaluateScript("(() => { const V = { to: \(to) }; \(script); return parts(TO).join(' '); })()")
            #expect(js.exception == nil)
            return try #require(value?.toString())
        }
        for (to, text) in [(5e12, "5 trillion years"), (50_000, "50 thousand years"), (1500, "1,500 years"), (1_500_000, "1.5 million years"),
                           (1_250_000_000, "1.25 billion years"), (7.999e12, "8 trillion years"), (85, "85 years"), (4.5, "4.5 years"),
                           (0.25, "0.25 years"), (0, "0 years"), (-3.75, "−3.75 years"),
                           (-50_000, "−50 thousand years"), (-2_500_000, "−2.5 million years"), (-1_234_567.891, "−1.23 million years")] {
            #expect(try shown(to) == text)
        }
    }

    /// A long counter of kilowatt-hours opened with "try a key, wrong → try another".
    @Test func onlyCountersAboutGuessingOpenWithGuesses() throws {
        let page = try String(contentsOf: #require(MotionRenderers.templatesDirectory).appendingPathComponent("counter.html"), encoding: .utf8)
        let start = try #require(page.range(of: "const GUESSES ="))
        let end = try #require(page.range(of: "const END_VALUE ="))
        let script = page[start.lowerBound..<end.lowerBound]
        for (values, guesses) in [("{}", true), ("{ to: 5e9 }", true), ("{ unit: 'years' }", true), ("{ unit: 'kWh' }", false), ("{ unit: '' }", false),
                                  ("{ unit: 'days', tryLabel: 'try a code' }", true)] {
            let js = try #require(JSContext())
            let value = js.evaluateScript("(() => { const V = \(values), cue = () => 5.25; \(script); return T0 > 0.8; })()")
            #expect(js.exception == nil)
            #expect(value?.toBool() == guesses, "\(values)")
        }
    }
}
