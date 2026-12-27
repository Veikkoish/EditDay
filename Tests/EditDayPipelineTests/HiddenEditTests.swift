import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation
import Testing
@testable import EditDayPipeline

/// Edits on items that are switched off: they keep their places, stay hidden, and take up room.
struct HiddenEditTests {
    /// 6 s of V1 as two clips; graphics "h" (hidden) 1–2 s and "s" (shown) 3–4 s on G1.
    private func session(_ change: (inout Project) -> Void = { _ in }) async throws -> (SessionFixture, ProjectSession) {
        let f = try SessionFixture()
        _ = try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "a1", source: "a", in: 0, out: 3), Cut(id: "a2", source: "a", in: 3, out: 6)]
            p.cutaways = [Self.graphic("h", 1...2, hidden: true), Self.graphic("s", 3...4)]
            change(&p)
            return "setup"
        }
        return (f, try await ProjectSession.open(f.dir, watch: false))
    }

    private static func graphic(_ id: String, _ range: ClosedRange<Double>, lane: Int = 0, hidden: Bool? = nil, kind: CutawayKind = .photo) -> Cutaway {
        var c = Cutaway(id: id, start: .t(range.lowerBound), end: .t(range.upperBound), kind: kind, asset: kind == .video ? "media/a.mp4" : "assets/p.png")
        c.manualRange = range
        c.lane = lane
        c.hidden = hidden
        return c
    }

    @discardableResult
    private func apply(_ edit: PrecisionEdit, _ session: ProjectSession) async throws -> Project {
        try await session.applyPrecision(edit, base: EditBase(await session.snapshot)).project
    }

    @Test func aHiddenGraphicIsEditedLikeAnyOtherAndStaysHidden() async throws {
        let (f, session) = try await session()
        defer { withExtendedLifetime(f) {} }
        func h(_ p: Project) throws -> Cutaway { try #require(p.cutaways.first { $0.id == "h" }) }
        #expect(try h(await apply(.moveGraphic("h", startFrame: 15, lane: 0), session)).manualRange == 0.5...1.5)
        #expect(try h(await apply(.trim(.graphic("h"), .end, 60), session)).manualRange == 0.5...2)
        #expect(try h(await apply(.moveMany([.graphic("h"), .graphic("s")], by: 0.5), session)).manualRange == 1...2.5)
        let split = try await apply(.split(.graphic("h"), 45), session)
        #expect(split.cutaways.count == 3 && split.cutaways.count { $0.hidden == true } == 2)
        let copied = try await apply(.duplicateGraphic("h", startFrame: 150), session)
        #expect(copied.cutaways.count { $0.hidden == true } == 3)
        #expect(await session.content.timeline.cutaways.map(\.id) == ["s"])
        #expect(try await session.copyOverlays(ids: ["h"]).overlays.count == 1)
        try await session.placeOverlay(id: "h", start: 0, duration: 1, expected: EditBase(await session.snapshot))
        #expect(try h(await session.snapshot.project).manualRange == 0...1)
        #expect(try h(await apply(.moveGraphic("h", startFrame: 0, lane: 1), session)).hidden == true)
        #expect(try await apply(.delete(.graphic("h")), session).cutaways.allSatisfy { $0.id != "h" })
    }

    @Test func aGroupWithAHiddenGraphicIsDeleted() async throws {
        let (f, session) = try await session()
        #expect(try await apply(.deleteMany([.graphic("h"), .graphic("s")]), session).cutaways.isEmpty)
        withExtendedLifetime(f) {}
    }

    @Test func theSameHoldsForAHiddenTrack() async throws {
        let (f, _) = try await session()
        var state = EditorTrackState()
        state.hidden = [0]
        try state.save(directory: f.dir)
        let session = try await ProjectSession.open(f.dir, watch: false)
        #expect(await session.content.timeline.cutaways.isEmpty)
        #expect(try await apply(.moveGraphic("s", startFrame: 120, lane: 0), session).cutaways.last?.manualRange == 4...5)
        #expect(try await apply(.delete(.graphic("s")), session).cutaways.map(\.id) == ["h"])
    }

    @Test func nothingIsPlacedOnAHiddenGraphic() async throws {
        let (f, session) = try await session()
        defer { withExtendedLifetime(f) {} }
        await #expect(throws: PipelineError.self) { try await apply(.moveGraphic("s", startFrame: 45, lane: 0), session) }
        await #expect(throws: PipelineError.self) {
            try await session.placeOverlay(id: "s", start: 1.5, expected: EditBase(await session.snapshot))
        }
        let copy = try await session.copyOverlays(ids: ["s"])
        await #expect(throws: PipelineError.self) { try await session.pasteOverlays(copy, at: 1.5, expected: EditBase(await session.snapshot)) }
        #expect(try await apply(.duplicateGraphic("s", startFrame: 45), session).cutaways.first { $0.id != "h" && $0.id != "s" }?.lane == 1)
        try await session.undo()
        let made = try await session.addGraphic(GraphicStarter.all[0], at: 1.2, expected: EditBase(await session.snapshot))
        #expect(made.snapshot.project.cutaways.last?.lane == 1)
    }

    /// Projects from before this rule can have a shown graphic over a hidden one. Neither is shortened by the other, and
    /// both can still be trimmed, split and moved.
    @Test func anOverlapFromBeforeDoesNotBlockEdits() async throws {
        let (f, session) = try await session { $0.cutaways = [Self.graphic("h", 1...3, hidden: true), Self.graphic("s", 2...4)] }
        defer { withExtendedLifetime(f) {} }
        #expect(await session.content.timeline.cutaways.map(\.outputStart) == [2])
        #expect(await session.content.timeline.cutaways.map(\.outputEnd) == [4])
        #expect(try await apply(.trim(.graphic("s"), .end, 105), session).cutaways.last?.manualRange == 2...3.5)
        #expect(try await apply(.split(.graphic("h"), 45), session).cutaways.count == 3)
        #expect(try await apply(.moveMany([.graphic("s")], by: 1), session).cutaways.last?.manualRange == 3...4.5)
    }

    /// The video is shorter while what ended it is hidden; the hidden item still keeps its whole range.
    @Test func aHiddenGraphicPastTheEndKeepsItsRange() async throws {
        let (f, session) = try await session { $0.cutaways = [Self.graphic("h", 7...9, hidden: true)] }
        defer { withExtendedLifetime(f) {} }
        #expect(await session.content.duration == 6)
        #expect(try await apply(.moveMany([.picture("a2")], by: 1), session).cutaways.first?.manualRange == 7...9)
        #expect(try await apply(.moveGraphic("h", startFrame: 240, lane: 0), session).cutaways.first?.manualRange == 8...10)
        try await session.placeOverlay(id: "h", duration: 1, expected: EditBase(await session.snapshot))
        #expect(await session.snapshot.project.cutaways.first?.manualRange == 8...9)
    }

    /// Overlays tied to the footage stay where they are when V1 changes, hidden or not.
    @Test func hiddenAndShownOverlaysStayTogetherWhenV1Moves() async throws {
        let (f, session) = try await session { p in
            p.cutaways = [Self.graphic("h", 4...5, hidden: true), Self.graphic("s", 4...5, lane: 1)]
            for i in p.cutaways.indices { p.cutaways[i].manualRange = nil }
        }
        let moved = try await apply(.movePicture("a2", startFrame: 120), session)
        #expect(moved.cutaways.map(\.manualRange) == [4...5, 4...5])
        withExtendedLifetime(f) {}
    }

    /// Hiding is kept on the way to a video track and back. A hidden overlay is silent and a hidden V1 clip is heard, so the sound
    /// setting is carried along unchanged.
    @Test func aHiddenClipStaysHiddenOnAnotherTrack() async throws {
        let (f, session) = try await session { $0.cuts[1].hidden = true }
        let up = try await apply(.pictureToVideo("a2", startFrame: 90, lane: -1), session)
        let video = try #require(up.cutaways.last)
        #expect(video.hidden == true && video.includeAudio == true && up.cuts.map(\.id) == ["a1"])
        #expect(await session.content.timeline.cutaways.map(\.id) == ["s"])
        let down = try await apply(.videoToPicture(video.id, startFrame: 90), session)
        #expect(down.cuts.count == 2 && down.cuts.last?.hidden == true && down.cuts.last?.includeAudio == true)
        withExtendedLifetime(f) {}
    }

    @Test func newGraphicsSkipLockedAndHiddenTracks() async throws {
        for (locked, hidden) in [(Set([0]), Set<Int>()), ([], [0])] {
            let (f, session) = try await session { $0.cutaways = [] }
            var state = EditorTrackState()
            state.locked = locked
            state.hidden = hidden
            try state.save(directory: f.dir)
            let made = try await session.addGraphic(GraphicStarter.all[0], at: 1, expected: EditBase(await session.snapshot))
            #expect(made.snapshot.project.cutaways.map(\.lane) == [1])
            // G2 is taken there now, and the closed track is not an answer.
            await #expect(throws: PipelineError.self) {
                _ = try await session.addGraphic(GraphicStarter.all[0], at: 1, expected: EditBase(await session.snapshot))
            }
            let text = try await session.addTextCard(TextCardPreset.all[0], text: "Hi", at: 4.5, expected: EditBase(await session.snapshot))
            #expect(text.snapshot.project.cutaways.last?.lane == 1)
            state.locked = [0, 1]
            try state.save(directory: f.dir)
            await #expect(throws: PipelineError.self) {
                _ = try await session.addTextCard(TextCardPreset.all[0], text: "Hi", at: 5, expected: EditBase(await session.snapshot))
            }
        }
    }

    /// Through the compositor: what is hidden is not in the picture.
    @Test(.enabled(if: hasFFmpeg)) func hiddenPicturesAreNotDrawn() async throws {
        let f = try SessionFixture(video: true)
        defer { withExtendedLifetime(f) {} }
        _ = try f.store.mutate(command: "test") { p in
            p.cuts = [Cut(id: "a1", source: "a", in: 0, out: 2), Cut(id: "a2", source: "a", in: 2, out: 4)]
            p.cutaways = [Self.graphic("v", 3...4, lane: -1, kind: .video)]
            return "setup"
        }
        var rows = EditorTrackState()
        rows.captionsHidden = true
        try rows.save(directory: f.dir)
        let session = try await ProjectSession.open(f.dir, watch: false)
        func light(_ time: Double) async throws -> Double {
            Self.light(try await StillFrame.image(session, atOutput: time, size: CGSize(width: 108, height: 192)))
        }
        #expect(try await light(1) > 20)
        try await session.setOff([.picture("a1"), .picture("a2")], off: true, name: "clips", expected: EditBase(await session.snapshot))
        #expect(try await light(1) == 0)
        #expect(try await light(3.5) > 20)
        try await session.setOff([.graphic("v")], off: true, name: "v", expected: EditBase(await session.snapshot))
        #expect(try await light(3.5) == 0)
    }

    private static func light(_ image: CGImage) -> Double {
        var px = [UInt8](repeating: 0, count: 54 * 96 * 4)
        px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: 54, height: 96, bitsPerComponent: 8, bytesPerRow: 216, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: 54, height: 96))
        }
        return px.indices.filter { $0 % 4 != 3 }.reduce(0.0) { $0 + Double(px[$1]) } / Double(54 * 96 * 3)
    }
}
