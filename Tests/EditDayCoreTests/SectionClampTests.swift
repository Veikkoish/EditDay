import Foundation
import Testing
@testable import EditDayCore

@Suite struct SectionClampTests {
    /// Regression: after the last clip was trimmed a section still ended past the timeline, which made every edit fail.
    @Test func sectionsPastTheEndAreClippedOrDropped() {
        var p = Project.new(id: "p", title: "p", layout: .abRoll)
        p.sources = [Source(id: "a", mediaId: "a", path: "a.mov", duration: 5)]
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2)]
        p.compositionSections = [
            CompositionSection(startMs: 0, endMs: 1000, mode: .video),
            CompositionSection(startMs: 1000, endMs: 3000, mode: .video),
            CompositionSection(startMs: 3000, endMs: 4000, mode: .video),
        ]
        let timeline = TimelineBuilder.build(project: p, words: nil, captions: nil, style: CaptionStyle())
        #expect(timeline.compositionSections.map(\.endMs) == [1000, 2000])
        #expect(timeline.compositionSections.allSatisfy { $0.isValid(durationMs: 2000) })
    }

    @Test func trimPersistsBoundsBeforePictureIsExtendedAgain() throws {
        var p = Project.new(id: "p", title: "p", layout: .abRoll)
        p.sources = [Source(id: "a", mediaId: "a", path: "a.mov", duration: 5)]
        p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 5)]
        p.compositionSections = [.init(startMs: 2000, endMs: 4000, mode: .cutout),
                                 .init(startMs: 4000, endMs: 5000, mode: .hidden)]
        let frame = FrameGrid(fps: p.format.fps).frame(at: 3)
        #expect(try PrecisionPicture.apply(.trim(.picture("c1"), .end, frame), project: &p))
        #expect(p.compositionSections?.map(\.endMs) == [3000])
        let restore = FrameGrid(fps: p.format.fps).frame(at: 5)
        #expect(try PrecisionPicture.apply(.trim(.picture("c1"), .end, restore), project: &p))
        #expect(p.compositionSections?.map(\.endMs) == [3000])
    }
}
