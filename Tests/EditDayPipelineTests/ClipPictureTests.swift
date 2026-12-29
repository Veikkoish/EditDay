import AVFoundation
import CoreGraphics
import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// Fades, place, turn and mirror of V1 clips through the session, `eday` and the whole render.
@Suite(.heavyMedia) struct ClipPictureTests {
    @Test func oneUndoStepForAllAndOnlyWhatIsNamed() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false), start = await session.snapshot
        func cuts() async -> [Cut] { await session.snapshot.project.cuts }
        func set(_ ids: [String], _ change: ClipPictureChange) async throws { try await session.setClipPicture(ids: ids, change, expected: EditBase(await session.snapshot)) }
        try await set(["c1"], ClipPictureChange(scale: 0.5, rotation: 5))
        try await set(["c1", "c2", "c3"], ClipPictureChange(opacity: 0.8, turn: 90))
        #expect(await cuts().map(\.rotation) == [95, 90, 90])
        #expect(await cuts().map { $0.transform?.scale } == [0.5, 1, 1])
        #expect(await cuts().allSatisfy { $0.transform?.opacity == 0.8 })
        _ = try await session.undo()
        #expect(await cuts().map(\.rotation) == [5, nil, nil])
        try await set(["c1"], .reset)
        #expect(await cuts() == start.project.cuts, "nothing is left in the file")
        for (ids, change) in [(["c9"], ClipPictureChange(x: 0.1)), (["c1"], .init(scale: 9)), (["c1"], .init(fadeIn: 11)), (["c1"], .init(fadeOut: -1)),
                              (["c1"], .init(rotation: 400)), (["c1"], .init(turn: .infinity)), (["c1"], .init(opacity: 1)), (["c1"], .init(x: .nan))] {
            await #expect(throws: PipelineError.self, "\(change)") { try await set(ids, change) }
        }
        #expect(await cuts() == start.project.cuts)
    }

    @Test func throughEday() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let edits = AgentEdits(projectDir: f.dir)
        func set(_ id: String, _ text: String) async throws -> AgentEditResult {
            var fields: [AgentField] = []
            for part in text.split(separator: " ") { fields.append(try AgentField(String(part))) }
            return try await edits.set(id, fields)
        }
        func settings(_ id: String) async throws -> [String: JSONValue] {
            try await TimelineReport.load(projectDir: f.dir).items.first { $0.id == id }?.settings ?? [:]
        }
        #expect(try await settings("V1:c2").isEmpty)
        let made = try await set("V1:c2", "x=0.1 scale=0.5 opacity=0.9 fadeIn=0.2 fadeOut=0.3 rotation=270 flipX=on")
        #expect(made.id == "V1:c2" && made.lines == ["set V1:c2 x=0.1 scale=0.5 opacity=0.9 fadeIn=0.2 fadeOut=0.3 rotation=270 flipX=on (v\(made.version))"])
        #expect(try await settings("V1:c2") == ["x": .number(0.1), "y": .number(0), "scale": .number(0.5), "opacity": .number(0.9), "fadeIn": .number(0.2),
                                                "fadeOut": .number(0.3), "rotation": .number(-90), "flipX": .bool(true)])
        #expect(try await set("V1:c2", "flipX=on fadeIn=0.2").lines == ["V1:c2 already has those values; nothing changed"])
        // The transition is drawn there, and says so.
        _ = try await edits.setTransitions(["V1:c2"], TransitionChange(kind: .dissolve))
        #expect(try await settings("V1:c2")["fades"] == .string("fade in not drawn: there is a transition"))
        #expect(try await set("V1:c1", "fadeOut=0.4").lines.last == "note: fade out not drawn: there is a transition")
        // Hidden goes with the others, and alone.
        _ = try await set("V1:c3", "hidden=on flipY=on")
        #expect(try await settings("V1:c3") == ["hidden": .bool(true), "flipY": .bool(true)])
        _ = try await set("V1:c3", "hidden=off")
        #expect(try await settings("V1:c3") == ["flipY": .bool(true)])
        for wrong in ["scale=9", "lane=V2", "rotation=x", "flipX=maybe", "x=0.1 x=0.2", "x=0.1 h1.width=0.02", "fadeIn=20"] {
            await #expect(throws: PipelineError.self, "\(wrong)") { try await set("V1:c1", wrong) }
        }
        await #expect(throws: PipelineError.self) { try await set("V1:nope", "x=0.1") }
    }

    @Test func anOverlayTakesNoRotation() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        try f.store.mutate(command: "test") { p in
            p.cutaways = [Cutaway(id: "g1", start: .t(0), end: .t(1), kind: .photo, asset: "media/p.png")]
            return "photo"
        }
        do {
            _ = try await AgentEdits(projectDir: f.dir).set("g1", [AgentField("rotation=90")])
            Issue.record("taken")
        } catch { #expect("\(error)".contains("V1 clips only")) }
    }

    @Test func nothingToSeeIsAGap() {
        var timeline = RenderTimeline(width: 1080, height: 1920, fps: 30, segments: [.init(sourceId: "a", sourceIn: 0, sourceOut: 2, outputStart: 0)], captions: [])
        #expect(ExportChecks.gaps(timeline).isEmpty)
        timeline.segments[0].transform = OverlayTransform(scale: 0.4)
        #expect(ExportChecks.gaps(timeline).isEmpty, "small is a choice")
        timeline.segments[0].transform = OverlayTransform(opacity: 0)
        #expect(ExportChecks.gaps(timeline).count == 1)
    }

    @Test func choosingTheEndsOfAClipShowsNoFade() async throws {
        let f = try TransitionTests.fixture()
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setClipPicture(ids: ["c2"], ClipPictureChange(fadeIn: 0.5, rotation: 90), expected: nil)
        let shown = try PreviewBuilder.trimProject(content: await session.content, target: .picture("c2"))
        #expect(shown.cuts.count == 1 && shown.cuts[0].fades == nil && shown.cuts[0].rotation == 90)
    }

    /// The still (`eday frame`), the player with its proxies and the exported file show the same picture at the same time.
    @Test(.enabled(if: hasFFmpeg)) func previewStillAndExportAgree() async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        let plain = f.dir.appendingPathComponent("plain.mp4"), drawn = f.dir.appendingPathComponent("drawn.mp4")
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: plain, projectDir: f.dir)
        try await session.setClipPicture(ids: ["c1"], ClipPictureChange(fadeIn: 0.5, fadeOut: 0.4, rotation: 90, flipX: true), expected: nil)
        try await session.setClipPicture(ids: ["c2"], ClipPictureChange(x: 0.1, y: -0.2, scale: 0.6, opacity: 0.7, fadeOut: 0.5, rotation: -7), expected: nil)
        _ = try await RenderProject(paths: f.sb.paths).run(preview: true, out: drawn, projectDir: f.dir)
        let content = await session.content
        func generator(_ url: URL) -> AVAssetImageGenerator {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
            return generator
        }
        let file = generator(drawn), before = generator(plain), frames = [0, 4, 15, 26, 45, 56, 75]
        for (n, still) in zip(frames, try await StillFrame.images(content: content, atOutput: frames.map { Double($0) / 30 })) {
            let time = CMTime(value: CMTimeValue(n), timescale: 30)
            let off = HDRFootageTests.difference(still, try await file.image(at: time).image)
            #expect(off < 3, "frame \(n): \(off)")
            #expect((HDRFootageTests.difference(still, try await before.image(at: time).image) > 8) == (n < 60), "frame \(n)")
        }
        for (time, image) in try await TransitionTests.played(session, at: [0.2, 0.9, 1.8]) {
            let off = HDRFootageTests.difference(try await StillFrame.image(content: content, atOutput: time), image)
            #expect(off < 1, "player at \(time): \(off)")
        }
        let (a, b) = (AVURLAsset(url: plain), AVURLAsset(url: drawn))
        #expect(try await a.load(.duration) == b.load(.duration))
        // The app's small copies are framed alike.
        let proxies = PreviewProxies(projectDir: f.dir)
        for source in content.inputs.project.sources { _ = try await proxies.generate(source, original: try #require(content.inputs.sources[source.id])) }
        var small = content
        small.inputs.sources = proxies.sources(for: content.inputs)
        #expect(small.inputs.sources != content.inputs.sources)
        let times = [0.5, 1.5]
        for (x, y) in zip(try await StillFrame.images(content: small, atOutput: times), try await StillFrame.images(content: content, atOutput: times)) {
            #expect(HDRFootageTests.difference(x, y) < 4)
        }
    }

    /// Backwards, the fades stay where the clip starts and ends on the timeline, and the picture lies the same way.
    @Test(.enabled(if: hasFFmpeg)) func aReversedClipKeepsItsPicture() async throws {
        let f = try TransitionTests.fixture(video: true)
        defer { withExtendedLifetime(f) {} }
        let session = try await ProjectSession.open(f.dir, watch: false)
        try await session.setClipPicture(ids: ["c2"], ClipPictureChange(scale: 0.6, fadeIn: 0.5, rotation: 90), expected: nil)
        let before = await session.snapshot.project.cuts[1]
        try await session.reverseClips([.picture("c2")])
        let after = await session.snapshot.project.cuts[1]
        #expect(after.source != before.source && after.fades == before.fades && after.orientation == before.orientation && after.transform == before.transform)
        let black = try await StillFrame.image(content: await session.content, atOutput: 1)
        #expect(PicturePixels.brightest(black) < 4, "it still fades in first")
    }
}

enum PicturePixels {
    static func brightest(_ image: CGImage) -> Int {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return stride(from: 0, to: px.count, by: 4).map { Int(max(px[$0], px[$0 + 1], px[$0 + 2])) }.max() ?? 0
    }
}
