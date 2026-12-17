import Foundation
import Testing
@testable import EditDayCore

@Suite struct MotionCoreTests {
    @Test func motionBoxFromPlatformData() throws {
        let platforms = try PlatformLoader.loadAll()
        let style = CaptionStyle.default
        let caption = SafeArea.captionPlacement(style: style, platforms: platforms)
        let box = SafeArea.motionBox(captionPlacement: caption, style: style, platforms: platforms)
        #expect(abs(box.x - 0.070) < 0.01)
        #expect(abs(box.maxX - 0.761) < 0.015)
        #expect(abs(box.y - 0.135) < 0.01)
        #expect(abs(box.maxY - 0.64) < 0.015)
    }

    @Test func motionBoxWithoutPlatforms() {
        let box = SafeArea.motionBox(captionPlacement: .fullFrame, style: .default, platforms: [])
        #expect(box.x == 0.01 && box.y == 0.01)
        #expect(abs(box.maxY - (0.70 - 0.048 - 0.02)) < 1e-9)
    }

    func project(cuts: [Cut], cutaways: [Cutaway]) -> Project {
        var p = Project(id: "t", title: "t")
        p.cuts = cuts; p.cutaways = cutaways
        return p
    }

    let words = WordTranscript(engine: "test", source: "s1", words: (0..<10).map {
        Word(text: "w\($0)", start: Double($0), end: Double($0) + 0.8)
    })

    @Test func motionIsMappedLikeVideo() {
        let c = Cutaway(id: "m1", start: .word(1), end: .word(3), kind: .motion, asset: "assets/motion/a.mov")
        let p = project(cuts: [Cut(id: "c1", source: "s1", in: 0, out: 10)], cutaways: [c])
        let d = TimelineBuilder.buildDetailed(project: p, words: words, captions: nil, style: .default)
        #expect(d.droppedCutaways.isEmpty)
        #expect(d.timeline.cutaways.map(\.kind) == ["motion"])
    }

    @Test func soloRangeAndCueTimesFollowTheCuts() {
        let c = Cutaway(id: "m1", start: .word(2), end: .word(7), kind: .motion)
        let p = project(cuts: [Cut(id: "c1", source: "s1", in: 1, out: 10)], cutaways: [c])
        let range = TimelineBuilder.soloOutputRange(of: c, project: p, words: words)
        #expect(abs((range?.lowerBound ?? -1) - 1) < 1e-9)
        #expect(abs((range?.upperBound ?? -1) - 6.8) < 1e-9)
        #expect(TimelineBuilder.outputTime(of: .word(4), project: p, words: words) == 3)
        #expect(TimelineBuilder.outputTime(of: .word(0), project: p, words: words) == nil)
        #expect(TimelineBuilder.outputTime(of: .word(99), project: p, words: words) == nil)
    }
}
