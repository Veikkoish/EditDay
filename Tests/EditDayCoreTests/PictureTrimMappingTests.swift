import EditDayCore
import Testing

@Suite struct PictureTrimMappingTests {
    @Test(arguments: [0.5, 2.0])
    func sourceBoundariesAndTrimAgreeAtSpeed(speed: Double) throws {
        var project = Project.new(id: "p", title: "p", layout: .abRoll)
        project.sources = [Source(id: "a", mediaId: "a", path: "a.mov", duration: 20)]
        var cut = Cut(id: "c", source: "a", in: 2, out: 10)
        cut.speed = speed
        project.cuts = [cut]
        let entry = try #require(TimelineMap(cuts: project.cuts).entries.first)
        #expect(abs(entry.output(atSource: 0, unclamped: true) + 2 / speed) < 1e-9)
        #expect(abs(entry.output(atSource: 20, unclamped: true) - 18 / speed) < 1e-9)
        let grid = FrameGrid(fps: project.format.fps)
        let frame = grid.frame(at: entry.output(atSource: 14, unclamped: true))
        #expect(try PrecisionPicture.apply(.trim(.picture("c"), .end, frame), project: &project))
        #expect(abs(project.cuts[0].out - 14) < 1e-9)
    }
}
