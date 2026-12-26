import EditDayCore
import Foundation
import Testing

@Suite struct MarkPathTests {
    static let rect = NormalizedRect(x: 0.2, y: 0.4, width: 0.2, height: 0.1)

    /// Moves right by 0.1 a second from time `from`, not seen between 2 and 3 s after it.
    static func path(from: Double = 0) -> MarkPath {
        MarkPath(seeds: [MarkSeed(time: from, rect: rect)], keys: [0, 1, 2, 3, 4].map {
            .init(time: from + $0, map: AffineMap(tx: 0.1 * $0), seen: $0 != 2)
        })
    }

    static func mark(_ path: MarkPath? = nil, start: Double = 0, end: Double? = nil) -> PictureHighlight {
        var mark = PictureHighlight(id: "h1", shape: .spotlight, rect: rect, start: start, end: end, draw: 0.2)
        mark.path = path
        return mark
    }

    @Test func followsBetweenKeysAndHidesWithItsSubject() throws {
        let path = Self.path()
        #expect(abs(path.map(at: 1.5).tx - 0.15) < 1e-9)
        #expect(path.opacity(at: 1) == 1 && path.opacity(at: 2.5) == 0 && path.opacity(at: 3.5) == 1)
        #expect(abs(path.opacity(at: 2 - MarkPath.fade / 2) - 0.5) < 1e-6 && abs(path.opacity(at: 3 + MarkPath.fade / 2) - 0.5) < 1e-6)
        #expect(path.opacity(at: 4.05) == 1 && path.opacity(at: 4.5) == 0 && path.opacity(at: -0.5) == 0)
        #expect(path.hidden == [2...3])
        #expect(Self.mark(path).state(at: 2.5) == nil && Self.mark(path).state(at: 1) != nil)
    }

    @Test func growsAroundItsOwnMiddleAndThenFollows() {
        var mark = Self.mark(Self.path())
        mark.grow = 2
        let box = mark.box(at: 1)
        #expect(abs(box.x - 0.2) < 1e-9 && abs(box.width - 0.4) < 1e-9 && abs(box.y - 0.35) < 1e-9 && abs(box.height - 0.2) < 1e-9)
    }

    @Test func thinningKeepsThePathAndItsGaps() {
        let keys = (0...300).map { i -> MarkPath.Key in
            let t = Double(i) / 30
            return .init(time: t, map: AffineMap(tx: 0.1 * sin(t), ty: 0.02 * t), seen: !(90..<120).contains(i))
        }
        let full = MarkPath(seeds: [MarkSeed(time: 0, rect: Self.rect)], keys: keys), thin = full.thinned()
        #expect(thin.keys.count < 80 && thin.hidden == full.hidden)
        for key in keys { #expect(abs(thin.map(at: key.time).tx - key.map.tx) < 0.0007) }
    }

    @Test func mirroringTwiceGivesThePathBack() {
        let path = Self.path(from: 1), turned = path.mirrored(around: 8)
        #expect(turned.isValid && turned.hidden == [4...5])
        for t in stride(from: 1.0, through: 5, by: 0.25) { #expect(abs(turned.map(at: 8 - t).tx - path.map(at: t).tx) < 1e-9) }
        #expect(turned.mirrored(around: 8).keys.map(\.time) == path.keys.map(\.time))
    }

    @Test func projectKeepsMarksOnV1AndOldFilesReadAndWriteTheSame() throws {
        var mark = Self.mark(Self.path(from: 10), start: 10, end: 14)
        mark.name = "trackpad"; mark.points = Self.rect.corners; mark.round = true; mark.soft = 0.03; mark.dim = 0.5; mark.grow = 1.2
        var cut = Cut(id: "c1", source: "a", in: 9, out: 15)
        cut.highlights = [mark]
        let data = try JSONEncoder().encode(cut)
        #expect(try JSONDecoder().decode(Cut.self, from: data) == cut)
        #expect(String(decoding: data, as: UTF8.self).contains("\"10 1 0 0 1 0 0 1\""))
        // Without the new fields nothing new is written.
        let old = Data(#"{"id":"h1","shape":"spotlight","rect":{"x":0.1,"y":0.1,"width":0.2,"height":0.2},"start":1}"#.utf8)
        let read = try JSONDecoder().decode(PictureHighlight.self, from: old)
        let written = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: Any])
        #expect(Set(written.keys).isSubset(of: ["id", "shape", "rect", "start", "end", "draw", "color", "width"]))
        let plain = try JSONEncoder().encode(Cut(id: "c1", source: "a", in: 0, out: 1))
        #expect(!String(decoding: plain, as: UTF8.self).contains("highlights"))
    }

    @Test func fieldsOfANewerAppSurvive() throws {
        let data = Data(#"{"id":"h1","rect":{"x":0.1,"y":0.1,"width":0.2,"height":0.2},"glow":3}"#.utf8)
        let mark = try JSONDecoder().decode(PictureHighlight.self, from: data)
        #expect(String(decoding: try JSONEncoder().encode(mark), as: UTF8.self).contains("\"glow\":3"))
    }

    @Test func brokenPathIsNotDrawn() {
        var mark = Self.mark(Self.path())
        #expect(mark.isValid)
        mark.path?.keys[1].map.tx = .nan
        #expect(!mark.isValid)
        mark = Self.mark(MarkPath(seeds: [], keys: []))
        #expect(!mark.isValid)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(MarkPath.Key.self, from: Data("\"1 2 3\"".utf8)) }
    }

    @Test func reversedV1ClipShowsTheMarkOnTheSameFrames() throws {
        var cut = Cut(id: "c1", source: "a", in: 10, out: 14)
        cut.highlights = [Self.mark(Self.path(from: 10), start: 11, end: 12.5)]
        // File time 0 of the reversed file is second 16 of the original.
        let turned = ReverseClip.mirror(cut, source: "r", end: 16), mark = try #require(turned.highlights?.first)
        #expect(turned.in == 2 && abs(mark.start - 3.5) < 1e-9 && abs((mark.end ?? 0) - 5) < 1e-9)
        for t in [10.5, 11, 12, 13.5] { #expect(abs(mark.box(at: 16 - t).x - cut.highlights![0].box(at: t).x) < 1e-9) }
        // One that is there all the time still draws on at the start, and its path runs backwards all the same.
        cut.highlights = [Self.mark(Self.path(from: 10), start: 10)]
        let whole = try #require(ReverseClip.mirror(cut, source: "r", end: 16).highlights?.first)
        #expect(whole.start == 2 && whole.end == nil && abs(whole.box(at: 6).x - 0.2) < 1e-9)
    }

    @Test func marksMoveBetweenV1AndVideoTracks() throws {
        var p = Project(id: "t", title: "t", sources: [Source(id: "a", mediaId: "a", path: "media/a.mp4", duration: 20, hasAudio: true)])
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 4), Cut(id: "c2", source: "a", in: 10, out: 14)]
        p.cuts[1].highlights = [Self.mark(Self.path(from: 10), start: 11)]
        func timeline() -> RenderTimeline { TimelineBuilder.build(project: p, words: nil, captions: [], style: .default) }
        #expect(timeline().segments.last?.highlights?.count == 1)
        try PrecisionPicture.toVideo("c2", frame: 0, lane: -1, project: &p, timeline: timeline())
        let over = try #require(p.cutaways.first?.highlights?.first)
        #expect(over.start == 1 && abs(over.box(at: 2).x - 0.4) < 1e-9)
        try PrecisionPicture.fromVideo(p.cutaways[0].id, frame: 0, source: p.sources[0], project: &p, timeline: timeline())
        let back = try #require(p.cuts.first { $0.in == 10 }?.highlights?.first)
        #expect(back.start == 11 && abs(back.box(at: 12).x - 0.4) < 1e-9)
    }
}
