import AVFoundation
import CoreGraphics
import EditDayCore
import EditDayGraphics
import Foundation
import Testing
@testable import EditDayPipeline


private func run(_ args: [String]) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
    p.arguments = ["-y", "-v", "error"] + args
    try p.run()
    p.waitUntilExit()
    #expect(p.terminationStatus == 0)
}

/// Project with a 3 s 320x240 testsrc2 + sine clip as source "a" and fake words with a long gap.
private struct RenderFixture {
    let sb: Sandbox
    let dir: URL
    var store: ProjectStore { ProjectStore(directory: dir) }

    init() throws {
        sb = try Sandbox()
        dir = URL(fileURLWithPath: try sb.makeProject().path)
        try run(["-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=3", "-f", "lavfi",
                 "-i", "sine=frequency=440:duration=3", "-shortest", "-pix_fmt", "yuv420p", "-c:a", "aac",
                 dir.appendingPathComponent("media/a.mp4").path])
        try store.mutate(command: "test-source") { p in
            p.sources.append(Source(id: "a", mediaId: "sha256:x", path: "media/a.mp4", role: .talent, duration: 3))
            return "source"
        }
        let words = [("hello", 0.6, 0.9), ("there", 0.9, 1.2), ("second", 2.4, 2.7), ("part", 2.7, 2.95)]
        let t = WordTranscript(engine: "fake", source: "a", words: words.map { Word(text: $0.0, start: $0.1, end: $0.2) })
        try TranscriptFiles.write(t, to: dir.appendingPathComponent(TranscriptFiles.wordsFile))
    }
}

@Suite(.heavyMedia) struct RenderTests {
    @Test(.enabled(if: hasFFmpeg)) func roughcutMutatesCuts() async throws {
        let fx = try RenderFixture()
        let dry = try await PlanRoughcut(paths: fx.sb.paths).run(dryRun: true, projectDir: fx.dir)
        #expect(dry.dryRun && dry.version == nil && dry.cuts >= 2)
        #expect(try fx.store.load().cuts.isEmpty)

        // A title in the pause goes with it, and the dry run says so.
        let gap = try #require(dry.removedByReason["silence"])
        #expect(gap > 0.5 && dry.removedOverlays.isEmpty)
        _ = try fx.store.mutate(command: "title") { p in
            var c = Cutaway(id: "t1", start: .t(0), end: .t(1), kind: .motion, params: TextCardPreset.all[0].params(text: "Gone"))
            c.manualRange = 1.55...1.85
            p.cutaways.append(c)
            return "title"
        }
        #expect(try await PlanRoughcut(paths: fx.sb.paths).run(dryRun: true, projectDir: fx.dir).humanLines
            .contains("Gone was on removed footage and goes too"))
        #expect(try fx.store.load().cutaways.contains { $0.id == "t1" })
        let before = try fx.store.load().version
        let s = try await PlanRoughcut(paths: fx.sb.paths).run(projectDir: fx.dir)
        let project = try fx.store.load()
        #expect(project.version == before + 1 && s.version == project.version)
        #expect(project.cuts.count == s.cuts && s.cuts >= 2)
        #expect(abs(s.keptSeconds + s.removedSeconds - 3) < 0.05)
        #expect((s.removedByReason["head"] ?? 0) > 0.3 && (s.removedByReason["silence"] ?? 0) > 0.5)
        #expect(s.humanLines.first?.hasPrefix("roughcut: kept") == true)
        #expect(try fx.store.activity().last?.command == "roughcut")
        // A continuous sine has no silences although the words have a 1.2 s gap: word timing decides, with a warning.
        #expect(s.silenceDetectorUnreliable && s.humanLines.contains { $0.hasPrefix("warning: silence detector") })
    }

    @Test func roughcutNeedsTranscript() async throws {
        let sb = try Sandbox()
        let dir = URL(fileURLWithPath: try sb.makeProject().path)
        do {
            _ = try await PlanRoughcut(paths: sb.paths).run(projectDir: dir)
            Issue.record("expected throw")
        } catch {
            #expect(error.exitCode == 1 && error.message.contains("eday transcribe"))
        }
    }

    @Test(.enabled(if: hasFFmpeg)) func renderEndToEnd() async throws {
        let fx = try RenderFixture()
        _ = try await PlanRoughcut(paths: fx.sb.paths).run(projectDir: fx.dir)
        let project = try fx.store.load()
        let expected = project.cuts.reduce(0) { $0 + $1.out - $1.in }
        let s = try await RenderProject(paths: fx.sb.paths).run(projectDir: fx.dir)
        let file = fx.dir.appendingPathComponent(s.file)
        #expect(s.file == "renders/\(project.id)-v\(project.version).mp4")
        #expect(FileManager.default.fileExists(atPath: file.path) && s.bytes > 1000)
        #expect(abs(s.seconds - expected) < 0.15, "\(s.seconds) vs \(expected)")
        #expect(s.captions >= 1 && s.codec == "hevc" && s.width == 1080 && s.height == 1920)
        let record = try TranscriptFiles.read(RenderRecord.self, fx.dir.appendingPathComponent("derived/render.json"))
        #expect(abs(record.timelineDuration - expected) < 0.05 && record.captionCount == s.captions)
        #expect(record.report.loudnessOut != nil && record.projectVersion == project.version && record.preset == "final")

        let p = try await RenderProject(paths: fx.sb.paths).run(preview: true, projectDir: fx.dir)
        #expect(p.file.hasSuffix("-preview.mp4") && p.width == 540 && p.codec == "h264")
        // Previews keep their own record; the final one is untouched.
        let after = try TranscriptFiles.read(RenderRecord.self, fx.dir.appendingPathComponent(RenderProject.recordFile))
        #expect(after == record)
        let prevRecord = try TranscriptFiles.read(RenderRecord.self, fx.dir.appendingPathComponent(RenderProject.previewRecordFile))
        #expect(prevRecord.preset == "preview" && prevRecord.preview)

        let sheet = try await ContactSheet(paths: fx.sb.paths).run(from: 0, to: 2, projectDir: fx.dir)
        #expect(sheet.file == "renders/sheet-0-2.png")
        #expect(FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent(sheet.file).path))
        #expect(FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent(ContactSheet.logFile).path))

        // A render path with spaces goes through as one argument.
        let spaced = fx.dir.appendingPathComponent("renders/my render copy.mp4")
        try FileManager.default.copyItem(at: file, to: spaced)
        let sheet2 = try await ContactSheet(paths: fx.sb.paths).run(from: 0, to: 1, render: spaced, projectDir: fx.dir)
        #expect(sheet2.render == "renders/my render copy.mp4")
        #expect(FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent(sheet2.file).path))
    }

    /// Publishing uploads the recorded render, so a file without captions must never become it.
    @Test(.enabled(if: hasFFmpeg)) func anExportWithoutCaptionsStaysApart() async throws {
        let fx = try RenderFixture()
        _ = try await PlanRoughcut(paths: fx.sb.paths).run(projectDir: fx.dir)
        let render = RenderProject(paths: fx.sb.paths)
        let with = try await render.run(preview: true, projectDir: fx.dir, subtitles: true)
        let record = try Data(contentsOf: fx.dir.appendingPathComponent(RenderProject.previewRecordFile))
        let without = try await render.run(preview: true, projectDir: fx.dir, captions: false, subtitles: true)
        #expect(with.captions > 0 && without.captions == 0)
        #expect(without.file == with.file.replacingOccurrences(of: ".mp4", with: "-no-captions.mp4"))
        #expect(try Data(contentsOf: fx.dir.appendingPathComponent(RenderProject.previewRecordFile)) == record)
        // The words are still wanted as subtitles, and the same ones.
        let texts = try [with, without].map { try String(contentsOf: fx.dir.appendingPathComponent(try #require($0.subtitles)), encoding: .utf8) }
        #expect(texts[0] == texts[1] && texts[0].hasPrefix("1\n00:00:0"))

        // The caption is in one picture and not in the other.
        let caption = try #require(try RenderInputs.load(projectDir: fx.dir).timeline.captions.first)
        let time = CMTime(seconds: (caption.start + caption.end) / 2, preferredTimescale: 600)
        let shown = try await [with, without].images(in: fx.dir, at: time)
        #expect(HDRFootageTests.difference(shown[0], shown[1]) > 0.1)
    }

    @Test func subtitlesNeverReplaceAFileOfYours() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("srt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let wanted = dir.appendingPathComponent("talk.srt")
        #expect(try SubtitleExport.writeBeside("one", at: wanted) == wanted)
        #expect(try SubtitleExport.writeBeside("one", at: wanted) == wanted)
        let second = try SubtitleExport.writeBeside("two", at: wanted)
        #expect(second.lastPathComponent == "talk-2.srt")
        #expect(try String(contentsOf: wanted, encoding: .utf8) == "one" && String(contentsOf: second, encoding: .utf8) == "two")
    }

    @Test(.enabled(if: hasFFmpeg)) func sheetFallsBackToPreviewRender() async throws {
        let fx = try RenderFixture()
        let sheet = try await ContactSheet(paths: fx.sb.paths).run(from: 0, to: 2, projectDir: fx.dir)
        #expect(sheet.render.hasSuffix("-preview.mp4"))
        // Past the end it says where the video ends, not which ffmpeg command failed.
        let error = await #expect(throws: PipelineError.self) { try await ContactSheet(paths: fx.sb.paths).run(from: 100, to: 200, projectDir: fx.dir) }
        #expect(error?.message.hasPrefix("the video ends at") == true)
        // A script in an older text encoding says how to fix it.
        let old = fx.sb.root.appendingPathComponent("old.md")
        try Data([0x4A, 0xE4, 0xE4]).write(to: old)
        let unread = #expect(throws: PipelineError.self) { try ScriptSet(paths: fx.sb.paths).run(file: old, projectDir: fx.dir) }
        #expect(unread?.message.contains("UTF-8") == true)
        #expect(FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent(sheet.file).path))
        #expect(!FileManager.default.fileExists(atPath: fx.dir.appendingPathComponent(RenderProject.recordFile).path))
    }

    @Test(.enabled(if: hasFFmpeg)) func evalLoudnessIgnoresPreviewRenders() async throws {
        let fx = try RenderFixture()
        _ = try await RenderProject(paths: fx.sb.paths).run(preview: true, projectDir: fx.dir)
        let ref = fx.sb.root.appendingPathComponent("ref-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: ref, withIntermediateDirectories: true)
        let version = try fx.store.load().version
        let s = try await Eval(paths: fx.sb.paths).run(reference: ref, projectDir: fx.dir)
        #expect(s.report.loudness == nil)
        #expect(s.notes.contains("no final render for v\(version); loudness skipped (run eday render)"))
    }

    @Test func levelNoteOnlyWhenKeptAboveTarget() {
        var s = RenderSummary(file: "x", seconds: 1, bytes: 1, codec: "hevc", width: 1, height: 1, preview: false, captions: 0,
                              lufsIn: -12, lufsOut: -12.3, truePeakOut: -1, gainDB: 0, targetLUFS: -14, elapsed: 1, speed: 1)
        #expect(s.humanLines.contains("note: input already above target; kept level (limited peaks)"))
        s.gainDB = 3; s.lufsIn = -17
        #expect(s.levelNote == nil)
    }

    @Test func sheetWithoutRenderFails() async throws {
        let sb = try Sandbox()
        let dir = URL(fileURLWithPath: try sb.makeProject().path)
        do {
            _ = try await ContactSheet(paths: sb.paths).run(from: 0, to: 5, projectDir: dir)
            Issue.record("expected throw")
        } catch {
            // No sources: the fallback preview render cannot run either.
            #expect(error.message.contains("preview render failed") && error.message.contains("eday render first"))
        }
    }

    @Test func layerProviderFramesCaption() throws {
        let canvas = CGSize(width: 540, height: 960)
        let style = CaptionStyle.default
        let placement = SafeArea.captionPlacement(style: style, platforms: try PlatformLoader.loadAll())
        let provider = RenderLayerProvider(style: style, captionPlacement: placement, stills: [:])
        let layer = try #require(provider.caption(index: 0, text: "Hello world", canvas: canvas))
        let expected = CaptionRasterizer().render(text: "Hello world", style: style, placement: placement, canvas: canvas)
        #expect(layer.frame == expected.frame)
        #expect(layer.image.width == expected.image.width && layer.image.height == expected.image.height)
        #expect(layer.frame.minX >= placement.box.x * 540 - 0.5 && layer.frame.maxX <= placement.box.maxX * 540 + 0.5)
        #expect(provider.still(cutawayID: "nope", canvas: canvas) == nil)
    }
}

@Suite(.heavyMedia) struct EvalCutsLoudnessTests {
    @Test func cutsBlockUsesWholeSourceWithoutCuts() async throws {
        let fx = try SpeechFixture()
        _ = try await fx.transcribe.run(engine: "fake", projectDir: fx.dir)
        let ref = fx.sb.root.appendingPathComponent("ref", isDirectory: true)
        try FileManager.default.createDirectory(at: ref, withIntermediateDirectories: true)
        try Data(#"{"source":"a","kept":[[0,5]],"unmatchedEditWords":4,"note":"x"}"#.utf8).write(to: ref.appendingPathComponent("cuts.ref.json"))
        let s = try await Eval(paths: fx.sb.paths).run(reference: ref, projectDir: fx.dir)
        let c = try #require(s.report.cuts)
        #expect(c.wholeSource && abs(c.iou - 0.5) < 1e-9 && c.recall == 1 && c.unmatchedEditWords == 4)
        #expect(s.markdown.contains("Cuts (vs reference"))
        #expect(s.report.loudness == nil && s.notes.contains { $0.contains("loudness skipped") })
    }
}

private extension [RenderSummary] {
    func images(in dir: URL, at time: CMTime) async throws -> [CGImage] {
        var out: [CGImage] = []
        for summary in self {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: dir.appendingPathComponent(summary.file)))
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            out.append(try await generator.image(at: time).image)
        }
        return out
    }
}
