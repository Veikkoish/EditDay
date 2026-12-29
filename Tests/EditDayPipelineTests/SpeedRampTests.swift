import AVFoundation
import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

/// Speed ramps through the session, `eday` and the whole render.
@Suite(.heavyMedia) struct SpeedRampTests {
    @Test func oneUndoStepEach() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), start = await session.snapshot
        let made = try await session.setSpeedRamp(ids: ["c1", "c2"], .preset(.slowMiddle), expected: EditBase(start))
        #expect(made.project.cuts.filter { $0.pace.ramp != nil }.map(\.id) == ["c1", "c2"])
        #expect(await session.content.timeline.duration > 3.3)
        await #expect(throws: PipelineError.self) { try await session.setSpeedRamp(ids: ["c1"], .points(SpeedRamp([])), expected: nil) }
        await #expect(throws: PipelineError.self) { try await session.setSpeedRamp(ids: ["c1"], .points(SpeedRamp([.init(time: 0, speed: 50)])), expected: nil) }
        await #expect(throws: PipelineError.self) { try await session.setSpeedRamp(ids: ["c1", "c2"], .points(SpeedRamp([.init(time: 0, speed: 2)])), expected: nil) }
        await #expect(throws: PipelineError.self) { try await session.setSpeedRamp(ids: ["c3"], .off, expected: nil) }
        let still = try await session.freezeFrame(.end(of: "c3"), seconds: 1, expected: nil)
        await #expect(throws: PipelineError.self) { try await session.setSpeedRamp(ids: [still.id], .preset(.easeIn), expected: nil) }
        _ = try await session.undo()
        _ = try await session.undo()
        #expect(await session.snapshot.project.cuts == start.project.cuts)
    }

    @Test func throughEday() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir)
        // Clip c2 plays from second 1 to 2; the points are said in those seconds.
        let made = try await edits.ramp("V1:c2", points: [(1.0, 1), (1.5, 2)])
        let cut = try f.store.load().cuts[1], entry = try #require(try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == "V1:c2" })
        #expect(cut.ramp?.points.map(\.speed) == [1, 2] && abs((cut.ramp?.points[1].time ?? 0) - cut.in - 0.5) < 1e-9)
        let end = 1 + cut.pace.length(from: cut.in, to: cut.in + 0.5)
        #expect(entry.settings["ramp"] == .string("1× at 1.00, 2× at \(Format.number(end, 2))"), "\(entry.settings)")
        #expect(made.lines.first?.hasPrefix("V1:c2 speed 1× at 1.00") == true)
        await #expect(throws: PipelineError.self) { try await edits.ramp("V1:c2", points: [(0.2, 2)]) }
        await #expect(throws: PipelineError.self) { try await edits.ramp("V1:none", points: [(0.2, 2)]) }
        _ = try await edits.ramp(["V1:c2"], nil)
        #expect(try f.store.load().cuts.allSatisfy { $0.ramp == nil })
    }

    // MARK: Picture

    /// A ramp changes when a picture shows, not what is on it: each frame is the one the clip without a ramp has at that
    /// moment of the footage, with the marks, zoom, framing and steadiness that belong to it.
    private func check(_ f: SessionFixture, _ limit: Double = 0.3, copies: Bool = false, sources: SourceLocation = #_sourceLocation) async throws {
        let session = try await ProjectSession.open(f.dir, watch: false)
        var plain = await session.content
        _ = try await session.setSpeedRamp(ids: [plain.map.entries[0].cutID], .preset(.fastMiddle), expected: nil)
        var ramped = await session.content
        (plain.inputs.detailed.timeline.captions, ramped.inputs.detailed.timeline.captions) = ([], [])
        if copies {
            let proxies = PreviewProxies(projectDir: f.dir)
            for source in plain.inputs.project.sources { _ = try await proxies.generate(source, original: try #require(plain.inputs.sources[source.id])) }
            let small = proxies.sources(for: plain.inputs)
            #expect(small != plain.inputs.sources)
            (plain.inputs.sources, ramped.inputs.sources) = (small, small)
        }
        let (was, now) = (plain.map.entries[0], ramped.map.entries[0])
        #expect(now.duration < was.duration * 0.8, sourceLocation: sources)
        let last = Int(now.duration * 30) - 1, frames = [0, last / 5, last / 3, last / 2, last * 3 / 4, last]
        let before = try await StillFrame.images(content: plain, atOutput: frames.map { was.output(atSource: now.source(atOutput: Double($0) / 30 + 1e-4)) })
        let after = try await StillFrame.images(content: ramped, atOutput: frames.map { Double($0) / 30 })
        for (i, frame) in frames.enumerated() {
            let off = HDRFootageTests.difference(before[i], after[i])
            #expect(off <= limit, "frame \(frame): \(off)", sourceLocation: sources)
        }
        #expect(HDRFootageTests.difference(before[1], before[3]) > 2 * limit, "the footage moves", sourceLocation: sources)
    }

    @Test(.enabled(if: hasFFmpeg), arguments: ["plain", "fast", "look", "copies"]) func thePictureIsWhatItWas(_ look: String) async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 4.5)]
            switch look {
            case "fast": p.cuts[0].speed = 1.7
            case "look":
                p.cuts[0].rotation = 90
                p.cuts[0].flipX = true
                p.cuts[0].transform = OverlayTransform(x: 0.1, y: 0, scale: 0.6, opacity: 0.8)
                p.cuts[0].zoomKeyframes = [ZoomKeyframe(sourceTime: 0.5, scale: 1), ZoomKeyframe(sourceTime: 4, scale: 2)]
                p.cuts[0].highlights = [PictureHighlight(id: "m1", rect: NormalizedRect(x: 0.3, y: 0.3, width: 0.3, height: 0.2), start: 0.6)]
            default: break
            }
            return look
        }
        try await check(f, copies: look == "copies")
    }

    @Test(.enabled(if: hasFFmpeg)) func backwards() async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "test") { p in p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 4.5)]; return "one" }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setSpeedRamp(ids: ["c1"], .preset(.easeIn), expected: nil)
        let there = await session.content.map.entries[0]
        try await session.reverseClips([.picture("c1")])
        let back = await session.content.map.entries[0]
        #expect(abs(there.duration - back.duration) < 1e-6 && abs(there.pace.rate(at: there.sourceIn + 0.1) - back.pace.rate(at: back.sourceOut - 0.1)) < 1e-6)
        try await session.setSpeedRamp(ids: ["c1"], .off, expected: nil)
        try await check(f)
    }

    @Test func facesAndSteadiness() async throws {
        let film = try await FaceFramingTests.project()
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) { try await AgentEdits(projectDir: film.dir).reframe([], true) }
        try await check(film, 0.1)
        let shaky = try SessionFixture()
        try await ShakyFilm.write(to: shaky.dir.appendingPathComponent("media/a.mov"), seconds: 4, frame: CMTime(value: 1, timescale: 30))
        try shaky.store.mutate(command: "test") { p in
            p.sources = [Source(id: "a", mediaId: "sha256:shaky", path: "media/a.mov", role: .talent, duration: 4)]
            p.cuts = [Cut(id: "c1", source: "a", in: 0.5, out: 3)]
            p.cuts[0].stabilize = Stabilization()
            return "setup"
        }
        _ = try await StabilizationCache.ensure(try RenderInputs.load(projectDir: shaky.dir))
        try await check(shaky, 0.1)
    }

    // MARK: Whole video

    /// `eday frame`, the player and the file agree, across a transition into the ramped clip and under a graphic.
    @Test(.enabled(if: hasFFmpeg)) func previewStillAndExportAgree() async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2), Cut(id: "c2", source: "a", in: 2, out: 5.5)]
            var c = Cutaway(id: "k", start: .t(3), end: .t(4), kind: .video, asset: "media/a.mp4")
            c.manualRange = 3...4
            c.transform = OverlayTransform(x: 0, y: -0.3, scale: 0.4)
            c.lane = -1
            p.cutaways = [c]
            return "two"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setSpeedRamp(ids: ["c2"], .preset(.slowMiddle), expected: nil)
        try await session.setTransitions(into: ["c2"], TransitionChange(kind: .dissolve, seconds: 0.6), expected: EditBase(await session.snapshot))
        let content = await session.content, length = content.timeline.duration
        #expect(ExportChecks.gaps(content.timeline).isEmpty && length > 6)
        let out = f.dir.appendingPathComponent("o.mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: out, projectDir: f.dir)
        let file = AVURLAsset(url: out), exported = AVAssetImageGenerator(asset: file)
        exported.requestedTimeToleranceBefore = .zero
        exported.requestedTimeToleranceAfter = .zero
        let frames = [30, 55, 60, 66, 80, 101, 122, 143, 170]
        let stills = try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })
        for (n, still) in zip(frames, stills) {
            let off = HDRFootageTests.difference(still, try await exported.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image)
            #expect(off < 3, "frame \(n): \(off)")
        }
        for (time, image) in try await TransitionTests.played(session, at: [1.95, 3.7, 5.1]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image)
            #expect(off < 1, "player at \(time): \(off)")
        }
        #expect(abs(try await file.load(.duration).seconds - length) < 0.05)
        let sound = try await AudioLevels.rms(of: out, in: [0.2...1.8, 2.2...3.2, 3.2...4.8, 4.8...(length - 0.3)])
        #expect(sound.allSatisfy { $0 > 0.02 }, "\(sound)")
    }

    /// A long take with a ramp: what it costs is paid once, not at every change elsewhere.
    @Test(.enabled(if: hasFFmpeg)) func aLongClip() async throws {
        let f = try SessionFixture()
        defer { withExtendedLifetime(f) {} }
        let url = f.dir.appendingPathComponent("long.mov")
        try RetimedRenderTests.ffmpeg(["-f", "lavfi", "-i", "color=c=gray:s=64x64:r=30:d=300", "-f", "lavfi", "-i", "sine=f=300:r=48000:d=300",
                                "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", url.path])
        var clip = RenderTimeline.Segment(sourceId: "a", sourceIn: 0, sourceOut: 295, outputStart: 0, includeAudio: nil, speed: 1)
        clip.ramp = SpeedRampPreset.slowMiddle.ramp(from: 0, to: 295)
        let timeline = RenderTimeline(width: 90, height: 160, fps: 30, segments: [clip], captions: [])
        var spent: [Duration] = []
        for _ in 0..<2 {
            spent.append(try await ContinuousClock().measure {
                let built = try await CompositionBuilder.build(timeline: timeline, sources: ["a": url], renderID: UUID())
                #expect(abs(built.duration.seconds - clip.duration) < 0.001)
            })
        }
        #expect(spent[1] < spent[0] / 4, "the sound is made once: \(spent)")
    }
}
