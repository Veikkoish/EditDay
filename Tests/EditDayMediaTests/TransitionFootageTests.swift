import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// A transition draws each clip as a plain cut draws it, whatever the clip is. While two clips dissolve, the picture must
/// be the plain cut's own frames mixed: the moving side at its time, the other side on its frame at the join.
@Suite(.heavyMedia, .enabled(if: renderHasFFmpeg)) struct TransitionFootageTests {
    final class Footage: Sendable {
        let dir: URL, moving: URL, hdr: URL, turned: URL
        init() throws {
            dir = try RenderTestSupport.tempDir()
            moving = dir.appendingPathComponent("moving.mp4")
            hdr = dir.appendingPathComponent("hdr.mov")
            turned = dir.appendingPathComponent("turned.mp4")
            let scene = ["-f", "lavfi", "-i", "testsrc2=s=180x320:r=30:d=4"]
            try RenderTestSupport.run(scene + ["-c:v", "libx264", "-g", "300", "-crf", "12", "-pix_fmt", "yuv420p", moving.path])
            try RenderTestSupport.run(scene + [
                "-pix_fmt", "yuv420p10le", "-c:v", "libx265", "-tag:v", "hvc1", "-crf", "12",
                "-x265-params", "log-level=0:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc",
                "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc", hdr.path,
            ])
            let flat = dir.appendingPathComponent("flat.mp4")
            try RenderTestSupport.run(["-f", "lavfi", "-i", "testsrc=s=320x180:r=25:d=4", "-c:v", "libx264", "-pix_fmt", "yuv420p", flat.path])
            try RenderTestSupport.run(["-display_rotation", "-90", "-i", flat.path, "-c", "copy", turned.path])
        }
        deinit { try? FileManager.default.removeItem(at: dir) }
    }
    static let shared = Result { try Footage() }

    enum Case: CaseIterable {
        case sameRecording, hdrInto709, hdrOnBothSides, rotatedInto, steadied, marked, zoomed, faster, hiddenBefore, hiddenAfter, turnedAndPlaced
    }

    static func timeline(_ footage: Case) -> RenderTimeline {
        let first = footage == .hdrInto709 || footage == .hdrOnBothSides ? "hdr" : footage == .rotatedInto ? "turned" : "moving"
        var a = RenderTimeline.Segment(sourceId: first, sourceIn: 0.2, sourceOut: 1.2, outputStart: 0)
        if footage == .faster { (a.sourceOut, a.speed) = (1.7, 1.5) }
        var b = RenderTimeline.Segment(sourceId: footage == .hdrOnBothSides ? "hdr" : "moving", sourceIn: 2.5, sourceOut: 3.5, outputStart: 1)
        (a.cutID, b.cutID) = ("c1", "c2")
        switch footage {
        case .marked:
            // Both are still being drawn at the join.
            let box = NormalizedRect(x: 0.2, y: 0.3, width: 0.5, height: 0.3)
            a.highlights = [PictureHighlight(id: "h", shape: .ellipse, rect: box, start: 0.9, draw: 1, width: 0.03)]
            b.highlights = [PictureHighlight(id: "h", shape: .ellipse, rect: box, start: 2.3, draw: 1, color: "#00FF00", width: 0.03)]
        case .zoomed:
            a.zoomKeyframes = [ZoomKeyframe(sourceTime: 0.2, scale: 1), ZoomKeyframe(sourceTime: 1.2, scale: 1.6)]
            b.zoomKeyframes = [ZoomKeyframe(sourceTime: 2.5, scale: 1.4), ZoomKeyframe(sourceTime: 3.5, scale: 1)]
        case .turnedAndPlaced:
            a.orientation = ClipOrientation(rotation: 90, flipX: true)
            b.transform = OverlayTransform(x: 0.1, scale: 0.6, opacity: 0.7)
        case .hiddenBefore: a.hidden = true
        case .hiddenAfter: b.hidden = true
        default: break
        }
        return RenderTimeline(width: 90, height: 160, fps: 30, segments: [a, b], captions: [])
    }

    static func frames(_ timeline: RenderTimeline, _ numbers: [Int], steady: SteadySet) async throws -> [Int: [UInt8]] {
        let footage = try shared.get()
        let built = try await CompositionBuilder.build(timeline: timeline, sources: ["moving": footage.moving, "hdr": footage.hdr, "turned": footage.turned],
                                                       renderID: UUID(), steady: steady)
        let generator = TransitionRenderTests.generator(built)
        var out: [Int: [UInt8]] = [:]
        for n in numbers { out[n] = try values(try await TransitionRenderTests.frame(generator, n)) }
        return out
    }

    @Test(arguments: Case.allCases) func eachSideIsWhatThePlainCutShows(_ footage: Case) async throws {
        var timeline = Self.timeline(footage), steady = SteadySet()
        if footage == .steadied {
            // Shakes the whole time, so a frame steadied for another moment is in another place.
            let motion = CameraMotion(aspect: 320.0 / 180, frames: (0..<120).map {
                let t = Double($0) / 30
                return .init(time: t, run: 0, map: AffineMap(tx: 0.05 * sin(t * 21), ty: 0.05 * cos(t * 17)))
            })
            steady[cut: "c1"] = SteadyPath(motion, Stabilization())
            steady[cut: "c2"] = SteadyPath(motion, Stabilization())
            #expect((steady[cut: "c1"]?.zoom ?? 1) > 1.02)
        }
        let join = 30, asked = [24, 27, 29, 30, 32, 35]
        let plain = try await Self.frames(timeline, asked, steady: steady)
        timeline.segments[1].transition = ClipTransition(.dissolve, seconds: 0.5)
        let drawn = try await Self.frames(timeline, asked.shuffled(), steady: steady)
        let last = try #require(plain[join - 1]), next = try #require(plain[join])
        #expect(Self.apart(last, next).mean > 8, "the clips differ, or this shows nothing")
        for n in asked {
            let own = try #require(plain[n]), mix = TransitionLook(.dissolve, at: 0.5 + Double(n - join) / 30 / 0.5).mix
            let before = n < join ? own : last, after = n < join ? next : own
            let wanted = zip(before, after).map { UInt8((Double($0) * (1 - mix) + Double($1) * mix).rounded()) }
            let off = Self.apart(try #require(drawn[n]), wanted)
            #expect(off.mean < 1 && off.most <= 6, "\(footage) frame \(n): \(off)")
        }
    }

    /// A gap is black, and nothing leads across it.
    @Test func acrossAGapNothingChanges() async throws {
        var timeline = Self.timeline(.sameRecording)
        timeline.segments[1].outputStart = 1.2
        let asked = [25, 29, 30, 33, 35, 36, 40], plain = try await Self.frames(timeline, asked, steady: SteadySet())
        timeline.segments[1].transition = ClipTransition(.zoom)
        #expect(try await Self.frames(timeline, asked, steady: SteadySet()) == plain)
    }

    /// The numbers as drawn. In another colour space than the image's own they are bent by its curve, and a mix no longer adds up.
    static func values(_ image: CGImage) throws -> [UInt8] {
        let space = try #require(image.colorSpace)
        var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try out.withUnsafeMutableBytes { raw in
            let c = try #require(CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                           space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return out
    }

    static func apart(_ a: [UInt8], _ b: [UInt8]) -> (mean: Double, most: Int) {
        let off = zip(a, b).map { abs(Int($0) - Int($1)) }
        return (Double(off.reduce(0, +)) / Double(max(1, off.count)), off.max() ?? 0)
    }
}
