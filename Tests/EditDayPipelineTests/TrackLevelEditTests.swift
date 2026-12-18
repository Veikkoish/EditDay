import Foundation
import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct TrackLevelEditTests {
    private func opened() async throws -> (ProjectSession, SessionFixture, UUID) {
        let fixture = try SessionFixture()
        let id = UUID()
        try fixture.store.mutate(command: "test-audio") { p in
            var mix = ProjectAudio()
            mix.tracks = [ProjectAudioTrack(id: id, name: "bed.wav", asset: "assets/audio/bed.wav", referenceSource: nil, offset: 0)]
            p.audioMix = mix
            return "audio"
        }
        return (try await ProjectSession.open(fixture.dir, watch: false), fixture, id)
    }

    @Test func releasingASliderDragCommitsOneVersion() async throws {
        let (session, fixture, id) = try await opened()
        defer { withExtendedLifetime(fixture) {} }
        let start = await session.snapshot
        let historyBefore = try await session.history().count
        // A drag previews many values in the UI (no session calls); only the final one is committed from the drag-start base.
        let mix = try #require(start.project.audioMix)
        let released = (0..<30).reduce(mix) { $0.updatingTrack(id, gainDB: -Double($1) * 1.7) }
        let after = try await session.setAudioMix(released, expected: EditBase(start))
        #expect(after.version == start.version + 1)
        #expect(try await session.history().count == historyBefore + 1)
        #expect(after.project.audioMix?.tracks.first?.level.gainDB == -49.3)
        #expect(after.project.audioMix?.camera == mix.camera)

        let undone = try await session.undo()
        #expect(undone.project.audioMix == mix)
    }

    @Test func staleBaseIsRejectedAndGainClamps() async throws {
        let (session, fixture, id) = try await opened()
        defer { withExtendedLifetime(fixture) {} }
        let start = await session.snapshot
        let mix = try #require(start.project.audioMix)
        #expect(mix.updatingTrack(id, gainDB: -200).tracks[0].level.gainDB == -60)
        #expect(mix.updatingTrack(id, gainDB: 12).tracks[0].level.gainDB == 0)
        #expect(mix.updatingTrack(UUID(), gainDB: -5) == mix)
        let muted = mix.updatingTrack(id, muted: true)
        _ = try await session.setAudioMix(muted, expected: EditBase(start))
        await #expect(throws: PipelineError.self) {
            _ = try await session.setAudioMix(mix.updatingTrack(id, gainDB: -10), expected: EditBase(start))
        }
    }
}
