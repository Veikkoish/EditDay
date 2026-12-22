import Foundation
import Testing
@testable import EditDayCore

@Suite struct BlenderUseTests {
    private let recipe = BlenderRecipe(blend: "/tmp/a.blend", duration: 5)

    private func source(_ recipe: BlenderRecipe, seconds: Double) -> Source {
        Source(id: "b", mediaId: "sha256:0", path: "media/blender/a.mov", role: .broll, duration: seconds, blender: recipe)
    }

    private func overlay(offset: Double, assetIn: Double? = nil) -> Cutaway {
        var c = Cutaway(id: "c1", start: .t(0), end: .t(1), kind: .video, asset: "media/blender/a.mov",
                        params: assetIn.map { .object(["in": .number($0)]) })
        c.mediaOffset = offset
        c.lane = -1
        return c
    }

    private func timeline(_ c: Cutaway, seconds: Double) -> RenderTimeline {
        var t = RenderTimeline(width: 1080, height: 1920, fps: 30, segments: [], captions: [])
        t.cutaways = [.init(id: c.id, kind: "video", asset: c.asset ?? "", outputStart: 10, outputEnd: 10 + seconds,
                            lane: -1, mediaOffset: c.mediaOffset, isManual: true)]
        return t
    }

    @Test func oldProjectsLoadAndSaveWithoutTheField() throws {
        let old = #"{"duration":3,"id":"a","mediaId":"sha256:0","path":"media/a.mp4","role":"talent","rotation":0}"#
        let source = try JSONDecoder().decode(Source.self, from: Data(old.utf8))
        #expect(source.blender == nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let saved = String(decoding: try encoder.encode(source), as: UTF8.self)
        #expect(saved == old)
    }

    @Test func recipeRoundTripsWithUnknownFields() throws {
        var r = BlenderRecipe(blend: "blender/coils.blend", scene: "Main", subject: ["Lid"], shot: "custom", values: ["turn": 40],
                              script: "blender/coils.anim.py", duration: 4.5, quality: "final", samples: 16, step: 1, start: 0.5, end: 3)
        r.extras = ["later": "x"]
        let back = try JSONDecoder().decode(BlenderRecipe.self, from: JSONEncoder().encode(r))
        #expect(back == r)
    }

    @Test func sameShotIgnoresQualityAndPart() {
        var final = recipe
        final.quality = "final"; final.samples = 16; final.step = 1; final.start = 1; final.end = 2; final.hash = "x"
        #expect(final.isSameShot(as: recipe))
        final.values["turn"] = 90
        #expect(!final.isSameShot(as: recipe))
    }

    @Test func aRoundingErrorDoesNotAskForAnotherFrame() {
        var part = recipe
        (part.start, part.end) = (0.5, 3.3)
        // Exactly the frames the file holds, give or take what adding seconds does to the last digit.
        let use = BlenderUse(range: 0.0...(3.3 - 0.5 + 1e-9), loops: false, firstKey: nil)
        #expect(BlenderUse.frames(for: [use], recipe: part, fps: 30, handles: 0) == part.frames(fps: 30))
        let early = BlenderUse(range: -1e-9...1, loops: false, firstKey: nil)
        #expect(BlenderUse.frames(for: [early], recipe: part, fps: 30, handles: 0).lowerBound == 15)
    }

    @Test func rendersTheUsedPartWithHandles() {
        let c = overlay(offset: 1.5)
        var p = Project.new(id: "p", title: "p")
        p.cutaways = [c]
        let uses = BlenderUse.all(of: source(recipe, seconds: 5), project: p, timeline: timeline(c, seconds: 2))
        #expect(uses == [BlenderUse(range: 1.5...3.5, loops: false, firstKey: nil)])
        #expect(BlenderUse.frames(for: uses, recipe: recipe, fps: 30) == 30..<120)
        #expect(BlenderUse.frames(for: [], recipe: recipe, fps: 30) == 0..<150)
        let looping = BlenderUse.all(of: source(recipe, seconds: 5), project: p, timeline: timeline(c, seconds: 6))
        #expect(BlenderUse.frames(for: looping, recipe: recipe, fps: 30) == 0..<150)
        // A second render of a file that already starts at 1 s counts from the shot, not from the file.
        var part = recipe
        part.start = 1; part.end = 4
        #expect(BlenderUse.frames(for: [BlenderUse(range: 0.5...2.5, loops: false, firstKey: nil)], recipe: part, fps: 30) == 30..<120)
    }

    @Test func aKeyBeforeTheTrimKeepsTheFramesItNeeds() {
        var c = overlay(offset: 2)
        c.transformKeyframes = [.init(time: 0.2, transform: .init()), .init(time: 3, transform: .init(scale: 2))]
        var p = Project.new(id: "p", title: "p")
        p.cutaways = [c]
        let uses = BlenderUse.all(of: source(recipe, seconds: 5), project: p, timeline: timeline(c, seconds: 2))
        #expect(BlenderUse.frames(for: uses, recipe: recipe, fps: 30).lowerBound == 6)
    }

    @Test func overlayShowsTheSameMomentInTheNewFile() throws {
        var c = overlay(offset: 1.5, assetIn: 0.25)
        c.highlights = [PictureHighlight(id: "h1", shape: .ellipse, rect: .init(x: 0, y: 0, width: 0.5, height: 0.5), start: 2, end: 3)]
        c.camera = [.init(time: 1.5, view: .init()), .init(time: 3, view: .init(zoom: 2))]
        let moved = try #require(c.movedToFile(startingLater: 1))
        #expect(abs(BlenderUse.position(moved) - 0.75) < 1e-9)
        // The mark was 2.25 s into the old file, so it is 1.25 s into the new one.
        let mark = try #require(moved.highlights?.first)
        #expect(abs(BlenderUse.assetIn(moved) + mark.start - 1.25) < 1e-9 && abs((mark.end ?? 0) - mark.start - 1) < 1e-9)
        #expect(abs((moved.camera?.last?.time ?? 0) + BlenderUse.assetIn(moved) - 2.25) < 1e-9)
        let back = try #require(moved.movedToFile(startingLater: -1))
        #expect(abs(BlenderUse.position(back) - BlenderUse.position(c)) < 1e-9)
        #expect(c.movedToFile(startingLater: 2) == nil)
        #expect(c.movedToFile(startingLater: 0) == c)
    }

    @Test func keysBeforeTheNewStartKeepTheirValueThere() throws {
        var c = overlay(offset: 2)
        c.transformKeyframes = [.init(time: 0, transform: .init(scale: 1), interpolation: .linear), .init(time: 2, transform: .init(scale: 3))]
        let keys = try #require(c.movedToFile(startingLater: 1)?.transformKeyframes)
        #expect(keys.map(\.time) == [0, 1] && abs(keys[0].transform.scale - 2) < 1e-9)
        let valid = keys.filter(\.isValid)
        #expect(valid.count == 2)
    }

    @Test func cutMovesWithItsZoom() throws {
        var cut = Cut(id: "c1", source: "b", in: 2, out: 4)
        cut.zoomKeyframes = [ZoomKeyframe(sourceTime: 2.5, scale: 2)]
        let moved = try #require(cut.movedToFile(startingLater: 1.5))
        #expect(moved.in == 0.5 && moved.out == 2.5 && moved.zoomKeyframes?.first?.sourceTime == 1)
        #expect(cut.movedToFile(startingLater: 3) == nil)
    }
}
