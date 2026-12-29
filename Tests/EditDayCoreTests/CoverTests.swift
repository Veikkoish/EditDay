import Foundation
import Testing
@testable import EditDayCore

@Suite struct CoverTests {
    private static func cut(_ id: String, _ a: Double, _ b: Double, _ source: String = "a", speed: Double? = nil, freeze: Double? = nil) -> Cut {
        var cut = Cut(id: id, source: source, in: a, out: b)
        cut.speed = speed ?? cut.speed
        cut.freeze = freeze
        return cut
    }

    private static func place(_ cover: VideoCover, _ cuts: [Cut]) -> VideoCover.Place {
        let map = TimelineMap(cuts: cuts)
        return cover.place(in: map, duration: map.duration, fps: 30)
    }

    /// Chosen at 6 s: second 7 of clip b, which shows 5–10 from output 4.
    private static let cuts = [cut("a", 0, 4), cut("b", 5, 10)]
    private static let cover = VideoCover(at: 6, in: TimelineMap(cuts: cuts))

    @Test func itStaysOnItsMoment() {
        #expect(Self.cover.cut == "b" && Self.cover.source == "a" && Self.cover.at == 7 && Self.cover.hold == nil)
        for (name, cuts, time) in [
            ("as it was", Self.cuts, 6.0),
            ("trimmed before", [Self.cut("a", 0, 1), Self.cut("b", 5, 10)], 3),
            ("moved to the front", [Self.cut("b", 5, 10), Self.cut("a", 0, 4)], 2),
            ("its own start trimmed", [Self.cut("a", 0, 4), Self.cut("b", 6, 10)], 5),
            ("divided, new ids", [Self.cut("a", 0, 4), Self.cut("x", 5, 6), Self.cut("y", 6, 10)], 6),
            ("twice as fast", [Self.cut("a", 0, 4), Self.cut("b", 5, 10, speed: 2)], 5),
            ("the same footage earlier too", [Self.cut("z", 5, 10), Self.cut("a", 0, 4), Self.cut("b", 5, 10)], 11),
        ] {
            let place = Self.place(Self.cover, cuts)
            #expect(abs(place.time - time) < 1e-6 && !place.isMoved, "\(name): \(place)")
        }
    }

    @Test func aMomentThatWasCutGoesToTheNearestOneLeft() {
        let before = Self.place(Self.cover, [Self.cut("a", 0, 4), Self.cut("b", 5, 6.5)])
        #expect(before.isMoved && abs(before.time - (5.5 - 1.0 / 30)) < 1e-6)
        let after = Self.place(Self.cover, [Self.cut("a", 0, 4), Self.cut("b", 8, 10)])
        #expect(after.isMoved && abs(after.time - 4) < 1e-6)
        // None of the footage is left, and the video is shorter.
        let gone = Self.place(Self.cover, [Self.cut("q", 0, 3, "other")])
        #expect(gone.isMoved && abs(gone.time - (3 - 1.0 / 30)) < 1e-6)
    }

    @Test func aFreezeFrameKeepsItsOwnTime() {
        let still = [Self.cut("a", 0, 4), Self.cut("s", 4, 6, freeze: 4), Self.cut("b", 4, 8)]
        let cover = VideoCover(at: 5, in: TimelineMap(cuts: still))
        #expect(cover.cut == "s" && cover.at == 4 && cover.hold == 1)
        #expect(Self.place(cover, still) == .init(time: 5, isMoved: false))
        #expect(abs(Self.place(cover, [Self.cut("a", 0, 4), Self.cut("s", 4, 4.5, freeze: 4)]).time - (4.5 - 1.0 / 30)) < 1e-6)
        // The still is gone; the same picture is in the clip after it.
        #expect(Self.place(cover, [Self.cut("a", 0, 4), Self.cut("b", 4, 8)]) == .init(time: 4, isMoved: false))
    }

    @Test func itIsAWholeFrame() {
        let map = TimelineMap(cuts: Self.cuts)
        for frame in 0..<Int(map.duration * 30) {
            let time = Double(frame) / 30
            #expect(abs(Self.place(VideoCover(at: time, in: map), Self.cuts).time - time) < 1e-9)
        }
    }

    @Test func projectsWithoutOneAreAsBefore() throws {
        var project = Project.new(id: "p", title: "P")
        let old = try ProjectCoding.encode(project)
        #expect(!String(decoding: old, as: UTF8.self).contains("cover"))
        #expect(try ProjectCoding.encode(ProjectCoding.decode(old)) == old)
        project.cover = Self.cover
        project.cover?.extras = ["later": .bool(true)]
        #expect(try ProjectCoding.decode(ProjectCoding.encode(project)) == project)
    }
}
