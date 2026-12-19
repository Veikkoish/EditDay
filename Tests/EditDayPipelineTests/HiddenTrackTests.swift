import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

struct HiddenTrackTests {
    @Test func hiddenLaneIsExcludedFromRenderButKeepsProjectDecisions() throws {
        let f = try SessionFixture()
        let p = try f.store.mutate(command: "test-overlay") { project in
            var clip = Cutaway(id: "g", start: .t(0), end: .t(2), kind: .photo, asset: "assets/image.png")
            clip.manualRange = 0...2
            project.cutaways = [clip]
            return "overlay"
        }
        #expect(try RenderInputs.load(project: p, projectDir: f.dir).timeline.cutaways.count == 1)
        var state = EditorTrackState()
        state.hidden = [0]
        try state.save(directory: f.dir)
        let inputs = try RenderInputs.load(project: p, projectDir: f.dir)
        #expect(inputs.timeline.cutaways.isEmpty)
        #expect(inputs.project.cutaways.count == 1)
    }
    @Test func mutePreservesVideoAndProjectAudioDecision() async throws {
        let f = try SessionFixture()
        let p = try f.store.mutate(command: "test-video") { project in
            var clip = Cutaway(id: "v", start: .t(0), end: .t(2), kind: .video, asset: "assets/v.mp4")
            clip.manualRange = 0...2
            clip.lane = -1
            project.cutaways = [clip]
            return "video"
        }
        let oldRoundTrip = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(oldRoundTrip == p)
        #expect(oldRoundTrip.cutaways.first?.includeAudio == nil)
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.snapshot
        let after = try await session.setVideoAudio(id: "v", enabled: true, expected: EditBase(before))
        var state = EditorTrackState()
        state.muted = [-1]
        try state.save(directory: f.dir)
        let muted = try RenderInputs.load(project: after.project, projectDir: f.dir)
        #expect(muted.timeline.cutaways.count == 1)
        #expect(muted.timeline.cutaways.first?.includeAudio == false)
        #expect(muted.project.cutaways.first?.includeAudio == true)
        do {
            try await session.setVideoAudio(id: "v", enabled: false, expected: EditBase(before))
            Issue.record("Expected stale rejection")
        } catch { #expect(error == ProjectSession.staleEdit) }
        let undone = try await session.undo()
        #expect(undone.project.cutaways.first?.includeAudio == nil)
    }

}
