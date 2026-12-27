import Foundation
import Testing
@testable import EditDayCore

@Suite struct PunchInTests {
    private func timeline(_ cuts: [Cut]) -> RenderTimeline {
        var p = Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "a.mov", duration: 90), Source(id: "b", mediaId: "b", path: "b.mov", duration: 90)])
        p.cuts = cuts
        return TimelineBuilder.build(project: p, words: nil, captions: nil, style: .default)
    }

    private func cut(_ id: String, _ from: Double, _ to: Double, _ scale: Double? = nil, source: String = "a") -> Cut {
        var cut = Cut(id: id, source: source, in: from, out: to)
        cut.punchIn = scale.map { PunchIn(scale: $0) }
        return cut
    }

    @Test func everyOtherJumpCutGoesCloser() {
        let cuts = [cut("c1", 0, 2), cut("c2", 3, 5), cut("c3", 6, 8), cut("c4", 9, 11)]
        #expect(timeline(cuts).alternatingPunchIns() == PunchPlan(closer: ["c2", "c4"], wide: ["c1", "c3"]))
        // A split is not a jump cut: both halves are equally close.
        #expect(timeline([cut("c1", 0, 2), cut("c2", 3, 4), cut("s", 4, 5), cut("c3", 6, 8)]).alternatingPunchIns().closer == ["c2", "s"])
        // Another recording starts as recorded, and so does what comes after it.
        #expect(timeline([cut("c1", 0, 2), cut("c2", 3, 4), cut("x", 0, 2, source: "b"), cut("y", 3, 4, source: "b"), cut("c3", 6, 8)]).alternatingPunchIns().closer == ["c2", "y"])
        // A transition is a change already.
        var joined = cuts
        joined[1].transition = ClipTransition(.dissolve)
        #expect(timeline(joined).alternatingPunchIns().closer == ["c3"])
        // After a gap there is no jump.
        var apart = cuts
        (apart[0].outputStart, apart[1].outputStart, apart[2].outputStart, apart[3].outputStart) = (0, 3, 5, 7)
        #expect(timeline(apart).alternatingPunchIns().closer == ["c3"])
    }

    @Test func ownZoomsFewPixelsAndASelectionAreRespected() {
        var cuts = [cut("c1", 0, 2), cut("c2", 3, 5), cut("c3", 6, 8), cut("c4", 9, 11)]
        cuts[1].zoomKeyframes = [ZoomKeyframe(sourceTime: 3, scale: 1.4)]
        #expect(timeline(cuts).alternatingPunchIns() == PunchPlan(closer: ["c3"], wide: ["c1", "c2", "c4"], zoomed: ["c2"]))
        cuts[1].zoomKeyframes = nil
        #expect(timeline(cuts).alternatingPunchIns(cannot: ["c1", "c2", "c3", "c4"]).closer.isEmpty)
        // Only the selected ones change, counted from the one before them.
        cuts[1].punchIn = PunchIn()
        #expect(timeline(cuts).alternatingPunchIns(["c3", "c4"]) == PunchPlan(closer: ["c4"], wide: ["c3"]))
        cuts[1].punchIn = nil
        #expect(timeline(cuts).alternatingPunchIns(["c3", "c4"]) == PunchPlan(closer: ["c3"], wide: ["c4"]))
    }

    @Test func bareJumpCutsAreFound() {
        let now = timeline([cut("c1", 0, 2), cut("c2", 3, 5, 1.12), cut("c4", 9, 11, 1.12), cut("s", 11, 12, 1.12), cut("c5", 20, 21)])
        #expect(now.jumpCuts.map(\.id) == ["c2", "c4", "c5"] && now.jumpCuts.filter(\.isBare).map(\.id) == ["c4"])
    }

    @Test func itStaysWithItsClipWhateverIsEdited() {
        let one = [cut("c1", 0, 10, 1.2)]
        // Cutting a part out of it, and putting it back.
        let two = CutEditor.removeOutputRange(4...5, cuts: one)
        #expect(two.count == 2 && two.allSatisfy { $0.punchIn?.scale == 1.2 })
        let back = CutEditor.insert(4...5, into: two, sourceId: "a")
        #expect(back.count == 1 && back[0].punchIn?.scale == 1.2 && back[0].out == 10)
        // Reversing keeps the place in the picture.
        var placed = one[0]
        placed.punchIn = PunchIn(scale: 1.2, x: 0.3, y: 0.4)
        #expect(ReverseClip.mirror(placed, source: "r", end: 20).punchIn == placed.punchIn)
        // Two clips that are not equally close stay two.
        #expect(!cut("c1", 0, 2).hasSameSettings(as: cut("c2", 2, 3, 1.2)))
        // Its own zoom keys win, and it comes back without them.
        placed.zoomKeyframes = [ZoomKeyframe(sourceTime: 1, scale: 1)]
        #expect(timeline([placed]).segments[0].punchIn == nil)
        placed.zoomKeyframes = []
        #expect(timeline([placed]).segments[0].punchIn == placed.punchIn)
        placed.punchIn?.scale = .infinity
        #expect(timeline([placed]).segments[0].punchIn == nil)
    }

    @Test func theFaceKeepsItsPlaceAndThePictureFillsTheFrame() throws {
        let tall = 9.0 / 16
        #expect(ClipFraming.view(face: nil, punch: nil, pictureAspect: tall, frameAspect: tall) == nil)
        var cases: [(Double, (Double, Double), Double, PicturePoint?)] = []
        for aspect in [tall, 16.0 / 9, 1] {
            for anchor in [(0.5, 0.3), (0.05, 0.05), (0.98, 0.9), (0.4, 0.6)] {
                for scale in [1.05, 1.12, 1.5] {
                    cases += [nil, PicturePoint(x: 0.3, y: 0.5), PicturePoint(x: 1, y: 0)].map { (aspect, anchor, scale, $0) }
                }
            }
        }
        for (aspect, anchor, scale, face) in cases {
            let wide = try #require(ClipFraming.view(face: face ?? PicturePoint(x: 0.5, y: 0.5), punch: nil, pictureAspect: aspect, frameAspect: tall))
            let near = try #require(ClipFraming.view(face: face, punch: PunchIn(scale: scale, x: anchor.0, y: anchor.1), pictureAspect: aspect, frameAspect: tall))
            #expect(near.zoom == scale)
            let clamped = near.clamped(pictureAspect: aspect, frameAspect: tall)
            #expect(abs(clamped.x - near.x) < 1e-9 && abs(clamped.y - near.y) < 1e-9, "never past the picture")
            // Where the face is in the frame, before and after, when it is in the frame at all.
            let size = wide.visible(pictureAspect: aspect, frameAspect: tall)
            let before = (anchor.1 - wide.y) / size.height, after = (anchor.1 - near.y) / size.height * scale
            if abs(before) <= 0.5 { #expect(abs(before - after) < 1e-9) }
            if face == nil {
                let across = (anchor.0 - wide.x) / size.width
                if abs(across) <= 0.5 { #expect(abs(across - (anchor.0 - near.x) / size.width * scale) < 1e-9) }
            }
        }
    }

    @Test func itStaysSharp() {
        let video = (width: 1080.0, height: 1920.0)
        #expect(PunchIn.closest(picture: (1080, 1920), video: video) == 1.5)
        #expect(PunchIn.closest(picture: (2160, 3840), video: video) == 1.5)
        #expect(abs(PunchIn.closest(picture: (1920, 1080), video: video) - 1.125) < 1e-9)
        #expect(PunchIn.closest(picture: (1280, 720), video: video) < 1)
        #expect(PunchIn.closest(picture: (1920, 1080), video: video, steadied: 1.1) < PunchIn.range.lowerBound)
    }

    @Test func oldProjectsRoundTripAndUnknownFieldsStay() throws {
        func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
        let old = #"{"id":"c1","source":"a","in":0,"out":2}"#
        #expect(try json(String(decoding: JSONEncoder().encode(JSONDecoder().decode(Cut.self, from: Data(old.utf8))), as: UTF8.self)) == json(old))
        let new = #"{"id":"c1","source":"a","in":0,"out":2,"punchIn":{"scale":1.2,"x":0.4,"ease":true}}"#
        let cut = try JSONDecoder().decode(Cut.self, from: Data(new.utf8))
        #expect(cut.punchIn == PunchIn(scale: 1.2, x: 0.4, extras: ["ease": .bool(true)]))
        #expect(try json(String(decoding: JSONEncoder().encode(cut), as: UTF8.self)) == json(new))
        #expect(try JSONDecoder().decode(PunchIn.self, from: Data("{}".utf8)) == PunchIn())
    }
}
