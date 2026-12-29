import AVFoundation
import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

/// A style on a video that already uses everything else: each part was made by itself, and here they meet.
@Suite(.heavyMedia) struct StyleOnFullEditTests {
    private let help = ApplyStyleTests()

    /// Two clips of the recording with a still, a changing speed, a photo in half of the picture, music, subtitles from a file and a cover.
    private func full() async throws -> SessionFixture {
        let f = try await help.imported()
        try FileManager.default.createDirectory(at: f.dir.appendingPathComponent("assets/audio"), withIntermediateDirectories: true)
        try SessionFixture.writeWAV(to: f.dir.appendingPathComponent("assets/audio/m.wav"), seconds: 8, tones: [0...8])
        try TimelineE2EProject.writePNG(to: f.dir.appendingPathComponent("assets/p.png"))
        try f.store.mutate(command: "test") { p in
            p.timelineCleared = nil
            p.cuts = [Cut(id: "c1", source: "a", in: 0.3, out: 2.3), Cut(id: "c2", source: "a", in: 2.3, out: 5.8)]
            p.cuts[1].ramp = SpeedRampPreset.easeIn.ramp(from: 2.3, to: 5.8)
            var photo = Cutaway(id: "k1", start: .t(1), end: .t(2), kind: .photo, asset: "assets/p.png")
            photo.manualRange = 0.8...1.6
            p.cutaways = [photo]
            var mix = ProjectAudio()
            mix.tracks = [ProjectAudioTrack(id: UUID(), name: "Music", asset: "assets/audio/m.wav", referenceSource: nil, offset: 0)]
            p.audioMix = mix
            return "x"
        }
        let edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.split("k1", .top, share: 0.4)
        _ = try await edits.freeze(.end(of: "c1"), seconds: 1)
        let srt = f.dir.appendingPathComponent("derived/s.srt")
        try "1\n00:00:00,400 --> 00:00:01,500\nWe built a motor\n\n2\n00:00:03,300 --> 00:00:04,400\nthat runs cold\n".write(to: srt, atomically: true, encoding: .utf8)
        let session = try await ProjectSession.open(f.dir, watch: false)
        _ = try await session.importSubtitles(srt, expected: EditBase(await session.snapshot))
        _ = try await session.setCover(at: 3.6)
        return f
    }

    private var style: CreatorStyle {
        var style = ApplyStyleTests.style, mix = ProjectAudio()
        (mix.camera.gainDB, mix.voiceEnhance) = (-3, 0.6)
        style.parts.audio = StyleAudio(mix: mix, duck: AudioDuck(by: 12))
        style.parts.transitions = StyleTransitions(every: 1, transition: ClipTransition(.dissolve, seconds: 0.4))
        style.parts.format = StyleFormat(Format(width: 1080, height: 1350, fps: 30))
        return style
    }

    @Test func theFrameTheExportAndOneStepBack() async throws {
        let f = try await full(), before = try f.store.load()
        let report = try await help.apply(f, style, parts: Set(StylePart.allCases).subtracting([.pacing]))
        let p = try f.store.load()
        #expect(report.items.allSatisfy { $0.part == .pacing || $0.applied != nil }, "\(report.humanLines)")
        #expect(p.version == before.version + 1 && p.format.shape == .portrait)
        #expect(p.cuts.count == 3 && p.cuts[1].freeze != nil && p.cuts[2].ramp == before.cuts[2].ramp && p.cuts[1...].allSatisfy { $0.transition?.kind == .dissolve })
        #expect(p.audioMix?.voiceEnhance == 0.6 && p.audioMix?.tracks.first?.duck?.by == 12)
        #expect(p.captions.manual == before.captions.manual && p.cover == before.cover && p.cutaways[0].split != nil)

        let content = try SessionContent.load(project: p, projectDir: f.dir), out = f.dir.appendingPathComponent("renders/all.mp4")
        _ = try await FaceCache.$finder.withValue(WideFilm.finder) { try await RenderProject(paths: f.sb.paths).run(preview: true, out: out, projectDir: f.dir) }
        let exported = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        (exported.requestedTimeToleranceBefore, exported.requestedTimeToleranceAfter) = (.zero, .zero)
        // Split, first dissolve, still, second dissolve, changing speed, and the last frame.
        let frames = [30, 57, 75, 88, 100, Int(content.duration * 30) - 2]
        let stills = try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })
        for (n, still) in zip(frames, stills) {
            let shown = try await exported.image(at: CMTime(value: CMTimeValue(n), timescale: 30)).image
            #expect(HDRFootageTests.difference(still, shown) < 2, "frame \(n): \(HDRFootageTests.difference(still, shown))")
        }
        _ = try HistoryService(projectDir: f.dir).undo()
        var undone = try f.store.load()
        undone.version = before.version
        #expect(undone == before)
    }

    /// Cut again, what was placed on the video by hand stays with what is said.
    @Test func cuttingAgainMovesImportedSubtitles() async throws {
        let f = try await full(), before = try f.store.load()
        let report = try await help.apply(f, style, parts: [.pacing]), p = try f.store.load()
        #expect(report.changed && p.cuts.contains { $0.freeze != nil }, "\(report.humanLines) \(p.cuts)")
        let old = TimelineMap(cuts: before.cuts), new = TimelineMap(cuts: p.cuts)
        #expect(new.duration < old.duration - 0.5 && p.captions.manual.count == 2)
        for (a, b) in zip(before.captions.manual, p.captions.manual) {
            // The first moment under the subtitle that is still in the video; what comes before it is a pause that was cut.
            let heard = stride(from: a.start, to: a.end, by: 0.05).compactMap { time -> Double? in
                guard let entry = old.entries.first(where: { !$0.isFrozen && $0.outputStart <= time && time < $0.outputEnd }) else { return nil }
                let said = entry.source(atOutput: time)
                return new.entries.first { !$0.isFrozen && $0.sourceIn <= said && said < $0.sourceOut }?.output(atSource: said)
            }
            let now = try #require(heard.first)
            #expect(b.start - 0.1 <= now && now <= b.end + 0.1, "\(b.start)–\(b.end), said at \(now)")
        }
    }

    /// A style file can come from somebody else: numbers that no mixer allows must not stop the mixer from working afterwards.
    @Test func impossibleSoundSettingsAreBroughtIntoRange() async throws {
        let f = try await help.imported()
        let file = #"{"name": "Odd", "parts": {"audio": {"mix": {"camera": {"gainDB": 40, "muted": false}, "loudness": 3, "voiceEnhance": 7}}}}"#
        let odd = try JSONDecoder().decode(CreatorStyle.self, from: Data(file.utf8))
        _ = try await help.apply(f, odd, parts: [.audio])
        let session = try await ProjectSession.open(f.dir, watch: false), mix = try #require(await session.snapshot.project.audioMix)
        #expect(mix.camera.gainDB == 0 && mix.loudness == -9 && mix.voiceEnhance == 1)
        var next = mix
        next.camera.gainDB = -4
        _ = try await session.setAudioMix(next, expected: EditBase(await session.snapshot))
    }
}
