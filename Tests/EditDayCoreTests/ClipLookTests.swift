import Foundation
import Testing
@testable import EditDayCore

/// Fades, place, turn and mirror of V1 clips.
@Suite struct ClipLookTests {
    static func cut(_ id: String = "c1", _ low: Double = 0, _ high: Double = 6) -> Cut {
        var cut = Cut(id: id, source: "a", in: low, out: high)
        cut.fades = ClipFades(fadeIn: 1, fadeOut: 2)
        cut.transform = OverlayTransform(x: 0.1, scale: 0.5)
        (cut.rotation, cut.flipX) = (5, true)
        return cut
    }
    static func project(_ cuts: [Cut] = [cut()]) -> Project {
        var p = Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "a.mov", duration: 30, hasAudio: true)])
        p.cuts = cuts
        return p
    }
    static func fades(_ p: Project) -> [[Double]] { p.cuts.map { [$0.fades?.fadeIn ?? 0, $0.fades?.fadeOut ?? 0] } }
    static func build(_ p: Project) -> RenderTimeline { TimelineBuilder.build(project: p, words: nil, captions: nil, style: .default) }

    // MARK: Data

    @Test func oldAndNewerProjectsRoundTrip() throws {
        func json(_ data: Data) throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: data) }
        let old = Data(#"{"id":"k1","source":"a","in":0,"out":4,"later":7}"#.utf8), cut = try JSONDecoder().decode(Cut.self, from: old)
        #expect(cut.transform == nil && cut.fades == nil && cut.rotation == nil && cut.flipX == nil && cut.orientation.isRest)
        #expect(try json(JSONEncoder().encode(cut)) == json(old), "saved as it was")
        let segment = Self.build(Self.project([cut])).segments[0]
        #expect(segment.transform == nil && segment.fades == nil && segment.orientation == nil && !segment.isNeverSeen)

        let newer = Data(#"""
            {"id":"k1","source":"a","in":0,"out":4,"rotation":450,"flipX":true,"flipY":false,
             "transform":{"x":0,"y":0.1,"scale":9,"opacity":1,"skew":3},"fades":{"fadeIn":1,"fadeOut":0,"curve":"soft"}}
            """#.utf8)
        let strange = try JSONDecoder().decode(Cut.self, from: newer), shown = Self.build(Self.project([strange])).segments[0]
        #expect(try json(JSONEncoder().encode(strange)) == json(newer), "nothing of a newer version is lost")
        #expect(shown.orientation == ClipOrientation(rotation: 90, flipX: true) && shown.transform == nil, "a place out of range is not used")
        #expect(shown.fades?.fadeIn == 1)
        // What moves on a split keeps the unknown parts too.
        #expect(strange.piece(last: false).fades?.extras == ["curve": .string("soft")] && strange.piece(first: false).fades == nil)
    }

    // MARK: Angles

    @Test func angles() {
        #expect([0, 90, -90, 180, -180, 270, 361, -450, .nan, 720].map(ClipOrientation.normalized) == [0, 90, -90, 180, 180, -90, 1, -90, 0, 0])
        var seen = ClipOrientation(rotation: 5)
        #expect((seen.quarter, seen.tilt) == (0, 5))
        seen = seen.turned(by: 90)
        #expect((seen.quarter, seen.tilt) == (90, 5))
        #expect((ClipOrientation(rotation: -178).quarter, ClipOrientation(rotation: -178).tilt) == (180, 2))
        // Four turns, or the same mirror twice, are nothing.
        #expect((0..<4).reduce(seen) { o, _ in o.turned(by: 90) } == seen)
        #expect(seen.mirrored(horizontally: true).mirrored(horizontally: true) == seen)
        // Both mirrors are half a turn.
        let both = ClipOrientation().mirrored(horizontally: true).mirrored(horizontally: false)
        #expect((both.flipX, both.flipY, both.rotation) == (true, true, 0))
    }

    @Test func mirroringKeepsALevelHorizon() {
        var cut = Cut(id: "c", source: "a", in: 0, out: 1)
        cut.rotation = 5
        #expect(ClipPictureChange(flipX: true).applied(to: cut).rotation == -5)
        #expect(ClipPictureChange(rotation: 5, flipX: true).applied(to: cut).rotation == 5, "asked for")
        let once = ClipPictureChange(flipY: true).applied(to: cut)
        #expect(ClipPictureChange(flipY: true).applied(to: once) == once, "saying it twice changes nothing")
        #expect(ClipPictureChange(turn: 90).applied(to: cut).rotation == 95)
        // Clips turned differently lean alike.
        cut.rotation = 92
        #expect(ClipPictureChange(tilt: -3).applied(to: cut).rotation == 87)
        cut.rotation = 5
        #expect(ClipPictureChange.reset.applied(to: Self.cut()).orientation.isRest && ClipPictureChange.reset.applied(to: Self.cut()).transform == nil)
        #expect(ClipPictureChange.reset.applied(to: Self.cut()).fades == Self.cut().fades)
        #expect(ClipPictureChange(fadeIn: 0, fadeOut: 0).applied(to: Self.cut()).fades == nil)
    }

    /// The turned frame never looks past the picture, whatever is asked for.
    @Test(arguments: [9.0 / 16, 16.0 / 9, 1, 0.4]) func aTurnedPictureFillsTheFrame(_ pictureAspect: Double) throws {
        for frameAspect in [9.0 / 16, 1, 16.0 / 9] {
            for angle in stride(from: -180.0, through: 180, by: 7.5) {
                for (n, punch) in [nil, PunchIn(scale: 1.3, x: 0.05, y: 0.9)].enumerated() {
                    for face in [nil, PicturePoint(x: 0.95, y: 0.1)] {
                        let o = ClipOrientation(rotation: angle, flipX: n == 1)
                        guard let view = ClipFraming.view(face: face, punch: punch, orientation: o, pictureAspect: pictureAspect, frameAspect: frameAspect) else { continue }
                        let scale = max(frameAspect / pictureAspect, 1) * view.zoom, a = angle * .pi / 180
                        for (dx, dy) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)] {
                            // The frame's corner, turned back and mirrored back into the picture.
                            let (x, y) = (dx * frameAspect / 2, dy / 2)
                            let back = (x: (x * cos(a) + y * sin(a)) * (view.flipX ? -1 : 1), y: -x * sin(a) + y * cos(a))
                            let at = (x: view.x + back.x / scale / pictureAspect, y: view.y + back.y / scale)
                            #expect(at.x > -1e-9 && at.x < 1 + 1e-9 && at.y > -1e-9 && at.y < 1 + 1e-9, "\(pictureAspect) in \(frameAspect) at \(angle)°: \(at)")
                        }
                    }
                }
            }
        }
    }

    @Test func aTurnEnlargesNoMoreThanItMust() throws {
        // A sideways recording fits a vertical video exactly when it is turned.
        let wide = ClipOrientation(rotation: 90).cover(picture: (1920, 1080), frame: (1080, 1920))
        #expect(wide.scale == 1 && wide.width == 1 && wide.height == 1)
        #expect(ClipOrientation(rotation: 180).cover(picture: (1080, 1920), frame: (1080, 1920)).scale == 1)
        #expect((1.05...1.16).contains(ClipOrientation(rotation: 5).cover(picture: (1080, 1920), frame: (1080, 1920)).scale))
        #expect(ClipFraming.view(face: nil, punch: nil, pictureAspect: 1, frameAspect: 0.5) == nil, "nothing set: drawn as always")
        // Turned, a horizontal 1080p recording has pixels to spare for a punch-in, and a vertical one has none.
        let video = (width: 1080.0, height: 1920.0)
        #expect(PunchIn.closest(picture: (1920, 1080), video: video, orientation: ClipOrientation(rotation: 90)) == 1.5)
        #expect(PunchIn.closest(picture: (1080, 1920), video: video, orientation: ClipOrientation(rotation: 90)) < 1.2)
    }

    /// The head sits above the middle of the frame as it is seen, also when the recording lies on its side or is mirrored.
    @Test func theFaceStaysAboveTheMiddleOfATurnedFrame() throws {
        func middle(_ o: ClipOrientation, width: Double, height: Double) throws -> PicturePoint {
            let track = FacePathTests.track(5, width: width, height: height) { _ in [FacePathTests.face(0.5, 0.5)] }
            return try #require(FacePath(track, frameAspect: 1, orientation: o)).center(at: 2)
        }
        let up = try middle(.init(), width: 1080, height: 1920)
        #expect(up.x == 0.5 && up.y > 0.55)
        #expect(abs(try middle(.init(flipY: true), width: 1080, height: 1920).y - (1 - up.y)) < 1e-9)
        #expect(abs(try middle(.init(rotation: 180), width: 1080, height: 1920).y - (1 - up.y)) < 1e-9)
        // Turned a quarter clockwise, down in the frame is right in the recording.
        let side = try middle(.init(rotation: 90), width: 1920, height: 1080)
        #expect(abs(side.x - up.y) < 1e-9 && side.y == 0.5, "\(side)")
        #expect(abs(try middle(.init(rotation: -90), width: 1920, height: 1080).x - (1 - up.y)) < 1e-9)
        #expect(abs(try middle(.init(rotation: 90, flipX: true), width: 1920, height: 1080).x - (1 - up.y)) < 1e-9)
    }

    // MARK: Editing

    @Test func aSplitFadesOnlyAtTheEnds() throws {
        var p = Self.project()
        #expect(try PrecisionPicture.apply(.split(.picture("c1"), 90), project: &p))
        #expect(Self.fades(p) == [[1, 0], [0, 2]])
        #expect(p.cuts.allSatisfy { $0.transform == Self.cut().transform && $0.orientation == Self.cut().orientation })
        #expect(try PrecisionPicture.apply(.split(.picture("c1"), 45), project: &p))
        #expect(Self.fades(p) == [[1, 0], [0, 0], [0, 2]])
        #expect(try PrecisionPicture.apply(.joinPictures(Set(p.cuts.map(\.id))), project: &p))
        #expect(p == Self.project(), "joined again as it was")
        // Clips that fade where they meet are two on purpose.
        var two = Self.project([Self.cut("c1", 0, 3), Self.cut("c2", 3, 6)])
        #expect(throws: (any Error).self) { try PrecisionPicture.apply(.joinPictures(["c1", "c2"]), project: &two) }
    }

    @Test func removedAndRestoredWordsLeaveTheFadesAlone() {
        let words = (0..<12).map { Word(text: "w\($0)", start: Double($0) * 0.5 + 0.1, end: Double($0) * 0.5 + 0.4) }
        let before = [Self.cut()], removed = CutEditor.removeWords(4...6, words: words, cuts: before, sourceId: "a", options: .default)
        #expect(removed.map { [$0.fades?.fadeIn ?? 0, $0.fades?.fadeOut ?? 0] } == [[1, 0], [0, 2]])
        let back = CutEditor.restoreWords(4...6, words: words, cuts: removed, sourceId: "a", sourceDuration: 30, options: .default)
        #expect(back == before)
        // Everything gone but the end: what comes back is turned like the rest, and does not fade in the middle.
        let end = CutEditor.removeWords(0...9, words: words, cuts: before, sourceId: "a", options: .default)
        #expect(end.count == 1 && end[0].fades == before[0].fades, "a shorter clip still fades at its ends")
        let some = CutEditor.restoreWords(2...3, words: words, cuts: end, sourceId: "a", sourceDuration: 30, options: .default)
        #expect(some.count == 2 && some[0].orientation == before[0].orientation && some[0].transform == before[0].transform && some[0].fades == nil)
    }

    @Test func insertingFootageSplitsWithoutAFade() throws {
        var p = Self.project()
        try PrecisionPicture.insert(Source(id: "b", mediaId: "b", path: "b.mov", duration: 1), into: &p, at: 3)
        #expect(Self.fades(p) == [[1, 0], [0, 0], [0, 2]])
    }

    @Test func trimmingAndReversingKeepTheFades() throws {
        var p = Self.project()
        #expect(try PrecisionPicture.apply(.trim(.picture("c1"), .end, 120), project: &p))
        #expect(p.cuts[0].out == 4 && p.cuts[0].fades == Self.cut().fades)
        let turned = ReverseClip.mirror(Self.cut(), source: "r", end: 10)
        #expect(turned.fades == Self.cut().fades && turned.orientation == Self.cut().orientation && turned.transform == Self.cut().transform)
    }

    // MARK: Between tracks

    @Test func placeAndFadesGoBetweenTracks() throws {
        var p = Self.project([Self.cut("c1", 0, 6), Cut(id: "c2", source: "a", in: 10, out: 12)])
        #expect(throws: (any Error).self, "a track cannot turn it") {
            var q = p
            try PrecisionPicture.toVideo("c1", frame: 0, lane: -1, project: &q, timeline: Self.build(q))
        }
        p.cuts[0].orientation = ClipOrientation()
        let before = p.cuts[0]
        try PrecisionPicture.toVideo("c1", frame: 0, lane: -1, project: &p, timeline: Self.build(p))
        let video = try #require(p.cutaways.first)
        #expect(video.transform == before.transform && video.fades == before.fades)
        try PrecisionPicture.fromVideo(video.id, frame: 0, source: p.sources[0], project: &p, timeline: Self.build(p))
        let back = try #require(p.cuts.first { $0.in == 0 })
        #expect(p.cutaways.isEmpty && back.transform == before.transform && back.fades == before.fades)
    }

    @Test func aVideoLaidOverAFadingClip() throws {
        var p = Self.project([Self.cut("c1", 0, 6)])
        var video = Cutaway(id: "v", start: .t(2), end: .t(3), kind: .video, asset: "a.mov")
        (video.lane, video.manualRange) = (-1, 2...3)
        p.cutaways = [video]
        try PrecisionPicture.fromVideo("v", frame: 60, source: p.sources[0], project: &p, timeline: Self.build(p))
        #expect(Self.fades(p) == [[1, 0], [0, 0], [0, 2]])
    }

    // MARK: With transitions

    @Test func aDrawnTransitionTakesThePlaceOfTheFade() {
        var p = Self.project([Self.cut("c1", 0, 6), Self.cut("c2", 8, 14)])
        func under(_ id: String) -> [Bool] { let u = Self.build(p).fadesUnderTransitions(id); return [u.in, u.out] }
        #expect(under("c1") == [false, false] && under("c2") == [false, false])
        p.cuts[1].transition = ClipTransition(.dissolve)
        #expect(under("c1") == [false, true] && under("c2") == [true, false])
        p.cuts[1].outputStart = 7
        #expect(under("c1") == [false, false] && under("c2") == [false, false], "over a gap no transition is drawn")
    }

    @Test func whatIsNeverSeen() {
        func seen(_ t: OverlayTransform) -> Bool { var c = Self.cut(); c.transform = t; return !Self.build(Self.project([c])).segments[0].isNeverSeen }
        #expect(seen(.init(x: 0.7)) && seen(.init(scale: 0.2)) && seen(.init(opacity: 0.1)))
        #expect(!seen(.init(opacity: 0)) && !seen(.init(x: 1)) && !seen(.init(y: -0.8, scale: 0.5)))
    }
}
