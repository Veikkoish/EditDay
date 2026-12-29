import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayGraphics
@testable import EditDayPipeline

/// What is switched off is left out of the export, and out of everything that is said about it.
@Suite(.heavyMedia) struct HiddenOutputTests {
    /// 4 s of V1 as two clips.
    private func fixture(video: Bool = true, _ change: (inout Project) -> Void = { _ in }) throws -> SessionFixture {
        let f = try SessionFixture(video: video)
        _ = try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "a1", source: "a", in: 0, out: 2), Cut(id: "a2", source: "a", in: 2, out: 4)]
            change(&p)
            return "setup"
        }
        return f
    }

    private func rows(_ f: SessionFixture, _ change: (inout EditorTrackState) -> Void) throws {
        var state = EditorTrackState()
        change(&state)
        try state.save(directory: f.dir)
    }

    private func issues(_ f: SessionFixture, _ kind: ExportIssue.Kind) throws -> [ExportIssue] {
        try ExportChecks.run(projectDir: f.dir).issues.filter { $0.kind == kind }
    }

    @Test(.enabled(if: hasFFmpeg)) func blackFromAHiddenClipOrRowIsFound() throws {
        let f = try fixture { $0.cuts[1].hidden = true }
        let gaps = try issues(f, .blackGap)
        #expect(gaps.count == 1 && gaps.first?.time == 2, "\(gaps)")
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try f.store.mutate(command: "t") { p in
            var c = Cutaway(id: "k", start: .t(2), end: .t(4), kind: .video, asset: "media/a.mp4")
            c.manualRange = 2...4
            p.cutaways = [c]
            return "t"
        }
        #expect(try issues(f, .blackGap).isEmpty)
        try rows(f) { $0.pictureHidden = true }
        #expect(try issues(f, .blackGap).map(\.time) == [0])
    }

    /// Nobody sees the mark on a hidden clip end early.
    @Test(.enabled(if: hasFFmpeg)) func marksOnHiddenClipsAreNotChecked() throws {
        let f = try fixture { p in
            var mark = PictureHighlight(id: "h1", shape: .ellipse, rect: NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), start: 0)
            mark.path = MarkPath(seeds: [MarkSeed(time: 0, rect: mark.rect)], keys: [MarkPath.Key(time: 0, map: AffineMap(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0))])
            p.cuts[0].highlights = [mark]
        }
        #expect(try issues(f, .markStops).count == 1)
        try f.store.mutate(command: "t") { $0.cuts[0].hidden = true; return "t" }
        #expect(try issues(f, .markStops).isEmpty)
    }

    /// The other rows are muted already, so the mix is what solo asks for; the video overlay must still go quiet.
    @Test func soloSilencesVideoOverlaysWhateverTheMix() throws {
        let mic = UUID()
        let f = try fixture(video: false) { p in
            var mix = ProjectAudio()
            mix.camera.muted = true
            mix.tracks = [ProjectAudioTrack(id: mic, name: "mic", asset: "assets/mic.wav", referenceSource: nil, offset: 0)]
            p.audioMix = mix
            var c = Cutaway(id: "k", start: .t(0), end: .t(1), kind: .video, asset: "media/a.mp4")
            (c.manualRange, c.lane, c.includeAudio) = (0...1, -1, true)
            p.cutaways = [c]
        }
        let content = try SessionContent.load(project: f.store.load(), projectDir: f.dir)
        #expect(content.timeline.cutaways.map(\.includeAudio) == [true])
        #expect(content.hearing(only: .tracks([mic])).timeline.cutaways.map(\.includeAudio) == [false])
        #expect(content.hearing(only: .camera).timeline.cutaways.map(\.includeAudio) == [false])
        // The soloed row was deleted: nothing changes.
        #expect(content.hearing(only: .tracks([UUID()])) == content)
        #expect(content.hearing(only: nil) == content)
    }

    @Test(.enabled(if: hasFFmpeg)) func captionsThatAreOffAreNotCounted() async throws {
        let f = try fixture()
        let render = RenderProject(paths: f.sb.paths)
        #expect(try await render.run(preview: true, projectDir: f.dir).captions > 0)
        try rows(f) { $0.captionsHidden = true }
        #expect(try await render.run(preview: true, projectDir: f.dir).captions == 0)
        let record = try TranscriptFiles.read(RenderRecord.self, f.dir.appendingPathComponent(RenderProject.previewRecordFile))
        #expect(record.captionCount == 0)
    }

    /// An export draws only the graphics it shows. Naming one still draws it.
    @Test func hiddenGraphicsAreNotDrawnForAnExport() async throws {
        let f = try fixture(video: false) { p in
            p.cutaways = [0, 1, 0].enumerated().map { i, lane in
                var c = Cutaway(id: "g\(i)", start: .t(0), end: .t(1), kind: .motion, params: TextCardPreset.all[0].params(text: "Hi \(i)"))
                (c.manualRange, c.lane, c.hidden) = (Double(i)...Double(i) + 1, lane, i == 0 ? true : nil)
                return c
            }
        }
        try rows(f) { $0.hidden = [1] }
        let renderer = FakeMotionRenderer()
        let pipeline = MotionPipeline(renderer: renderer, templatesDirectory: MotionRenderers.templatesDirectory)
        #expect(try await pipeline.ensure(projectDir: f.dir).failed.isEmpty)
        #expect(renderer.count == 1)
        #expect(try f.store.load().cutaways.map { $0.asset != nil } == [false, false, true])
        // A hidden one that cannot be drawn is no news either.
        try f.store.mutate(command: "t") { $0.cutaways[0].params = .object(["template": .string("gone")]); return "t" }
        #expect(try await pipeline.ensure(projectDir: f.dir).notes.isEmpty)
        _ = try await pipeline.render(projectDir: f.dir, id: "g1")
        #expect(renderer.count == 2)
    }
}
