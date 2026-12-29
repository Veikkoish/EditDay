import AVFoundation
import CoreGraphics
import CoreImage
import EditDayCore
import Foundation
import Testing
import VideoToolbox
@testable import EditDayMedia

/// Transitions through the real compositor. The recording is red (0–2 s), then a removed take in green (2–4 s), then
/// blue (4–6 s), so any frame of the removed take shows as green.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct TransitionRenderTests {
    static let kinds = TransitionKind.known

    final class Footage: Sendable {
        let dir: URL, takes: URL, counted: URL, sideways: URL

        init() throws {
            dir = try RenderTestSupport.tempDir()
            takes = dir.appendingPathComponent("takes.mov")
            counted = dir.appendingPathComponent("counted.mp4")
            sideways = dir.appendingPathComponent("sideways.mp4")
            // One keyframe only: every held frame has to be found by decoding from the start. Uncompressed 48 kHz sound:
            // AVFoundation does not read AAC or 44.1 kHz to exactly the same samples each time.
            try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=0xD02020:s=90x160:r=30:d=2",
                                       "-f", "lavfi", "-i", "color=c=0x20D020:s=90x160:r=30:d=2",
                                       "-f", "lavfi", "-i", "color=c=0x2020D0:s=90x160:r=30:d=2",
                                       "-f", "lavfi", "-i", "aevalsrc=0.3*sin(2*PI*440*t):s=48000:d=6",
                                       "-filter_complex", "[0][1][2]concat=n=3[v]", "-map", "[v]", "-map", "3", "-c:v", "libx264", "-g", "300",
                                       "-crf", "12", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le", takes.path])
            // Brightness counts the frames.
            try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=black:s=64x64:r=30:d=4,geq=lum='16+N*1.7':cb=128:cr=128",
                                       "-c:v", "libx264", "-g", "300", "-bf", "3", "-crf", "6", "-pix_fmt", "yuv420p", counted.path])
            let flat = dir.appendingPathComponent("flat.mp4")
            try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=0xD0D020:s=320x180:r=25:d=3", "-c:v", "libx264", "-pix_fmt", "yuv420p", flat.path])
            try RenderTestSupport.run(["-display_rotation", "-90", "-i", flat.path, "-c", "copy", sideways.path])
        }
        deinit { try? FileManager.default.removeItem(at: dir) }
    }
    static let shared = Result { try Footage() }

    static func takes(_ kind: TransitionKind?, seconds: Double = 0.6, out: Double = 2, into: Double = 4) -> RenderTimeline {
        var timeline = RenderTimeline(width: 90, height: 160, fps: 30, segments: [
            .init(sourceId: "a", sourceIn: 0.5, sourceOut: out, outputStart: 0),
            .init(sourceId: "a", sourceIn: into, sourceOut: into + 1.5, outputStart: out - 0.5),
        ], captions: [])
        timeline.segments[0].cutID = "c1"
        timeline.segments[1].cutID = "c2"
        timeline.segments[1].transition = kind.map { ClipTransition($0, seconds: seconds) }
        return timeline
    }

    static func build(_ timeline: RenderTimeline, _ sources: [String: URL]? = nil, assets: [String: URL] = [:], renderID: UUID = UUID(),
                      cutout: CutoutInput? = nil) async throws -> BuiltComposition {
        let footage = try shared.get()
        return try await CompositionBuilder.build(timeline: timeline, sources: sources ?? ["a": footage.takes, "s": footage.sideways],
                                                  cutawayAssets: assets, renderID: renderID, cutout: cutout)
    }

    static func generator(_ built: BuiltComposition) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return generator
    }

    static func frame(_ generator: AVAssetImageGenerator, _ n: Int, fps: Int32 = 30) async throws -> CGImage {
        try await generator.image(at: CMTime(value: CMTimeValue(n), timescale: fps)).image
    }

    /// The colour at a place on the canvas, 0…1 from the top left.
    static func color(_ image: CGImage, _ x: Double = 0.5, _ y: Double = 0.5) -> (r: Int, g: Int, b: Int) {
        let (px, w, h) = RenderTestSupport.rgba(image)
        let i = (min(h - 1, Int(y * Double(h))) * w + min(w - 1, Int(x * Double(w)))) * 4
        return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
    }

    static func same(_ a: CGImage, _ b: CGImage) -> Bool { RenderTestSupport.rgba(a).pixels == RenderTestSupport.rgba(b).pixels }

    @Test(arguments: kinds) func theRemovedTakeNeverShows(_ kind: TransitionKind) async throws {
        // At a take's very edge, and in the middle of a source frame. Order of asking is shuffled, as when scrubbing.
        for (out, into) in [(2.0, 4.0), (1.987, 4.011), (1.7, 4.45)] {
            let generator = Self.generator(try await Self.build(Self.takes(kind, seconds: 0.6, out: out, into: into)))
            let join = Int(((out - 0.5) * 30).rounded())
            for n in (join - 12...join + 12).shuffled() {
                let (px, w, h) = RenderTestSupport.rgba(try await Self.frame(generator, n))
                let green = stride(from: 0, to: w * h * 4, by: 4).filter { px[$0 + 1] > 70 }.count
                #expect(green == 0, "\(kind) \(out) frame \(n)")
            }
        }
    }

    @Test(arguments: kinds) func startMiddleAndEnd(_ kind: TransitionKind) async throws {
        let plain = Self.generator(try await Self.build(Self.takes(nil))), drawn = Self.generator(try await Self.build(Self.takes(kind)))
        // 0.6 s around the join at 1.5 s: frames 36…53.
        for n in [0, 20, 35, 36, 54, 70, 89] {
            #expect(Self.same(try await Self.frame(plain, n), try await Self.frame(drawn, n)), "\(kind) frame \(n) is outside the transition")
        }
        let before = try await Self.frame(drawn, 40), middle = try await Self.frame(drawn, 45), after = try await Self.frame(drawn, 50)
        switch kind {
        case .dissolve, .zoom:
            let c = Self.color(middle)
            #expect(abs(c.r - c.b) < 6 && (100...140).contains(c.r), "half of each: \(c)")
            if kind == .dissolve {
                #expect(Self.color(before).r > Self.color(before).b && Self.color(before).b > 45, "\(Self.color(before))")
                #expect(Self.color(after).b > Self.color(after).r && Self.color(after).r > 45, "\(Self.color(after))")
            }
        case .dip:
            #expect(Self.color(middle) == (0, 0, 0))
            #expect((40...190).contains(Self.color(before).r) && Self.color(before).b < 45)
            #expect((40...190).contains(Self.color(after).b) && Self.color(after).r < 45)
        case .slide, .whip:
            // The new picture comes in from the right.
            #expect(Self.color(middle, 0.1).r > 150 && Self.color(middle, 0.9).b > 150)
            #expect(Self.color(before, 0.05).r > 180 && Self.color(after, 0.95).b > 180)
            let seam = (0..<90).map { Self.color(middle, (Double($0) + 0.5) / 90) }
            #expect(seam.allSatisfy { $0.r + $0.b > 200 }, "no dark seam between the pictures")
        case .unknown: break
        }
    }

    @Test func colorAndDirection() async throws {
        var timeline = Self.takes(.dip)
        timeline.segments[1].transition?.color = "#FFFFFF"
        #expect(Self.color(try await Self.frame(Self.generator(try await Self.build(timeline)), 45)).g > 250)
        for (way, new) in [(TransitionDirection.right, (0.1, 0.5)), (.up, (0.5, 0.95)), (.down, (0.5, 0.05)), (.left, (0.9, 0.5))] {
            timeline.segments[1].transition = ClipTransition(.slide, seconds: 0.6, direction: way)
            let image = try await Self.frame(Self.generator(try await Self.build(timeline)), 45)
            #expect(Self.color(image, new.0, new.1).b > 150 && Self.color(image, 1 - new.0, 1 - new.1).r > 150, "\(way)")
        }
    }

    /// What is held is the very frame a plain cut shows beside the join, at any speed and off the frame grid.
    @Test(arguments: [1.0, 2, 0.5, 1.1, 3.7]) func heldFramesAreTheEdgeFrames(_ speed: Double) async throws {
        let counted = try Self.shared.get().counted
        for (out, into) in [(1.0, 2.0), (1.01, 2.513), (1.2, 2.0166)] {
            var first = RenderTimeline.Segment(sourceId: "a", sourceIn: 0.1, sourceOut: out, outputStart: 0)
            first.speed = speed
            var second = RenderTimeline.Segment(sourceId: "a", sourceIn: into, sourceOut: into + 0.9, outputStart: first.outputEnd)
            second.speed = speed
            second.transition = ClipTransition(.dissolve, seconds: 0.4)
            let timeline = RenderTimeline(width: 64, height: 64, fps: 30, segments: [first, second], captions: [])
            let built = try await Self.build(timeline, ["a": counted])
            let tracks = built.composition.tracks(withMediaType: .video)
            try #require(tracks.count == 2)
            func shown(_ track: AVCompositionTrack, _ time: CMTime) async throws -> Int {
                let alone = AVMutableComposition()
                let copy = try #require(alone.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
                try copy.insertTimeRange(CMTimeRange(start: .zero, end: built.duration), of: track, at: .zero)
                let generator = AVAssetImageGenerator(asset: alone)
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                return Self.color(try await generator.image(at: time).image).g
            }
            let place = try #require(CompositionBuilder.placeTransitions(timeline, placed: built.segmentRanges).first)
            let last = try await shown(tracks[0], place.lastBefore), next = try await shown(tracks[0], place.firstAfter)
            #expect(last != next)
            for part in [0.0, 0.5, 0.95] {
                let half = CMTimeMultiplyByFloat64(place.join - place.range.start, multiplier: part)
                #expect(try await shown(tracks[1], place.range.start + half) == next, "\(speed)× \(out): the next clip waits on its first frame")
                #expect(try await shown(tracks[1], place.join + half) == last, "\(speed)× \(out): the last clip stays on its last frame")
            }
        }
    }

    @Test func withoutTransitionsNothingIsAdded() async throws {
        func shape(_ built: BuiltComposition) -> [String] {
            built.videoComposition.instructions.map { i in
                "\(i.timeRange.start.value)+\(i.timeRange.duration.value) \((i.requiredSourceTrackIDs ?? []).map { "\($0)" })"
            } + ["\(built.videoTracks.count) \(built.composition.tracks.count) \(built.duration.value) \(built.joinRanges.map(\.start.value))"]
        }
        let plain = shape(try await Self.build(Self.takes(nil)))
        #expect(plain == ["0+45000 [\"1\"]", "45000+45000 [\"1\"]", "1 2 90000 [0, 45000]"])
        // Unknown, on the first clip, across a gap, or too short to see: all plain cuts.
        var first = Self.takes(nil), gap = Self.takes(.dissolve)
        first.segments[0].transition = ClipTransition(.dissolve)
        gap.segments[1].outputStart += 0.1
        #expect(shape(try await Self.build(first)) == plain)
        #expect(shape(try await Self.build(Self.takes(.unknown("spiral")))) == plain)
        #expect(shape(try await Self.build(Self.takes(.dissolve, seconds: 0.05))) == plain)
        #expect(try await Self.build(gap).videoTracks.count == 1)
        // A dip shows one clip at a time, so it needs no second track.
        let dip = try await Self.build(Self.takes(.dip)), dissolve = try await Self.build(Self.takes(.dissolve))
        #expect(dip.videoTracks.count == 1 && dissolve.videoTracks.count == 2)
        #expect(dissolve.duration.value == 90000 && dissolve.joinRanges.map(\.start.value) == [0, 45000])
        let sound = try await AudioPass.read(dissolve, frames: 144_000), before = try await AudioPass.read(Self.build(Self.takes(nil)), frames: 144_000)
        #expect(sound == before && sound.contains { abs($0) > 0.05 })
    }

    /// Another recording with its own size, rotation and frame rate; a clip with a transition at both ends; a split clip.
    @Test func otherRecordingsAndShortClips() async throws {
        var timeline = Self.takes(.dissolve, seconds: 2)
        timeline.segments[1] = .init(sourceId: "s", sourceIn: 1, sourceOut: 1.4, outputStart: 1.5)
        timeline.segments[1].transition = ClipTransition(.dissolve, seconds: 2)
        timeline.segments.append(.init(sourceId: "a", sourceIn: 4, sourceOut: 5, outputStart: 1.9))
        timeline.segments[2].transition = ClipTransition(.slide, seconds: 2)
        #expect(timeline.joins.map(\.seconds).map { ($0 * 100).rounded() } == [0, 40, 40])
        let built = try await Self.build(timeline), generator = Self.generator(built)
        #expect(built.videoTracks.count == 4)
        let half = Self.color(try await Self.frame(generator, 45)), middle = Self.color(try await Self.frame(generator, 51))
        #expect(half.r > 180 && (90...140).contains(half.g), "red and yellow: \(half)")
        #expect(middle.r > 180 && middle.g > 180, "only the short clip is left in its middle: \(middle)")
        #expect(built.videoComposition.instructions.count == 6)
    }

    @Test func switchedOffClipsFadeFromBlack() async throws {
        var timeline = Self.takes(.dissolve)
        timeline.segments[0].hidden = true
        let middle = Self.color(try await Self.frame(Self.generator(try await Self.build(timeline)), 45))
        #expect((90...120).contains(middle.b) && middle.r < 20, "\(middle)")
        timeline.segments[1].hidden = true
        #expect(try await Self.build(timeline).videoTracks.count == 1)
    }

    /// Each side keeps the layout it has on its own side of the join, and its own zoom.
    @Test func layoutsAndZoomBelongToTheClips() async throws {
        var timeline = Self.takes(.dissolve)
        timeline.compositionSections = [CompositionSection(startMs: 1500, endMs: 3000, mode: .video, scale: 0.5, colorHex: "#00FF00")]
        let generator = Self.generator(try await Self.build(timeline))
        let first = Self.color(try await Self.frame(generator, 37), 0.05, 0.05), last = Self.color(try await Self.frame(generator, 53), 0.05, 0.05)
        #expect(first.r > 190 && first.g < 60 && last.g > 240 && last.r < 40, "\(first) \(last)")
        let middle = Self.color(try await Self.frame(generator, 45), 0.05, 0.05), corner = Self.color(try await Self.frame(generator, 44), 0.05, 0.05)
        #expect(abs(middle.g - corner.g) < 30, "no jump at the join: \(corner) \(middle)")
        // The same layout on both sides: its backdrop stands still while the pictures slide.
        timeline.compositionSections[0].startMs = 0
        timeline.segments[1].transition = ClipTransition(.slide, seconds: 0.6)
        let sliding = try await Self.frame(Self.generator(try await Self.build(timeline)), 45)
        #expect(Self.color(sliding, 0.02, 0.02).g > 240 && Self.color(sliding, 0.98, 0.98).g > 240)
    }

    /// A person cut out of each take, over a backdrop: the held frame needs the held matte.
    @Test func cutoutHoldsItsMatte() async throws {
        let footage = try Self.shared.get(), matte = footage.dir.appendingPathComponent("matte-\(UUID().uuidString).mp4")
        // The person is the left half before the join and the right half after it, everything in the removed take.
        try RenderTestSupport.run(["-f", "lavfi", "-i", "color=c=black:s=90x160:r=30:d=6,geq=lum='if(lt(T,2),if(lt(X,45),235,16),if(lt(T,4),235,if(lt(X,45),16,235)))':cb=128:cr=128",
                                   "-c:v", "libx264", "-g", "300", "-crf", "8", "-pix_fmt", "yuv420p", matte.path])
        var timeline = Self.takes(.dissolve)
        timeline.compositionSections = [CompositionSection(startMs: 0, endMs: 3000, mode: .cutout, colorHex: "#FFFFFF")]
        let input = CutoutInput(mattes: ["a": matte], background: nil)
        let built = try await Self.build(timeline, cutout: input), generator = Self.generator(built)
        #expect(built.videoTracks.count == 4)
        for n in [40, 44, 45, 50] {
            let image = try await Self.frame(generator, n), left = Self.color(image, 0.2), right = Self.color(image, 0.8)
            #expect(left.r > 180 && left.b > 30 && right.b > 180 && right.r > 30, "frame \(n): \(left) \(right)")
            #expect(left.g > 30 && right.g > 30, "frame \(n): half of the backdrop shows through")
        }
    }

    /// Graphics and captions stand still while the pictures under them move.
    @Test func overlaysDoNotMove() async throws {
        var timeline = Self.takes(.whip)
        timeline.cutaways = [.init(id: "p", kind: "photo", asset: "p.png", outputStart: 1, outputEnd: 1.52,
                                   placement: LayerPlacement(box: NormalizedRect(x: 0, y: 0, width: 0.5, height: 0.25), fit: .cover))]
        let id = UUID()
        OverlayRegistry.register(try CutawayRenderTests.provider(), for: id)
        defer { OverlayRegistry.unregister(id) }
        let still = try CutawayRenderTests.fixture("still64", "png")
        let generator = Self.generator(try await Self.build(timeline, assets: ["p": still], renderID: id))
        let quiet = Self.color(try await Self.frame(generator, 32), 0.2, 0.1)
        for n in [40, 44, 45] { #expect(Self.color(try await Self.frame(generator, n), 0.2, 0.1) == quiet, "frame \(n)") }
    }

    /// Reading a video from start to end and asking for single frames give the same pictures.
    @Test(arguments: kinds) func readingEqualsAsking(_ kind: TransitionKind) async throws {
        let built = try await Self.build(Self.takes(kind)), generator = Self.generator(built)
        let reader = try AVAssetReader(asset: built.composition)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: built.videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = built.videoComposition
        reader.add(output)
        #expect(reader.startReading())
        let input = BlockingTransfer(value: output)
        let (n, read) = await BlockingIO.run { _ in
            var n = 0, read: [Int: CGImage] = [:]
            while let sample = input.value.copyNextSampleBuffer() {
                defer { n += 1 }
                guard (34...56).contains(n), let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &read[n])
            }
            return (n, read)
        }
        #expect(n == 90 && read.count == 23 && reader.status == .completed)
        for (n, image) in read {
            let off = RenderTestSupport.meanAbsDiff(image, try await Self.frame(generator, n))
            #expect(off < 1, "\(kind) frame \(n): \(off)")
        }
    }
}
