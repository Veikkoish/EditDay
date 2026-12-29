import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

/// One at a time: every render encodes a clip, and many encoders at once starve the timing tests of other suites.
@Suite(.heavyMedia, .serialized) struct BlenderOneOffTests {
    private func script(_ b: BlenderFixture, _ text: String) throws -> String {
        let file = b.f.sb.root.appendingPathComponent("build.py")
        try Data(text.utf8).write(to: file)
        return file.path
    }

    @Test func aOneOffIsBuiltWithItsScriptBesideIt() async throws {
        let b = try BlenderFixture(), before = try b.project().version
        let made = try await b.shots.make(.init(name: "Palm Coils", script: try script(b, "one"), duration: 2))
        #expect(made.blend == "blender/palm-coils.blend" && made.script == "blender/palm-coils.py")
        #expect(try String(contentsOf: b.f.dir.appendingPathComponent(made.script), encoding: .utf8) == "one")
        // Untouched: the changed script may build it again. The project itself is not edited.
        _ = try await b.shots.make(.init(name: "Palm Coils", script: try script(b, "two"), duration: 2))
        #expect(try String(contentsOf: b.f.dir.appendingPathComponent(made.script), encoding: .utf8) == "two")
        #expect(try b.project().version == before && b.blender.calls(.build).allSatisfy { $0.job["new"] == .bool(true) && $0.job["total"] == .int(60) })
        let shot = try await b.shots.add(.init(file: "palm-coils", placement: .library(seconds: 1)))
        #expect(try b.project().sources.last?.blender?.blend == made.blend && shot.lines.contains { $0.contains("palm-coils.blend") })
    }

    @Test func aHandEditIsNeverBuiltOver() async throws {
        let b = try BlenderFixture()
        let path = try script(b, "one")
        let made = try await b.shots.make(.init(name: "coils", script: path, duration: 1)), file = b.f.dir.appendingPathComponent(made.blend)
        try Data("changed by hand".utf8).write(to: file)
        await #expect(throws: PipelineError.self) { try await b.shots.make(.init(name: "coils", script: path, duration: 1)) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "changed by hand" && b.blender.calls(.build).count == 1)
        // The next change works on the file itself, and after that the build script no longer describes it.
        _ = try await b.shots.edit("coils", script: path, duration: 1)
        #expect(b.blender.calls(.build).last?.blend == file.path && b.blender.calls(.build).last?.job["new"] == .bool(false))
        await #expect(throws: PipelineError.self) { try await b.shots.make(.init(name: "coils", script: path, duration: 1)) }
    }

    @Test func onlyOneOffsAreEverWritten() async throws {
        let b = try BlenderFixture(), path = try script(b, "one")
        await #expect(throws: PipelineError.self) { try await b.shots.edit(b.model.path, script: path, duration: 1) }
        #expect(b.blender.calls(.build).isEmpty)
    }

    @Test func oneChangeRendersAgainInPlace() async throws {
        let b = try BlenderFixture()
        let first = try await b.shots.add(b.request(.time(1, seconds: 2)) { $0.settings = ["azimuth=40"]; $0.name = "Lamp" })
        let id = try #require(first.id), old = try b.project()
        let second = try await b.shots.render({ var r = BlenderShots.RenderRequest(id: id); r.settings = ["material=Coils=copper"]; return r }())
        let now = try b.project(), before = try #require(old.sources.last?.blender), after = try #require(now.sources.last?.blender)
        #expect(second.source == first.source && second.asset != first.asset && now.sources.count == old.sources.count && now.version == old.version + 1)
        var expected = before
        expected.values["materials"] = .object(["Coils": .string("copper")])
        #expect(after.isSameShot(as: expected) && after.quality == "draft")
        var clip = try #require(old.cutaways.last)
        clip.asset = second.asset
        #expect(now.cutaways.last == clip && second.asset.hasPrefix("media/blender/lamp-"))
        #expect(FileManager.default.fileExists(atPath: b.f.dir.appendingPathComponent(first.asset).path), "undo needs the old file")
        let again = try await b.shots.render(.init(id: id))
        #expect(again.version == now.version && again.lines[0].contains("nothing changed"))
        await #expect(throws: PipelineError.self) { try await b.shots.render(.init(id: "nope")) }
    }

    @Test func aBuildScriptChangedByHandIsNotReplaced() async throws {
        let b = try BlenderFixture(), path = try script(b, "one")
        let made = try await b.shots.make(.init(name: "coils", script: path, duration: 1)), kept = b.f.dir.appendingPathComponent(made.script)
        try Data("tuned by hand".utf8).write(to: kept)
        await #expect(throws: PipelineError.self) { try await b.shots.make(.init(name: "coils", script: path, duration: 1)) }
        #expect(try String(contentsOf: kept, encoding: .utf8) == "tuned by hand")
        // The changed script itself may build the model again.
        _ = try await b.shots.make(.init(name: "coils", script: made.script, duration: 1))
        _ = try await b.shots.make(.init(name: "coils", script: path, duration: 1))
        #expect(try String(contentsOf: kept, encoding: .utf8) == "one")
    }

    @Test func aMovedProjectKeepsItsRenders() async throws {
        let b = try BlenderFixture()
        _ = try await b.shots.make(.init(name: "coils", script: try script(b, "one"), duration: 1))
        let first = try await b.shots.add(.init(file: "coils", placement: .time(1, seconds: 1)))
        let moved = b.f.dir.deletingLastPathComponent().appendingPathComponent("renamed")
        try FileManager.default.moveItem(at: b.f.dir, to: moved)
        let shots = BlenderShots(projectDir: moved, paths: b.f.sb.paths, renderer: b.blender, finder: b.shots.finder, freeSpace: { .max })
        #expect(try await !shots.render(.init(id: first.source)).changed)
    }
}
