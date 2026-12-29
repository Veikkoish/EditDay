import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
import VideoToolbox
@testable import EditDayPipeline

/// Transitions through the session, `eday` and the whole render.
@Suite(.heavyMedia) struct TransitionTests {
    /// Two takes of `media/a.mp4` with a removed second between them.
    static func fixture(video: Bool = false) throws -> SessionFixture {
        let f = try SessionFixture(video: video)
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 1.5), Cut(id: "c2", source: "a", in: 2.5, out: 3.5), Cut(id: "c3", source: "a", in: 4.5, out: 5.5)]
            return "takes"
        }
        return f
    }

    @Test func oneUndoStepEach() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), start = await session.snapshot
        func project() async -> Project { await session.snapshot.project }
        try await session.setTransitions(into: nil, TransitionChange(kind: .dissolve), expected: EditBase(start))
        #expect(await project().cuts.map { $0.transition?.kind } == [nil, .dissolve, .dissolve])
        let timeline = await session.content.timeline
        #expect(timeline.duration == 3 && timeline.joins.map(\.seconds) == [0, 0.5, 0.5])
        _ = try await session.undo()
        #expect(await project().cuts == start.project.cuts)
        _ = try await session.redo()
        #expect(await project().cuts.filter { $0.transition != nil }.count == 2)
        try await session.setTransitions(into: ["c3"], TransitionChange(kind: .dip, color: "#FFFFFF"), expected: EditBase(await session.snapshot))
        #expect(await project().cuts[2].transition == ClipTransition(.dip, color: "#FFFFFF"))
        try await session.removeTransitions(into: ["c2"], expected: EditBase(await session.snapshot))
        #expect(await project().cuts.map { $0.transition?.kind } == [nil, nil, .dip])
        for (ids, change) in [(["c1"], TransitionChange()), (["c9"], TransitionChange()), (["c2"], TransitionChange(kind: .unknown("spiral"))),
                              (["c2"], TransitionChange(seconds: 5)), (["c2"], TransitionChange(kind: .dip, color: "white"))] {
            await #expect(throws: PipelineError.self) { try await session.setTransitions(into: ids, change, expected: EditBase(await session.snapshot)) }
        }
    }

    @Test func throughEday() async throws {
        let f = try Self.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir)
        #expect(try await edits.transitions().humanLines == ["plain cuts: V1:c2 at 1 s, V1:c3 at 2 s"])
        let added = try await edits.setTransitions(["V1:c2"], TransitionChange(kind: .slide, seconds: 2, direction: .up))
        #expect(added.id == "V1:c2" && added.lines.first?.hasPrefix("slide 2 s up into V1:c2 at 1 s") == true, "\(added.lines)")
        let all = try await edits.setTransitions([], TransitionChange(kind: .whip))
        #expect(all.lines.first?.contains("whip 2 s up into V1:c2 at 1 s (1.6 s fits); whip 0.4 s left into V1:c3") == true, "\(all.lines)")
        let report = try await TimelineReport.load(projectDir: f.dir)
        #expect(report.items.first { $0.id == "V1:c3" }?.settings["transition"] == .string("whip 0.4 s left"))
        #expect(report.items.first { $0.id == "V1:c1" }?.settings["transition"] == nil)
        await #expect(throws: PipelineError.self) { try await edits.setTransitions(["V1:c2"], TransitionChange(color: "#FFFFFF")) }
        await #expect(throws: PipelineError.self) { try await edits.setTransitions(["c2"], TransitionChange()) }
        _ = try await edits.removeTransitions([])
        #expect(try await edits.transitions().joins.allSatisfy { $0.transition == nil && $0.seconds == 0 })
    }

    /// The still (`eday frame`), the player and the exported file show the same picture at the same time.
    @Test(.enabled(if: hasFFmpeg), arguments: TransitionKind.known) func previewStillAndExportAgree(_ kind: TransitionKind) async throws {
        let f = try Self.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let plain = f.dir.appendingPathComponent("plain.mp4"), drawn = f.dir.appendingPathComponent("drawn.mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: plain, projectDir: f.dir)
        try await session.setTransitions(into: nil, TransitionChange(kind: kind, seconds: 0.6), expected: EditBase(await session.snapshot))
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: drawn, projectDir: f.dir)
        let content = await session.content
        func generator(_ url: URL) -> AVAssetImageGenerator {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            return generator
        }
        let exported = generator(drawn), before = generator(plain), frames = [22, 26, 29, 30, 34, 38, 45, 60]
        let stills = try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })
        for (n, still) in zip(frames, stills) {
            let time = CMTime(value: CMTimeValue(n), timescale: 30)
            let off = HDRFootageTests.difference(still, try await exported.image(at: time).image)
            #expect(off < 3, "\(kind) frame \(n): \(off)")
            if n == 30 { #expect(HDRFootageTests.difference(still, try await before.image(at: time).image) > 8, "it is there at the join") }
        }
        for (time, image) in try await Self.played(session, at: [0.8, 1.1, 0.95]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image)
            #expect(off < 1, "\(kind) player at \(time): \(off)")
        }
        let (a, b) = (AVURLAsset(url: plain), AVURLAsset(url: drawn))
        #expect(try await a.load(.duration) == b.load(.duration))
    }

    /// With the app's small preview copies, and beside a clip that runs backwards, the join shows half of each edge frame of
    /// a plain cut.
    @Test(.enabled(if: hasFFmpeg), arguments: [false, true]) func proxiesAndReversedClips(_ reversed: Bool) async throws {
        let f = try Self.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        if reversed { try await session.reverseClips([.picture("c2")]) }
        var plain = await session.content
        try await session.setTransitions(into: ["c2", "c3"], TransitionChange(kind: .dissolve), expected: EditBase(await session.snapshot))
        var drawn = await session.content
        if !reversed {
            let proxies = PreviewProxies(projectDir: f.dir)
            for source in plain.inputs.project.sources { _ = try await proxies.generate(source, original: try #require(plain.inputs.sources[source.id])) }
            let small = proxies.sources(for: plain.inputs)
            #expect(small != plain.inputs.sources)
            (plain.inputs.sources, drawn.inputs.sources) = (small, small)
        }
        let edges = try await StillFrame.images(content: plain, atOutput: [29, 30, 59, 60].map { $0 / 30 })
        let joins = try await StillFrame.images(content: drawn, atOutput: [1, 2])
        for (i, join) in joins.enumerated() {
            let off = HDRFootageTests.difference(join, try Self.halves(edges[2 * i], edges[2 * i + 1]))
            #expect(off < 1.5, "join \(i): \(off)")
            #expect(HDRFootageTests.difference(join, edges[2 * i + 1]) > 4)
        }
    }

    private static func halves(_ a: CGImage, _ b: CGImage) throws -> CGImage {
        let space = try #require(a.colorSpace)
        let c = try #require(CGContext(data: nil, width: a.width, height: a.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let all = CGRect(x: 0, y: 0, width: a.width, height: a.height)
        c.draw(a, in: all)
        c.setAlpha(0.5)
        c.draw(b, in: all)
        return try #require(c.makeImage())
    }

    /// Frames of the app's player after seeking.
    @MainActor static func played(_ session: ProjectSession, at times: [Double]) async throws -> [(Double, CGImage)] {
        let preview = try await PreviewBuilder.makePlayerItem(session)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        preview.playerItem.add(output)
        let player = AVPlayer(playerItem: preview.playerItem)
        player.isMuted = true
        var frames: [(Double, CGImage)] = []
        for time in times {
            let wanted = CMTime(value: CMTimeValue((time * 30).rounded()), timescale: 30)
            let deadline = ContinuousClock.now + .seconds(60)
            while preview.playerItem.status != .readyToPlay, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            await player.seek(to: wanted, toleranceBefore: .zero, toleranceAfter: .zero)
            await preview.settle(player, at: wanted)  // as the app does
            // The picture that stays: one that was put right may still be on its way.
            var shown = CMTime.invalid, buffer: CVPixelBuffer?, since = ContinuousClock.now
            while buffer == nil || shown != wanted || since.duration(to: .now) < .milliseconds(200), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
                if output.hasNewPixelBuffer(forItemTime: wanted) {
                    buffer = output.copyPixelBuffer(forItemTime: wanted, itemTimeForDisplay: &shown)
                    since = .now
                }
            }
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(try #require(buffer), options: nil, imageOut: &image)
            #expect(shown == wanted)
            frames.append((wanted.seconds, try #require(image)))
        }
        return frames
    }
}
