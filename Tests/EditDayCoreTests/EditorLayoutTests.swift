import XCTest
@testable import EditDayCore

final class EditorLayoutTests: XCTestCase {
    typealias L = EditorLayout

    func testRememberedSplitKeepsBothPanelsUsable() {
        XCTAssertEqual(L.leftPanelHeight(available: 300, ratio: 0.1), 140)
        XCTAssertEqual(L.leftPanelHeight(available: 300, ratio: 0.9), 160)
        XCTAssertEqual(L.leftPanelHeight(available: 600, ratio: 0.6), 360)
    }

    func testWaveformFillsRoomAndCapsGrowth() {
        XCTAssertEqual(L.waveformHeight(available: 300, laneCount: 2, trackHeight: 30, preferred: 80, automatic: false), 80)
        XCTAssertEqual(L.waveformHeight(available: 300, laneCount: 2, trackHeight: 30, preferred: 44), 134)
        XCTAssertEqual(L.waveformHeight(available: 600, laneCount: 2, trackHeight: 30, preferred: 44), 160)
    }


    func testDeclaredMinimumFitsWithLibraryClosedAndOpen() {
        XCTAssertLessThanOrEqual(L.minContentWidth(libraryOpen: false), L.minWindowWidth)
        // Open below the breakpoint is a drawer, so the minimum does not change.
        XCTAssertLessThanOrEqual(L.minContentWidth(libraryOpen: true, window: L.minWindowWidth), L.minWindowWidth)
        XCTAssertLessThanOrEqual(L.minContentWidth(libraryOpen: true, window: L.columnBreakpoint), L.columnBreakpoint)
    }

    func testWidthsFillTheWindowAndKeepMinimums() {
        for window in [1080.0, 1280, 1299, 1300, 1512, 1920] {
            for open in [false, true] {
                let w = L.widths(window: window, libraryOpen: open)
                XCTAssertEqual(w.total, window, accuracy: 0.001, "\(window) open=\(open)")
                XCTAssertGreaterThanOrEqual(w.left, L.leftMin)
                XCTAssertGreaterThanOrEqual(w.preview, L.previewMin)
                XCTAssertLessThanOrEqual(w.preview, L.previewMax(.vertical1080))
                XCTAssertGreaterThanOrEqual(w.inspector, L.inspectorMin)
                XCTAssertLessThanOrEqual(w.inspector, L.inspectorMax)
            }
        }
    }

    func test1080() {
        let w = L.widths(window: 1080, libraryOpen: false)
        XCTAssertEqual(w, .init(mode: .collapsed, rail: 44, drawer: 0, left: 345, preview: 388, inspector: 300))
        let open = L.widths(window: 1080, libraryOpen: true)
        XCTAssertEqual(open.mode, .drawer)
        XCTAssertEqual(open.drawer, 276)
        XCTAssertEqual(open.left, w.left)  // a drawer overlays; the columns do not move
    }

    func test1280IsStillDrawer() {
        XCTAssertEqual(L.widths(window: 1280, libraryOpen: true).mode, .drawer)
        XCTAssertEqual(L.widths(window: 1280, libraryOpen: false).rail, 44)
    }

    func test1512() {
        let closed = L.widths(window: 1512, libraryOpen: false)
        XCTAssertEqual(closed.mode, .collapsed)
        XCTAssertEqual(closed.preview, L.previewIdeal)
        let open = L.widths(window: 1512, libraryOpen: true)
        XCTAssertEqual(open.mode, .column)
        XCTAssertEqual(open.rail, 276)
        XCTAssertEqual(open.drawer, 0)
        XCTAssertGreaterThanOrEqual(open.left, L.leftIdeal)
    }

    func test1920GivesTheRestToTheLeftPanel() {
        let w = L.widths(window: 1920, libraryOpen: true)
        XCTAssertEqual(w.preview, L.previewIdeal)
        XCTAssertEqual(w.inspector, L.inspectorMax)
        XCTAssertEqual(w.left, 1920 - 276 - 3 - 388 - 360, accuracy: 0.001)
    }

    func testBelowMinimumStaysAtMinimums() {
        let w = L.widths(window: 900, libraryOpen: false)
        XCTAssertEqual(w.left, L.leftMin)
        XCTAssertEqual(w.preview, L.previewMin)
        XCTAssertEqual(w.inspector, L.inspectorMin)
    }

    func testTimelineHeightClampsToKeepTopArea() {
        let small = L.timelineHeights(window: 640, audioRows: 0)
        XCTAssertEqual(small.min, 234)
        XCTAssertEqual(small.max, 272)
        XCTAssertEqual(640 - L.headerHeight - small.max, L.topMinHeight)
        let tall = L.timelineHeights(window: 945, audioRows: 0)
        XCTAssertEqual(tall.max, 390)
        XCTAssertEqual(tall.ideal, 234)
    }

    func testAudioRowsRaiseIdealButScrollPastThree() {
        let few = L.timelineHeights(window: 945, audioRows: 2)
        XCTAssertEqual(few.min, 259)
        XCTAssertEqual(few.ideal, 284)
        let many = L.timelineHeights(window: 945, audioRows: 9)
        XCTAssertEqual(many.ideal, 309)
        XCTAssertLessThanOrEqual(many.max, 390)
        let cramped = L.timelineHeights(window: 640, audioRows: 9)
        XCTAssertEqual(cramped.ideal, 272)
        XCTAssertLessThanOrEqual(cramped.min, cramped.max)
    }

    func testZoomFractionRoundTrips() {
        let fit = TimelineViewport.fitting(duration: 60, width: 1000)
        XCTAssertEqual(fit.zoomFraction(width: 1000), 0, accuracy: 1e-9)
        let mid = fit.withZoomFraction(0.5, width: 1000, anchor: 10)
        XCTAssertEqual(mid.zoomFraction(width: 1000), 0.5, accuracy: 1e-9)
        XCTAssertEqual(mid.x(at: 10), fit.x(at: 10), accuracy: 1e-6)
        let max = fit.withZoomFraction(1, width: 1000, anchor: 0)
        XCTAssertEqual(max.pixelsPerSecond, TimelineViewport.maxPixelsPerSecond, accuracy: 1e-6)
        XCTAssertEqual(fit.withZoomFraction(.nan, width: 1000, anchor: 0).pixelsPerSecond, fit.pixelsPerSecond, accuracy: 1e-9)
    }

    func testShowingRangeFillsWidth() {
        let v = TimelineViewport.showing(10...12, duration: 60, width: 1000, padding: 0.1)
        XCTAssertEqual(v.x(at: 10), 1000 * 0.1 / 1.2, accuracy: 1e-6)
        XCTAssertEqual(v.x(at: 12), 1000 * 1.1 / 1.2, accuracy: 1e-6)
    }
}
