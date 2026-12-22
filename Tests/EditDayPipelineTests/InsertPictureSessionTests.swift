import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

struct InsertPictureSessionTests {
    @Test(.enabled(if: hasFFmpeg)) func insertionIsOneUndoAndRejectsStaleBase() async throws {
        let f = try SessionFixture(video: true)
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let file = f.dir.appendingPathComponent("media/a.mp4")
        let after = try await session.insertPicture(file: file, at: 3, expected: EditBase(before))
        #expect(after.version == before.version + 1)
        #expect(TimelineMap(cuts: after.project.cuts).duration == 12)
        do {
            try await session.insertPicture(file: file, at: 0, expected: EditBase(before))
            Issue.record("Expected stale rejection")
        } catch { #expect(error == ProjectSession.staleEdit) }
        let undone = try await session.undo()
        #expect(undone.project.cuts == before.project.cuts)
        #expect(undone.project.sources == before.project.sources)
    }

    /// Footage from a new file moves what comes after it by its own length, once.
    @Test(.enabled(if: hasFFmpeg)) func laterItemsMoveOnceWithTheirFootage() async throws {
        let f = try SessionFixture(video: true)
        try f.store.mutate(command: "test") { p in
            p.compositionSections = [.init(startMs: 4000, endMs: 5000, mode: .hidden)]
            p.captions.manual = [.init(text: "two", start: 4, end: 4.5)]
            var c = Cutaway(id: "g", start: .t(0), end: .t(1), kind: .photo, asset: "p.png")
            c.manualRange = 4.2...4.8
            p.cutaways = [c]
            var mix = ProjectAudio()
            mix.tracks = [ProjectAudioTrack(id: UUID(), name: "music", asset: "assets/audio/m.wav", referenceSource: nil, offset: 4)]
            p.audioMix = mix
            return "setup"
        }
        let clip = f.dir.appendingPathComponent("new.mp4")
        let make = Process()
        make.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        make.arguments = ["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=90x160:rate=30:duration=2",
                          "-pix_fmt", "yuv420p", clip.path]
        try make.run()
        make.waitUntilExit()
        let session = try await ProjectSession.open(f.dir, watch: false)
        let length = try await session.insertPicture(file: clip, at: 3, expected: EditBase(await session.snapshot)).project.cuts
            .first { $0.source != "a" }.map { $0.out - $0.in } ?? 0
        let p = await session.snapshot.project
        #expect(abs(length - 2) < 0.05)
        #expect(abs((p.captions.manual.first?.start ?? 0) - 4 - length) < 1e-6)
        #expect(abs((p.cutaways.first?.manualRange?.lowerBound ?? 0) - 4.2 - length) < 1e-6)
        #expect(abs((p.audioMix?.tracks.first?.offset ?? 0) - 4 - length) < 1e-6)
        #expect(p.compositionSections?.map(\.startMs) == [Int(((4 + length) * 1000).rounded())])
    }
}
