import EditDayCore
import Testing
@testable import EditDayPipeline

@Suite struct BlenderShotDraftTests {
    private let recipe = BlenderRecipe(blend: "a.blend", values: ["zoom": 1.5], duration: 4, quality: "medium", samples: 32, step: 1)

    @Test func asksOnlyForWhatChanged() {
        var draft = BlenderShotDraft()
        // Moved and moved back: still the same shot.
        (draft.light, draft.zoom, draft.background) = (1, 1.5, "dark")
        var request = draft.request("s1", recipe: recipe)
        #expect(request.settings.isEmpty && request.background == nil && request.quality == nil && request.samples == nil)

        draft.samples = 64
        request = draft.request("s1", recipe: recipe)
        #expect(request.quality == nil && request.samples == 64)

        draft = BlenderShotDraft()
        draft.light = 2.5
        request = draft.request("s1", recipe: recipe)
        // The quality stays, with the samples the shot was given.
        #expect(request.settings == ["light=2.5"] && request.quality == "medium" && request.samples == 32)
    }

    @Test func anotherQualityBringsItsOwnSamples() {
        var draft = BlenderShotDraft()
        draft.quality = "final"
        #expect(draft.values(recipe).samples == 16)
        #expect(draft.request("s1", recipe: recipe).samples == nil)
        let frame = draft.frameRequest("s1", recipe: recipe)
        #expect(frame.quality == "final" && frame.samples == 16)
        draft.quality = "draft"
        #expect(draft.longest(recipe, fps: 30, frameSeconds: 2) == 80)
    }
}
