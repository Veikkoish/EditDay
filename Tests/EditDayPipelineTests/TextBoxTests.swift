import AVFoundation
import CoreGraphics
import CryptoKit
import EditDayCore
import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline

/// The box of a text card: where it is, how wide, and that cards from before are drawn as they were.
@Suite(.heavyMedia) struct TextBoxTests {
    private static let sentence = "A longer title that has to wrap over a few lines"

    private static func inputs(_ width: Int = 1080, _ height: Int = 1920) async throws -> (RenderInputs, SessionFixture) {
        let f = try OverlayAnimationTests.fixture()
        try f.store.mutate(command: "shape") { $0.format.width = width; $0.format.height = height; return "x" }
        return (try await ProjectSession.open(f.dir, watch: false).content.inputs, f)
    }

    private static func card(_ params: JSONValue, _ change: (inout Cutaway) -> Void = { _ in }) -> Cutaway {
        var c = Cutaway(id: "m", start: .t(1), end: .t(2), kind: .motion, params: params)
        c.manualRange = 1...2
        change(&c)
        return c
    }

    private static func params(_ text: String = "Hello", _ values: [String: JSONValue] = [:], backdrop: String = "none") -> JSONValue {
        let all: [String: JSONValue] = ["text": .string(text), "size": .number(80), "box": .bool(false)]
        return .object(["template": .string("text-card"), "backdrop": .string(backdrop), "values": .object(all.merging(values) { _, new in new })])
    }

    private static func piece(_ c: Cutaway, _ inputs: RenderInputs, _ f: SessionFixture) throws -> MotionPiece {
        try MotionPieces.resolve(c, inputs: inputs, projectDir: f.dir, templates: MotionRenderers.templatesDirectory, backend: "test")
    }

    /// Columns and rows with anything in them, as fractions, and how much there is in all.
    private static func ink(_ image: CGImage) throws -> (rect: NormalizedRect, sum: Double) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        try px.withUnsafeMutableBytes { bytes in
            let c = try #require(CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var (left, right, top, bottom, sum) = (w, -1, h, -1, 0.0)
        for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 40 {
            left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y); sum += Double(px[(y * w + x) * 4 + 3])
        } }
        try #require(right >= left)
        return (NormalizedRect(x: Double(left) / Double(w), y: Double(top) / Double(h), width: Double(right - left + 1) / Double(w),
                               height: Double(bottom - top + 1) / Double(h)), sum)
    }

    // MARK: - Cards from before

    @Test func oldCardsKeepTheirPageAndTheirDrawing() async throws {
        let (inputs, f) = try await Self.inputs()
        let templates = try #require(MotionRenderers.templatesDirectory)
        let page = try Data(contentsOf: templates.appendingPathComponent("text-card.html"))
        // Its bytes are in the cache names, so any change draws every old card again.
        #expect(SHA256.hash(data: page).map { String(format: "%02x", $0) }.joined() == "91e98b0605fdf60b252d0e010efecc553bc3528bdf098173fb9422858333b8f7")
        let old = try Self.piece(Self.card(Self.params()), inputs, f)
        #expect(old.spec.page == nil && old.spec.skipStart == nil && old.spec.skipEnd == nil)
        #expect(Set(try #require(old.spec.values.objectValue).keys) == ["text", "size", "box"])
        #expect(!String(decoding: try JSONEncoder().encode(old.spec), as: UTF8.self).contains("page"))
    }

    @Test func anOldProjectIsReadAndWrittenAsItWas() throws {
        let json = #"""
            {"asset":"assets/motion/5b12d17f8f95.mov","end":{"t":3},"id":"c3","kind":"motion","manualRange":[0,3.5],
            "params":{"backdrop":"none","duration":3.5,"hash":"5b12d17f8f95","template":"text-card","values":{"box":false,"size":65.6,"text":"CAD"}},
            "placement":"full","start":{"t":0},"transform":{"opacity":1,"scale":0.98,"x":0.05,"y":-0.16}}
            """#
        let card = try JSONDecoder().decode(Cutaway.self, from: Data(json.utf8))
        #expect(TextCard.hasSoftEnd(card, .in) && TextCard.hasSoftEnd(card, .out))
        let before = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(card)) == before)
        var new = card
        new.params = TextCard.setting(new.params, "width", .number(55))
        TextCard.setPlain(&new, .in)
        #expect(try JSONDecoder().decode(Cutaway.self, from: JSONEncoder().encode(new)) == new)
        #expect(!TextCard.hasSoftEnd(new, .in) && TextCard.hasSoftEnd(new, .out))
    }

    /// Giving an old card a width or an alignment changes only that: its place and its letters stay, also when they had been shrunk to fit.
    @MainActor @Test(arguments: [80.0, 300.0]) func anOldCardWithAWidthStaysWhereItWas(size: Double) async throws {
        let (inputs, f) = try await Self.inputs(), still = MotionStill()
        defer { still.close() }
        func rect(_ values: [String: JSONValue]) async throws -> (NormalizedRect, Double) {
            let c = Self.card(Self.params(Self.sentence, values.merging(["size": .number(size)]) { a, _ in a }))
            let picture = try await still.draw(Self.piece(c, inputs, f).renderSpec), ink = try Self.ink(picture.image)
            return (ink.rect, ink.sum)
        }
        let old = try await rect([:]), same = try await rect(["align": .string("center")])
        #expect(abs(old.0.x - same.0.x) < 0.002 && abs(old.0.y - same.0.y) < 0.002 && abs(old.0.width - same.0.width) < 0.002 && abs(old.0.height - same.0.height) < 0.002)
        let narrow = try await rect(["width": .number(size > 100 ? 60 : 40)])
        #expect(narrow.0.width < old.0.width)
        // The same letters in other lines: as much ink as before.
        #expect(abs(narrow.1 / old.1 - 1) < 0.03, "\(narrow.1) \(old.1)")
    }

    // MARK: - Background and outline

    /// One color for each point, given in fractions of the picture: red, green, blue, alpha, premultiplied.
    private static func pixels(_ image: CGImage, _ points: [(Double, Double)]) throws -> [[Int]] {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        try px.withUnsafeMutableBytes { bytes in
            let c = try #require(CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return points.map { x, y in (0..<4).map { Int(px[(Int(y * Double(h)) * w + Int(x * Double(w))) * 4 + $0]) } }
    }

    @MainActor @Test(arguments: [true, false]) func whatIsNotChosenIsDrawnAsBefore(box: Bool) async throws {
        let (inputs, f) = try await Self.inputs(), still = MotionStill()
        defer { still.close() }
        let asBefore: [String: JSONValue] = ["boxColor": "#0A0A0C", "boxOpacity": 72, "boxRadius": 35, "boxPadding": 50,
                                             "outlineWidth": .number(box ? 0 : 9), "outlineColor": "#111111"]
        func data(_ values: [String: JSONValue]) async throws -> Data {
            let c = Self.card(TextCard.fresh(Self.params(Self.sentence, values.merging(["box": .bool(box)]) { a, _ in a }), inputs: inputs))
            return try #require(try await still.draw(Self.piece(c, inputs, f).renderSpec).image.dataProvider?.data) as Data
        }
        let plain = try await data([:])
        #expect(try await data(asBefore) == plain)
        #expect(try await data(["outlineWidth": 4]) != plain)
        // The page of the oldest cards draws the same look.
        let old = try await still.draw(Self.piece(Self.card(Self.params("Hi", ["box": .bool(box)])), inputs, f).renderSpec)
        let now = try await still.draw(Self.piece(Self.card(Self.params("Hi", ["box": .bool(box), "boxRadius": 35])), inputs, f).renderSpec)
        let (a, b) = (try Self.ink(old.image), try Self.ink(now.image))
        #expect(abs(a.rect.x - b.rect.x) < 0.002 && abs(a.rect.height - b.rect.height) < 0.002 && abs(a.sum / b.sum - 1) < 0.01)
    }

    @MainActor @Test func theBoxTakesAColorAnOpacityAPaddingAndAnOutline() async throws {
        let (inputs, f) = try await Self.inputs(), still = MotionStill()
        defer { still.close() }
        func draw(_ values: [String: JSONValue]) async throws -> MotionStill.Picture {
            let c = Self.card(TextCard.fresh(Self.params("Hi", values.merging(["box": true]) { a, _ in a }), inputs: inputs))
            return try await still.draw(Self.piece(c, inputs, f).renderSpec)
        }
        let red = try await draw(["boxColor": "#FF0000", "boxOpacity": 100, "boxRadius": 0]), box = try #require(red.text)
        // Just inside the corner, which is square now.
        let corner = (box.x + 0.004, box.y + 0.003)
        let solid = try Self.pixels(red.image, [corner])[0]
        #expect(solid[0] > 225 && solid[1] < 60 && solid[2] < 60 && solid[3] == 255, "\(solid)")
        let half = try Self.pixels(try await draw(["boxColor": "red", "boxOpacity": 50, "boxRadius": 0]).image, [corner])[0]
        #expect(abs(half[3] - 128) < 4, "\(half)")
        let round = try Self.pixels(try await draw(["boxOpacity": 100, "boxRadius": 100]).image, [corner])[0]
        #expect(round[3] < 20, "\(round)")
        let wide = try #require(try await draw(["boxPadding": 100]).text), none = try #require(try await draw(["boxPadding": 0]).text)
        #expect(wide.width > box.width && wide.height > box.height && none.width < box.width && none.height < box.height)
        // The letters stay in the middle.
        #expect(abs(wide.x + wide.width / 2 - 0.5) < 0.002 && abs(none.x + none.width / 2 - 0.5) < 0.002)
        // An outline outside the box's color shows that both can be there.
        let both = try Self.ink(try await draw(["boxOpacity": 0, "outlineWidth": 20, "outlineColor": "#00FF00"]).image)
        let letters = try Self.ink(try await draw(["boxOpacity": 0]).image)
        #expect(both.sum > letters.sum * 1.1 && both.rect.width > letters.rect.width)
    }

    /// Only what the older page cannot draw moves a card to the newer one.
    @Test func theLookOfAnOldCardDecidesItsPage() async throws {
        let (inputs, f) = try await Self.inputs()
        #expect(try Self.piece(Self.card(Self.params("Hi", ["box": true])), inputs, f).spec.page == nil)
        for (name, value) in ["boxColor": "#FFFFFF", "boxOpacity": 40, "boxRadius": 0, "boxPadding": 10, "outlineWidth": 0, "outlineColor": "#FFFFFF"] as [String: JSONValue] {
            #expect(try Self.piece(Self.card(Self.params("Hi", [name: value])), inputs, f).spec.page == "text-box", "\(name)")
        }
        #expect(TextCard.outlineWidth(["box": true]) == 0 && TextCard.outlineWidth(["box": false]) == 9 && TextCard.outlineWidth(["box": true, "outlineWidth": 3]) == 3)
    }

    // MARK: - Typing

    private static func typed(_ inputs: RenderInputs, _ values: [String: JSONValue] = [:], seconds: Double = 1, _ change: (inout Cutaway) -> Void = { _ in }) -> Cutaway {
        card(TextCard.fresh(params(sentence, values), inputs: inputs)) {
            $0.animateIn = OverlayAnimation(.type, seconds: seconds)
            $0.manualRange = 1...3
            change(&$0)
        }
    }

    private static func values(_ piece: MotionPiece) -> (start: Double?, seconds: Double?) {
        (piece.renderSpec.values["typeStart"]?.doubleValue, piece.renderSpec.values["typeSeconds"]?.doubleValue)
    }

    @Test func typingFollowsTheClip() async throws {
        let (inputs, f) = try await Self.inputs()
        let plain = try Self.piece(Self.typed(inputs) { $0.animateIn = nil }, inputs, f), typed = try Self.piece(Self.typed(inputs), inputs, f)
        #expect(plain.hash != typed.hash && Self.values(plain).seconds == nil)
        // From the first frame: the page's own time begins before the movie.
        #expect(Self.values(typed) == (0.3, 1) && typed.spec.skipStart == 0.3 && typed.spec.page == "text-box")
        // Trimmed on the left it still begins with the first letter; made too short it types faster.
        #expect(Self.values(try Self.piece(Self.typed(inputs) { $0.motionRange = 1...3; $0.manualRange = 1.5...3; $0.mediaOffset = 0.5 }, inputs, f)) == (0.8, 1))
        #expect(Self.values(try Self.piece(Self.typed(inputs) { $0.motionRange = 1...3; $0.manualRange = 1...1.5 }, inputs, f)).seconds == 0.5)
        // The oldest cards can be typed too. Nothing else can.
        #expect(try Self.piece(Self.card(Self.params()) { $0.animateIn = OverlayAnimation(.type) }, inputs, f).spec.page == "text-box")
        #expect(!TextCard.allows(.type, .out, on: Self.typed(inputs)) && !TextCard.allows(.type, .in, on: Cutaway(id: "p", start: .t(0), end: .t(1), kind: .photo)))
        await #expect(throws: PipelineError.self) { _ = try await AgentEdits(projectDir: f.dir).set("k1", [AgentField("animateIn=type")]) }
    }

    /// Letters come one after another where they stay, on every line, and the last frames are those of the text at rest.
    @MainActor @Test(arguments: [false, true]) func lettersComeWhereTheyStay(box: Bool) async throws {
        let (inputs, f) = try await Self.inputs(540, 960)
        func movie(_ card: Cutaway) async throws -> [CGImage] {
            let piece = try Self.piece(card, inputs, f), url = f.dir.appendingPathComponent("\(UUID().uuidString).mov")
            _ = try await WebKitMotionRenderer().render(piece.renderSpec, to: url, progress: nil)
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
            var out: [CGImage] = []
            for t in [0.0, 0.3, 0.6, 0.9, 1.2] { out.append(try await generator.image(at: CMTime(seconds: t + 0.005, preferredTimescale: 600)).image) }
            return out
        }
        let look: [String: JSONValue] = ["box": .bool(box), "width": 60]
        let typed = try await movie(Self.typed(inputs, look)), rest = try await movie(Self.typed(inputs, look) { $0.animateIn = nil })
        // Bright pixels are the letters' own.
        func letters(_ image: CGImage) throws -> Set<Int> {
            let w = image.width, h = image.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            try px.withUnsafeMutableBytes { bytes in
                let c = try #require(CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return Set((0..<w * h).filter { px[$0 * 4] > 200 })
        }
        let steps = try typed.map(letters), all = try letters(rest[4])
        #expect(!steps[0].isEmpty && steps[0].count * 10 < all.count, "\(steps.map(\.count)) of \(all.count)")
        for (a, b) in zip(steps, steps.dropFirst()) { #expect(a.count < b.count || b.count * 50 > all.count * 49) }
        // Compression moves a few pixels at the edges.
        for step in steps { #expect(step.subtracting(all).count * 50 < all.count) }
        #expect(steps[4].symmetricDifference(all).count * 50 < all.count)
        // The box is all there from the start, and nothing is left of the letters to come.
        if !box { #expect(try Self.ink(typed[0]).rect.width < Self.ink(rest[0]).rect.width / 4) }
    }

    /// In the preview, while a setting is changed, all of the text shows.
    @MainActor @Test func atRestATypedTextIsWhole() async throws {
        let (inputs, f) = try await Self.inputs(), still = MotionStill()
        defer { still.close() }
        let typed = try await still.draw(Self.piece(Self.typed(inputs), inputs, f).renderSpec)
        let plain = try await still.draw(Self.piece(Self.typed(inputs) { $0.animateIn = nil }, inputs, f).renderSpec)
        #expect(typed.text == plain.text && typed.image.dataProvider?.data == plain.image.dataProvider?.data)
    }

    // MARK: - New cards

    @MainActor @Test(arguments: [(1080, 1920), (1920, 1080), (1080, 1080)]) func aNewCardIsCenteredOnThePicture(width: Int, height: Int) async throws {
        let (inputs, f) = try await Self.inputs(width, height), still = MotionStill()
        defer { still.close() }
        for preset in TextCardPreset.all {
            let c = Self.card(TextCard.fresh(preset.params(text: preset.sample), inputs: inputs))
            let ink = try Self.ink(try await still.draw(Self.piece(c, inputs, f).renderSpec).image).rect
            #expect(abs(ink.x + ink.width / 2 - 0.5) < 0.012, "\(preset.name): \(ink.x + ink.width / 2)")
        }
    }

    @MainActor @Test func theWidthWrapsAndNeverResizes() async throws {
        let (inputs, f) = try await Self.inputs(), still = MotionStill()
        defer { still.close() }
        var sums: [Double] = [], heights: [Double] = []
        for width in [100.0, 60, 30] {
            let c = Self.card(TextCard.fresh(Self.params(Self.sentence, ["width": .number(width), "size": .number(110)]), inputs: inputs))
            let picture = try await still.draw(Self.piece(c, inputs, f).renderSpec), ink = try Self.ink(picture.image)
            let text = try #require(picture.text)
            #expect(text.width <= width / 100 + 1e-6)
            // The outline is that of the text: around the letters, and not much more.
            #expect(ink.rect.x > text.x - 0.012 && ink.rect.maxX < text.maxX + 0.012 && ink.rect.x < text.x + 0.012 && ink.rect.maxX > text.maxX - 0.012,
                    "\(text) \(ink.rect)")  // a space at the end of a line counted once
            #expect(ink.rect.y > text.y - 0.005 && ink.rect.maxY < text.maxY + 0.005 && ink.rect.height > text.height * 0.6)
            sums.append(ink.sum); heights.append(text.height)
        }
        #expect(heights[0] < heights[1] && heights[1] < heights[2])
        // Lines above each other cover each other's outlines a little.
        #expect(sums.allSatisfy { abs($0 / sums[0] - 1) < 0.06 }, "\(sums)")
    }

    @MainActor @Test func alignmentPutsTheTextAtThatEdgeOfTheBox() async throws {
        let (inputs, f) = try await Self.inputs(), still = MotionStill()
        defer { still.close() }
        for (align, edge) in [("left", 0.2), ("right", 0.8), ("center", 0.5)] {
            let c = Self.card(TextCard.fresh(Self.params("Hi", ["width": .number(60), "align": .string(align)]), inputs: inputs))
            let text = try #require(try await still.draw(Self.piece(c, inputs, f).renderSpec).text)
            let place = align == "left" ? text.x : align == "right" ? text.maxX : text.x + text.width / 2
            #expect(abs(place - edge) < 0.002, "\(align): \(place)")
        }
    }

    /// The preview draws the card as one picture, the export the whole movie, also larger. All break the lines in the same places.
    @MainActor @Test func previewAndExportWrapTheSame() async throws {
        let (inputs, f) = try await Self.inputs(540, 960), still = MotionStill()
        defer { still.close() }
        for font in ["rounded", "sans", "serif", "mono"] {
            let c = Self.card(TextCard.fresh(Self.params(Self.sentence, ["width": .number(47), "font": .string(font)]), inputs: inputs)) { $0.manualRange = 1...1.1 }
            var spec = try Self.piece(c, inputs, f).renderSpec
            let preview = try Self.ink(try await still.draw(spec).image).rect
            for scale in [nil, 2] {
                spec.scale = scale
                let image = try await Self.frames(spec, [0], in: f.dir)[0]
                let export = try Self.ink(image).rect
                #expect(abs(export.x - preview.x) < 0.006 && abs(export.width - preview.width) < 0.008 && abs(export.height - preview.height) < 0.006, "\(font) \(export) \(preview)")
            }
        }
    }

    private static func frames(_ spec: MotionSpec, _ frames: [Int], in dir: URL) async throws -> [CGImage] {
        let url = dir.appendingPathComponent("card-\(UUID().uuidString).mov")
        _ = try await MotionRenderers.default().render(spec, to: url, progress: nil)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var out: [CGImage] = []
        for n in frames { out.append(try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image) }
        return out
    }

    // MARK: - None

    @Test(arguments: ["none", "scrim"]) func noneMeansThereFromTheFirstFrameToTheLast(backdrop: String) async throws {
        let (inputs, f) = try await Self.inputs(270, 480)
        func sums(_ params: JSONValue) async throws -> [Double] {
            let spec = try Self.piece(Self.card(params), inputs, f).renderSpec
            return try await Self.frames(spec, [0, 15, 29], in: f.dir).map { try Self.ink($0).sum }
        }
        let new = try await sums(TextCard.fresh(Self.params("Hello", backdrop: backdrop), inputs: inputs))
        #expect(abs(new[0] / new[1] - 1) < 0.02 && abs(new[2] / new[1] - 1) < 0.02, "\(new)")
        if backdrop == "none" {
            let spec = try Self.piece(Self.card(Self.params("Hello")), inputs, f).renderSpec
            let old = try await Self.frames(spec, [4, 15], in: f.dir).map { try Self.ink($0).sum }
            #expect(old[0] < old[1] * 0.8, "a card from before still fades in: \(old)")
        }
    }

    @Test func choosingNoneTakesAnOldCardsFadeAway() async throws {
        let (_, f) = try await Self.inputs()
        try f.store.mutate(command: "card") { $0.cutaways = [Self.card(Self.params())]; return "x" }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let base = await session.state().base
        let after = try await session.setOverlayAnimation(id: "m", .in, nil, expected: base)
        #expect(after.project.cutaways[0].params?["plainIn"] == .bool(true) && after.project.cutaways[0].params?["plainOut"] == nil)
        let again = await session.state().base
        await #expect(throws: PipelineError.self) { try await session.setOverlayAnimation(id: "m", .in, nil, expected: again) }
    }

    // MARK: - eday

    @Test func edaySetsWidthAlignmentAndNone() async throws {
        let (_, f) = try await Self.inputs(270, 480)
        try f.store.mutate(command: "card") { $0.cutaways = [Self.card(Self.params())]; return "x" }
        func settings() async throws -> [String: JSONValue] {
            try #require(try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == "m" }).settings
        }
        let old = try await settings()
        #expect(old["animateIn"]?.stringValue?.hasPrefix("soft") == true && old["values.align"] == .string("center") && old["values.width"]?.doubleValue ?? 0 > 60)
        _ = try await AgentEdits(projectDir: f.dir).set("m", [AgentField("values.width=45"), AgentField("values.align=left"), AgentField("animateIn=none"), AgentField("animateOut=none")])
        let card = try f.store.load().cutaways[0]
        #expect(card.params?["values"]?["width"]?.doubleValue == 45 && card.params?["values"]?["align"] == .string("left"))
        #expect(card.params?["plainIn"] == .bool(true) && card.params?["plainOut"] == .bool(true) && card.params?["centered"] == nil)
        let now = try await settings()
        #expect(now["animateIn"] == nil && now["values.width"]?.doubleValue == 45 && now["values.align"] == .string("left"))
        for bad in ["values.width=5", "values.width=140", "values.align=middle"] {
            await #expect(throws: PipelineError.self, "\(bad)") { try await AgentEdits(projectDir: f.dir).set("m", [AgentField(bad)]) }
        }
    }

    @Test func everyWayToMakeACardMakesANewOne() async throws {
        let (inputs, f) = try await Self.inputs(270, 480)
        let made = try await AgentEdits(projectDir: f.dir).addText("Hello", preset: "Title", at: 0)
        let added = try await MotionPipeline().add(.init(template: "text-card", at: 3.5, duration: 1, lane: 1, values: #"{"text":"Hi"}"#), paths: EditDayPaths(), projectDir: f.dir)
        let project = try f.store.load()
        for id in [made.id, added.id] {
            let card = try #require(project.cutaways.first { $0.id == id })
            #expect(card.params?["centered"] == .bool(true) && card.params?["values"]?["width"] != nil)
            #expect(!TextCard.hasSoftEnd(card, .in) && !TextCard.hasSoftEnd(card, .out))
        }
        // Far too much text gets a size that fits, once.
        let long = await TextCard.fitted(TextCard.fresh(Self.params(String(repeating: Self.sentence + " ", count: 8), ["size": .number(200)]), inputs: inputs), inputs: inputs, projectDir: f.dir)
        #expect(long["values"]?["size"]?.doubleValue ?? 200 < 120)
        #expect(TextCard.fresh(["template": "counter"], inputs: inputs) == ["template": "counter"])
    }

    // MARK: - Dragging and sizes

    @Test func draggingASideFollowsTheHand() {
        let text = NormalizedRect(x: 0.3, y: 0.4, width: 0.4, height: 0.1)
        func drag(_ align: String, _ side: TextBoxResize.Side, _ dx: Double, scale: Double = 1) -> TextBoxResize {
            TextBoxResize(text: text, box: .init(center: 0.5, width: 0.69, align: align), side: side, dx: dx, scale: scale)
        }
        // Centered: both sides, and nothing moves.
        #expect(abs(drag("center", .right, 0.05).width - 50.2) < 0.01 && drag("center", .right, 0.05).x == 0)
        #expect(abs(drag("center", .left, 0.05).width - 30.2) < 0.01)
        // Left aligned: the left edge of the box is the text's, wherever the right one goes.
        for dx in [-0.1, 0, 0.1] {
            let r = drag("left", .right, dx)
            #expect(abs(0.5 + r.x - r.width / 200 - text.x) < 1e-4 && abs(r.width - (40.2 + dx * 100)) < 0.01)
            let l = drag("right", .left, dx)
            #expect(abs(0.5 + l.x + l.width / 200 - text.maxX) < 1e-4)
        }
        // A card drawn at half size needs twice the way.
        #expect(abs(drag("center", .right, 0.05, scale: 0.5).width - 60.2) < 0.01)
        #expect(drag("center", .right, 2).width == 100 && drag("center", .right, -2).width == 10)
    }

    @Test func aBoxDragIsOneStepAndMovesKeyframesToo() async throws {
        let (_, f) = try await Self.inputs()
        let keys = [OverlayKeyframe(time: 0, transform: OverlayTransform(x: 0.1)), OverlayKeyframe(time: 0.5, transform: OverlayTransform(x: 0.2, scale: 2))]
        try f.store.mutate(command: "card") { $0.cutaways = [Self.card(Self.params()) { $0.transformKeyframes = keys }]; return "x" }
        let session = try await ProjectSession.open(f.dir, watch: false), state = await session.state()
        let after = try await session.setTextBox(id: "m", params: TextCard.setting(state.content.inputs.project.cutaways[0].params, "width", .number(50)), movedBy: 0.05, expected: state.base)
        #expect(after.version == state.base.version + 1)
        let moved = try #require(after.project.cutaways[0].transformKeyframes)
        #expect(zip(moved, keys).allSatisfy { abs($0.transform.x - $1.transform.x - 0.05) < 1e-9 && $0.transform.scale == $1.transform.scale })
    }

    @Test func oneSizeCountsTheSavedScale() async throws {
        let (inputs, _) = try await Self.inputs()
        let c = Self.card(Self.params("Hi", ["size": .number(65.6)])) { $0.transform = OverlayTransform(x: 0.05, scale: 0.5) }
        #expect(abs(TextCard.shownSize(c) - 32.8) < 1e-9 && TextCard.size(shown: 32.8, c) == 65.6)
        #expect(TextCard.size(shown: 900, c) == 400)
        // 0 % is the middle: an old card says how far it is from there.
        let box = TextCard.box(c, inputs: inputs)
        #expect(abs(TextCard.offset(c, scale: 0.5, inputs: inputs) - (box.center - 0.5) * 0.5) < 1e-9)
        #expect(TextCard.offset(Self.card(TextCard.fresh(Self.params(), inputs: inputs)), scale: 1, inputs: inputs) == 0)
    }

    @Test func aCardTurnsAboutItsText() async throws {
        let (_, f) = try await Self.inputs()
        func pivot(_ position: String) async throws -> OverlayPivot {
            try f.store.mutate(command: "card") { p in
                p.cutaways = [Self.card(Self.params("Hi", ["position": .string(position)])) { $0.asset = "assets/m.mov"; $0.transform = OverlayTransform(rotation: 20) }]
                return "x"
            }
            let content = try await ProjectSession.open(f.dir, watch: false).content
            return try #require(content.timeline.cutaways.first?.pivot)
        }
        let top = try await pivot("top"), middle = try await pivot("center"), low = try await pivot("lower-third")
        #expect(top.y < middle.y && middle.y < low.y && top.y > 0 && low.y < 1)
        #expect(top.aspect == 9.0 / 16)
    }

    @Test func eachOverlayTakesARotation() async throws {
        let (_, f) = try await Self.inputs()
        try f.store.mutate(command: "card") { $0.cutaways = [Self.card(Self.params())]; return "x" }
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.set("m", [AgentField("rotation=-15")])
        #expect(try f.store.load().cutaways[0].transform?.rotation == -15)
        await #expect(throws: PipelineError.self) { _ = try await edits.set("m", [AgentField("rotation=400")]) }
    }
}
