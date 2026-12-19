import Foundation
import Testing
@testable import EditDayCore

@Suite struct ClipSpeedAdjustTests {
    @Test func oldCutFormatRoundTripsWithoutNewFields() throws {
        let data = Data(#"{"id":"c1","source":"a","in":1,"out":3}"#.utf8)
        let cut = try JSONDecoder().decode(Cut.self, from: data)
        #expect(cut.speed == nil && cut.adjust == nil && cut.effectiveSpeed == 1)
        let text = String(decoding: try JSONEncoder().encode(cut), as: UTF8.self)
        #expect(!text.contains("speed") && !text.contains("adjust"))
    }

    @Test func newFieldsRoundTrip() throws {
        var cut = Cut(id: "c1", source: "a", in: 0, out: 4)
        cut.speed = 8
        cut.adjust = ColorAdjust(exposure: 0.5, temperature: -0.2)
        let back = try JSONDecoder().decode(Cut.self, from: try JSONEncoder().encode(cut))
        #expect(back == cut)
    }

    @Test func speedShortensOutputAndMapsTimes() {
        var fast = Cut(id: "c1", source: "a", in: 10, out: 20)
        fast.speed = 5
        let normal = Cut(id: "c2", source: "a", in: 30, out: 32)
        let map = TimelineMap(cuts: [fast, normal])
        #expect(map.entries[0].duration == 2)
        #expect(map.entries[1].outputStart == 2)
        #expect(map.duration == 4)
        #expect(map.outputTime(forSource: "a", time: 15) == 1)
        let s = map.sourceTime(forOutput: 1.5)
        #expect(s?.time == 17.5)
    }

    @Test func speedRangeAndSnapping() {
        #expect(PlaybackSpeed.clamp(0.1) == 0.5)
        #expect(PlaybackSpeed.clamp(99) == 20)
        #expect(PlaybackSpeed.clamp(.nan) == 1)
        #expect(PlaybackSpeed.snapped(1.03) == 1.05)
        #expect(PlaybackSpeed.snapped(7.26) == 7.3)
        #expect(PlaybackSpeed.label(1) == "1×")
        #expect(PlaybackSpeed.label(2.5) == "2.5×")
    }

    @Test func autoBrightensDarkAndCoolsOrangeFrames() {
        let dark = ColorAdjust.auto(meanRed: 0.1, meanGreen: 0.1, meanBlue: 0.1, lumaSpread: 0.3)
        #expect(dark.exposure > 0.5)
        let warm = ColorAdjust.auto(meanRed: 0.6, meanGreen: 0.45, meanBlue: 0.3, lumaSpread: 0.3)
        #expect(warm.temperature < 0)
        let neutral = ColorAdjust.auto(meanRed: 0.45, meanGreen: 0.45, meanBlue: 0.45, lumaSpread: 0.3)
        #expect(abs(neutral.exposure) < 0.05 && abs(neutral.temperature) < 0.05)
    }
}
