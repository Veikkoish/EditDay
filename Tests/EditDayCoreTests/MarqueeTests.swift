import Testing
@testable import EditDayCore

@Suite struct MarqueeTests {
    @Test func edgeScrollingIsBoundedAndDirectional() {
        #expect(Marquee.scrollStep(pointerX: 50, width: 100) == 0)
        #expect(Marquee.scrollStep(pointerX: 0, width: 100) == -12)
        #expect(Marquee.scrollStep(pointerX: 100, width: 100) == 12)
        #expect(Marquee.scrollStep(pointerX: -100, width: 100) == -12)
        #expect(Marquee.scrollStep(pointerX: 10, width: 100) < 0)
        #expect(Marquee.scrollStep(pointerX: 0, width: 0) == 0)
        #expect(Marquee.scrollStep(pointerX: .nan, width: 100) == 0)
    }

    private let rows: [Marquee.Row] = [
        .init(targets: [(.caption("a"), 0...2), (.caption("b"), 3...5)]),
        .init(targets: [(.graphic("g"), 1...4)]),
        .init(targets: [(.picture("p1"), 0...3), (.picture("p2"), 3...6)]),
    ]

    @Test func rowsFollowGeometryAndGaps() {
        // stride 33, gap 3, top 23: row 0 = 23..<53, row 1 = 56..<86, row 2 = 89..<119
        #expect(Marquee.rows(y: 30...40, top: 23, stride: 33, gap: 3, count: 3) == 0..<1)
        #expect(Marquee.rows(y: 30...70, top: 23, stride: 33, gap: 3, count: 3) == 0..<2)
        #expect(Marquee.rows(y: 54.5...55.5, top: 23, stride: 33, gap: 3, count: 3) .isEmpty)
        #expect(Marquee.rows(y: 0...10, top: 23, stride: 33, gap: 3, count: 3).isEmpty)
        #expect(Marquee.rows(y: 0...500, top: 23, stride: 33, gap: 3, count: 3) == 0..<3)
    }

    @Test func overlapIsStrictAndSkipsUnselectableRows() {
        var found = Marquee.targets(rows: rows, range: 0..<3, time: 2...3)
        #expect(Set(found) == [.graphic("g"), .picture("p1")])
        found = Marquee.targets(rows: rows, range: 0..<1, time: 2.5...2.9)
        #expect(found.isEmpty)
        var locked = rows
        locked[1].selectable = false
        #expect(!Marquee.targets(rows: locked, range: 0..<3, time: 0...10).contains(.graphic("g")))
    }

    @Test func startOnClipIsDetected() {
        #expect(Marquee.startsOnTarget(rows: rows, row: 2, time: 1))
        #expect(!Marquee.startsOnTarget(rows: rows, row: 0, time: 2.5))
        #expect(!Marquee.startsOnTarget(rows: rows, row: 9, time: 1))
    }

    @Test func selectionApplyKeepsEarliestPrimaryAndAdds() {
        var s = TimelineSelection()
        s.apply(marquee: [.picture("p2"), .picture("p1")], adding: nil) { $0 == .picture("p1") ? 0 : 3 }
        #expect(s.targets == [.picture("p1"), .picture("p2")] && s.primary == .picture("p1"))
        let base = TimelineSelection(.caption("a"))
        var t = TimelineSelection()
        t.apply(marquee: [.picture("p1")], adding: base) { _ in 1 }
        #expect(t.count == 2)
        var empty = TimelineSelection(.caption("a"))
        empty.apply(marquee: [], adding: nil) { _ in 0 }
        #expect(empty.isEmpty)
    }
}
