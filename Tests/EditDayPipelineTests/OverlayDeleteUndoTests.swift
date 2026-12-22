import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// The edits the UI tests used to leave on one shared project, in their order, each in its own session as after an
/// app relaunch. The overlay must survive all of them, and come back when its deletion is undone.
@Suite struct OverlayDeleteUndoTests {
    @Test func undoBringsTheOverlayBackAfterEarlierEditsAndRelaunches() async throws {
        let fixture = try SessionFixture()
        let png = fixture.dir.appendingPathComponent("photo.png")
        let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        try #require(Data(base64Encoded: pixel)).write(to: png)

        func relaunched(_ edits: (ProjectSession) async throws -> Void) async throws {
            let session = try await ProjectSession.open(fixture.dir, watch: false)
            try await edits(session)
            await session.close()
        }

        try await relaunched { session in
            _ = try await session.addCutaway(file: png, at: 1.0, duration: 1.5, expected: EditBase(session.snapshot))
        }
        try await relaunched { session in
            let preset = try #require(TextCardPreset.all.first)
            _ = try await session.addTextCard(preset, text: "Title", at: 0, expected: EditBase(session.snapshot))
            try await session.undo()
        }
        try await relaunched { session in
            let base = await EditBase(session.snapshot)
            var mix = ProjectAudio()
            mix.camera.gainDB = -3
            try await session.setAudioMix(mix, expected: base)
            try await session.undo()
        }
        try await relaunched { _ = try await $0.setCaptionText(card: 0, text: "edited") }
        try await relaunched { session in
            try await session.removeWords(3...3)
            try await session.undo()
            try await session.redo()
        }
        try await relaunched { session in
            // The cut above shortened it, so compare with how it is now.
            let overlays = await session.snapshot.project.cutaways
            let overlay = try #require(overlays.first)
            #expect(overlays.count == 1)
            let base = await EditBase(session.snapshot)
            try await session.applyPrecision(.delete(.graphic(overlay.id)), base: base)
            #expect(await session.snapshot.project.cutaways.isEmpty)
            try await session.undo()
            #expect(await session.snapshot.project.cutaways == [overlay])
            #expect(await session.content.timeline.cutaways.map(\.id) == [overlay.id], "the timeline shows it again")
        }
    }
}
