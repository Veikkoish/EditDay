import EditDayCore
import Testing
@testable import EditDayPipeline

struct TextCardPreviewTests {
    @Test func draftSpecKeepsProjectAndHistoryUntouched() throws {
        let f = try SessionFixture()
        let project = try f.store.load()
        let beforeHistory = try f.store.historyFiles()
        let inputs = try RenderInputs.load(project: project, projectDir: f.dir)
        let preset = try #require(TextCardPreset.all.first { $0.name == "Quote" })
        var card = Cutaway(id: "draft", start: .t(0), end: .t(3), kind: .motion, params: preset.params(text: "Draft"))
        card.manualRange = 0...3
        let draft = try TextCardPreview.draft(cutaway: card, params: preset.params(text: "Changed"), inputs: inputs, projectDir: f.dir)
        let spec = draft.spec
        #expect(!draft.isRendered && spec.values["text"]?.stringValue == "Changed")
        #expect(spec.width == 1080 && spec.height == 1920)
        #expect(spec.safeBox.x >= 0 && spec.safeBox.maxX <= 1)
        #expect(try f.store.load() == project)
        #expect(try f.store.historyFiles() == beforeHistory)
    }
}
