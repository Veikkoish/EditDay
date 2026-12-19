import Foundation
import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct AudioImportTests {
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
}
