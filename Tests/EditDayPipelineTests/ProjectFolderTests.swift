import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct ProjectFolderTests {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var paths: EditDayPaths { EditDayPaths(environment: ["HOME": home.path]) }
    var root: URL { home.appendingPathComponent("Movies/EditDay-Projects") }
    var folders: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted() }

    @Test func folderIsNamedExactlyLikeTheTitle() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        _ = try NewProject(paths: paths).run(name: "Mökki Vlog #2")
        _ = try NewProject(paths: paths).run(name: "A/B test")
        #expect(folders == ["A:B test", "Mökki Vlog #2"])
        #expect(ProjectFolder.name(for: ".hidden") == nil && ProjectFolder.name(for: "  ") == nil)
    }

    @Test func duplicatesGetMatchingTitles() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let made = try NewProject(paths: paths).run(name: "Demo")
        let store = ProjectStore(directory: URL(fileURLWithPath: made.path))
        for _ in 0..<2 {
            let copy = try store.duplicate(expectedID: made.id)
            #expect(try ProjectStore(directory: copy).load().title == copy.lastPathComponent)
        }
        #expect(folders == ["Demo", "Demo Copy", "Demo Copy 2"])
    }

    @Test func renameMovesTheFolderAndSurvivesUndo() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let made = try NewProject(paths: paths).run(name: "demo")
        _ = try NewProject(paths: paths).run(name: "Taken")
        try ProjectLibrary.setActive(URL(fileURLWithPath: made.path), paths: paths)
        let rename = RenameProject(paths: paths)
        let cased = try rename.run(directory: URL(fileURLWithPath: made.path), title: "Demo")
        let moved = try rename.run(directory: cased, title: "Final Cut")
        #expect(folders == ["Final Cut", "Taken"])
        #expect(throws: PipelineError.self) { try rename.run(directory: moved, title: "Taken") }
        #expect(try ProjectStore(directory: moved).load().title == "Final Cut")
        let listed = try ProjectLibrary.list(paths: paths)
        #expect(listed.count == 2 && listed.allSatisfy { $0.unavailable != true })
        #expect(try ActiveProject.load(paths: paths)?.url.lastPathComponent == "Final Cut")
        try ProjectStore(directory: moved).mutate(command: "edit") { $0.style = "other"; return "edit" }
        try HistoryService(projectDir: moved).undo()
        #expect(try ProjectStore(directory: moved).load().title == "Final Cut")
        #expect(try OpenProject(paths: paths).resolve(made.id).lastPathComponent == "Final Cut")
    }

    @Test func idsStayUniqueAfterRename() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let first = try NewProject(paths: paths).run(name: "demo")
        try RenameProject(paths: paths).run(directory: URL(fileURLWithPath: first.path), title: "Final")
        #expect(try NewProject(paths: paths).run(name: "demo").id == "demo-2")
    }

    @Test func revertAfterMigrationKeepsTheFolderName() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let old = home.appendingPathComponent("Movies/EditDay/img-1")
        let store = try ProjectStore.create(at: old, project: .new(id: "img-1", title: "IMG_1"))
        try store.mutate(command: "rename") { $0.title = "Charging"; return "renamed" }
        let moved = try #require(try MigrateProjects(paths: paths).run().first)
        try HistoryService(projectDir: moved).revert(to: 0)
        #expect(try ProjectStore(directory: moved).load().title == "Charging")
    }

    @Test func oldProjectsMoveOnce() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let legacy = home.appendingPathComponent("Movies/EditDay")
        let old = legacy.appendingPathComponent("img-1")
        try ProjectStore.create(at: old, project: .new(id: "img-1", title: "wireless-charging"))
        try ActiveProject(path: old.path).save(paths: paths)
        #expect(try MigrateProjects(paths: paths).run().map(\.lastPathComponent) == ["wireless-charging"])
        #expect(try MigrateProjects(paths: paths).run().isEmpty)
        #expect(folders == ["wireless-charging"])
        #expect(try ActiveProject.load(paths: paths)?.url.lastPathComponent == "wireless-charging")
        #expect(try ProjectLibrary.list(paths: paths).count == 1)
    }

    @Test func customHomeNeverMovesProjects() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let old = home.appendingPathComponent("Movies/EditDay/img-1")
        try ProjectStore.create(at: old, project: .new(id: "img-1", title: "Keep"))
        let custom = EditDayPaths(environment: ["HOME": home.path, "EDITDAY_HOME": home.appendingPathComponent("x").path])
        #expect(try MigrateProjects(paths: custom).run().isEmpty)
        #expect(FileManager.default.fileExists(atPath: old.path))
    }
}
