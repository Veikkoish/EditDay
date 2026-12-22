import XCTest
@testable import EditDayCore

final class TimelineSelectionTests: XCTestCase {
    func testSelectReplacesAndClears() {
        var s = TimelineSelection(.picture("a"))
        s.select(.graphic("g"))
        XCTAssertEqual(s.targets, [.graphic("g")])
        XCTAssertEqual(s.primary, .graphic("g"))
        s.select(nil)
        XCTAssertTrue(s.isEmpty)
        XCTAssertNil(s.primary)
    }

    func testToggleAcrossLanes() {
        var s = TimelineSelection(.picture("a"))
        s.toggle(.caption("c"))
        XCTAssertEqual(s.targets, [.picture("a"), .caption("c")])
        XCTAssertEqual(s.primary, .caption("c"))
        XCTAssertEqual(s.pictureIDs, ["a"])
        s.toggle(.caption("c"))
        XCTAssertEqual(s.targets, [.picture("a")])
        XCTAssertEqual(s.primary, .picture("a"))
        s.toggle(.picture("a"))
        XCTAssertTrue(s.isEmpty)
        XCTAssertNil(s.primary)
    }

    func testDragMovesTheWholeSelectionOnlyFromInsideIt() {
        var s = TimelineSelection(.picture("a"))
        s.toggle(.graphic("g"))
        XCTAssertEqual(s.dragTargets(from: .picture("a")), [.picture("a"), .graphic("g")])
        XCTAssertEqual(s.dragTargets(from: .graphic("g")), [.picture("a"), .graphic("g")])
        XCTAssertEqual(s.dragTargets(from: .picture("b")), [.picture("b")])
    }

    func testExtendWithinLane() {
        let lane: [PrecisionTarget] = [.picture("a"), .picture("b"), .picture("c"), .picture("d")]
        var s = TimelineSelection(.picture("b"))
        s.extend(to: .picture("d"), in: lane)
        XCTAssertEqual(s.targets, [.picture("b"), .picture("c"), .picture("d")])
        XCTAssertEqual(s.primary, .picture("d"))
        s.extend(to: .picture("a"), in: lane)
        XCTAssertEqual(s.targets.count, 4)
    }

    func testExtendWithoutPrimaryInLaneSelectsOne() {
        let lane: [PrecisionTarget] = [.graphic("x"), .graphic("y")]
        var s = TimelineSelection(.picture("a"))
        s.extend(to: .graphic("y"), in: lane)
        XCTAssertEqual(s.targets, [.graphic("y")])
        s.extend(to: .graphic("zzz"), in: lane)
        XCTAssertEqual(s.targets, [.graphic("y")])
    }

    func testSurvivingKeepsExistingIdsAndRepairsPrimary() {
        var s = TimelineSelection(.picture("a"))
        s.toggle(.picture("b"))
        let kept = s.surviving(ids: [.picture("a"), .picture("b"), .picture("new")])
        XCTAssertEqual(kept, s)
        let lostPrimary = s.surviving(ids: [.picture("a")])
        XCTAssertEqual(lostPrimary.targets, [.picture("a")])
        XCTAssertEqual(lostPrimary.primary, .picture("a"))
        XCTAssertTrue(s.surviving(ids: []).isEmpty)
        XCTAssertNil(s.surviving(ids: []).primary)
    }

    func testSplitKeepsLeftIdSoSelectionSurvives() {
        // After a split the left half keeps its id and the right half is new.
        let s = TimelineSelection(.picture("a"))
        XCTAssertEqual(s.surviving(ids: [.picture("a"), .picture("a2")]).primary, .picture("a"))
    }
}
