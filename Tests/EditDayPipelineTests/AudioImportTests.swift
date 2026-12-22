import AVFoundation
import Foundation
import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct AudioImportTests {
    @Test func importedAndLegacyAudioExtendTheSequence() async throws {
        let fixture = try SessionFixture()
        defer { withExtendedLifetime(fixture) {} }
        let file = fixture.dir.appendingPathComponent("derived/audio/long.wav")
        try SessionFixture.writeWAV(to: file, seconds: 12, tones: [])
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let before = await session.snapshot
        let saved = try await session.importAudio(file: file, referenceSource: nil, expected: EditBase(before))
        let track = try #require(saved.project.audioMix?.tracks.first)
        #expect(track.sourceDuration == 12)
        #expect(await session.content.duration == 12)

        var legacy = saved.project
        legacy.audioMix?.tracks[0].sourceDuration = nil
        let loaded = try RenderInputs.load(project: legacy, projectDir: fixture.dir)
        #expect(loaded.timeline.duration == 12)
        #expect(legacy.audioMix?.tracks[0].sourceDuration == nil)
    }

    @Test func recordedTakeLandsAtItsStartTimeWithName() async throws {
        let fixture = try SessionFixture()
        defer { withExtendedLifetime(fixture) {} }
        let file = fixture.dir.appendingPathComponent("derived/audio/take.wav")
        try SessionFixture.writeWAV(to: file, seconds: 2, tones: [])
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let before = await session.snapshot
        let saved = try await session.importAudio(file: file, referenceSource: nil, expected: EditBase(before),
                                                  name: "Voice-over", startOffset: 4.5)
        let track = try #require(saved.project.audioMix?.tracks.first)
        #expect(track.offset == 4.5)
        #expect(track.name == "Voice-over")
    }

    @MainActor
    @Test func audioOnlyTimelinePlaysWithoutPicture() async throws {
        let fixture = try SessionFixture()
        defer { withExtendedLifetime(fixture) {} }
        let file = fixture.dir.appendingPathComponent("derived/audio/memo.wav")
        try SessionFixture.writeWAV(to: file, seconds: 3, tones: [])
        _ = try fixture.store.mutate(command: "clear") { project in
            project.cuts = []
            project.cutaways = []
            project.timelineCleared = true
            return "cleared"
        }
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        _ = try await session.importAudio(file: file, referenceSource: nil, expected: EditBase(await session.snapshot),
                                          startOffset: 1)
        let item = try await PreviewBuilder.makePlayerItem(session)
        #expect(abs(item.duration - 4) < 0.05)
        #expect(item.playerItem.videoComposition == nil)
        let player = AVPlayer(playerItem: item.playerItem)
        for _ in 0..<200 where item.playerItem.status == .unknown { try await Task.sleep(for: .milliseconds(25)) }
        #expect(item.playerItem.status == .readyToPlay)
        withExtendedLifetime(player) {}
    }

    @Test func staleImportDoesNotCopyAudio() async throws {
        let fixture = try SessionFixture()
        defer { withExtendedLifetime(fixture) {} }
        let session = try await ProjectSession.open(fixture.dir, watch: false)
        let original = await session.snapshot
        _ = try await session.setAudioMix(ProjectAudio(), expected: EditBase(original))
        let file = fixture.dir.appendingPathComponent("derived/audio/a.wav")
        let folder = fixture.dir.appendingPathComponent("assets/audio")
        do {
            _ = try await session.importAudio(file: file, referenceSource: nil, expected: EditBase(original))
            Issue.record("Expected stale edit")
        } catch {
            #expect(error == ProjectSession.staleEdit)
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        #expect(files.isEmpty)
        #expect(try fixture.store.load().audioMix?.tracks.isEmpty == true)
    }

    /// OBS records MKV by default. The first drop must say what to do and leave no empty project behind.
    @Test(arguments: ["mkv", "webm", "mov"]) func aVideoThatCannotBeOpenedLeavesNoProject(ext: String) async throws {
        let fixture = try SessionFixture()
        defer { withExtendedLifetime(fixture) {} }
        let file = fixture.dir.appendingPathComponent("take.\(ext)"), root = fixture.dir.appendingPathComponent("projects")
        try Data("not a video".utf8).write(to: file)
        do {
            _ = try await ImportFiles(paths: fixture.sb.paths).run(files: [file], projectDir: nil, projectsDir: root)
            Issue.record("imported")
        } catch {
            #expect(String(describing: error).contains("Save it as MP4 first") == (ext == "mkv"), "\(error)")
            #expect(String(describing: error).contains("WEBM") == (ext == "webm"), "\(error)")
        }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] == [])
    }
}
