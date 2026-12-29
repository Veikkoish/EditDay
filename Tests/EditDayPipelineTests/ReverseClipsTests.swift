import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct ReverseClipsTests {
    /// Mean absolute grey difference (0–255) of two frames.
    static func difference(_ a: CGImage, _ b: CGImage) -> Double {
        func grey(_ i: CGImage) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: 90 * 160)
            out.withUnsafeMutableBytes { raw in
                CGContext(data: raw.baseAddress, width: 90, height: 160, bitsPerComponent: 8, bytesPerRow: 90,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.draw(i, in: CGRect(x: 0, y: 0, width: 90, height: 160))
            }
            return out
        }
        return zip(grey(a), grey(b)).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / 14_400
    }

    private func fixture(_ edit: (inout Project) -> Void = { _ in }) async throws -> (SessionFixture, ProjectSession) {
        let f = try SessionFixture(video: true)
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 2), Cut(id: "c2", source: "a", in: 3, out: 5)]
            edit(&p)
            return "setup"
        }
        return (f, try await ProjectSession.open(f.dir))
    }

    @Test(.enabled(if: hasFFmpeg)) func pictureRunsBackwardsAndForwardAgain() async throws {
        let (f, session) = try await fixture()
        defer { withExtendedLifetime(f) {} }  // its folder goes with it
        let original = await session.content
        try await session.reverseClips([.picture("c2")])
        let reversed = await session.content
        #expect(ProjectSession.isReversed(.picture("c2"), in: reversed.inputs.project))
        #expect(!ProjectSession.isReversed(.picture("c1"), in: reversed.inputs.project))
        #expect(abs(reversed.duration - original.duration) < 1e-6)
        // The frame shown 0.35 s into the clip is the one that was 0.35 s from its end.
        let now = try await StillFrame.image(content: reversed, atOutput: 1.35)
        let mirrored = try await StillFrame.image(content: original, atOutput: 3 - 0.35 - 1.0 / 60)
        let unmoved = try await StillFrame.image(content: original, atOutput: 1.35)
        #expect(Self.difference(now, mirrored) < 4)
        #expect(Self.difference(now, unmoved) > 2 * Self.difference(now, mirrored))

        // Trimming works on the new footage, and turning it forward keeps the trim.
        try await session.applyPrecision(.trim(.picture("c2"), .start, 45), base: EditBase(await session.snapshot))
        try await session.reverseClips([.picture("c2")])
        let project = await session.snapshot.project
        let cut = try #require(project.cuts.first { $0.id == "c2" })
        #expect(cut.source == "a" && abs(cut.in - 3) < 1e-6 && abs(cut.out - 4.5) < 1e-6)
        #expect(project.sources.map(\.id) == ["a"])
    }

    @Test(.enabled(if: hasFFmpeg)) func linkedSoundIsReversedAndUndoRestoresIt() async throws {
        let track = ProjectAudioTrack(id: UUID(), name: "mic", asset: "assets/audio/mic.wav", referenceSource: "a", offset: 0)
        let louder = [VolumeKeyframe(time: 3, gainDB: -20), VolumeKeyframe(time: 5, gainDB: 0)]
        let (f, session) = try await fixture { p in
            var mix = p.audioMix ?? ProjectAudio()
            mix.tracks = [track]
            mix.tracks[0].volumeKeyframes = louder
            p.audioMix = mix
        }
        // Sound only in the first half second of c2.
        try SessionFixture.writeWAV(to: f.dir.appendingPathComponent(track.asset), seconds: 6, tones: [3.0...3.5])
        let before = await session.snapshot.project
        try await session.reverseClips([.picture("c2")])
        let project = await session.snapshot.project
        let cut = try #require(project.cuts.first { $0.id == "c2" })
        let made = try #require(project.audioMix?.tracks.first { $0.referenceSource == cut.source })
        #expect(project.audioMix?.tracks.count == 2)
        // Its volume points run backwards with it.
        let volume = VolumeCurve(made.volumeKeyframes), shift = made.offset
        #expect(abs(volume.gainDB(at: cut.in - shift)) < 0.01 && abs(volume.gainDB(at: cut.out - shift) + 20) < 0.01)
        let file = try AVAudioFile(forReading: f.dir.appendingPathComponent(made.asset))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try #require(buffer.floatChannelData?[0]), rate = file.processingFormat.sampleRate
        func level(_ from: Double, _ to: Double) -> Float {
            (Int(from * rate)..<Int(to * rate)).map { abs(samples[$0]) }.max() ?? 0
        }
        #expect(level(cut.in + 0.05, cut.out - 0.55) < 0.01)
        #expect(level(cut.out - 0.45, cut.out - 0.05) > 0.2)

        try await session.undo()
        #expect(await session.snapshot.project.sameContent(as: before))
    }

    @Test(.enabled(if: hasFFmpeg)) func overlayRunsBackwards() async throws {
        let (f, session) = try await fixture { p in
            var c = Cutaway(id: "k1", start: .word(0), end: .word(0), kind: .video, asset: "assets/k.mp4")
            c.lane = -1
            c.manualRange = 0.5...2.5
            c.mediaOffset = 1
            p.cutaways = [c]
        }
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.dir.appendingPathComponent("media/a.mp4"), to: f.dir.appendingPathComponent("assets/k.mp4"))
        await session.reload()
        let original = await session.content
        try await session.reverseClips([.graphic("k1")])
        let now = try await StillFrame.image(content: await session.content, atOutput: 0.9)
        let mirrored = try await StillFrame.image(content: original, atOutput: 2.1 - 1.0 / 60)
        #expect(Self.difference(now, mirrored) < 4)
        try await session.reverseClips([.graphic("k1")])
        let back = await session.snapshot.project.cutaways[0]
        #expect(back.asset == "assets/k.mp4" && abs(back.mediaOffset - 1) < 1e-6)
    }

    @Test(.enabled(if: hasFFmpeg)) @MainActor func trimFootageReachesPastTheClip() async throws {
        let (f, session) = try await fixture()
        defer { withExtendedLifetime(f) {} }  // its folder goes with it
        let content = await session.content
        let item = try await PreviewBuilder.makeTrimItem(content: content, target: .picture("c2"))
        #expect(abs(item.duration - 6) < 0.05)
    }

    @Test(.enabled(if: hasFFmpeg)) func reversedOverlayKeepsItsMovesInTime() async throws {
        let (f, session) = try await fixture { p in
            var c = Cutaway(id: "k1", start: .word(0), end: .word(0), kind: .video, asset: "assets/k.mp4")
            c.lane = -1
            c.manualRange = 0.5...2.5
            c.motion = "slow-push"
            c.transformKeyframes = [OverlayKeyframe(time: 0, transform: .init(opacity: 0)), OverlayKeyframe(time: 1, transform: .init())]
            c.camera = [CameraKeyframe(time: 0.5, view: CameraView(zoom: 2)), CameraKeyframe(time: 1, view: CameraView())]
            p.cutaways = [c]
        }
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.dir.appendingPathComponent("media/a.mp4"), to: f.dir.appendingPathComponent("assets/k.mp4"))
        await session.reload()
        let before = await session.snapshot.project.cutaways[0]
        try await session.reverseClips([.graphic("k1")])
        let turned = await session.snapshot.project.cutaways[0]
        #expect(turned.mediaOffset == 0 && (turned.params?["in"]?.doubleValue ?? 0) > 0)
        #expect(turned.transformKeyframes == before.transformKeyframes)
        #expect(turned.camera?.map(\.time) == [1, 1.5])
        try await session.reverseClips([.graphic("k1")])
        #expect(await session.snapshot.project.cutaways[0] == before)
    }

    /// A camera move that was trimmed off mid-way survives two turns, with its handle.
    @Test(.enabled(if: hasFFmpeg)) func reversingKeepsACameraKeyPastTheTrimmedEnd() async throws {
        let (f, session) = try await fixture { p in
            var c = Cutaway(id: "k1", start: .word(0), end: .word(0), kind: .video, asset: "assets/k.mp4")
            c.lane = -1
            c.manualRange = 0.5...2.5
            c.camera = [CameraKeyframe(time: 0, view: CameraView(zoom: 1)), CameraKeyframe(time: 3, view: CameraView(zoom: 3))]
            p.cutaways = [c]
        }
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.dir.appendingPathComponent("media/a.mp4"), to: f.dir.appendingPathComponent("assets/k.mp4"))
        await session.reload()
        let before = await session.snapshot.project.cutaways[0]
        try await session.reverseClips([.graphic("k1")])
        let turned = await session.snapshot.project.cutaways[0]
        #expect(turned.mediaOffset == 2 && turned.camera?.count == 2)
        for t in [0.0, 0.7, 1.5, 2] {
            let now = CameraKeyframe.value(at: turned.mediaOffset + t, keys: turned.camera ?? [])?.zoom ?? 0
            #expect(abs(now - (CameraKeyframe.value(at: 2 - t, keys: before.camera ?? [])?.zoom ?? 0)) < 1e-6)
        }
        try await session.reverseClips([.graphic("k1")])
        #expect(await session.snapshot.project.cutaways[0] == before)
    }

    /// Only the footage turns: layouts, captions, music and overlays stay where they are on the timeline.
    @Test(.enabled(if: hasFFmpeg)) func reversingAClipLeavesTheRestOfTheTimelineAlone() async throws {
        let (f, session) = try await fixture { p in
            p.compositionSections = [.init(startMs: 200, endMs: 2500, mode: .hidden)]
            p.captions.manual = [.init(text: "one", start: 0.2, end: 0.8), .init(text: "two", start: 1.5, end: 2.2)]
            var mix = ProjectAudio()
            mix.tracks = [ProjectAudioTrack(id: UUID(), name: "music", asset: "assets/audio/m.wav", referenceSource: nil, offset: 1.2)]
            p.audioMix = mix
            var c = Cutaway(id: "g", start: .t(0), end: .t(1), kind: .photo, asset: "p.png")
            c.manualRange = 1.8...2.6
            p.cutaways = [c]
        }
        defer { withExtendedLifetime(f) {} }
        let before = await session.snapshot.project
        for target in ["c1", "c2"] {
            try await session.reverseClips([.picture(target)])
            let after = await session.snapshot.project
            #expect(after.compositionSections == before.compositionSections)
            #expect(after.captions.manual == before.captions.manual)
            #expect(after.audioMix == before.audioMix)
            #expect(after.cutaways == before.cutaways)
        }
    }
}
