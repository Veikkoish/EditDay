import EditDayCore
import EditDayVision
import Foundation
import Testing
@testable import EditDayPipeline

/// Moves whatever was pointed out 0.1 of the frame to the right each second, and cannot see it from second 4 on.
struct FakeTracker: RegionTracking {
    func track(url: URL, range: ClosedRange<Double>, seeds: [RegionSeed],
               progress: (@Sendable (Double) -> Void)?) async throws(VisionError) -> RegionTrack {
        guard let first = seeds.first, first.corners.allSatisfy({ $0.x < 2 }) else { throw .failed(message: "nothing there") }
        let samples = stride(from: max(0, range.lowerBound), through: min(6, range.upperBound), by: 0.1).map { t in
            RegionTrack.Sample(time: t, map: AffineMap(tx: 0.1 * (t - first.time)), seen: t < 4, confidence: 1)
        }
        return RegionTrack(samples: samples, usedSurroundings: false)
    }
}

struct MaskTests {
    static let box = NormalizedRect(x: 0.2, y: 0.4, width: 0.2, height: 0.1)

    private func edits(_ f: SessionFixture) -> AgentEdits {
        var edits = AgentEdits(projectDir: f.dir)
        edits.follower.tracker = FakeTracker()
        return edits
    }

    @Test func aMaskOnV1FollowsAndIsOneUndoStep() async throws {
        let f = try SessionFixture(), edits = edits(f)
        try f.store.mutate(command: "cut") { p in
            p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 1), Cut(id: "c2", source: "a", in: 2, out: 5)]
            p.cuts[1].speed = 2
            return "cut"
        }
        let version = try f.store.load().version
        // c2 shows file seconds 2–5 at timeline 1–2.5.
        let made = try await edits.addMask("V1:c2", name: "track\npad", spot: MaskSpot(time: 1.5, box: Self.box), look: MaskLook(), from: nil, until: nil)
        let project = try f.store.load(), mark = try #require(project.cuts[1].highlights?.first)
        #expect(made.id == "h1" && project.version == version + 1 && project.cuts[0].highlights == nil)
        #expect(mark.shape == .spotlight && mark.name == "track pad" && mark.start == 2 && mark.end == nil && mark.path?.seeds.first?.time == 3)
        #expect(abs(mark.box(at: 3).x - 0.2) < 1e-6 && abs(mark.box(at: 2).x - 0.1) < 1e-6)
        #expect(made.lines.contains { $0.contains("hidden: 2.0–2.5 s") }, "\(made.lines)")
        let report = try await TimelineReport.load(projectDir: f.dir)
        let shown = try #require(report.items.first { $0.id == "V1:c2" }?.marks.first)
        #expect(shown.start == 1 && shown.follows == true && shown.line.contains("\"track pad\""))

        _ = try await edits.set("V1:c2", [AgentField("h1.grow=1.5"), AgentField("h1.shape=box"), AgentField("h1.start=1.5"), AgentField("h1.color=#FFFFFF")])
        let changed = try #require(try f.store.load().cuts[1].highlights?.first)
        #expect(changed.grow == 1.5 && changed.shape == .box && changed.start == 3 && changed.path == mark.path)
        for bad in ["h1.x=0.1", "h1.grow=99", "lane=V2", "h2.width=0.02", "h1.round=maybe", "h1.start=9"] {
            await #expect(throws: PipelineError.self, "\(bad)") { try await edits.set("V1:c2", [AgentField(bad)]) }
        }
        _ = try await edits.undo()
        #expect(try f.store.load().cuts[1].highlights?.first == mark)
        _ = try await edits.removeHighlight("V1:c2", mark: "h1")
        #expect(try f.store.load().cuts[1].highlights == nil)
    }

    @Test func aCroppedVideoIsFollowedInTheWholeFrameAndDrawnInTheCrop() async throws {
        let f = try SessionFixture(), edits = edits(f)
        try f.store.mutate(command: "add") { p in
            var c = Cutaway(id: "v", start: .t(1), end: .t(3), kind: .video, asset: "media/a.mp4",
                            params: .object(["in": .number(0.5), "crop": .object(["x": .number(0.5), "y": .number(0), "w": .number(0.5), "h": .number(0.5)])]))
            c.lane = -1; c.manualRange = 1...3; c.mediaOffset = 1
            p.cutaways = [c]
            return "add"
        }
        try Data().write(to: f.dir.appendingPathComponent("media/a.mp4"))
        _ = try await edits.addMask("v", name: nil, spot: MaskSpot(time: 1.5, box: Self.box), look: MaskLook(style: .ring), from: 1.2, until: 2.8)
        let mark = try #require(try f.store.load().cutaways.first?.highlights?.first)
        #expect(abs(mark.start - 1.2) < 1e-9 && abs((mark.end ?? 0) - 2.8) < 1e-9)
        // A tenth of the frame a second is a fifth of the crop.
        #expect(abs((mark.path?.map(at: 2.5).tx ?? 0) - 0.2) < 1e-5, "\(String(describing: mark.path))")
    }

    @Test func correctingKeepsEveryMomentAndRefusesWhatCannotBe() async throws {
        let f = try SessionFixture(), edits = edits(f)
        try f.store.mutate(command: "cut") { p in p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 5)]; return "cut" }
        _ = try await edits.addMask("V1:c1", name: nil, spot: MaskSpot(time: 2, box: Self.box), look: MaskLook(), from: nil, until: nil)
        let moved = NormalizedRect(x: 0.25, y: 0.4, width: 0.2, height: 0.1)
        _ = try await edits.fixMask("V1:c1", mark: "h1", spot: MaskSpot(time: 1, box: moved))
        var mark = try #require(try f.store.load().cuts[0].highlights?.first)
        #expect(mark.path?.seeds.map(\.time) == [1, 2] && abs(mark.rect.x - moved.x) < 1e-9)
        // The same moment again replaces it.
        _ = try await edits.fixMask("V1:c1", mark: "h1", spot: MaskSpot(time: 1.05, box: Self.box))
        mark = try #require(try f.store.load().cuts[0].highlights?.first)
        #expect(mark.path?.seeds.map(\.time) == [1.05, 2])
        let version = try f.store.load().version
        for spot in [MaskSpot(time: 9, box: Self.box), MaskSpot(time: 1, box: .init(x: 0.2, y: 0.2, width: 0, height: 0.1)),
                     MaskSpot(time: 1, points: [.init(x: 0, y: 0), .init(x: 1, y: 1)]), MaskSpot(time: 1, box: .init(x: 2.1, y: 0, width: 0.5, height: 0.5)),
                     MaskSpot(time: .nan, box: Self.box)] {
            await #expect(throws: PipelineError.self) { try await edits.fixMask("V1:c1", mark: "h1", spot: spot) }
        }
        await #expect(throws: PipelineError.self) { try await edits.fixMask("V1:c1", mark: "h7", spot: MaskSpot(time: 1, box: Self.box)) }
        await #expect(throws: PipelineError.self) { try await edits.look("V1:nope", at: nil, region: nil) }
        #expect(try f.store.load().version == version)
    }

    /// A mark that stood still can start to follow, and a clip made longer than its path is reported before export.
    @Test func aFixedMarkCanFollowAndALongerClipIsNoticed() async throws {
        let f = try SessionFixture(), edits = edits(f)
        try f.store.mutate(command: "cut") { p in p.cuts = [Cut(id: "c1", source: "a", in: 1, out: 2)]; return "cut" }
        _ = try await edits.highlights("V1:c1", marks: [["shape": "box", "x": 0.2, "y": 0.4, "w": 0.2, "h": 0.1, "time": 0.5]], adding: true)
        #expect(try f.store.load().cuts[0].highlights?.first?.start == 1.5)
        _ = try await edits.followMask("V1:c1", mark: "h1")
        #expect(try f.store.load().cuts[0].highlights?.first?.path?.seeds.first?.time == 1.5)
        func stops() async throws -> Bool {
            ExportChecks.run(try await edits.open().content, projectDir: f.dir).issues.contains { $0.kind == .markStops }
        }
        #expect(try await !stops())
        try f.store.mutate(command: "trim") { p in p.cuts[0].out = 5; return "trim" }
        #expect(try await stops())
        _ = try await edits.followMask("V1:c1", mark: "h1")
        #expect(try await !stops())
    }

    @Test(.enabled(if: hasFFmpeg)) func looksAndChecksWritePictures() async throws {
        let f = try SessionFixture(video: true), edits = AgentEdits(projectDir: f.dir)
        try f.store.mutate(command: "cut") { p in p.cuts = [Cut(id: "c1", source: "a", in: 0, out: 2)]; return "cut" }
        let look = try await edits.look("V1:c1", at: 1, region: .init(x: 0.5, y: 0.25, width: 0.5, height: 0.5))
        #expect(FileManager.default.fileExists(atPath: look.url.path))
        await #expect(throws: PipelineError.self) { try await edits.look("V1:c1", at: 1, region: .init(x: 0.8, y: 0, width: 0.5, height: 1)) }
        await #expect(throws: PipelineError.self) { try await edits.maskSheet("V1:c1", mark: nil) }
        _ = try await edits.addMask("V1:c1", name: "square", spot: MaskSpot(time: 1, box: Self.box), look: MaskLook(), from: nil, until: nil, following: false)
        #expect(try f.store.load().cuts[0].highlights?.first?.path == nil)
        let sheet = try await edits.maskSheet("V1:c1", mark: "h1", frames: 2)
        #expect(FileManager.default.fileExists(atPath: sheet.url.path))
    }
}
