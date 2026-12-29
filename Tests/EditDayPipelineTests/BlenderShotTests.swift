import EditDayCore
import Foundation
import Synchronization
import Testing
@testable import EditDayGraphics
@testable import EditDayPipeline

/// One at a time: every render encodes a clip, and many encoders at once starve the timing tests of other suites.
@Suite(.heavyMedia, .serialized) struct BlenderShotTests {
    @Test func aShotLandsInTheLibraryAndOnV2AsOneStep() async throws {
        let b = try BlenderFixture()
        let before = try b.project()
        let made = try await b.shots.add(b.request(.time(1, seconds: 2)))
        let after = try b.project()
        let source = try #require(after.sources.last), clip = try #require(after.cutaways.last)
        #expect(after.version == before.version + 1 && made.id == clip.id && made.source == source.id)
        #expect(source.role == .broll && source.path == clip.asset && abs(source.duration - 2) < 0.01 && source.fps == 30)
        #expect(source.display == PixelSize(width: 160, height: 284) && clip.lane == -1 && clip.manualRange == 1...3 && clip.title == "lamp orbit")
        #expect(source.blender?.quality == "draft" && source.blender?.step == 3 && b.blender.drawn == 20)
        #expect(FileManager.default.fileExists(atPath: b.f.dir.appendingPathComponent(source.path).path))

        let history = HistoryService(projectDir: b.f.dir)
        let undone = try history.undo().project
        #expect(undone.sameContent(as: before))
        #expect(try history.redo().project.sameContent(as: after))
    }

    @Test func wordsKeepTheShotOnTheWords() async throws {
        let b = try BlenderFixture()
        _ = try await b.shots.add(b.request(.words(3...5)))
        let clip = try #require(try b.project().cutaways.last)
        #expect(clip.start == .word(3) && clip.end == .word(5) && clip.manualRange == nil)
        _ = try await b.shots.add(b.request(.word(0, seconds: 1)))
        #expect(try b.project().cutaways.last?.manualRange?.lowerBound == 0.5)
        await #expect(throws: PipelineError.self) { try await b.shots.add(b.request(.words(3...70))) }
    }

    @Test func aTakenV2MovesTheShotUpAndSaysSo() async throws {
        let b = try BlenderFixture()
        _ = try await b.shots.add(b.request(.time(0, seconds: 2)))
        let second = try await b.shots.add(b.request(.time(1, seconds: 2)) { $0.settings = ["azimuth=90"] })
        #expect(try b.project().cutaways.last?.lane == 0 && second.lines.contains { $0.contains("V2 is taken") })
        let renders = b.blender.calls(.shot).count
        await #expect(throws: PipelineError.self) { try await b.shots.add(b.request(.time(1, seconds: 1)) { $0.lane = -1; $0.settings = ["azimuth=10"] }) }
        #expect(b.blender.calls(.shot).count == renders, "refused before rendering")
    }

    @Test func theSameShotIsNotRenderedTwice() async throws {
        let b = try BlenderFixture()
        let first = try await b.shots.add(b.request(.time(0, seconds: 1)))
        let again = try await b.shots.add(b.request(.time(3, seconds: 1)))
        #expect(again.asset == first.asset && again.source == first.source && b.blender.calls(.shot).count == 1)
        #expect(try b.project().sources.count == 2 && again.lines.contains { $0.contains("already rendered") })
        // A saved change to the model is a new picture.
        try Data("model v2, longer".utf8).write(to: b.model)
        let changed = try await b.shots.add(b.request(.library(seconds: 1)))
        #expect(changed.asset != first.asset && changed.id == nil && b.blender.calls(.prepare).count == 2)
    }

    @Test func aLinkedFileThatChangedIsNoticed() async throws {
        let b = try BlenderFixture()
        let library = b.f.sb.root.appendingPathComponent("parts.blend")
        try Data("parts 1".utf8).write(to: library)
        b.blender.libraries.withLock { $0 = [library.path] }
        let first = try await b.shots.add(b.request(.library(seconds: 1)))
        try Data("parts 2 changed".utf8).write(to: library)
        #expect(try await b.shots.add(b.request(.library(seconds: 1))).asset != first.asset)
    }

    @Test func aCancelledRenderContinuesFromItsFrames() async throws {
        let b = try BlenderFixture()
        b.blender.stop(after: 4)
        await #expect(throws: PipelineError.blender(.cancelled)) { try await b.shots.add(b.request(.time(0, seconds: 1))) }
        #expect(try b.project().cutaways.isEmpty && b.blender.drawn == 4)
        _ = try await b.shots.add(b.request(.time(0, seconds: 1)))
        #expect(b.blender.drawn == 10, "the half-written fifth frame is drawn again, the first four are not")
        let left = try FileManager.default.contentsOfDirectory(atPath: b.shots.workspace.frames.path)
        #expect(left.isEmpty)
    }

    @Test func editsMadeWhileItRendersSurvive() async throws {
        let b = try BlenderFixture()
        let store = b.f.store
        b.blender.during.withLock {
            $0 = {
                _ = try? store.mutate(command: "other") { p in
                    p.title = "Renamed meanwhile"
                    return "title"
                }
            }
        }
        _ = try await b.shots.add(b.request(.time(1, seconds: 1)))
        let project = try b.project()
        #expect(project.title == "Renamed meanwhile" && project.cutaways.count == 1)
    }

    @Test func anEmptyTimelineGetsALibraryFileOnly() async throws {
        let b = try BlenderFixture()
        try b.f.store.mutate(command: "empty") { p in
            p.sources = []; p.cuts = []
            return "empty"
        }
        let made = try await b.shots.add(b.request(.time(0, seconds: 1)))
        let project = try b.project()
        #expect(made.id == nil && project.sources.first?.role == .broll && project.cutaways.isEmpty && project.timelineCleared == true)
    }

    @Test func littleDiskSpaceStopsItBeforeItStarts() async throws {
        let b = try BlenderFixture()
        var workspace = b.shots.workspace
        workspace.freeSpace = { 8_000_000_001 }
        await #expect(throws: PipelineError.self) { try await workspace.workingCopy(of: b.model, scene: nil) }
        #expect(b.blender.calls(.prepare).isEmpty)
    }

    @Test func theOpenFilesUnsavedCopyIsUsedWhileItIsNewer() async throws {
        let b = try BlenderFixture()
        let copy = b.f.sb.root.appendingPathComponent("unsaved.blend")
        try Data("unsaved".utf8).write(to: copy)
        let made = try await b.shots.add(b.request(.library(seconds: 1)) { $0.copy = copy.path })
        #expect(b.blender.calls(.prepare).last?.blend == copy.path && made.lines.contains { $0.contains("unsaved changes") })
        #expect(try b.project().sources.last?.blender?.blend == b.model.path)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: b.model.path)
        _ = try await b.shots.add(b.request(.library(seconds: 1)) { $0.copy = copy.path })
        #expect(b.blender.calls(.prepare).last?.blend == b.model.path)
    }

    @Test func stillsMakeOneLabelledSheet() async throws {
        let b = try BlenderFixture()
        let sheet = try await b.shots.still(b.request(.library(seconds: 5)), kind: .angles)
        #expect(sheet.labels.first == "azimuth=0 height=8" && FileManager.default.fileExists(atPath: sheet.path))
        #expect(try await b.shots.still(b.request(.library(seconds: 5)), kind: .view).labels == ["0.0 s", "2.5 s", "4.9 s"])
        #expect(try b.project().sources.count == 1)
    }

    @Test func oneFrameOfAPlacedShotTriesSettingsAndChangesNothing() async throws {
        let b = try BlenderFixture()
        let made = try await b.shots.add(b.request(.time(1, seconds: 2)) { $0.name = "Lamp" })
        let before = try b.project(), clip = try #require(made.id)
        var request = BlenderShots.RenderRequest(id: clip)
        (request.settings, request.samples) = (["light=2"], 64)
        let frame = try await b.shots.frame(request, at: 0.5)
        let job = try #require(b.blender.calls(.shot).last?.job)
        #expect(job["first"] == .int(15) && job["last"] == .int(16) && job["samples"] == .int(64) && job["values"]?["light"]?.doubleValue == 2)
        #expect(frame.time == 0.5 && frame.width == 320 && frame.height == 568, "full size, as in the final render")
        #expect(FileManager.default.fileExists(atPath: frame.path) && frame.path.contains("/derived/blender/"))
        #expect(try b.project() == before)
        #expect(try await b.shots.frame(.init(id: clip), at: 99).time == Double(59) / 30, "kept inside the shot")
        await #expect(throws: PipelineError.self) { try await b.shots.frame(.init(id: "S1"), at: 0) }
        request.samples = 0
        await #expect(throws: PipelineError.self) { try await b.shots.frame(request, at: 0) }

        let session = try await ProjectSession.open(b.f.dir, watch: false)
        let content = await session.content
        func shown(_ time: Double) -> Double? { BlenderShots.shotTime(of: clip, at: time, project: before, timeline: content.timeline) }
        #expect(abs(try #require(shown(1.75)) - 0.75) < 0.05 && shown(0.5) == nil && shown(3.5) == nil)
    }

    /// More samples make the same picture cleaner; it does not become another shot or another quality.
    @Test func samplesOfOneShotCanBeSet() async throws {
        let b = try BlenderFixture()
        let made = try await b.shots.add(b.request(.time(1, seconds: 1)))
        var request = BlenderShots.RenderRequest(id: try #require(made.id))
        request.samples = 32
        #expect(try await b.shots.render(request).changed)
        let recipe = try #require(try b.project().sources.last?.blender)
        #expect(recipe.samples == 32 && recipe.quality == "draft" && recipe.step == 3)
        #expect(try await b.shots.render(BlenderShots.RenderRequest(id: request.id)).changed == false, "rendering again keeps the samples")
    }

    @Test func settingsAreCheckedBeforeBlenderStarts() async throws {
        let apply = { (items: [String]) throws(PipelineError) in try BlenderShotSettings.applying(items, to: ["zoom": .number(2)], shot: "orbit") }
        #expect(try apply(["turn=60", "zoom=", "dof=off", "hide=Plane, Cube"]) ==
            ["turn": .number(60), "dof": .bool(false), "hide": .array([.string("Plane"), .string("Cube")])])
        #expect(try apply(["material=Coils=copper"])["materials"] == .object(["Coils": .string("copper")]))
        for bad in ["turn=fast", "trun=60", "zoom=0", "floor=maybe", "turn"] { #expect(throws: PipelineError.self) { try apply([bad]) } }
        #expect(try BlenderShotSettings.applying(["coils=3"], to: [:], shot: "custom") == ["coils": .number(3)])
        let b = try BlenderFixture()
        await #expect(throws: PipelineError.self) { try await b.shots.add(b.request(.library(seconds: 1)) { $0.shot = "spin" }) }
        await #expect(throws: PipelineError.self) { try await b.shots.add(b.request(.library(seconds: 1)) { $0.shot = "custom" }) }
        #expect(b.blender.calls.isEmpty)
    }

    @Test func aLongNameStillFindsItsOwnRender() async throws {
        let b = try BlenderFixture()  // the 40th character of the file name is a dash
        let made = try await b.shots.add(b.request(.time(1, seconds: 1)) { $0.name = String(repeating: "x", count: 39) + " from the left" })
        let again = try await b.shots.render(.init(id: made.source))
        #expect(!again.changed && again.asset == made.asset)
    }

    @Test func aShotOnV1IsReportedAsRendered() async throws {
        let b = try BlenderFixture()
        let made = try await b.shots.add(b.request(.library(seconds: 1)))
        try b.f.store.mutate(command: "v1") { p in
            p.cuts.append(Cut(id: "v1", source: made.source, in: 0, out: 1))
            return "v1"
        }
        try Data("model v2, longer".utf8).write(to: b.model)
        let result = try await b.shots.render(.init(id: made.source))
        #expect(result.changed && result.id == nil && result.asset != made.asset)
    }

    @Test func aSecondRequestInTheQueueStartsFromTheFirstOnesResult() async throws {
        let b = try BlenderFixture()
        let made = try await b.shots.add(b.request(.time(1, seconds: 1)))
        b.blender.during.withLock { $0 = { try? await Task.sleep(for: .milliseconds(400)) } }
        var closer = BlenderShots.RenderRequest(id: made.source), copper = closer
        closer.settings = ["zoom=2"]
        copper.settings = ["material=Coils=copper"]
        async let first = b.shots.render(closer)
        async let second = b.shots.render(copper)
        let changed = try await [first.changed, second.changed]
        let values = try #require(try b.project().sources.last?.blender?.values)
        #expect(changed == [true, true] && values["zoom"]?.doubleValue == 2 && values["materials"] != nil)
    }

    @Test func cancellingAtTheVeryEndAddsNothing() async throws {
        let b = try BlenderFixture(), before = try b.project()
        await #expect(throws: PipelineError.blender(.cancelled)) {
            try await b.shots.add(b.request(.time(1, seconds: 1))) { step, fraction in
                if step == .encoding, fraction >= 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        #expect(try b.project() == before)
    }

    @Test func cancellingNeverDeletesAFinishedRender() async throws {
        let b = try BlenderFixture(), made = try await b.shots.add(b.request(.time(1, seconds: 1)))
        await #expect(throws: PipelineError.self) {
            try await b.shots.render(.init(id: made.source)) { _, _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        #expect(FileManager.default.fileExists(atPath: b.f.dir.appendingPathComponent(made.asset).path))
    }

    @Test func progressNeverGoesBack() async throws {
        let b = try BlenderFixture(), seen = Mutex<[Double]>([]), board = b.shots.jobs
        _ = try await b.shots.add(b.request(.time(1, seconds: 1))) { _, _ in
            seen.withLock { $0 += board.running().map(\.fraction) }
        }
        let fractions = seen.withLock { $0 }
        #expect(fractions == fractions.sorted())
        #expect(BlenderStep.rendering.overall(1) == BlenderStep.encoding.overall(0) && BlenderStep.encoding.overall(1) == 1)
    }

    @Test func anglesUseTheCamerasOfTheChosenScene() async throws {
        let b = try BlenderFixture()
        b.blender.scenes.withLock { $0 = [("Scene", ["Hero"]), ("Closeup", ["Macro"])] }
        let labels = try await b.shots.still(b.request(.library(seconds: 1)) { $0.scene = "Closeup" }, kind: .angles).labels
        #expect(labels.contains("camera=Macro") && !labels.contains("camera=Hero"))
    }
}

/// Renders for real: `EDITDAY_BLENDER_TEST=1 swift test --filter BlenderIntegrationTests`.
struct BlenderIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EDITDAY_BLENDER_TEST"] == "1")) func tenFramesOfACube() async throws {
        let b = try BlenderFixture()
        let blender = BlenderRenderer()
        let script = b.f.sb.root.appendingPathComponent("cube.py"), cube = b.f.sb.root.appendingPathComponent("cube.blend")
        try "bpy.ops.mesh.primitive_cube_add(size=0.1)".write(to: script, atomically: true, encoding: .utf8)
        _ = try await blender.run(.build, blend: nil, job: ["new": .bool(true), "script": .string(script.path), "output": .string(cube.path), "fps": .number(30),
                                                           "width": .int(320), "height": .int(568), "total": .int(10)], log: nil, onFrame: nil)
        let shots = BlenderShots(projectDir: b.f.dir, paths: b.f.sb.paths, renderer: blender, finder: BlendFinder(roots: [], recentLists: []), freeSpace: { .max })
        var request = BlenderShots.AddRequest(file: cube.path, placement: .time(1, seconds: 10.0 / 30))
        request.quality = "medium"
        let made = try await shots.add(request)
        let source = try #require(try b.project().sources.last)
        #expect(made.id != nil && source.blender?.step == 1 && abs(source.duration - 10.0 / 30) < 0.001)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["EDITDAY_BLENDER_TEST"] == "1")) func aBackdropAskedForAsTheSubjectStays() async throws {
        let b = try BlenderFixture(), script = b.f.sb.root.appendingPathComponent("table.py")
        try """
        bpy.ops.mesh.primitive_plane_add(size=4); bpy.context.object.name = "Table"
        bpy.ops.mesh.primitive_cube_add(size=0.2); bpy.context.object.name = "Box"
        """.write(to: script, atomically: true, encoding: .utf8)
        let shots = BlenderShots(projectDir: b.f.dir, paths: b.f.sb.paths, renderer: BlenderRenderer(), finder: BlendFinder(roots: [], recentLists: []))
        _ = try await shots.make(.init(name: "table", script: script.path, duration: 1))
        func hidden(_ subject: [String]) async throws -> Bool {
            var request = BlenderShots.AddRequest(file: "table", placement: .library(seconds: 0.1))
            request.subject = subject
            return try await shots.still(request, kind: .view).lines.contains { $0.contains("hid the floor") }
        }
        #expect(try await hidden([]))
        #expect(try await !hidden(["Table"]))
    }

    /// A copy of unsaved work may be the only record of what a clip shows.
    @Test func copiesOfUnsavedFilesAreNeverSwept() throws {
        let b = try BlenderFixture(), fm = FileManager.default, workspace = b.shots.workspace
        let copy = workspace.open.appendingPathComponent("lamp.blend"), scene = workspace.scenes.appendingPathComponent("old/scene.blend")
        for file in [copy, scene] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        workspace.sweep(now: Date().addingTimeInterval(400 * 86_400))
        #expect(fm.fileExists(atPath: copy.path) && !fm.fileExists(atPath: scene.path))
    }
}
