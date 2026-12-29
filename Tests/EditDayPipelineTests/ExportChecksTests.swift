import EditDayCore
import EditDayGraphics
import EditDayMedia
import EditDayServices
import Foundation
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct ExportChecksTests {
    private func kinds(_ f: SessionFixture) throws -> [ExportIssue.Kind] { try ExportChecks.run(projectDir: f.dir).issues.map(\.kind) }

    /// The export draws graphics again, so what the preview shows can differ.
    @Test func graphicsThatWillLookDifferentAreNamed() throws {
        let f = try SessionFixture(), store = f.store
        func issues(_ change: (inout Cutaway) -> Void) throws -> [ExportIssue] {
            _ = try store.mutate(command: "t") { p in
                var c = Cutaway(id: "g1", start: .t(0), end: .t(1), kind: .motion,
                                params: TextCardPreset.all[0].params(text: "Hi"))
                c.manualRange = 0...1
                change(&c)
                p.cutaways = [c]
                return "t"
            }
            return try ExportChecks.run(projectDir: f.dir).issues.filter { [.redrawn, .notShown].contains($0.kind) }
        }
        #expect(try issues { _ in }.map(\.kind) == [.redrawn])
        let project = try store.load(), content = try SessionContent.load(project: project, projectDir: f.dir)
        let piece = try MotionPieces.resolve(project.cutaways[0], inputs: content.inputs, projectDir: f.dir,
                                             templates: MotionRenderers.templatesDirectory, backend: MotionRenderers.defaultBackend)
        let file = f.dir.appendingPathComponent(piece.asset)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("movie".utf8).write(to: file)
        #expect(try issues { _ in }.isEmpty)
        #expect(try issues { $0.params = TextCardPreset.all[0].params(text: "Bye"); $0.asset = piece.asset }.map(\.kind) == [.redrawn])
        #expect(try issues { $0.params = .object(["template": .string("gone")]) }.map(\.kind) == [.notShown])
        _ = try store.mutate(command: "t") { p in
            p.cutaways = ["One", "Two"].enumerated().map { i, text in
                var c = Cutaway(id: "g\(i)", start: .t(0), end: .t(1), kind: .motion, params: TextCardPreset.all[0].params(text: text))
                c.manualRange = Double(1 - i)...Double(2 - i)
                return c
            }
            return "t"
        }
        let both = try ExportChecks.run(projectDir: f.dir).issues.filter { $0.kind == .redrawn }
        #expect(both.count == 1 && both.first?.message.hasPrefix("2 graphics are out of date") == true, "\(both)")
    }

    @Test(.enabled(if: hasFFmpeg)) func aPlainProjectHasNothingToFix() throws {
        let f = try SessionFixture(video: true)
        #expect(try kinds(f).isEmpty)
        #expect(try ExportChecks.run(projectDir: f.dir).humanLines == ["nothing to fix before export"])
    }

    @Test(.enabled(if: hasFFmpeg)) func gapsMissingFilesAndSilenceAreFound() throws {
        let f = try SessionFixture(video: true)
        try f.store.mutate(command: "t") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 1, outputStart: 0), Cut(id: "c2", source: "a", in: 2, out: 3, outputStart: 3)]
            for i in p.cuts.indices { p.cuts[i].includeAudio = false }
            var c = Cutaway(id: "k", start: .t(0), end: .t(1), kind: .photo, asset: "assets/gone.png")
            c.manualRange = 0...0.5
            p.cutaways = [c]
            return "t"
        }
        let issues = try ExportChecks.run(projectDir: f.dir).issues
        let kinds: [ExportIssue.Kind] = issues.map(\.kind).filter { $0 != .fastCaption && $0 != .coveredCaption }
        #expect(kinds == [.missingFile, .noSound, .blackGap])
        #expect(issues.first { $0.kind == .blackGap }?.time == 1)
        // A full-screen picture fills the gap; a small one does not.
        var timeline = try SessionContent.load(project: f.store.load(), projectDir: f.dir).timeline
        timeline.cutaways[0].outputStart = 1
        timeline.cutaways[0].outputEnd = 3
        #expect(ExportChecks.gaps(timeline).isEmpty)
        timeline.cutaways[0].transform = OverlayTransform(scale: 0.5)
        #expect(ExportChecks.gaps(timeline).count == 1)
        // An enlarged picture that still reaches every edge fills it too, unless it moves off or lets black through.
        func gaps(_ t: OverlayTransform) -> Int { timeline.cutaways[0].transform = t; return ExportChecks.gaps(timeline).count }
        #expect(gaps(OverlayTransform(scale: 1.2)) == 0 && gaps(OverlayTransform(x: 0.1, scale: 1.2)) == 0)
        #expect(gaps(OverlayTransform(x: 0.11, scale: 1.2)) == 1 && gaps(OverlayTransform(scale: 1.2, opacity: 0.5)) == 1)
        timeline.cutaways[0].kind = "motion"
        #expect(ExportChecks.gaps(timeline).isEmpty)
    }

    @Test(.enabled(if: hasFFmpeg)) func aVideoShorterThanItsWordsIsFound() throws {
        let f = try SessionFixture(video: true)
        func check(_ edit: (inout Cutaway) -> Void) throws -> [ExportIssue] {
            var c = Cutaway(id: "k", start: .t(1), end: .t(4), kind: .video, asset: "media/a.mp4")
            edit(&c)
            let made = c
            try f.store.mutate(command: "t") { $0.cutaways = [made]; return "t" }
            return try ExportChecks.run(projectDir: f.dir).issues.filter { [.endsEarly, .notShown].contains($0.kind) }
        }
        let end = try #require(MediaCheck.pictureEnd(f.dir.appendingPathComponent("media/a.mp4")))
        #expect(try check { _ in }.isEmpty)
        let early = try check { $0.params = .object(["in": .number(end - 1)]) }
        #expect(early.map(\.kind) == [.endsEarly] && abs((early.first?.time ?? 0) - 2) < 0.05, "\(early)")
        #expect(try check { $0.params = .object(["in": .number(end + 1)]) }.map(\.kind) == [.notShown])
        #expect(try check { $0.params = .object(["in": .number(end - 1)]); $0.manualRange = 1...4 }.isEmpty)
    }

    @Test(.enabled(if: hasFFmpeg)) func footageWhosePictureEndsEarlyIsFound() throws {
        let f = try SessionFixture(video: true)
        func write(_ name: String, _ arguments: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: try #require(ffmpegPath))
            p.arguments = ["-y", "-v", "error"] + arguments + ["-f", "lavfi", "-i", "sine=d=4", "-c:a", "aac", f.dir.appendingPathComponent("media/" + name).path]
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
        }
        try write("short.mp4", ["-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=2"])
        try write("sound.m4a", [])
        func check(_ file: String, speed: Double) throws -> [ExportIssue] {
            try f.store.mutate(command: "t") { p in
                p.sources[0].path = "media/" + file
                p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 3.9)]
                p.cuts[0].speed = speed
                return "t"
            }
            return try ExportChecks.run(projectDir: f.dir).issues.filter { [.blackGap, .unreadableFile].contains($0.kind) }
        }
        let gap = try #require(try check("short.mp4", speed: 2).first)
        #expect(gap.kind == .blackGap && abs((gap.time ?? 0) - 0.5) < 0.05)
        #expect(try check("sound.m4a", speed: 1).map(\.kind) == [.unreadableFile])
        #expect(try check("a.mp4", speed: 1).isEmpty)
    }

    @Test(.enabled(if: hasFFmpeg)) func aCameraUnderItsMicrophoneIsFound() throws {
        let f = try SessionFixture(video: true)
        func check(_ camera: TrackLevel) throws -> Bool {
            try f.store.mutate(command: "mic") { p in
                var mix = ProjectAudio()
                mix.camera = camera
                mix.tracks = [ProjectAudioTrack(id: UUID(), name: "mic.wav", asset: "media/a.mp4", referenceSource: "a", offset: 0)]
                p.audioMix = mix
                return "mic"
            }
            return try kinds(f).contains(.doubledVoice)
        }
        var level = TrackLevel()
        #expect(try check(level))
        level.gainDB = -20
        #expect(try !check(level))
        level = TrackLevel()
        level.muted = true
        #expect(try !check(level))
    }

    @Test(.enabled(if: hasFFmpeg)) func aSoundThatCannotBeReadIsFound() throws {
        let f = try SessionFixture(video: true)
        try Data("not a sound".utf8).write(to: f.dir.appendingPathComponent("media/bad.wav"))
        for (muted, expected) in [(false, [ExportIssue.Kind.unreadableFile]), (true, [])] {
            try f.store.mutate(command: "mix") { p in
                var mix = ProjectAudio()
                mix.tracks = [ProjectAudioTrack(id: UUID(), name: "bad.wav", asset: "media/bad.wav", referenceSource: nil, offset: 0)]
                mix.tracks[0].level.muted = muted
                p.audioMix = mix
                return "mix"
            }
            #expect(try kinds(f) == expected)
        }
    }

    /// Without a platform, a sound meant for one platform is left out of the export.
    @Test(.enabled(if: hasFFmpeg)) func aSoundForOnePlatformIsCheckedOnlyThere() throws {
        let f = try SessionFixture(video: true)
        try f.store.mutate(command: "mix") { p in
            var mix = ProjectAudio(), track = ProjectAudioTrack(id: UUID(), name: "gone.wav", asset: "media/gone.wav", referenceSource: nil, offset: 0)
            track.platforms = ["tiktok"]
            mix.tracks = [track]
            p.audioMix = mix
            return "mix"
        }
        #expect(try kinds(f).isEmpty)
        #expect(try ExportChecks.run(projectDir: f.dir, platform: "tiktok").issues.contains { $0.kind == .missingFile })
    }

    @Test func onlyUnreadableCaptionsAreFlagged() {
        func item(_ text: String, _ shown: Double) -> CaptionItem {
            CaptionItem(id: 0, card: 0, text: text, originalText: text, overridden: false, outputStart: 1, outputEnd: 1 + shown)
        }
        #expect(ExportChecks.fastCaptions([item("so", 0.3), item("electromagnetic", 0.6), item("", 0.1)]).isEmpty)
        #expect(ExportChecks.fastCaptions([item("so", 0.1), item("electromagnetic induction", 0.4)]).map(\.message) == ["2 captions are too short to read, first “so” (0.10 s)."])
    }

    @Test func licensesAskForWhatTheyNeed() {
        func note(_ license: String?, by: String? = nil) -> String? {
            ExportChecks.licenseNote(AssetSource(service: "openverse", license: license, attribution: by))
        }
        #expect(note(nil)?.contains("check that you may use it") == true)
        #expect(note("unknown (review before publishing)")?.contains("check") == true)
        #expect(note("CC BY-SA 4.0", by: "Ann")?.contains("credit Ann.") == true)
        #expect(note("BY-NC 2.0")?.contains("Not for commercial use") == true)
        #expect(note("CC0 1.0") == nil && note("Public domain") == nil && note("PDM 1.0") == nil && note("CC0") == nil)
        #expect(note("BY 2.0", by: "\"Coil\" by Ann is licensed under CC BY 2.0. To view a copy") == "BY 2.0, credit \"Coil\" by Ann.")
        #expect(note("CC-BY-SA-3.0")?.contains("credit the author") == true)
        for other in ["GFDL", "All rights reserved", "Permission unverified", "GIPHY terms (review before publishing)"] {
            #expect(note(other)?.contains("check that you may use it") == true, "\(other)")
        }
    }

    /// Through the downloader that writes the note, so both sides agree on the format.
    @Test(.enabled(if: hasFFmpeg)) func aDownloadedPicturesLicenseIsSeen() async throws {
        let f = try SessionFixture(video: true)
        func search(_ body: Data) -> AssetSearch {
            AssetSearch(paths: f.sb.paths, secrets: Secrets(environment: [:], paths: f.sb.paths),
                        transport: AssetSearchUseCaseTests.Fake(.success(HTTPResponse(status: 200, body: body))))
        }
        let json = #"{"results":[{"id":"1","title":"Coil","url":"https://example.com/c.png","license":"by-sa","license_version":"4.0","creator":"Ann"}]}"#
        _ = try await search(Data(json.utf8)).search("coil", source: "openverse", limit: 1, projectDir: f.dir)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 1, count: 64)
        let asset = try await search(png).fetch(1, projectDir: f.dir).asset
        try f.store.mutate(command: "t") { p in
            p.cutaways = [Cutaway(id: "k", start: .t(0), end: .t(1), kind: .photo, asset: asset)]
            return "t"
        }
        let found = try ExportChecks.run(projectDir: f.dir).issues.filter { $0.kind == .license }
        #expect(found.count == 1 && found[0].message.hasSuffix(": BY-SA 4.0, credit Ann."))
    }
}
