import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

/// Freeze frames through the session, `eday` and the whole render.
@Suite(.heavyMedia) struct FreezeFrameTests {
    @Test func oneUndoStepEach() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), start = await session.snapshot
        let made = try await session.freezeFrame(.at(0.5), seconds: 1, expected: EditBase(start))
        #expect(made.snapshot.project.cuts.count == 5 && made.snapshot.project.cuts[1].id == made.id && made.snapshot.project.cuts[1].freeze == 1)
        #expect(await session.content.timeline.duration == 4)
        let longer = try await session.setFreezeLength(ids: [made.id], seconds: 3, expected: EditBase(await session.snapshot))
        #expect(longer.project.cuts.count == 5)
        #expect(await session.content.timeline.duration == 6)
        await #expect(throws: PipelineError.self) { try await session.setCutSpeed(ids: [made.id], speed: 2, expected: EditBase(longer)) }
        await #expect(throws: PipelineError.self) { try await session.setFreezeLength(ids: ["c1"], seconds: 2, expected: nil) }
        #expect(!ProjectSession.canReverse(.picture(made.id), in: longer.project))
        _ = try await session.undo()
        _ = try await session.undo()
        #expect(await session.snapshot.project.cuts == start.project.cuts)
    }

    @Test func throughEday() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir)
        let made = try await edits.freeze(.end(of: "c1"), seconds: 1.5), id = try #require(made.id)
        #expect(made.lines == ["froze the picture as \(id) at 1.00–2.50 s; later clips moved along (v\(made.version))"])
        let item = try #require(try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == id })
        #expect(item.settings["freeze"] == .string("stands still, second 1.47 of the recording"), "\(item.settings)")
        #expect(try await edits.setFreeze(id, seconds: 0.5).lines.first?.hasPrefix("\(id) stands still for 0.50 s") == true)
        for wrong in ["V1:c1", "c1", "g1"] {
            await #expect(throws: PipelineError.self) { try await edits.setFreeze(wrong, seconds: 1) }
            await #expect(throws: PipelineError.self) { try await edits.removeFreeze(wrong) }
        }
        _ = try await edits.removeFreeze(id)
        #expect(try f.store.load().cuts.map(\.id) == ["c1", "c2", "c3"])
    }

    // MARK: Picture

    /// Holding a picture changes nothing but time: every frame of the still is the frame that was there, and all others
    /// are what they were.
    private func check(_ f: SessionFixture, at frame: Int, _ limit: Double = 0.05, copies: Bool = false, sources: SourceLocation = #_sourceLocation) async throws {
        let session = try await ProjectSession.open(f.dir, watch: false), open = await session.content
        let made = try await session.freezeFrame(.at(Double(frame) / 30), seconds: 1, expected: nil)
        var (plain, still) = (open, await session.content)
        // Captions are grouped anew around the still; here it is about the picture.
        (plain.inputs.detailed.timeline.captions, still.inputs.detailed.timeline.captions) = ([], [])
        if copies {
            let proxies = PreviewProxies(projectDir: f.dir)
            for source in plain.inputs.project.sources { _ = try await proxies.generate(source, original: try #require(plain.inputs.sources[source.id])) }
            let small = proxies.sources(for: plain.inputs)
            #expect(small != plain.inputs.sources)
            (plain.inputs.sources, still.inputs.sources) = (small, small)
        }
        try #require(still.timeline.segments.contains { $0.cutID == made.id && $0.freeze != nil })
        let pairs = [(frame, frame), (frame, frame + 1), (frame, frame + 17), (frame, frame + 29), (frame, frame + 30), (frame + 9, frame + 39), (frame - 1, frame - 1)]
        let before = try await StillFrame.images(content: plain, atOutput: pairs.map { Double($0.0) / 30 })
        let after = try await StillFrame.images(content: still, atOutput: pairs.map { Double($0.1) / 30 })
        for (i, pair) in pairs.enumerated() {
            let off = HDRFootageTests.difference(before[i], after[i])
            #expect(off <= limit, "\(pair): \(off)", sourceLocation: sources)
        }
        #expect(HDRFootageTests.difference(before[0], before[5]) > max(0.2, 2 * limit), "the footage moves", sourceLocation: sources)
    }

    @Test(.enabled(if: hasFFmpeg), arguments: ["plain", "fast", "slow", "look", "layout"]) func theMomentIsHeld(_ look: String) async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 4.5)]
            switch look {
            case "fast": p.cuts[0].speed = 1.7
            case "slow": p.cuts[0].speed = 0.6
            case "look":
                p.cuts[0].rotation = 90
                p.cuts[0].flipX = true
                p.cuts[0].transform = OverlayTransform(x: 0.1, y: 0, scale: 0.6, opacity: 0.8)
                p.cuts[0].adjust = ColorAdjust(exposure: 0.4)
                p.cuts[0].zoomKeyframes = [ZoomKeyframe(sourceTime: 0.5, scale: 1), ZoomKeyframe(sourceTime: 4, scale: 2)]
                p.cuts[0].highlights = [PictureHighlight(id: "m1", rect: NormalizedRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2), start: 0.6)]
            case "layout": p.compositionSections = [CompositionSection(startMs: 0, endMs: 1500, mode: .video, scale: 0.5, colorHex: "#00FF00")]
            default: break
            }
            return look
        }
        try await check(f, at: 31)
    }

    @Test(.enabled(if: hasFFmpeg)) func aReversedClip() async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.reverseClips([.picture("c2")])
        try await check(f, at: 45)
    }

    @Test(.enabled(if: hasFFmpeg)) func smallPreviewCopies() async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        try await check(f, at: 45, copies: true)
    }

    @Test func facesAndSteadiness() async throws {
        let film = try await FaceFramingTests.project()
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) { try await AgentEdits(projectDir: film.dir).reframe([], true) }
        try await check(film, at: 80)
        let shaky = try SessionFixture()
        try await ShakyFilm.write(to: shaky.dir.appendingPathComponent("media/a.mov"), seconds: 4, frame: CMTime(value: 1, timescale: 30))
        try shaky.store.mutate(command: "test") { p in
            p.sources = [Source(id: "a", mediaId: "sha256:shaky", path: "media/a.mov", role: .talent, duration: 4)]
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 3)]
            p.cuts[0].stabilize = Stabilization()
            return "setup"
        }
        _ = try await StabilizationCache.ensure(try RenderInputs.load(projectDir: shaky.dir))
        try await check(shaky, at: 40)
    }

    // MARK: Whole video

    /// `eday frame`, the player and the file agree, beside a transition and with a graphic that goes on over the still; the
    /// still is silent while music plays on.
    @Test(.enabled(if: hasFFmpeg)) func previewStillAndExportAgree() async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.freezeFrame(.end(of: "c1"), seconds: 4, expected: nil)
        try await session.setTransitions(into: ["c2"], TransitionChange(kind: .dissolve, seconds: 0.6), expected: EditBase(await session.snapshot))
        // Music from second 3 on, in the middle of the still.
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets/audio"), withIntermediateDirectories: true)
        try SessionFixture.writeWAV(to: f.dir.appendingPathComponent("assets/audio/song.wav"), seconds: 4, tones: [0...4])
        try f.store.mutate(command: "test") { p in
            var c = Cutaway(id: "k", start: .t(0.5), end: .t(4), kind: .video, asset: "media/a.mp4")
            c.manualRange = 0.5...4
            c.transform = OverlayTransform(x: 0, y: -0.3, scale: 0.4)
            c.lane = -1
            p.cutaways = [c]
            var mix = ProjectAudio()
            mix.tracks = [ProjectAudioTrack(id: UUID(), name: "song", asset: "assets/audio/song.wav", referenceSource: nil, offset: 3)]
            p.audioMix = mix
            return "overlay"
        }
        let whole = try await ProjectSession.open(f.dir, watch: false), content = await whole.content
        #expect(ExportChecks.gaps(content.timeline).isEmpty && content.timeline.duration == 7)
        let out = f.dir.appendingPathComponent("o.mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: out, projectDir: f.dir)
        let file = AVURLAsset(url: out), exported = AVAssetImageGenerator(asset: file)
        exported.requestedTimeToleranceBefore = .zero
        exported.requestedTimeToleranceAfter = .zero
        let frames = [29, 30, 70, 110, 141, 149, 150, 155, 170]
        let stills = try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })
        for (n, still) in zip(frames, stills) {
            let off = HDRFootageTests.difference(still, try await exported.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image)
            #expect(off < 3, "frame \(n): \(off)")
        }
        #expect(HDRFootageTests.difference(stills[1], stills[2]) > 1, "the graphic plays on over the still")
        for (time, image) in try await TransitionTests.played(whole, at: [1.5, 4.9, 3.2]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image)
            #expect(off < 1, "player at \(time): \(off)")
        }
        #expect(abs(try await file.load(.duration).seconds - 7) < 0.05)
        // The camera's tone is there before and after, and not during; the music is.
        let sound = try await AudioLevels.rms(of: out, in: [0.2...0.8, 1.2...2.8, 3.2...4.8, 5.3...5.8])
        #expect(sound[0] > 0.02 && sound[1] < 0.001 && sound[2] > 0.02 && sound[3] > 0.02, "\(sound)")
    }
}

enum AudioLevels {
    static func rms(of url: URL, in ranges: [ClosedRange<Double>]) async throws -> [Double] {
        let file = try AVAudioFile(forReading: url), rate = file.processingFormat.sampleRate
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = try #require(buffer.floatChannelData)[0], count = Int(buffer.frameLength)
        return ranges.map { range in
            let part = max(0, Int(range.lowerBound * rate))..<min(count, Int(range.upperBound * rate))
            return part.isEmpty ? 0 : (part.reduce(0.0) { $0 + Double(samples[$1] * samples[$1]) } / Double(part.count)).squareRoot()
        }
    }
}
