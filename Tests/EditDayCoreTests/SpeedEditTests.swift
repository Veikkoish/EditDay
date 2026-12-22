import Testing
@testable import EditDayCore

@Suite struct SpeedEditTests {
    private func project(speed: Double) -> Project {
        var p = Project.new(id: "p", title: "p", layout: .abRoll)
        p.sources = [Source(id: "a", mediaId: "a", path: "a.mov", duration: 20)]
        var cut = Cut(id: "c1", source: "a", in: 2, out: 10)
        cut.speed = speed
        p.cuts = [cut]
        return p
    }

    @Test func splitAndTrimUseSourceTimeAtSpeed() throws {
        var p = project(speed: 2)
        let grid = FrameGrid(fps: p.format.fps)
        #expect(try PrecisionPicture.apply(.split(.picture("c1"), grid.frame(at: 2)), project: &p))
        #expect(p.cuts.map(\.out) == [6, 10])
        #expect(p.cuts[1].in == 6)
        #expect(try PrecisionPicture.apply(.trim(.picture("c1"), .end, grid.frame(at: 1)), project: &p))
        #expect(p.cuts[0].out == 4)
        #expect(TimelineMap(cuts: p.cuts).entries[0].outputEnd == 1)
    }

    @Test func joinRejectsDifferentSpeedOrColor() throws {
        var p = project(speed: 2)
        var right = Cut(id: "c2", source: "a", in: 10, out: 14)
        p.cuts.append(right)
        #expect(throws: (any Error).self) {
            _ = try PrecisionPicture.apply(.joinPictures(["c1", "c2"]), project: &p)
        }
        right.speed = 2
        right.adjust = ColorAdjust(exposure: 1)
        p.cuts[1] = right
        #expect(throws: (any Error).self) {
            _ = try PrecisionPicture.apply(.joinPictures(["c1", "c2"]), project: &p)
        }
        p.cuts[1].adjust = nil
        #expect(try PrecisionPicture.apply(.joinPictures(["c1", "c2"]), project: &p))
        #expect(TimelineMap(cuts: p.cuts).duration == 6)
    }

    @Test func sectionRemappingUsesBothPlaybackSpeeds() {
        var p = project(speed: 2)
        p.compositionSections = [.init(startMs: 1000, endMs: 2000, mode: .cutout)]
        let before = p
        p.cuts[0].speed = 1
        p.remapSections(from: before)
        #expect(p.compositionSections?.first?.startMs == 2000)
        #expect(p.compositionSections?.first?.endMs == 4000)
    }

    @Test func transcriptRemovalRemapsSectionsOnce() {
        var p = project(speed: 1)
        p.compositionSections = [.init(startMs: 6000, endMs: 8000, mode: .cutout)]
        let before = p
        p.cuts = [Cut(id: "c1", source: "a", in: 2, out: 4),
                  Cut(id: "c2", source: "a", in: 6, out: 10)]
        PrecisionPicture.rippleTranscript(&p, from: before)
        #expect(p.compositionSections?.first?.startMs == 4000)
        #expect(p.compositionSections?.first?.endMs == 6000)
    }

    @Test func aLayoutOverSeveralClipsStaysInOnePiece() {
        var p = project(speed: 1)
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 4, out: 8)]
        p.compositionSections = [.init(startMs: 1000, endMs: 5000, mode: .hidden)]
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["c2"], project: &p) == 1)
        #expect(p.compositionSections == [.init(startMs: 1000, endMs: 3500, mode: .hidden)])
        let before = p
        p.cuts[0].in = 0.5
        p.remapSections(from: before)
        #expect(p.compositionSections == [.init(startMs: 500, endMs: 3000, mode: .hidden)])
    }

    /// A layout set on one of two clips that show the same footage stays on that clip.
    @Test func sectionsDoNotSpreadToACopyOfTheClip() {
        var p = project(speed: 1)
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 4), Cut(id: "copy", source: "a", in: 0, out: 4)]
        p.compositionSections = [.init(startMs: 1000, endMs: 2000, mode: .hidden)]
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["copy"], project: &p) == 1)
        #expect(p.compositionSections == [.init(startMs: 1000, endMs: 2000, mode: .hidden)])
        #expect(ClipSpeedEditing.setSpeed(2, ids: ["c1"], project: &p) == 1)
        #expect(p.compositionSections == [.init(startMs: 500, endMs: 1000, mode: .hidden)])
    }

    @Test func removingATimelineRangeFollowsSpeedAndGaps() {
        var fast = Cut(id: "c1", source: "a", in: 0, out: 4, outputStart: 1)
        fast.speed = 2
        let cuts = CutEditor.removeOutputRange(1.5...2, cuts: [fast, Cut(id: "c2", source: "a", in: 6, out: 8, outputStart: 4)])
        #expect(cuts.map(\.in) == [0, 2, 6] && cuts.map(\.out) == [1, 4, 8])
    }

    @Test func restoringWordsDoesNotJoinClipsWithDifferentSettings() {
        var fast = Cut(id: "c2", source: "a", in: 5, out: 8)
        fast.speed = 2
        let cuts = CutEditor.insert(4...5, into: [Cut(id: "c1", source: "a", in: 0, out: 4), fast], sourceId: "a")
        #expect(cuts.map(\.id) == ["c1", "c2"] && cuts.map(\.out) == [5, 8] && cuts[1].speed == 2)
    }
}
