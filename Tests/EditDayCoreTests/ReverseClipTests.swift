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
        for t in [3.2, 3.6, 3.9, 4.2, 4.4, 4.8] {
            #expect(abs(ZoomKeyframe.scale(at: t, keys: cut.zoomKeyframes ?? [])
                - ZoomKeyframe.scale(at: 7 - t, keys: back.zoomKeyframes ?? [])) < 0.005)
        }
        let again = ReverseClip.mirror(back, source: "a", end: 7)
        #expect(again.in == 3 && again.out == 5 && again.zoomKeyframes?.map(\.scale) == cut.zoomKeyframes?.map(\.scale))
        #expect(zip(again.zoomKeyframes ?? [], cut.zoomKeyframes ?? []).allSatisfy { abs($0.sourceTime - $1.sourceTime) < 1e-9 })
    }

    /// Every mix of held, eased and even steps shows the same zoom at the mirrored moment (a jump takes 1 ms, so a move
    /// into it may be off by a hair), and turning it back gives the same keys.
    @Test func everyKindOfKeyMirrorsExactly() {
        let kinds: [KeyframeInterpolation] = [.hold, .linear, .smooth]
        for mix in 0..<81 {
            let keys = (0..<5).map { i in
                ZoomKeyframe(sourceTime: 10 + Double(i), scale: [1, 2, 1.5, 1.5, 3][i],
                             interpolation: i < 4 ? kinds[mix / [1, 3, 9, 27][i] % 3] : .smooth)
            }
            var cut = Cut(id: "c", source: "a", in: 9, out: 16)
            cut.zoomKeyframes = keys
            let back = ReverseClip.mirror(cut, source: "r", end: 20), again = ReverseClip.mirror(back, source: "a", end: 20)
            for step in 0..<70 {
                let t = 9.05 + Double(step) / 10, value = ZoomKeyframe.scale(at: t, keys: keys)
                #expect(abs(ZoomKeyframe.scale(at: 20 - t, keys: back.zoomKeyframes ?? []) - value) < 0.005, "mix \(mix) at \(t)")
                #expect(abs(ZoomKeyframe.scale(at: t, keys: again.zoomKeyframes ?? []) - value) < 1e-9, "mix \(mix) at \(t), twice")
            }
            #expect(again.zoomKeyframes?.count == 5)
        }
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
