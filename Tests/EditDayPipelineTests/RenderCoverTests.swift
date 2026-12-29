import CoreGraphics
import EditDayCore
import EditDayMedia
import Foundation
import ImageIO
import Testing
@testable import EditDayPipeline

@Suite(.heavyMedia) struct RenderCoverTests {
    private static func read(_ file: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private static func pixels(_ image: CGImage) throws -> [UInt8] { try #require(GradeRenderer.pixels(of: image, width: image.width)).rgba }

    @Test(.enabled(if: hasFFmpeg)) func thePictureIsTheFrame() async throws {
        let f = try SessionFixture(video: true), edits = AgentEdits(projectDir: f.dir)
        _ = try await edits.setCover(at: 0.7)
        let content = try await edits.open().content, format = content.inputs.project.format
        #expect(content.cover == .init(time: 0.7, isMoved: false))
        // The size of `eday frame`, and the video's own.
        let small = try await StillFrame.image(content: content, atOutput: 0.7)
        #expect(try Self.pixels(#require(try await CoverPicture.image(content: content))) == Self.pixels(small))
        let png = f.dir.appendingPathComponent("renders/c.png")
        let made = try await CoverExport().run(projectDir: f.dir, out: png)
        #expect(made.width == format.width && made.height == format.height && made.file == "renders/c.png")
        let large = try await StillFrame.image(content: content, atOutput: 0.7, size: CGSize(width: format.width, height: format.height))
        #expect(try Self.pixels(Self.read(png)) == Self.pixels(large))
        let sharp = try await CoverExport().run(projectDir: f.dir, size: .uhd)
        #expect(sharp.width == format.width * 2 && sharp.file.hasSuffix("-4k-cover.jpg"))
    }

    @Test(.enabled(if: hasFFmpeg)) func anExportSavesItBesideTheVideo() async throws {
        let f = try SessionFixture(video: true), edits = AgentEdits(projectDir: f.dir)
        var tool = RenderProject(paths: f.sb.paths)
        tool.status = nil
        #expect(try await tool.run(preview: true, projectDir: f.dir).cover == nil)
        _ = try await edits.setCover(at: 0.7)
        #expect(try await tool.run(preview: true, projectDir: f.dir).cover == nil)
        let out = f.dir.appendingPathComponent("renders/mine.mp4"), theirs = f.dir.appendingPathComponent("renders/mine-cover.jpg")
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: theirs)
        let made = try await tool.run(out: out, projectDir: f.dir)
        #expect(made.cover == "renders/mine-cover-2.jpg" && made.humanLines.contains("cover renders/mine-cover-2.jpg"))
        #expect(try Data(contentsOf: theirs) == Data("theirs".utf8))
        let content = try await edits.open().content, image = try Self.read(f.dir.appendingPathComponent("renders/mine-cover-2.jpg"))
        let frame = try await StillFrame.image(content: content, atOutput: 0.7, size: CGSize(width: image.width, height: image.height))
        #expect(image.width == made.width && ReverseClipsTests.difference(frame, image) < 3)
    }

    @Test func choosingAndRemovingAreOneStepEach() async throws {
        let f = try SessionFixture(), session = try await ProjectSession.open(f.dir, watch: false)
        let key = RenderRecord.contentKey(try f.store.load(), projectDir: f.dir)
        let saved = try await session.setCover(at: 1)
        #expect(saved.project.cover?.at == 1 && saved.project.version == 2)
        // It is a picture beside the video, so the video itself is not out of date.
        #expect(RenderRecord.contentKey(saved.project, projectDir: f.dir) == key)
        await #expect(throws: PipelineError.self) { try await session.setCover(at: 1) }
        await #expect(throws: PipelineError.self) { try await session.setCover(at: 99) }
        #expect(try await session.removeCover().project.cover == nil)
        await #expect(throws: PipelineError.self) { try await session.removeCover() }
        await #expect(throws: PipelineError.self) { try await CoverExport().run(projectDir: f.dir) }
    }

    @Test func theCheckSaysWhenItsMomentWasCut() async throws {
        let f = try SessionFixture()
        _ = try await AgentEdits(projectDir: f.dir).setCover(at: 1)
        var project = try f.store.load()
        project.cuts = [Cut(id: "c1", source: "a", in: 3, out: 6)]
        let content = try SessionContent.load(project: project, projectDir: f.dir)
        #expect(content.cover == .init(time: 0, isMoved: true))
        #expect(ExportChecks.run(content, projectDir: f.dir).issues.contains { $0.kind == .movedCover && $0.isNote })
    }

    @Test(.enabled(if: hasFFmpeg)) func aReversedClipStillHasTheMoment() async throws {
        let f = try SessionFixture(video: true), session = try await ProjectSession.open(f.dir, watch: false)
        let id = try #require(await session.content.map.entries.first?.cutID), length = await session.content.duration
        let before = try await StillFrame.image(session, atOutput: 1)
        _ = try await session.setCover(at: 1)
        _ = try await session.reverseClips([.picture(id)])
        let content = await session.content, place = try #require(content.cover)
        #expect(!place.isMoved && abs(place.time - (length - 1 - 1.0 / 30)) < 1e-6)
        let after = try #require(try await CoverPicture.image(content: content))
        #expect(ReverseClipsTests.difference(before, after) < 6)
    }

    /// After a split the cover may be in the part with the new id. Reversing one part moves it only if it is in that part.
    @Test(.enabled(if: hasFFmpeg), arguments: [true, false]) func reversingOnePartOfASplitClip(coverInFirst: Bool) async throws {
        for reversesFirst in [true, false] {
            let f = try SessionFixture(video: true)
            try f.store.mutate(command: "test") { p in
                p.cuts = [Cut(id: "x", source: "a", in: 0, out: 6)]
                return "one clip"
            }
            let session = try await ProjectSession.open(f.dir, watch: false), time = coverInFirst ? 1.0 : 4.0
            _ = try await session.setCover(at: time)
            // The stored id stays with the first part here, wherever the cover is.
            let split = try await session.edit(command: "test-split", expected: nil) { project, _ throws(PipelineError) in
                project.cuts = [Cut(id: "x", source: "a", in: 0, out: 3), Cut(id: "y", source: "a", in: 3, out: 6)]
                return "split"
            }
            #expect(split.project.cover?.cut == "x")
            _ = try await session.reverseClips([.picture(reversesFirst ? "x" : "y")])
            let start = coverInFirst ? 0.0 : 3.0
            let want = reversesFirst == coverInFirst ? start + 3 - (time - start) - 1.0 / 30 : time
            let place = try #require(await session.content.cover)
            #expect(!place.isMoved && abs(place.time - want) < 1e-6, "\(place), not \(want)")
        }
    }
}
