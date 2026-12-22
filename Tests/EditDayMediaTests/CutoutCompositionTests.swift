import AVFoundation
import CoreGraphics
import CoreImage
import EditDayCore
import Foundation
import Testing
@testable import EditDayMedia

/// Phase 7 layout C: matte/background tracks are added only for a cutout input, and a looping background covers
/// the whole output.
@Suite struct CutoutCompositionTests {
    static func fixture(_ name: String, _ ext: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    }

    /// 3 s of output from three back-to-back 1 s segments of `rotated.mp4`, with a video cutaway in the middle.
    static func timeline() -> RenderTimeline {
        RenderTimeline(
            width: 64, height: 64, fps: 30,
            segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 0),
                       .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 1),
                       .init(sourceId: "a", sourceIn: 0, sourceOut: 1, outputStart: 2)],
            captions: [], cutaways: [.init(id: "c", kind: "video", asset: "rotated.mp4", outputStart: 1.2, outputEnd: 1.8)])
    }

    static func instructions(_ built: BuiltComposition) -> [EditDayInstruction] {
        built.videoComposition.instructions.compactMap { $0 as? EditDayInstruction }
    }

    static func shape(_ built: BuiltComposition) -> [String] {
        instructions(built).map { i in
            "\(i.timeRange.start.value)-\(i.timeRange.end.value) t\(i.trackID) req\((i.requiredSourceTrackIDs ?? []).map { "\($0)" }) c\(i.cutaway?.id ?? "-") cut\(i.cutout == nil ? "-" : "y")"
        }
    }

    @Test func nonCutoutCompositionIsUnchanged() async throws {
        let rotated = try Self.fixture("rotated", "mp4")
        let sources = ["a": rotated], assets = ["c": rotated]
        let plain = try await CompositionBuilder.build(timeline: Self.timeline(), sources: sources, cutawayAssets: assets,
                                                       renderID: UUID())
        // nil and a cutout input without any matte (preview before the first eday render) add nothing.
        for cutout in [nil, CutoutInput(mattes: [:], background: .still),
                       CutoutInput(mattes: [:], background: .video(url: rotated, loops: true, crop: nil))] {
            let built = try await CompositionBuilder.build(timeline: Self.timeline(), sources: sources,
                                                           cutawayAssets: assets, renderID: UUID(), cutout: cutout)
            #expect(built.videoTracks.count == plain.videoTracks.count && built.videoTracks.count == 2)
            #expect(built.composition.tracks.count == plain.composition.tracks.count)
            #expect(Self.shape(built) == Self.shape(plain))
            #expect(Self.instructions(built).allSatisfy { $0.cutout == nil })
            #expect(built.cutawayNotes == plain.cutawayNotes && built.drawnCutaways == 1)
        }
    }

    @Test func loopingBackgroundCoversTheWholeOutput() async throws {
        let rotated = try Self.fixture("rotated", "mp4"), alpha = try Self.fixture("alpha64", "mov")
        // The matte here is just a second copy of the source (same geometry); alpha64 is 0.67 s long.
        let input = CutoutInput(mattes: ["a": rotated], background: .video(url: alpha, loops: true, crop: nil))
        let built = try await CompositionBuilder.build(timeline: Self.timeline(), sources: ["a": rotated],
                                                       cutawayAssets: ["c": rotated], renderID: UUID(), cutout: input)
        #expect(built.cutawayNotes.isEmpty, "\(built.cutawayNotes)")
        #expect(built.videoTracks.count == 4)  // A, cutaway, matte, background
        let instructions = Self.instructions(built)
        let cutouts = instructions.compactMap(\.cutout)
        #expect(cutouts.count == instructions.count)
        let bgID = try #require(cutouts.first?.background?.trackID)
        #expect(cutouts.allSatisfy { $0.background?.trackID == bgID && $0.matte.trackID != bgID })
        for i in instructions {
            let req = (i.requiredSourceTrackIDs ?? []).compactMap { ($0 as? NSNumber)?.int32Value }
            #expect(req.contains(bgID) && req.contains(i.cutout?.matte.trackID ?? -1) && req.contains(i.trackID))
        }
        // Background track: back-to-back non-empty edits from 0 to the end of the output, no gaps.
        let track = try #require(built.composition.tracks.first { $0.trackID == bgID })
        let edits = track.segments.filter { !$0.isEmpty }.map(\.timeMapping.target).sorted { $0.start < $1.start }
        #expect(edits.count >= 5)
        #expect(edits.first?.start == .zero && edits.last?.end == built.duration)
        for (a, b) in zip(edits, edits.dropFirst()) { #expect(a.end == b.start) }
        // The matte track mirrors A's segments exactly.
        let matteID = try #require(cutouts.first?.matte.trackID)
        let matte = try #require(built.composition.tracks.first { $0.trackID == matteID })
        let aTrack = try #require(built.composition.tracks.first { $0.trackID == instructions.first?.trackID })
        func mapping(_ t: AVCompositionTrack) -> [String] {
            t.segments.filter { !$0.isEmpty }.map { "\($0.timeMapping.source.start.seconds)@\($0.timeMapping.target.start.seconds)+\($0.timeMapping.target.duration.seconds)" }
        }
        #expect(mapping(matte) == mapping(aTrack))
    }

    @Test func oneShotBackgroundIsInsertedOnce() async throws {
        let rotated = try Self.fixture("rotated", "mp4"), alpha = try Self.fixture("alpha64", "mov")
        let input = CutoutInput(mattes: ["a": rotated], background: .video(url: alpha, loops: false, crop: nil))
        let built = try await CompositionBuilder.build(timeline: Self.timeline(), sources: ["a": rotated],
                                                       renderID: UUID(), cutout: input)
        let bgID = try #require(Self.instructions(built).first?.cutout?.background?.trackID)
        let track = try #require(built.composition.tracks.first { $0.trackID == bgID })
        #expect(track.segments.filter { !$0.isEmpty }.count == 1)
    }

    @Test func matteOfAnotherGeometryIsRefused() async throws {
        let rotated = try Self.fixture("rotated", "mp4"), alpha = try Self.fixture("alpha64", "mov")
        let built = try await CompositionBuilder.build(timeline: Self.timeline(), sources: ["a": rotated],
                                                       renderID: UUID(),
                                                       cutout: CutoutInput(mattes: ["a": alpha], background: .still))
        #expect(Self.instructions(built).allSatisfy { $0.cutout == nil })
        #expect(built.cutawayNotes.contains { $0.contains("matte for source a not used") })
    }

    @Test func matteClampAbsorbsVideoRangeRounding() {
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        func through(_ v: CGFloat) -> UInt8 {
            let img = EditDayCompositor.clampMatte(CIImage(color: CIColor(red: v, green: v, blue: v)).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
            var px = [UInt8](repeating: 0, count: 4)
            ctx.render(img, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return px[0]
        }
        #expect(through(3.0 / 255) == 0 && through(252.0 / 255) == 255)
        #expect(abs(Int(through(0.5)) - 128) <= 2)
    }
}
