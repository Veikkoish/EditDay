import Testing
@testable import EditDayCore

@Suite struct PrecisionPictureTests {
    var project: Project {
        Project(id: "p", title: "Test", sources: [
            Source(id: "a", mediaId: "a", path: "a.mov", duration: 10)
        ], compositionSections: [CompositionSection(startMs: 1200, endMs: 3200, mode: .hidden)])
    }

    @Test func fractionalSyntheticSplit() throws {
        var p = project
        p.format.fps = 30_000 / 1001.0
        let grid = FrameGrid(fps: p.format.fps)
        #expect(grid.lastFrame(duration: grid.seconds(9000)) == 8999)
        let original = TimelineMap(cuts: TimelineBuilder.effectiveCuts(p))
        let id = try #require(original.entries.first?.cutID)
        _ = try PrecisionPicture.apply(.split(.picture(id), 1), project: &p)
        try #require(p.cuts.count == 2)
        #expect(p.cuts[0].id == id && p.cuts[1].id != id)
        #expect(p.cuts[0].out == grid.seconds(1))
        #expect(p.cuts[1].in == p.cuts[0].out)
        #expect(p.compositionSections == project.compositionSections)
        #expect(throws: (any Error).self) {
            _ = try PrecisionPicture.apply(.split(.picture(id), 1), project: &p)
        }
    }

    @Test func joinPreservesTimingAndRejectsDiscontinuities() throws {
        var p = project
        p.cuts = ["a", "b", "c"].enumerated().map { index, id in
            Cut(id: id, source: "a", in: Double(index), out: Double(index + 1))
        }
        let original = p.cuts
        #expect(throws: (any Error).self) {
            _ = try PrecisionPicture.apply(.joinPictures(["a", "c"]), project: &p)
        }
        p.cuts[1].in += 0.1
        #expect(throws: (any Error).self) {
            _ = try PrecisionPicture.apply(.joinPictures(["a", "b"]), project: &p)
        }
        p.cuts = original
        _ = try PrecisionPicture.apply(.joinPictures(["b", "a", "c"]), project: &p)
        #expect(p.cuts == [Cut(id: "a", source: "a", in: 0, out: 3)])
        #expect(p.compositionSections == project.compositionSections)
    }

    @Test func repeatedFootage() throws {
        var p = project
        p.cuts = ["x", "y"].map { Cut(id: $0, source: "a", in: 3, out: 5) }
        let old = TimelineMap(cuts: p.cuts)
        _ = try PrecisionPicture.apply(.split(.picture("y"), 90), project: &p)
        #expect(p.cuts.map(\.out) == [5, 4, 5])
        #expect(TimelineMap(cuts: p.cuts).outputTime(mapping: 3.5, from: old) == 3.5)
        _ = try PrecisionPicture.apply(.trim(.picture("y"), .start, 75), project: &p)
        #expect(p.cuts[1].in == 3.5)
        #expect(p.compositionSections?.first?.endMs == 3200)
        _ = try PrecisionPicture.apply(.delete(.picture("x")), project: &p)
        #expect(p.compositionSections?.first?.startMs == 0)
        #expect(p.compositionSections?.first?.endMs == 1200)
    }

    @Test func restorePreservesSplit() {
        var p = project
        p.cuts = [Cut(id: "x", source: "a", in: 0, out: 1),
                  Cut(id: "y", source: "a", in: 1, out: 1.02),
                  Cut(id: "z", source: "a", in: 2, out: 5)]
        let before = p
        p.cuts = CutEditor.insert(0.99...2.01, into: p.cuts, sourceId: "a")
        PrecisionPicture.rippleTranscript(&p, from: before)
        #expect(p.cuts.map(\.id) == ["x", "y"])
        #expect(p.compositionSections?.first?.startMs == 2180)
        #expect(p.compositionSections?.first?.endMs == 4180)
    }
}
