import Testing
@testable import EditDayCore

@Suite struct PictureBackgroundTests {
    private func section(_ start: Int, _ end: Int, _ mode: CompositionSection.Mode, scale: Double = 1) -> CompositionSection {
        CompositionSection(startMs: start, endMs: end, mode: mode, scale: scale)
    }

    @Test func sumsUpARange() {
        let sections = [section(1000, 2000, .cutout), section(3000, 4000, .hidden)]
        #expect(PictureBackground.of(0..<1000, in: sections) == .recorded)
        #expect(PictureBackground.of(1000..<2000, in: sections) == .cutout)
        #expect(PictureBackground.of(3200..<3800, in: sections) == .hidden)
        #expect(PictureBackground.of(500..<1500, in: sections) == .mixed)
    }

    @Test func cutsOutOnlyTheRangeAndKeepsPlacement() {
        let result = PictureBackground.setting(cutout: true, in: 1000..<3000, of: [section(500, 1500, .video, scale: 0.6)])
        #expect(result == [section(500, 1000, .video, scale: 0.6), section(1000, 1500, .cutout, scale: 0.6), section(1500, 3000, .cutout)])
        #expect(PictureBackground.of(1000..<3000, in: result) == .cutout)
    }

    @Test func asRecordedKeepsPlacementAndDropsPlainSections() {
        var behind = section(1000, 2000, .cutout, scale: 0.6)
        behind.graphicsBehind = true
        let result = PictureBackground.setting(cutout: false, in: 0..<3000, of: [behind, section(2000, 4000, .cutout)])
        #expect(result == [section(1000, 2000, .video, scale: 0.6), section(3000, 4000, .cutout)])
        #expect(result.allSatisfy { $0.isValid(durationMs: 4000) })
    }

    @Test func hiddenPartsStayHiddenUnlessAllOfItIs() {
        let hidden = section(1000, 2000, .hidden)
        #expect(PictureBackground.setting(cutout: false, in: 0..<3000, of: [hidden]) == [hidden])
        #expect(PictureBackground.setting(cutout: false, in: 1000..<2000, of: [hidden]).isEmpty)
        #expect(PictureBackground.setting(cutout: true, in: 1000..<2000, of: [hidden]) == [section(1000, 2000, .cutout)])
    }

    /// The older cutout of the whole video holds wherever no section says otherwise.
    @Test func theWholeVideoCutoutCountsWhereThereIsNoSection() {
        func of(_ range: Range<Int>, _ sections: [CompositionSection]) -> PictureBackground { .of(range, in: sections, cutoutLayout: true) }
        func set(_ cutout: Bool, _ range: Range<Int>, _ sections: [CompositionSection]) -> [CompositionSection] {
            PictureBackground.setting(cutout: cutout, in: range, of: sections, cutoutLayout: true)
        }
        #expect(of(0..<3000, []) == .cutout)
        let plain = section(1000, 2000, .video)
        #expect(of(1000..<2000, [plain]) == .recorded && of(0..<3000, [plain]) == .mixed)
        let recorded = set(false, 0..<3000, [plain])
        #expect(of(0..<3000, recorded) == .recorded && recorded.allSatisfy { $0.isValid(durationMs: 3000) })
        // Another stretch leaves the plain section alone; back to cutout needs no section, unless the picture is placed.
        #expect(set(false, 2500..<3000, [plain]) == [plain, section(2500, 3000, .video)])
        #expect(set(true, 0..<3000, [plain]).isEmpty)
        #expect(set(true, 0..<3000, [section(1000, 2000, .video, scale: 0.6)]) == [section(1000, 2000, .cutout, scale: 0.6)])
        #expect(set(true, 0..<3000, [section(1000, 2000, .cutout)]) == [section(1000, 2000, .cutout)])
    }

    @Test func placesAGraphicByItsEdges() {
        let box = NormalizedRect(x: 0.1, y: 0.4, width: 0.8, height: 0.3), t = OverlayTransform(x: 0.05, y: 0.2, scale: 0.5)
        let edges = GraphicFootprint.edges(.vertical1080)
        for (place, middle) in [(GraphicPlace.top, 0.195), (.middle, 0.5), (.bottom, 0.725)] {
            let moved = GraphicFootprint.placed(box, t, at: place, edges: edges)
            let rect = GraphicFootprint.rect(box, moved)
            #expect(abs(rect.y + rect.height / 2 - middle) < 1e-9)
            #expect(moved.x == t.x && moved.scale == t.scale)
            #expect(GraphicFootprint.place(box, moved, edges: edges) == place)
        }
        #expect(GraphicFootprint.place(box, t, edges: edges) == nil)
        #expect(!GraphicFootprint.canPlace(.full, OverlayTransform()))
    }
}
