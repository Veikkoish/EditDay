import EditDayCore
import Foundation
import Testing
@testable import EditDayPipeline

@Suite struct ProjectLibraryTests {
    @Test func legacyAndConcurrentLocations() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func home(_ name: String) -> EditDayPaths {
            EditDayPaths(environment: ["EDITDAY_HOME": root.appendingPathComponent(name).path, "HOME": root.path])
        }
        let paths = home("first")
        let external = root.appendingPathComponent("external")
        try ProjectStore.create(at: external, project: .new(id: "sample", title: "Legacy"))
        try FileManager.default.createDirectory(at: paths.activeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(ActiveProject(path: external.path)).write(to: paths.activeFile)
        _ = try NewProject(paths: paths).run(name: "sample")
        #expect(try ProjectLibrary.list(paths: home("first")).count == 2)
        try ProjectLibrary.setActive(external, paths: paths)
        #expect(try ProjectLibrary.list(paths: paths).count == 2)
        let history = paths.activeFile.deletingLastPathComponent().appendingPathComponent("projects.jsonl")
        try (Data(contentsOf: history) + Data("broken".utf8)).write(to: history)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<6 {
                group.addTask {
                    _ = try NewProject(paths: paths).run(name: "other-\(index)", projectsDir: root)
                }
            }
            try await group.waitForAll()
        }
        try FileManager.default.removeItem(at: external)
        #expect(throws: PipelineError.self) { try ProjectLibrary.setActive(external, paths: paths) }
        let result = try ProjectLibrary.discover(paths: paths)
        #expect(result.warning != nil)
        #expect(result.projects.count == 8)
        #expect(result.projects.filter { $0.unavailable == true }.count == 1)
        let savedActive = try ActiveProject.load(paths: paths)
        let active = try #require(savedActive)
        try ActiveProject.forget(external, paths: paths)
        #expect(try ActiveProject.load(paths: paths) == active)
        let remaining = try ProjectLibrary.discover(paths: paths)
        #expect(remaining.projects.count == 7)
        #expect(remaining.warning != nil)
        try ActiveProject.forget(active.url, paths: paths)
        #expect(try ActiveProject.load(paths: paths) == nil)
        #expect(try ActiveProject.remembered(home("second")).locations.isEmpty)
    }
}

extension ProjectLibraryTests {
    @Test func localWorkflowRejectsStaleEdits() async throws {
        let fx = try SpeechFixture()
        let original = try fx.store.load()
        let dir = fx.dir
        let useCase = Transcribe(paths: fx.sb.paths, engineFactory: { id, _ in
            #expect(id == "whisper")
            return FakeEngine()
        }, extractAudio: { _, _ in
            _ = try? ProjectStore(directory: dir).mutate(command: "concurrent") { project in
                project.title = "New title"
                return "rename"
            }
            return 10
        })
        // A rename while it listens is kept, and so are the words.
        _ = try await useCase.run(engine: "openai", projectDir: dir, initialProject: original)
        let renamed = try fx.store.load()
        #expect(renamed.title == "New title" && renamed.transcript != nil)
        // Starting from a project that is no longer the one on disk is refused.
        await #expect(throws: PipelineError.self) {
            try await fx.transcribe.run(projectDir: dir, initialProject: original)
        }
        #expect(try fx.store.load() == renamed)
        let transcribed = try fx.store.load()
        await #expect(throws: PipelineError.self) {
            try await PlanRoughcut(paths: fx.sb.paths).run(projectDir: dir, initialProject: transcribed, wordsDigest: "stale")
        }
        #expect(try fx.store.load() == transcribed)
    }
}

extension ProjectLibraryTests {
    @Test func duplicatePreservesInputsAndStartsIndependentHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("sample")
        let store = try ProjectStore.create(at: source, project: .new(id: "sample", title: "Original"))
        try Data("script".utf8).write(to: source.appendingPathComponent("script.md"))
        let copy = try store.duplicate(expectedID: "sample")
        let duplicate = try ProjectStore(directory: copy).load()
        #expect(duplicate.id != "sample")
        #expect(duplicate.title == "Original Copy")
        #expect(duplicate.version == 0)
        #expect(try Data(contentsOf: copy.appendingPathComponent("script.md")) == Data("script".utf8))
        #expect(try store.load().title == "Original")
        #expect(try store.duplicate(expectedID: "sample") != copy)
    }
}
