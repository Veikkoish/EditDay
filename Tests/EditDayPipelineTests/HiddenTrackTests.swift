import EditDayCore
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
}
