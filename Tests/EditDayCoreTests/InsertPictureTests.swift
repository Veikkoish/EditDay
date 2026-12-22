import Testing
@testable import EditDayCore

struct InsertPictureTests {
    var source: Source { Source(id: "b", mediaId: "b", path: "b.mov", role: .broll, duration: 2) }
    var project: Project {
        Project(id: "p", title: "p", sources: [Source(id: "a", mediaId: "a", path: "a.mov", duration: 10)],
                compositionSections: [.init(startMs: 6000, endMs: 9000, mode: .hidden)])
    }

    @Test(arguments: [0.0, 5, 10]) func insertAtStartMiddleAndEnd(_ at: Double) throws {
        var p = project
        try PrecisionPicture.insert(source, into: &p, at: at)
        let map = TimelineMap(cuts: p.cuts)
        #expect(map.duration == 12)
        let inserted = try #require(map.entries.first { $0.sourceId == "b" })
        #expect(inserted.outputStart == at)
        #expect(inserted.duration == 2)
        #expect(Set(p.cuts.map(\.id)).count == p.cuts.count)
        #expect(p.cuts.count == (at == 5 ? 3 : 2))
        #expect(p.compositionSections?.first?.startMs == (at <= 6 ? 8000 : 6000))
    }

    @Test func decimalDurationDoesNotLoseAFrameAndMalformedCutsAreRejected() throws {
        var p = project
        var clip = source
        clip.duration = 4.1
        try PrecisionPicture.insert(clip, into: &p, at: 5)
        #expect(abs((p.cuts.first { $0.source == "b" }?.out ?? 0) - 4.1) < 1e-9)
        p.cuts.insert(Cut(id: "broken", source: "a", in: 1, out: 0), at: 0)
        let before = p
        #expect(throws: (any Error).self) { try PrecisionPicture.insert(source, into: &p, at: 1) }
        #expect(p == before)
    }

    @Test func sourceNotDuplicatedAndInvalidInputLeavesProjectAlone() throws {
        var p = project
        let before = p
        #expect(throws: (any Error).self) { try PrecisionPicture.insert(source, into: &p, at: .nan) }
        #expect(p == before)
        var bad = source
        bad.duration = .infinity
        #expect(throws: (any Error).self) { try PrecisionPicture.insert(bad, into: &p, at: 1) }
        #expect(p == before)
        try PrecisionPicture.insert(source, into: &p, at: 5)
        try PrecisionPicture.insert(source, into: &p, at: 7)
        #expect(p.sources.filter { $0.id == "b" }.count == 1)
    }

    @Test func splittingASpedUpClipKeepsEveryFrame() throws {
        var p = project
        p.cuts = [Cut(id: "fast", source: "a", in: 0, out: 10)]
        p.cuts[0].speed = 2
        try PrecisionPicture.insert(source, into: &p, at: 2)
        let map = TimelineMap(cuts: p.cuts)
        #expect(map.entries.map(\.sourceIn) == [0, 0, 4])
        #expect(map.entries.map(\.sourceOut) == [4, 2, 10])
        #expect(map.entries.map(\.outputStart) == [0, 2, 4])
        #expect(map.duration == 7)
    }
}
