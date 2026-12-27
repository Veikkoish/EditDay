import Foundation
import Testing
@testable import EditDayCore

/// Whose face is followed, and how the framing goes with it. 16:9 pictures in a 9:16 video unless said otherwise.
@Suite struct FacePathTests {
    static let tall = 9.0 / 16
    /// Width of the part of a 16:9 picture that a 9:16 video shows.
    static let window = tall * tall

    static func face(_ x: Double, _ y: Double = 0.35, height: Double = 0.3) -> NormalizedRect {
        let width = height * 0.75 * tall
        return NormalizedRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
    }

    static func track(_ seconds: Double, width: Double = 1920, height: Double = 1080, _ faces: (Double) -> [NormalizedRect]) -> FaceTrack {
        FaceTrack(width: width, height: height, samples: stride(from: 0.1, to: seconds, by: 0.2).map { .init(time: $0, faces: faces($0)) })
    }

    /// Per frame at 60 fps.
    static func centers(_ path: FacePath, _ seconds: Double) -> [PicturePoint] { (0..<Int(seconds * 60)).map { path.center(at: Double($0) / 60) } }

    /// A repeatable measurement error.
    static func noise(_ t: Double) -> Double { 0.006 * sin(t * 91) + 0.004 * sin(t * 57 + 1) }

    @Test func aSittingSpeakerIsHeldPerfectlyStill() throws {
        let path = try #require(FacePath(Self.track(30) { [Self.face(0.62 + 0.012 * sin($0 * 0.9) + Self.noise($0))] }, frameAspect: Self.tall))
        #expect(path.holds.count == 1 && path.moves(in: 0...30) == 0)
        #expect(Set(Self.centers(path, 30).map(\.x)).count == 1)
        #expect(abs(path.center(at: 3).x - 0.62) < 0.012 && path.center(at: 3).y == 0.5)
    }

    @Test func aChangeOfPlaceIsOneSmoothGlideWithoutOvershoot() throws {
        let path = try #require(FacePath(Self.track(20) { t in [Self.face(t < 10 ? 0.3 : t < 11 ? 0.3 + (t - 10) * 0.35 : 0.65)] }, frameAspect: Self.tall))
        let x = Self.centers(path, 20).map(\.x), steps = zip(x, x.dropFirst()).map { $1 - $0 }
        #expect(abs(x[0] - 0.3) < 1e-9 && abs(x[x.count - 1] - 0.65) < 1e-9)
        #expect(steps.allSatisfy { $0 >= -1e-12 }, "only one way")
        // Seven tenths of the frame's width in well over a second, starting and stopping gently.
        #expect((steps.max() ?? 1) * 60 < 0.6)
        let turns = zip(steps, steps.dropFirst()).map { abs($1 - $0) }
        #expect((turns.max() ?? 1) < 0.0006, "\(turns.max() ?? 1)")
        let moving = steps.filter { $0 > 1e-9 }.count
        #expect(moving > 80 && moving < 240, "\(moving) frames")
    }

    @Test func someoneWalkingStaysInTheFrameAllTheTime() throws {
        func place(_ t: Double) -> Double { 0.5 + 0.3 * sin(t * 0.5) }
        let path = try #require(FacePath(Self.track(40) { [Self.face(place($0) + Self.noise($0))] }, frameAspect: Self.tall))
        let centers = Self.centers(path, 40)
        for (n, center) in centers.enumerated() {
            let off = (place(Double(n) / 60) - center.x) / Self.window
            #expect(abs(off) < 0.25, "at \(Double(n) / 60): \(off) of the frame")
        }
        let steps = zip(centers, centers.dropFirst()).map { $1.x - $0.x }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { abs($1 - $0) < 0.0004 }, "no jerks")
    }

    @Test func aNodOrAMistakeIsNotFollowed() throws {
        let path = try #require(FacePath(Self.track(20) { t in [Self.face((8..<8.7).contains(t) ? 0.8 : 0.4)] }, frameAspect: Self.tall))
        #expect(path.holds.count == 1)
    }

    @Test func theFrameNeverLooksPastThePicture() throws {
        let path = try #require(FacePath(Self.track(10) { t in [Self.face(t < 5 ? 0.02 : 0.97)] }, frameAspect: Self.tall))
        for center in Self.centers(path, 10) {
            #expect(center.x >= Self.window / 2 - 1e-9 && center.x <= 1 - Self.window / 2 + 1e-9 && center.y == 0.5)
        }
    }

    @Test func withoutAFaceTheLastPlaceIsKeptAndNobodyIsNoPath() throws {
        let path = try #require(FacePath(Self.track(20) { t in t < 6 ? [Self.face(0.3)] : t < 14 ? [] : [Self.face(0.7)] }, frameAspect: Self.tall))
        #expect(path.center(at: 12).x == 0.3 && abs(path.center(at: 14.2).x - 0.7) < 1e-9, "there before the face is")
        #expect(FacePath(Self.track(5) { _ in [] }, frameAspect: Self.tall) == nil)
    }

    @Test func aSmallFaceThatWalksFastIsOnePerson() {
        // Two face widths between looks; at 1.4 s the face is not found at all.
        let samples = (0..<50).filter { $0 != 7 }.map { n -> FaceTrack.Sample in
            let x = 0.1 + 0.08 * Double(min(9, max(0, n - 3)))
            return .init(time: Double(n) * 0.2, faces: [NormalizedRect(x: x, y: 0.3, width: 0.04, height: 0.07)])
        }
        #expect(FaceTrack(width: 1920, height: 1080, samples: samples).speaker.count == 49)
        // Somebody who takes over is followed from the start, not after a while.
        let two = (0..<50).map { n in FaceTrack.Sample(time: Double(n) * 0.2, faces: [NormalizedRect(x: n < 25 ? 0.1 : 0.8, y: 0.3, width: 0.04, height: 0.07)]) }
        #expect(FaceTrack(width: 1920, height: 1080, samples: two).speaker.count == 50)
    }

    @Test func whoIsSeenLargestAndLongestIsFollowed() throws {
        func x(_ faces: @escaping (Double) -> [NormalizedRect], at t: Double) throws -> Double {
            try #require(FacePath(Self.track(30, faces), frameAspect: Self.tall)).center(at: t).x
        }
        // Someone small behind the speaker, listed first.
        #expect(try x({ _ in [Self.face(0.75, height: 0.12), Self.face(0.35)] }, at: 15) == 0.35)
        // A large passer-by.
        #expect(try x({ t in [Self.face(0.35)] + ((10..<12).contains(t) ? [Self.face(0.7, height: 0.6)] : []) }, at: 11) == 0.35)
        // The speaker looks away for a moment, with someone beside them.
        #expect(try x({ t in ((10..<11).contains(t) ? [] : [Self.face(0.35)]) + [Self.face(0.7, height: 0.2)] }, at: 10.5) == 0.35)
        // The speaker leaves: the other one is shown, until they are back.
        let leaves = { (t: Double) in ((10..<20).contains(t) ? [] : [Self.face(0.35)]) + [Self.face(0.7, height: 0.15)] }
        #expect(try [5, 15, 25].map { try (x(leaves, at: $0) * 100).rounded() } == [35, 70, 35])
        // Both cross over: the face keeps its owner.
        #expect(abs(try x({ t in [Self.face(0.35 + t * 0.01), Self.face(0.65 - t * 0.01, 0.75, height: 0.2)] }, at: 29) - 0.64) < 0.04)
    }

    @Test func theHeadIsAboveTheMiddleWhereThereIsRoom() throws {
        // An upright picture in a square video: only up and down is free.
        let path = try #require(FacePath(Self.track(5, width: 1080, height: 1920) { _ in [Self.face(0.3, 0.5)] }, frameAspect: 1))
        let part = 9.0 / 16, center = path.center(at: 2)
        #expect(center.x == 0.5 && abs((0.5 - (center.y - part / 2)) / part - FacePath.height) < 1e-9)
        // The same shape as the video: nothing moves, whatever the face does.
        let same = try #require(FacePath(Self.track(20, width: 1080, height: 1920) { [Self.face(0.5 + 0.3 * sin($0))] }, frameAspect: Self.tall))
        #expect(Self.centers(same, 20).allSatisfy { $0 == PicturePoint(x: 0.5, y: 0.5) })
    }

    @Test func aSteadiedPictureIsFollowedAsItIsDrawn() throws {
        // The camera shakes by 3 % of the picture; the face stands still in the room.
        func hand(_ t: Double) -> Double { 0.03 * sin(t * 23) }
        let motion = CameraMotion(aspect: Self.tall, frames: (0..<600).map { n in
            let t = Double(n) / 60
            return .init(time: t, run: 0, map: AffineMap(tx: hand(t)))
        })
        let steady = SteadyPath(motion, Stabilization(strength: 1)), track = Self.track(10) { [Self.face(0.4 + hand($0))] }
        let path = try #require(FacePath(track, frameAspect: Self.tall, steady: steady))
        #expect(path.holds.count == 1)
        for t in stride(from: 1.0, to: 9, by: 0.1) {
            let shown = steady.map(at: t).apply(PicturePoint(x: 0.4 + hand(t), y: 0.35))
            #expect(abs(shown.x - path.center(at: t).x) < 0.01)
        }
    }

    @Test func aMeasurementIsStoredAsItIsUsed() throws {
        let track = Self.track(3) { [Self.face(0.41 + $0 / 100), Self.face(0.8)] }
        let stored = try JSONDecoder().decode(FaceTrack.self, from: JSONEncoder().encode(track))
        #expect(stored.isValid && stored.samples.count == track.samples.count && abs(stored.samples[4].faces[0].x - track.samples[4].faces[0].x) < 1e-4)
        #expect(try JSONDecoder().decode(FaceTrack.self, from: JSONEncoder().encode(stored)) == stored)
        #expect(!FaceTrack(width: 0, height: 9, samples: []).isValid)
    }

    // MARK: - The project

    @Test func autoFaceAloneStillMeansTheMiddle() throws {
        let old = #"{"id":"c1","source":"a","in":0,"out":2,"crop":{"mode":"auto-face","params":{"pad":0.1},"note":"x"}}"#
        var cut = try JSONDecoder().decode(Cut.self, from: Data(old.utf8))
        #expect(cut.crop?.followsFace == false && cut.crop?.follow == nil)
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(cut)) == JSONDecoder().decode(JSONValue.self, from: Data(old.utf8)))
        cut.crop = Crop.following(true, cut.crop)
        #expect(cut.crop?.followsFace == true && cut.crop?.extras["note"] == .string("x"))
        #expect(try JSONDecoder().decode(Cut.self, from: JSONEncoder().encode(cut)) == cut)
        cut.crop = Crop.following(false, cut.crop)
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(cut)) == JSONDecoder().decode(JSONValue.self, from: Data(old.utf8)))
        // On and off again leaves nothing behind.
        #expect(Crop.following(false, Crop.following(true, nil)) == nil && Crop.following(true, Crop(mode: "center"))?.followsFace == true)
        #expect(Crop.following(false, Crop(mode: "center")) == Crop(mode: "center"))
    }

    @Test func onlyFollowReachesTheTimeline() {
        var project = Project(id: "p", title: "t", sources: [Source(id: "a", mediaId: "m", path: "media/a.mp4", duration: 9)])
        project.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2, crop: Crop(mode: Crop.autoFace)),
                        Cut(id: "c2", source: "a", in: 3, out: 5, crop: Crop(mode: Crop.autoFace, follow: true)), Cut(id: "c3", source: "a", in: 5, out: 6)]
        let segments = TimelineBuilder.build(project: project, words: nil, captions: nil, style: .default).segments
        #expect(segments.map(\.followsFace) == [nil, true, nil] && segments.map(\.cropMode) == ["auto-face", "auto-face", "center"])
    }
}
