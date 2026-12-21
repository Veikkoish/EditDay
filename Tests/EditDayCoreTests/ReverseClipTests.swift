import EditDayCore
import Testing

@Suite struct ReverseClipTests {
    @Test func mirroringTwiceGivesTheClipBack() {
        var cut = Cut(id: "c1", source: "a", in: 3, out: 5)
        cut.speed = 2
        cut.zoomKeyframes = [ZoomKeyframe(sourceTime: 3.5, scale: 1, interpolation: .hold),
                             ZoomKeyframe(sourceTime: 4, scale: 2, interpolation: .linear),
                             ZoomKeyframe(sourceTime: 4.5, scale: 1.5, interpolation: .hold)]
        let back = ReverseClip.mirror(cut, source: "r1", end: 7)
        #expect(back.in == 2 && back.out == 4 && back.source == "r1" && back.speed == 2)
        #expect(back.zoomKeyframes?.map(\.sourceTime) == [2.5, 3, 3.5])
        for t in [4.2, 4.4] {
            #expect(abs(ZoomKeyframe.scale(at: t, keys: cut.zoomKeyframes ?? [])
                - ZoomKeyframe.scale(at: 7 - t, keys: back.zoomKeyframes ?? [])) < 1e-9)
        }
        let again = ReverseClip.mirror(back, source: "a", end: 7)
        #expect(again.in == 3 && again.out == 5 && again.zoomKeyframes?.map(\.scale) == cut.zoomKeyframes?.map(\.scale))
    }

    @Test func windowKeepsHandlesInsideTheFile() {
        #expect(ReverseClip.window(1...4, duration: 5) == 0...5)
        #expect(ReverseClip.window(10...12, duration: 60) == 8...14)
    }

    @Test func loopedOverlayOffsetMirrors() {
        #expect(abs(ReverseClip.mirroredOffset(1, duration: 2, length: 6) - 3) < 1e-9)
        #expect(abs(ReverseClip.mirroredOffset(1, duration: 14, length: 6) - 3) < 1e-9)
        #expect(ReverseClip.mirroredOffset(0, duration: 6, length: 6) == 0)
    }
}
