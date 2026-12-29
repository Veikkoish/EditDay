import AVFoundation
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Freeze frames in the composition itself. The counted recording is a little brighter in each frame.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct FreezeFrameRenderTests {
    private static func timeline(_ parts: [(from: Double, to: Double, freeze: Double?)], source: String = "n") -> RenderTimeline {
        var at = 0.0, segments: [RenderTimeline.Segment] = []
        for (i, part) in parts.enumerated() {
            var segment = RenderTimeline.Segment(sourceId: source, sourceIn: part.from, sourceOut: part.to, outputStart: at)
            (segment.cutID, segment.freeze) = ("c\(i)", part.freeze)
            if part.freeze != nil { segment.includeAudio = false }
            segments.append(segment)
            at += part.to - part.from
        }
        return RenderTimeline(width: 90, height: 160, fps: 30, segments: segments, captions: [])
    }

    private static func build(_ timeline: RenderTimeline, cutout: CutoutInput? = nil) async throws -> BuiltComposition {
        let footage = try TransitionRenderTests.shared.get()
        return try await TransitionRenderTests.build(timeline, ["n": footage.counted, "a": footage.takes, "s": footage.sideways], cutout: cutout)
    }

    /// Every output frame shows exactly the frame of the recording it should, asked for in any order.
    @Test func everyFrameIsTheRightOne() async throws {
        // A frame, the middle of a frame, the first and the last there is; two stills beside each other; footage right after.
        let parts: [(from: Double, to: Double, freeze: Double?)] = [
            (0.5, 1, nil), (1, 1.5, 1), (1, 1.4, nil), (2, 2.3, 1.418), (0, 0.3, 0), (3.5, 3.8, 3.999), (3.5, 3.8, 17), (1.4, 1.8, nil),
        ]
        let timeline = Self.timeline(parts), generator = TransitionRenderTests.generator(try await Self.build(timeline))
        // What each frame of the recording looks like.
        let whole = TransitionRenderTests.generator(try await Self.build(Self.timeline([(0, 4, nil)])))
        var looks: [Int] = []
        for n in 0..<120 { looks.append(TransitionRenderTests.color(try await TransitionRenderTests.frame(whole, n)).g) }
        #expect(zip(looks, looks.dropFirst()).allSatisfy { $0 <= $1 } && Set(looks).count > 110, "nearly each frame can be told from the next: \(looks)")
        for n in (0..<Int((timeline.duration * 30).rounded())).shuffled() {
            let segment = try #require(timeline.segments.last { $0.outputStart <= Double(n) / 30 + 1e-6 })
            let second = segment.freeze ?? segment.sourceIn + Double(n) / 30 - segment.outputStart
            let wanted = min(119, Int((second * 30 + 1e-6).rounded(.down)))
            let shown = TransitionRenderTests.color(try await TransitionRenderTests.frame(generator, n)).g
            #expect(shown == looks[wanted], "frame \(n) of \(segment.cutID ?? ""): \(shown), not \(looks[wanted]) (\(wanted))")
        }
    }

    /// A silent clip beside its own still: the same settings, and still not one run of footage.
    @Test func aStillIsNotPartOfTheFootageBesideIt() async throws {
        var timeline = Self.timeline([(0, 1, nil), (1, 2, 1), (2, 3, nil)])
        for i in timeline.segments.indices { timeline.segments[i].includeAudio = false }
        let built = try await Self.build(timeline)
        #expect(built.videoTracks.count == 1 && built.duration.seconds == 3)
        let generator = TransitionRenderTests.generator(built)
        let a = try await TransitionRenderTests.frame(generator, 31), b = try await TransitionRenderTests.frame(generator, 58), c = try await TransitionRenderTests.frame(generator, 61)
        #expect(TransitionRenderTests.same(a, b) && !TransitionRenderTests.same(b, c))
    }

    @Test func theCameraIsSilent() async throws {
        var timeline = Self.timeline([(0, 1, nil), (1, 2, 1), (4, 5, nil)], source: "a")
        timeline.segments[1].includeAudio = nil  // even if a file says otherwise
        let sound = try await AudioPass.read(try await Self.build(timeline), frames: 144_000), channels = sound.count / 144_000
        func loud(_ range: ClosedRange<Double>) -> Float {
            sound[Int(range.lowerBound * 48_000) * channels..<Int(range.upperBound * 48_000) * channels].reduce(0) { max($0, abs($1)) }
        }
        #expect(loud(0.1...0.9) > 0.05 && loud(1.01...1.99) == 0 && loud(2.1...2.9) > 0.05)
    }

    /// The mask of the person stands still with them.
    @Test func theCutoutStandsStillToo() async throws {
        let matte = try TransitionRenderTests.shared.get().dir.appendingPathComponent("matte-\(UUID().uuidString).mp4")
        // The person is left for a second and right after it.
        try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=black:s=90x160:r=30:d=6,geq=lum='if(lt(T,1),if(lt(X,45),235,16),if(lt(X,45),16,235))':cb=128:cr=128",
                                   "-c:v", "libx264", "-g", "300", "-crf", "8", "-pix_fmt", "yuv420p", matte.path])
        var timeline = Self.timeline([(0, 0.8, nil), (0.8, 1.8, 0.8), (1.2, 1.8, nil)], source: "a")
        timeline.compositionSections = [CompositionSection(startMs: 0, endMs: 5000, mode: .cutout, colorHex: "#00FF00")]
        let generator = TransitionRenderTests.generator(try await Self.build(timeline, cutout: CutoutInput(mattes: ["a": matte], background: nil)))
        for (n, left) in [(20, true), (24, true), (40, true), (53, true), (54, false)] {
            let image = try await TransitionRenderTests.frame(generator, n)
            let person = TransitionRenderTests.color(image, left ? 0.2 : 0.8), backdrop = TransitionRenderTests.color(image, left ? 0.8 : 0.2)
            #expect(person.r > 170 && person.g < 80 && backdrop.g > 200, "frame \(n): \(person) \(backdrop)")
        }
    }

    /// A still can come into view and go like any clip; the join holds it, not what was cut away.
    @Test(arguments: TransitionKind.known) func transitionsBesideAStill(_ kind: TransitionKind) async throws {
        var timeline = Self.timeline([(0.5, 1.5, nil), (1.5, 2.5, 1.95), (4, 5, nil)], source: "a")
        for i in 1...2 { timeline.segments[i].transition = ClipTransition(kind, seconds: 0.6) }
        let generator = TransitionRenderTests.generator(try await Self.build(timeline))
        for n in [25, 29, 30, 34, 45, 55, 59, 60, 65] {
            let (px, w, h) = RenderTestSupport.rgba(try await TransitionRenderTests.frame(generator, n))
            #expect(!stride(from: 0, to: w * h * 4, by: 4).contains { px[$0 + 1] > 70 }, "\(kind) frame \(n) shows the removed take")
        }
        let middle = TransitionRenderTests.color(try await TransitionRenderTests.frame(generator, 45))
        #expect(middle.r > 180 && middle.b < 80)
    }
}
