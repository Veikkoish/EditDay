import CoreGraphics
import EditDayCore
@testable import EditDayGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditDayPipeline

@Suite(.heavyMedia) struct BackgroundTests {
    let f: SessionFixture
    let templates: URL
    let renderer = FakeMotionRenderer()
    let pipeline: MotionPipeline
    let edit: BackgroundEdit
    let image: URL

    init() throws {
        f = try SessionFixture()
        templates = f.sb.root.appendingPathComponent("templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
        try Data("<html>bg</html>".utf8).write(to: templates.appendingPathComponent("demo.html"))
        try Data(#"{"type":"object","additionalProperties":false,"properties":{"title":{"type":"string"}}}"#.utf8)
            .write(to: templates.appendingPathComponent("demo.params.schema.json"))
        pipeline = MotionPipeline(renderer: renderer, templatesDirectory: templates)
        edit = BackgroundEdit(paths: f.sb.paths, templatesDirectory: templates)
        image = f.sb.root.appendingPathComponent("x.png")
        let ctx = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let dest = try #require(CGImageDestinationCreateWithURL(image as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test func setThenUndoRestoresTheProject() throws {
        let before = try f.store.load()
        _ = try edit.setLayout("cutout", projectDir: f.dir)
        let summary = try edit.set(.image(path: image.path, crop: nil), projectDir: f.dir)
        let project = try f.store.load()
        #expect(summary.version == before.version + 2 && project.layout == .cutout)
        #expect(project.typedBackground == ProjectBackground(kind: .image, asset: "assets/background/x.png"))
        _ = try ShowHistory().run(revert: before.version, limit: 5, projectDir: f.dir)
        var restored = try f.store.load()
        restored.version = before.version
        #expect(restored == before)
    }

    @Test func sameLayoutAndEmptyClearAddNoVersion() throws {
        let before = try f.store.load().version
        _ = try edit.setLayout("ab", projectDir: f.dir)
        _ = try edit.clear(projectDir: f.dir)
        #expect(try f.store.load().version == before)
    }

    @Test func badRequestsLeaveTheProjectAlone() throws {
        let before = try f.store.load()
        let bad: [BackgroundEdit.Request] = [
            .video(path: image.path, crop: nil), .image(path: image.path, crop: "0,0,2,1"),
            .image(path: "missing.png", crop: nil), .motion(template: "nope", params: [], loopSeconds: 8),
            .motion(template: "demo", params: ["x=1"], loopSeconds: 8), .motion(template: "demo", params: [], loopSeconds: 0),
        ]
        for r in bad {
            #expect(throws: PipelineError.self) { try edit.set(r, projectDir: f.dir) }
        }
        #expect(throws: PipelineError.self) { try edit.setLayout("pip", projectDir: f.dir) }
        #expect(try f.store.load() == before)
    }

    @Test func motionResolvesFullCanvasAndRecordsOnce() async throws {
        _ = try edit.setLayout("cutout", projectDir: f.dir)
        _ = try edit.set(.motion(template: "demo", params: ["title=hi"], loopSeconds: 4), projectDir: f.dir)
        let project = try f.store.load()
        let resolved = try #require(try await BackgroundResolver.resolve(project, projectDir: f.dir, motion: pipeline, progress: nil))
        let spec = try #require(renderer.specs.withLock { $0.first })
        #expect(spec.safeBox == .full && spec.backdrop == .none && spec.cues.isEmpty && spec.duration == 4)
        #expect(spec.values == .object(["title": .string("hi")]))
        let recorded = try f.store.load()
        let asset = try #require(recorded.typedBackground?.asset)
        #expect(recorded.version == project.version + 1)
        #expect(resolved.kind == .motion && resolved.loops && resolved.url == f.dir.appendingPathComponent(asset))
        #expect(try MotionGC.referenceTexts(projectDir: f.dir).contains { $0.contains(asset.lowercased()) })
        _ = try await BackgroundResolver.resolve(recorded, projectDir: f.dir, motion: pipeline, progress: nil)
        #expect(renderer.count == 1)
        #expect(try f.store.load().version == recorded.version)
    }

    @Test func motionFailureIsANoteButCancellationThrows() async throws {
        _ = try edit.setLayout("cutout", projectDir: f.dir)
        _ = try edit.set(.motion(template: "demo", params: [], loopSeconds: 4), projectDir: f.dir)
        let project = try f.store.load()
        let failing = MotionPipeline(renderer: FakeMotionRenderer(failure: .timeout(frame: 7)), templatesDirectory: templates)
        let result = try await BackgroundResolver.resolveWithNotes(project, projectDir: f.dir, motion: failing)
        #expect(result.background == nil && result.notes.count == 1)
        let cancelled = MotionPipeline(renderer: FakeMotionRenderer(failure: .cancelled), templatesDirectory: templates)
        await #expect(throws: PipelineError.motion(.cancelled)) {
            try await BackgroundResolver.resolve(project, projectDir: f.dir, motion: cancelled, progress: nil)
        }
    }

    @Test func missingAndEscapingAssetsAreNotes() throws {
        var p = try f.store.load()
        p.layout = .cutout
        p.typedBackground = ProjectBackground(kind: .image, asset: "assets/background/gone.png")
        var r = BackgroundResolver.existing(p, projectDir: f.dir)
        #expect(r.background == nil && r.notes.first?.contains("missing") == true)
        p.typedBackground = ProjectBackground(kind: .image, asset: "../../x.png")
        try FileManager.default.createDirectory(at: f.dir, withIntermediateDirectories: true)
        let outside = f.dir.appendingPathComponent("../../x.png").standardizedFileURL
        if !FileManager.default.fileExists(atPath: outside.path) { try FileManager.default.copyItem(at: image, to: outside) }
        r = BackgroundResolver.existing(p, projectDir: f.dir)
        #expect(r.background == nil && r.notes.first?.contains("outside") == true)
    }

    @Test func providerDrawsTheImageCoveringTheCanvas() throws {
        let inputs = try RenderInputs.load(projectDir: f.dir)
        let provider = RenderLayerProvider(style: inputs.style, captionPlacement: inputs.captionPlacement, stills: [:],
                                           background: .init(url: image, placement: .fullFrame))
        let canvas = CGSize(width: 54, height: 96)
        let layer = try #require(provider.background(canvas: canvas))
        #expect(layer.frame.minX <= 0 && layer.frame.minY <= 0.01)
        #expect(layer.frame.maxX >= 54 && layer.frame.maxY >= 95.99)
    }
}
