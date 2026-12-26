import AVFoundation
import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

/// Rows and single items switched off: left out of the video, kept in the project.
struct ItemVisibilityTests {
    @Test func aHiddenGraphicIsLeftOutAndComesBack() async throws {
        let f = try SessionFixture()
        _ = try f.store.mutate(command: "test") { project in
            var clip = Cutaway(id: "g", start: .t(0), end: .t(2), kind: .photo, asset: "assets/image.png")
            clip.manualRange = 0...2
            project.cutaways = [clip]
            return "overlay"
        }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let hidden = try await session.setOff([.graphic("g")], off: true, name: "g", expected: EditBase(await session.snapshot))
        #expect(hidden.project.cutaways.first?.hidden == true)
        #expect(await session.content.timeline.cutaways.isEmpty)
        #expect(ExportChecks.run(await session.content, projectDir: f.dir).issues.filter { $0.kind == .notShown }.isEmpty)
        _ = try await session.setOff([.graphic("g")], off: false, name: "g", expected: EditBase(hidden))
        #expect(await session.content.timeline.cutaways.count == 1)
        #expect(await session.snapshot.project.cutaways.first?.hidden == nil)
    }

    @Test func aHiddenClipKeepsItsPlaceAndSound() async throws {
        let f = try SessionFixture()
        let session = try await ProjectSession.open(f.dir, watch: false)
        let before = await session.content, id = try #require(before.map.entries.first?.cutID)
        try await session.setOff([.picture(id)], off: true, name: "a clip", expected: EditBase(await session.snapshot))
        let after = await session.content
        #expect(after.timeline.segments.first?.hidden == true)
        #expect(after.timeline.segments.first?.includeAudio == before.timeline.segments.first?.includeAudio)
        #expect(after.duration == before.duration && after.map.entries == before.map.entries)
        #expect(try await session.undo().project.cuts == before.inputs.project.cuts)
    }

    @Test func aHiddenManualCaptionIsListedAndNotDrawn() async throws {
        let f = try SessionFixture()
        let session = try await ProjectSession.open(f.dir, watch: false)
        _ = try f.store.mutate(command: "test") { project in
            project.captions.manual = [try JSONDecoder().decode(RenderTimeline.Caption.self, from: Data(#"{"text":"mine","start":0,"end":1,"identity":"m1","manual":true}"#.utf8))]
            return "caption"
        }
        _ = await session.reload()
        try await session.setOff([.manualCaption("m1")], off: true, name: "a caption", expected: EditBase(await session.snapshot))
        let content = await session.content
        #expect(!content.captions.contains { $0.text == "mine" })
        #expect(content.hiddenCaptions.first { $0.manualID == "m1" }?.text == "mine")
        await #expect(throws: PipelineError.self) {
            try await session.setOff([.manualCaption("nope")], off: true, name: "x", expected: EditBase(await session.snapshot))
        }
    }

    /// The caption and V1 rows: nothing is drawn, everything stays on the timeline, and an earlier render counts as old.
    @Test func hiddenRowsKeepTheirItems() throws {
        let f = try SessionFixture()
        let project = try f.store.load()
        let shown = try RenderInputs.load(project: project, projectDir: f.dir)
        var state = EditorTrackState()
        #expect(state.renderSignature.isEmpty)
        state.captionsHidden = true
        state.pictureHidden = true
        #expect(!state.renderSignature.isEmpty)
        try state.save(directory: f.dir)
        let inputs = try RenderInputs.load(project: project, projectDir: f.dir)
        #expect(inputs.timeline.captions == shown.timeline.captions && inputs.timeline.shownCaptions.isEmpty)
        #expect(inputs.timeline.segments.allSatisfy { $0.hidden == true })
        #expect(inputs.trackSignature == state.renderSignature)
    }

    @Test func projectsFromBeforeSayNothingAboutHiding() throws {
        let cut = Cut(id: "c", source: "a", in: 0, out: 1)
        let old = try JSONEncoder().encode(cut)
        #expect(!String(decoding: old, as: UTF8.self).contains("hidden"))
        #expect(try JSONDecoder().decode(Cut.self, from: old) == cut)
        let cutaway = Cutaway(id: "g", start: .t(0), end: .t(2), kind: .photo)
        let data = try JSONEncoder().encode(cutaway)
        #expect(!String(decoding: data, as: UTF8.self).contains("hidden"))
        #expect(try JSONDecoder().decode(Cutaway.self, from: data) == cutaway)
    }
}
