import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Phase 3 review fixes: join fades, tick placement, early-peak limiting, noisy silence, overlay cache generations.
@Suite struct RenderFixesTests {
    // MARK: Join fades

    /// Two sine segments with a phase jump (π/2, from 0 to the crest) at the join: |Δ| per sample is ≤ ~0.06 inside a sine at 440 Hz,
    /// but ~1.0 across the unfaded join.
    @Test func joinFadesRemoveClick() {
        let rate = 48_000.0
        let a = dspSine(frequency: 440, amplitudeDB: -6, seconds: 0.5, sampleRate: rate)
        let b = dspSine(frequency: 440, amplitudeDB: -6, seconds: 0.5, sampleRate: rate,
                        phase: 2 * .pi * 440 * 0.5 + .pi / 2)
        let raw = a + b
        let join = a.count
        func maxDelta(_ x: [Float]) -> Float {
            (join - 400..<join + 400).map { abs(x[$0] - x[$0 - 1]) }.max() ?? 0
        }
        #expect(maxDelta(raw) > 0.3, "test signal must click without fades")
        var faded = raw
        AudioPass.applyJoinFades(&faded, channels: 1, ranges: [0..<0.5, 0.5..<1.0], sampleRate: rate)
        let delta = maxDelta(faded)
        #expect(delta < 0.05, "max delta near join \(delta)")
        // Away from the joins the audio is untouched.
        #expect(faded[12_000] == raw[12_000])
        #expect(faded[join + 12_000] == raw[join + 12_000])
    }

    @Test func joinFadesClampToShortSegmentsAndStereo() {
        var x = [Float](repeating: 1, count: 2 * 100)  // 100 stereo frames, shorter than 2 × 192
        AudioPass.applyJoinFades(&x, channels: 2, ranges: [0..<100.0 / 48_000])
        #expect(x[0] < 0.01 && x[1] < 0.01 && x[198] < 0.01 && x[199] < 0.01)
        #expect(x[98] > 0.99 && x[99] > 0.99)
    }

    // MARK: Tick placement

    @Test func placementsAreCumulativeForArbitraryDoubles() {
        var segments: [RenderTimeline.Segment] = []
        var t = 0.0
        for i in 0..<50 {
            let d = 1.23456789 + Double(i) * 0.0101010101
            segments.append(.init(sourceId: "a", sourceIn: Double(i) * 0.37, sourceOut: Double(i) * 0.37 + d,
                                  outputStart: t))
            t += d
        }
        let placed = CompositionBuilder.placements(segments)
        for i in 1..<placed.count {
            #expect(placed[i].start == placed[i - 1].end, "segment \(i)")
        }
        #expect(abs((placed.last?.end.seconds ?? 0) - t) < 1e-3)
    }

    @Test func buildAcceptsNonCentisecondBoundaries() async throws {
        let url = try #require(Bundle.module.url(forResource: "rotated", withExtension: "mp4", subdirectory: "Fixtures"))
        let d1 = 0.123456789, d2 = 0.31234567, d3 = 0.2222222
        let timeline = RenderTimeline(width: 180, height: 320, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0, sourceOut: d1, outputStart: 0),
            .init(sourceId: "a", sourceIn: 0.3, sourceOut: 0.3 + d2, outputStart: d1),
            .init(sourceId: "a", sourceIn: 0.7, sourceOut: 0.7 + d3, outputStart: d1 + d2),
        ], captions: [])
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": url], renderID: UUID())
        #expect(abs(built.duration.seconds - (d1 + d2 + d3)) < 1e-4)
        #expect(built.segmentRanges[1].start == built.segmentRanges[0].end)
        #expect(built.segmentRanges[2].start == built.segmentRanges[1].end)
    }

    // MARK: Limiter

    /// A spike in the first 2 ms is limited by the gain curve itself, not by the static fallback: audio well after
    /// the spike stays bit-identical.
    @Test func earlyPeakIsLimited() {
        let rate = 48_000.0
        var x = dspSine(frequency: 220, amplitudeDB: -20, seconds: 1, sampleRate: rate)
        for i in 48..<72 { x[i] = i.isMultiple(of: 2) ? 0.99 : -0.99 }  // burst at 1.0–1.5 ms
        let original = x
        Limiter.process(&x, sampleRate: rate, ceilingDBTP: -6)
        let out = LoudnessMeter.measure(samples: x, sampleRate: rate, channels: 1)
        #expect(out.truePeakDBTP <= -6 + 0.1, "\(out)")
        // After the 50 ms release has recovered (19 time constants) the audio is within 0.1 dB of the input; the old
        // 1.0-padded attack left the spike to the static fallback, which attenuated everything by several dB.
        let ratio = (46_000..<46_100).map { abs(x[$0]) }.reduce(0, +) / (46_000..<46_100).map { abs(original[$0]) }.reduce(0, +)
        #expect(ratio > 0.99, "later audio scaled by \(ratio)")
    }

    // MARK: Silence

    /// Phone-like audio: tone at −15 dBFS over a −45 dBFS noise floor. The old p95 − 40 dB threshold (−55) sits
    /// under the noise, so no gap was found.
    @Test func silenceFoundOverNoiseFloor() {
        let rate = 16_000.0
        var x = dspSine(frequency: 300, amplitudeDB: -15 + 3.01, seconds: 6, sampleRate: rate)  // RMS −15 dBFS
        for i in Int(2.0 * rate)..<Int(3.0 * rate) { x[i] = 0 }
        for i in Int(4.5 * rate)..<Int(5.0 * rate) { x[i] = 0 }
        var seed: UInt64 = 7
        let noiseRMS = Float(pow(10, -45.0 / 20))
        for i in x.indices {  // uniform noise in [−a, a] has RMS a/√3
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let u = Float(Double(seed >> 11) / Double(1 << 53)) * 2 - 1
            x[i] += u * noiseRMS * 1.7320508
        }
        let ranges = SilenceDetector.detect(samples: x, sampleRate: rate, thresholdDB: -40, minDuration: 0.3)
        #expect(ranges.count == 2, "\(ranges)")
        guard ranges.count == 2 else { return }
        #expect(abs(ranges[0].lowerBound - 2.0) <= 0.03 && abs(ranges[0].upperBound - 3.0) <= 0.03, "\(ranges)")
        #expect(abs(ranges[1].lowerBound - 4.5) <= 0.03 && abs(ranges[1].upperBound - 5.0) <= 0.03, "\(ranges)")
    }

    // MARK: Overlay registry

    struct NoCaption: LayerProvider {
        func caption(index: Int, text: String, canvas: CGSize) -> OverlayImage? { nil }
        func still(cutawayID: String, canvas: CGSize) -> OverlayImage? { nil }
    }

    @Test func overlayRegistryGenerations() {
        let id = UUID()
        #expect(OverlayRegistry.entry(for: id) == nil)
        OverlayRegistry.register(NoCaption(), for: id)
        let first = OverlayRegistry.entry(for: id)?.generation
        OverlayRegistry.register(NoCaption(), for: id)
        let second = OverlayRegistry.entry(for: id)?.generation
        #expect(first != nil && second != nil && first != second)
        OverlayRegistry.unregister(id)
        #expect(OverlayRegistry.entry(for: id) == nil && OverlayRegistry.provider(for: id) == nil)
    }
}
