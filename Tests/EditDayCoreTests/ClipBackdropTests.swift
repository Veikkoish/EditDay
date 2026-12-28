import Foundation
import Testing
@testable import EditDayCore

/// Showing a recording whole, and the blurred copy around it.
@Suite struct ClipBackdropTests {
    typealias Look = ClipLookTests
    static let phone = 9.0 / 16

    @Test func oldAndNewerProjectsRoundTrip() throws {
        func json(_ data: Data) throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: data) }
        let old = Data(#"{"id":"k1","source":"a","in":0,"out":4,"crop":{"mode":"auto-face"},"later":7}"#.utf8), cut = try JSONDecoder().decode(Cut.self, from: old)
        #expect(cut.backdrop == nil && cut.crop?.fits == false)
        #expect(try json(JSONEncoder().encode(cut)) == json(old), "saved as it was")
        let segment = Look.build(Look.project([cut])).segments[0]
        #expect(segment.backdrop == nil && !segment.fits)

        let newer = Data(#"{"id":"k1","source":"a","in":0,"out":4,"crop":{"mode":"fit","edge":2},"backdrop":{"kind":"mirror","strength":0.4,"tint":"warm"}}"#.utf8)
        let strange = try JSONDecoder().decode(Cut.self, from: newer), shown = Look.build(Look.project([strange])).segments[0]
        #expect(try json(JSONEncoder().encode(strange)) == json(newer), "nothing of a newer version is lost")
        #expect(shown.fits && shown.backdrop == nil, "an unknown kind is not drawn")
        #expect(try JSONDecoder().decode(ClipBackdrop.self, from: Data("{}".utf8)) == ClipBackdrop())
        for strength in [0, 1.2, -1, .nan] { #expect(ClipBackdrop(strength: strength).blur == nil) }
        let timeline = Look.build(Look.project([ClipPictureChange(fits: true, blur: 0.3).applied(to: cut)]))
        #expect(try JSONDecoder().decode(RenderTimeline.self, from: JSONEncoder().encode(timeline)) == timeline && timeline.segments[0].backdrop?.blur == 0.3)
    }

    @Test func fittingAndFollowingExcludeEachOther() {
        let follows = Crop.following(true, nil), fits = Crop.fitting(true, follows)
        #expect(fits == Crop(mode: "fit") && fits?.followsFace == false)
        #expect(Crop.following(true, fits) == Crop(mode: "auto-face", follow: true))
        #expect(Crop.following(false, fits) == fits, "no face to stop following")
        #expect(Crop.fitting(false, fits) == nil && Crop.fitting(false, follows) == follows)
        let extras = Crop(mode: "auto-face", extras: ["later": .bool(true)])
        #expect(Crop.fitting(false, Crop.fitting(true, extras)) == Crop(mode: "center", extras: ["later": .bool(true)]))
    }

    @Test func changes() {
        let cut = Look.cut(), blurred = ClipPictureChange(fits: true, blur: 0.4).applied(to: cut)
        #expect(blurred.crop?.fits == true && blurred.backdrop == ClipBackdrop(strength: 0.4) && blurred.transform == cut.transform)
        #expect(ClipPictureChange(blur: 0).applied(to: blurred).backdrop == nil)
        #expect(ClipPictureChange(fits: false, blur: 0).applied(to: blurred) == cut)
        #expect(ClipPictureChange.reset.applied(to: blurred).backdrop != nil, "the place is put back, not the framing")
        var tinted = cut
        tinted.backdrop = ClipBackdrop(.unknown("mirror"), extras: ["tint": .string("warm")])
        #expect(ClipPictureChange(blur: 0.7).applied(to: tinted).backdrop == ClipBackdrop(strength: 0.7, extras: ["tint": .string("warm")]))
    }

    @Test func bothHalvesOfASplitKeepItAndJoinAgain() throws {
        var cut = Cut(id: "c1", source: "a", in: 0, out: 6)
        cut = ClipPictureChange(fits: true, blur: 0.4).applied(to: cut)
        let (left, right) = (cut.piece(last: false), cut.piece(first: false))
        #expect(left.backdrop == cut.backdrop && right.crop == cut.crop && left.continues(into: right))
        #expect(!left.continues(into: ClipPictureChange(blur: 0.5).applied(to: right)) && !left.continues(into: ClipPictureChange(fits: false).applied(to: right)))
        var back = Cut(id: "c2", source: "a", in: 7, out: 8)
        back.takeLook(of: cut)
        #expect(back.crop == cut.crop && back.backdrop == cut.backdrop)
        // Never moved to a track that cannot draw it.
        for change in [ClipPictureChange(fits: true), .init(blur: 0.5)] {
            var project = Look.project([change.applied(to: Cut(id: "c1", source: "a", in: 0, out: 2)), Cut(id: "c2", source: "a", in: 2, out: 4)])
            let before = project, timeline = Look.build(project)
            #expect(throws: (any Error).self) { try PrecisionPicture.toVideo("c1", frame: 0, lane: -1, project: &project, timeline: timeline) }
            #expect(project == before)
        }
    }

    // MARK: Geometry

    /// The corners of the picture in the frame (0…1), as the compositor maps them.
    static func corners(_ view: CameraView, picture: Double, frame: Double) -> [(x: Double, y: Double)] {
        let scale = max(frame / picture, 1) * view.zoom, a = view.rotation * .pi / 180
        return [(0.0, 0.0), (1, 0), (0, 1), (1, 1)].map { u, v in
            let x = (u - view.x) * picture * scale * (view.flipX ? -1 : 1), y = (v - view.y) * scale * (view.flipY ? -1 : 1)
            return ((x * cos(a) - y * sin(a)) / frame + 0.5, x * sin(a) + y * cos(a) + 0.5)
        }
    }

    @Test func allOfThePictureLiesInTheFrame() throws {
        for picture in [16.0 / 9, 9.0 / 16, 1, 3.5, 0.3] {
            for frame in [Self.phone, 16.0 / 9, 1] {
                for angle in [0.0, 90, -90, 180, 7, -33, 45] {
                    let o = ClipOrientation(rotation: angle, flipX: angle < 0)
                    let view = try #require(ClipFraming.view(face: nil, punch: nil, orientation: o, fits: true, pictureAspect: picture, frameAspect: frame))
                    let all = Self.corners(view, picture: picture, frame: frame), xs = all.map(\.x), ys = all.map(\.y)
                    let width = (xs.max() ?? 0) - (xs.min() ?? 0), height = (ys.max() ?? 0) - (ys.min() ?? 0)
                    #expect(abs(max(width, height) - 1) < 1e-9, "as large as fits: \(picture) in \(frame) at \(angle)°")
                    #expect(abs((xs.max() ?? 0) + (xs.min() ?? 0) - 1) < 1e-9 && abs((ys.max() ?? 0) + (ys.min() ?? 0) - 1) < 1e-9, "in the middle")
                }
            }
        }
    }

    @Test func aPunchInStaysInTheMiddleOfASideItDoesNotFill() throws {
        let wide = 16.0 / 9, punch = PunchIn(scale: 1.5, x: 0.1, y: 0.1)
        let view = try #require(ClipFraming.view(face: PicturePoint(x: 0, y: 0), punch: punch, fits: true, pictureAspect: wide, frameAspect: Self.phone))
        let all = Self.corners(view, picture: wide, frame: Self.phone)
        #expect(abs(all[0].y + all[3].y - 1) < 1e-9, "still in the middle from top to bottom")
        #expect(abs(all[0].x - (0.1 - 0.1 * 1.5)) < 1e-9 && all[3].x > 1, "the point keeps its place from side to side")
        // Without fitting nothing changed.
        #expect(ClipFraming.view(face: nil, punch: nil, pictureAspect: wide, frameAspect: Self.phone) == nil)
        #expect(PunchIn.closest(picture: (1920, 1080), video: (1080, 1920), fits: true) == 1.5)
    }

    @Test func aBlurIsAPicture() {
        var segment = RenderTimeline.Segment(sourceId: "a", sourceIn: 0, sourceOut: 2, outputStart: 0)
        segment.transform = OverlayTransform(x: 2)
        #expect(segment.isNeverSeen)
        segment.backdrop = ClipBackdrop()
        #expect(!segment.isNeverSeen)
    }
}
