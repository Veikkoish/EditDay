import EditDayCore
@testable import EditDayPipeline
import Testing

@Suite struct CaptionSafeZoneNavigationTests {
    private func caption(_ id: Int, at start: Double) -> CaptionItem {
        CaptionItem(id: id, card: id, text: "Card", originalText: "Card", overridden: false,
                    outputStart: start, outputEnd: start + 1)
    }

    @Test func findsOnlyViolationsAndRejectsMismatchedBounds() throws {
        let platform = try PlatformLoader.load(.tiktok)
        let captions = [caption(0, at: 0), caption(1, at: 2), caption(2, at: 4)]
        let safe = NormalizedRect(x: 0.4, y: 0.4, width: 0.02, height: 0.02)
        let unsafe = NormalizedRect(x: 0, y: 0, width: 0.1, height: 0.1)
        let result = CaptionSafeZoneNavigation.violations(captions: captions, bounds: [unsafe, safe, unsafe], platform: platform)
        #expect(result.map(\.id) == [0, 2])
        #expect(CaptionSafeZoneNavigation.violations(captions: captions, bounds: [unsafe], platform: platform).isEmpty)
    }

    @Test func navigationSkipsCurrentCardAndWraps() {
        let cards = [caption(0, at: 1), caption(1, at: 3), caption(2, at: 5)]
        #expect(CaptionSafeZoneNavigation.destination(in: cards, at: 3.5, forward: true) == 5)
        #expect(CaptionSafeZoneNavigation.destination(in: cards, at: 3.5, forward: false) == 1)
        #expect(CaptionSafeZoneNavigation.destination(in: cards, at: 1, forward: false) == 5)
        #expect(CaptionSafeZoneNavigation.destination(in: cards, at: 5, forward: true) == 1)
        #expect(CaptionSafeZoneNavigation.destination(in: [], at: 0, forward: true) == nil)
        #expect(CaptionSafeZoneNavigation.destination(in: cards, at: .nan, forward: true) == nil)
    }
}
