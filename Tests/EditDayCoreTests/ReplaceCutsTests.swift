import Foundation
import Testing
@testable import EditDayCore

/// A new rough cut of one recording takes along what was placed on it.
@Suite struct ReplaceCutsTests {
    private func project(_ cuts: [Cut], title: ClosedRange<Double>) -> Project {
        var p = Project.new(id: "p", title: "P")
        p.sources = [Source(id: "a", mediaId: "a", path: "media/a.mov", role: .talent, duration: 30)]
        p.cuts = cuts
        var c = Cutaway(id: "c1", start: .t(0), end: .t(1), kind: .motion)
        c.manualRange = title
        p.cutaways = [c]
        return p
    }
    private let planned = [Cut(id: "c1", source: "a", in: 0, out: 8), Cut(id: "c2", source: "a", in: 18, out: 24)]

    @Test func overlaysStayOnTheirFootage() throws {
        var p = project([], title: 20...22)
        PrecisionPicture.replaceCuts(&p, with: planned, duration: 30)
        #expect(p.cuts.map(\.in) == [0, 18] && p.cuts.map(\.out) == [8, 24])
        #expect(p.cutaways.map(\.manualRange) == [10...12])
    }

    @Test func trimmedFootageThatComesBackPushesThem() {
        // The timeline started at 5 s, so the title at 15 s sat on second 20 of the recording.
        var p = project([Cut(id: "x", source: "a", in: 5, out: 30)], title: 15...17)
        PrecisionPicture.replaceCuts(&p, with: planned, duration: 30)
        #expect(p.cutaways.map(\.manualRange) == [10...12])
        #expect(p.cuts.count == 2)
    }

    @Test func overlaysOnRemovedFootageGo() {
        var p = project([], title: 10...12)
        PrecisionPicture.replaceCuts(&p, with: planned, duration: 30)
        #expect(p.cutaways.isEmpty)
    }

    /// Footage in another order or at another speed has no simple way back, so only the cuts change.
    @Test func arrangedTimelinesOnlyGetTheCuts() {
        var fast = Cut(id: "x", source: "a", in: 0, out: 30)
        fast.speed = 2
        for cuts in [[fast], [Cut(id: "x", source: "a", in: 10, out: 30), Cut(id: "y", source: "a", in: 0, out: 10)]] {
            var p = project(cuts, title: 3...4)
            PrecisionPicture.replaceCuts(&p, with: planned, duration: 30)
            #expect(p.cuts == planned && p.cutaways.first?.manualRange == 3...4)
        }
    }
}
